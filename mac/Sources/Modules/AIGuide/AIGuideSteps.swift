import AppKit
import os

/// `run_steps`：一次交来的一串步骤，在本机连着做（docs/ai-guide/STEPS.md）。
/// 这里只负责找元素和排队；动手的全是原来的 click / type / press，规矩一样。
extension AIGuideService {
    private static let stepLog = Logger(subsystem: "com.baobox.app", category: "aiguide")
    private static let runTime: TimeInterval = 60
    /// 要点的东西还没出现、还是灰的，等这么久。
    private static let findTime: TimeInterval = 5

    func runSteps(_ raw: [String: Any], _ client: String, _ generation: Int) async throws -> MCPToolResult {
        guard let wanted = GuideArguments.text(raw["app"]) else { throw GuideArgumentError(message: "app is required") }
        let steps = try GuideStep.parse(raw["steps"])
        let app = try Self.resolve(wanted).get()
        let bundleID = app.bundleIdentifier ?? Self.name(of: app)
        try await permitSteps(app, bundleID: bundleID, client, generation)

        let start = Date()
        var window = GuideArguments.integer(raw["window"])
        var done: [String] = [], stopped: String?
        isRunningSteps = true
        defer { isRunningSteps = false }
        for (index, step) in steps.enumerated() {
            guard Date().timeIntervalSince(start) < Self.runTime else {
                stopped = "Stopped before step \(index + 1) of \(steps.count): time is up. Call run_steps again with the remaining steps."
                break
            }
            let began = Date()
            defer { Self.stepLog.notice("step \(index + 1) of \(steps.count): \(Date().timeIntervalSince(began), format: .fixed(precision: 1))s") }
            do {
                done.append("\(index + 1). \(step.label): " + (try await run(step, isFirst: index == 0, app, bundleID: bundleID, window: &window, client, generation)))
            } catch {
                let reason = Self.message(of: error)
                stopped = "Stopped at step \(index + 1) of \(steps.count) (\(step.label)): \(reason)" + (index + 1 < steps.count ? "\nThe steps after it were not done." : "")
                    + (done.isEmpty ? "" : "\nWhen you go on, do not repeat the steps that are done, except to open a menu that has closed.")
                break
            }
        }
        isRunningSteps = false
        // 中间读过的 AI 没见过：和它上次看到的比。
        dropScratch()
        let head = (stopped ?? "All \(steps.count) steps are done.") + (done.isEmpty ? "" : "\nDone:\n" + done.joined(separator: "\n"))
        guard isActive(client), actionGeneration == generation, mayLook(client, bundleID) else { return .error(head) }
        guard !app.isTerminated else { return .text(head + "\n\(Self.name(of: app)) is no longer running.") }
        let now = await read(app, bundleID: bundleID, LookArguments([:]), client: client, afterAction: true)
        let body = head + "\n\n" + (now.content.first?["text"] as? String ?? "")
        return stopped == nil ? .text(body) : .error(body)
    }

    /// 返回这一步的结果，一句话。
    private func run(_ step: GuideStep, isFirst: Bool, _ app: NSRunningApplication, bundleID: String, window: inout Int?, _ client: String, _ generation: Int) async throws -> String {
        func act(_ result: MCPToolResult) throws -> String {
            let text = result.content.first?["text"] as? String ?? ""
            if result.isError { throw GuideArgumentError(message: text) }
            return text
        }
        func click(_ id: GuideElementID) async throws -> String {
            try act(await self.click(ClickArguments(["element": id.text]), client, generation))
        }
        func locate(_ target: GuideStep.Target, _ want: GuideFinder.Want) async throws -> (id: GuideElementID, element: GuideElement) {
            let found = try await find(target, want, app, bundleID: bundleID, window: window, client, generation)
            // 做完一步可能换了窗口（弹出对话框）：给的窗口只管第一次找。
            return found
        }
        defer { window = nil }
        // 前面的步骤可能开了新窗口（cmd+n）：那是我们自己开的，读过就能接着在里面按键、打字。第一步不行，免得按进用户的另一扇窗。
        func noteFront() async {
            if !isFirst { _ = await read(app, bundleID: bundleID, LookArguments([:]), client: client, scratch: true) }
        }
        switch step.action {
        case .click(let target):
            return try await click(try await locate(target, .any).id)
        case .type(let target, let text, let replace, let enter):
            var raw: [String: Any] = ["text": text, "replace": replace, "enter": enter]
            guard let target else {
                await noteFront()
                raw["app"] = bundleID
                raw["window"] = window
                return try act(await type(TypeArguments(raw), client, generation))
            }
            let id = try await locate(target, .field).id
            raw["element"] = id.text
            return try act(await type(TypeArguments(raw), client, generation)) + (enter ? "" : await value(of: id))
        case .check(let target, let on):
            let found = try await locate(target, .toggle)
            let wanted = on ? "on" : "off"
            if found.element.value == wanted { return "already \(wanted)" }
            guard on || found.element.role != "AXRadioButton" else { throw GuideArgumentError(message: "a radio button cannot be turned off: check another one instead") }
            let outcome = try await click(found.id)
            guard found.element.value != nil else { return outcome }
            let now = await element(found.id)?.value
            guard now == nil || now == wanted else { throw GuideArgumentError(message: "clicked, but it is still \(now ?? "")") }
            return outcome + (now.map { ", now \($0)" } ?? "")
        case .choose(let target, let option):
            let popup = try await locate(target, .popup)
            if popup.element.value == option { return "already \"\(option)\"" }
            let opened = try await click(popup.id)
            let item = try await locate(GuideStep.Target(which: .name(option)), .option)
            let chosen = try await click(item.id) + (await value(of: popup.id))
            return opened.contains(Self.allowedNote) && !chosen.contains(Self.allowedNote) ? chosen + Self.allowedNote : chosen
        case .press(let keys):
            var raw: [String: Any] = ["app": bundleID, "keys": keys]
            raw["window"] = window
            await noteFront()
            return try act(await press(PressArguments(raw), client, generation))
        case .wait(let text, let gone, let seconds):
            let start = Date()
            var absent = 0
            while true {
                // nil = 这一遍没读到（App 忙、窗口不在这个桌面）：不能当成「没了」。App 忙时还可能只读到一半，连着两遍都没有才算。
                let isThere = try await isShown(text, app, window: window, client, generation)
                absent = isThere == false ? absent + 1 : 0
                if gone ? absent >= 2 : isThere == true { return gone ? "gone" : "it is there" }
                guard Date().timeIntervalSince(start) < seconds else {
                    throw GuideArgumentError(message: gone ? "it is still there after \(Int(seconds)) seconds" : "it did not appear within \(Int(seconds)) seconds")
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    private func value(of id: GuideElementID) async -> String {
        await element(id)?.value.map { ", now \"\($0)\"" } ?? ""
    }

    private func element(_ id: GuideElementID) async -> GuideElement? {
        guard let (snapshot, item) = try? item(id) else { return nil }
        return await Self.touching(snapshot.pid) { WindowReader.reread(item) }
    }

    /// 找到能用的才返回；没出现、还是灰的，等一会儿。
    private func find(_ target: GuideStep.Target, _ want: GuideFinder.Want, _ app: NSRunningApplication, bundleID: String, window: Int?,
                      _ client: String, _ generation: Int) async throws -> (id: GuideElementID, element: GuideElement) {
        if case .id(let id) = target.which {
            let (snapshot, item) = try item(id)
            // 授权是按 App 问的，编号不能带到别的 App 去。
            guard snapshot.client == client, snapshot.pid == app.processIdentifier else { throw GuideArgumentError(message: "\(id.text) is not in \(Self.name(of: app)).") }
            let live = await Self.touching(snapshot.pid) { WindowReader.reread(item) }
            return (id, live ?? item.element)
        }
        guard case .name(let name) = target.which else { throw GuideArgumentError(message: "give name or element") }
        let start = Date()
        while true {
            try stillRunning(client, generation)
            // 等的时候状态条和 Esc 也得在。
            GuideSession.shared.begin(client: client, app: Self.name(of: app), pid: app.processIdentifier)
            // 先只找对得上的（大页面也能找全）；没有再整扇读一遍，按旁边的字认。
            for query in [name, nil] {
                var raw: [String: Any] = [:]
                raw["query"] = query
                raw["window"] = window
                let reply = await read(app, bundleID: bundleID, LookArguments(raw), client: client, scratch: true)
                if reply.isError { throw GuideArgumentError(message: reply.content.first?["text"] as? String ?? "the window could not be read") }
                guard let latest = latestSnapshot(pid: app.processIdentifier, client: client) else { break }
                let elements = latest.items.map { $0?.element }
                switch GuideFinder.find(target, want: want, in: elements) {
                case .one(let index):
                    guard let element = elements[index] else { continue }
                    if element.enabled { return (GuideElementID(snapshot: latest.id, index: index + 1), element) }
                    if Date().timeIntervalSince(start) >= Self.findTime { throw GuideArgumentError(message: "it is disabled") }
                case .several(let indexes):
                    // 只找名字时读不到同一行别的字：整扇再读一遍。
                    raw["query"] = nil
                    _ = await read(app, bundleID: bundleID, LookArguments(raw), client: client, scratch: true)
                    let around = latestSnapshot(pid: app.processIdentifier, client: client)?.items.map { $0?.element } ?? []
                    let lines = indexes.prefix(12).enumerated().compactMap { order, index in
                        elements[index].map { "nth=\(order + 1): \(GuideElement.shortRole($0.role)) \"\($0.name ?? "")\"" + ($0.place == .offscreen ? " offscreen" : "") + Self.rowNote($0, around) }
                    }
                    throw GuideArgumentError(message: "\(indexes.count) elements match equally well. Add nth or role, or use an id: " + lines.joined(separator: "; "))
                case .none: continue
                }
                break
            }
            guard Date().timeIntervalSince(start) < Self.findTime else {
                let kind = [GuideFinder.Want.field: "text field", .toggle: "checkbox or radio button", .popup: "popup", .option: "option"][want] ?? "element"
                throw GuideArgumentError(message: "no \(kind) called \(target.label) was found")
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    private static func rowNote(_ element: GuideElement, _ around: [GuideElement?]) -> String {
        let text = GuideFinder.rowText(of: element, in: around)
        return text.isEmpty ? "" : " in the row \"\(text)\""
    }

    private func isShown(_ text: String, _ app: NSRunningApplication, window: Int?, _ client: String, _ generation: Int) async throws -> Bool? {
        try stillRunning(client, generation)
        GuideSession.shared.begin(client: client, app: Self.name(of: app), pid: app.processIdentifier)
        let pid = app.processIdentifier
        guard !app.isTerminated else { throw GuideArgumentError(message: "\(Self.name(of: app)) is no longer running") }
        return await Self.touching(pid) {
            (try? WindowReader.scan(pid: pid, windowID: window, query: text))?.items.contains { $0.element.place != .menuBar && $0.element.place != .offscreen }
        }
    }
}
