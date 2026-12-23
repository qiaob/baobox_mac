import AppKit
import ApplicationServices

/// 看和指的实现（docs/ai-guide/DESIGN.md §2、§4）。主线程上调度，读窗口、截图在后台。
/// 替用户动手的在 `AIGuideActions.swift`；这个文件里不合成鼠标 / 键盘事件。
@MainActor
final class AIGuideService: ObservableObject {
    static let shared = AIGuideService()

    /// 哪个 AI 能看哪个 App；设置页显示。
    @Published private(set) var grants: GuideGrants
    /// 哪个 AI 能操作哪个 App。
    @Published private(set) var actionGrants: GuideGrants
    /// 最近的操作，新的在前；只在内存里。
    @Published var actionLog: [LogEntry] = []
    /// 「允许这一次」。用掉了、或中间做过别的动作就清掉。
    var approvals: [String: GuideApproval] = [:]
    /// 眼前这个动作用的是什么时候点的「允许」；nil = 没用到。
    var usedApproval: Date?
    /// 眼前这个动作动的是哪个 App；上一次清许可时 `GuideInput.count` 是多少（对不上 = 之后又动过手）。
    var actingPid: pid_t = 0
    var settledInput = 0
    /// 菜单是从哪打开的。菜单开着时系统不报焦点在哪，里面的「移到废纸篓」管的是谁，要从这里找。
    var menuOrigin: MenuOrigin?
    /// 正在做 `run_steps`：每一步做完不读整扇窗。
    var isRunningSteps = false
    /// 长按、拖动时左键按在哪；nil = 没按着。
    var heldAt: CGPoint?
    /// 正在做动作的客户端；一次只做一个。
    var actingClient: String?
    /// 用户每叫停一次加一：进行中的动作发现变了就不再往下做。
    private(set) var actionGeneration = 0

    struct Snapshot {
        let id: Int
        let pid: pid_t
        let bundleID: String
        let appName: String
        let windowID: Int
        /// nil = 后来没了；编号不挪。
        var items: [WindowReader.Item?]
        let client: String
        /// 整扇窗都在里面（没用过滤词）：动手之后可以只说变化。
        let isWhole: Bool
        /// `run_steps` 中间读的，AI 没见过，做完就丢。
        var isScratch = false
    }

    /// 同一个 AX 元素。
    private struct ElementKey: Hashable {
        let handle: AXUIElement
        static func == (a: Self, b: Self) -> Bool { CFEqual(a.handle, b.handle) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(handle)) }
    }

    /// 最近几次 `look`，新的在后。
    private var snapshots: [Snapshot] = []
    /// 每个客户端各留最近这么多份，更早的编号作废（服务说明里也写着这个数）；`run_steps` 中间读的另算，不挤掉 AI 手里的编号。
    nonisolated static let maxSnapshots = 8
    private static let maxScratch = 4
    /// 每个客户端读过哪些窗口。编号只留最近几次的，「读过没有」不跟着忘：
    /// 去别的 App 做几步再回来按键，曾经被说成没读过这扇窗（2026-12-22 实测）。
    private var readWindows: [String: Set<Int>] = [:]
    /// 从随机数起：Baobox 重启后，AI 手里的旧编号不会碰巧指到新元素上。
    private var nextSnapshot = Int.random(in: 1...899)

    /// 被用户叫停、还没同意继续的客户端：一直允许的 App 也要先问一次。
    /// 值 = 叫停之后用户又重新同意过的 App。
    private var stoppedClients: [String: Set<String>] = [:]
    /// 叫停之后还没说能继续。
    func isStopped(_ client: String, _ bundleID: String) -> Bool { stoppedClients[client].map { !$0.contains(bundleID) } ?? false }

    private init() {
        func saved(_ key: String) -> GuideGrants {
            GuideGrants(saved: UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([GuideGrants.Entry].self, from: $0) } ?? [])
        }
        grants = saved(AIGuideEnv.grantsKey)
        actionGrants = saved(AIGuideEnv.actionGrantsKey)
        GuideSession.shared.onStop = { [weak self] client in self?.stopActions(client: client) }
    }

    /// 关掉功能：撤标记、撤授权弹窗、丢掉读过的内容。
    func reset() {
        GuideOverlay.shared.clear()
        GuideConsentPanel.shared.cancelAll()
        grants.dropTemporary(all: true)
        dropActions()
        snapshots = []
        readWindows = [:]
    }

    /// 功能还开着、这个客户端没被断开。等了一阵的请求在交出内容之前都要再问一次。
    func isActive(_ client: String) -> Bool {
        UserDefaults.standard.bool(forKey: AIGuideEnv.enabledKey) && AIGuideTokens.shared.has(client)
    }

    static let inactiveMessage = "The user turned this off or disconnected you. Stop using these tools."
    static let inactive = MCPToolResult.error(inactiveMessage)

    func call(_ name: String, _ arguments: [String: Any], client: String) async -> MCPToolResult {
        guard isActive(client) else { return Self.inactive }
        switch name {
        case "look":
            do {
                return await look(LookArguments(arguments), region: try GuideRegion.parse(arguments), client: client)
            } catch {
                return .error((error as? GuideArgumentError)?.message ?? "invalid arguments")
            }
        case "point":
            do {
                return await point(try PointArguments(arguments), client: client)
            } catch let error as GuideArgumentError {
                return .error(error.message)
            } catch {
                return .error("invalid arguments")
            }
        case "click", "type", "press", "scroll", "open_app", "run_steps", "drag": return await act(name, arguments, client: client)
        case "clear":
            GuideOverlay.shared.clear()
            return .text("cleared")
        default:
            return .error("unknown tool: \(name)")
        }
    }

    // MARK: - 授权

    func removeActionGrant(id: String) {
        actionGrants.remove(id: id)
        saveGrants()
    }

    /// 能看：允许过看，或者允许过操作（操作包含看）。
    func mayLook(_ client: String, _ bundleID: String) -> Bool {
        switch grants.decision(client: client, bundleID: bundleID) {
        case .allowed: return true
        case .denied: return false
        case .ask: return actionGrants.decision(client: client, bundleID: bundleID) == .allowed
        }
    }

    func recordActionAnswer(_ answer: GuideGrants.Answer, client: String, bundleID: String, appName: String) {
        guard Self.actionsEnabled else { return }
        actionGrants.record(answer, client: client, bundleID: bundleID, appName: appName)
        if answer != .never { stoppedClients[client]?.insert(bundleID) }
        saveGrants()
    }

    /// 叫停之后用户点了「继续」：一直允许的照旧。
    func resumeActions(client: String) { stoppedClients[client] = nil }

    /// 用户按了 Esc / 「停止」：手上的动作作废，这个客户端再要操作得重新问。
    private func stopActions(client: String) {
        actionGeneration += 1
        approvals = [:]
        actionGrants.dropTemporary(client: client)
        stoppedClients[client] = []
        GuideConsentPanel.shared.cancelActions(client: client)
    }

    /// 关掉「允许操作」：全停。
    func dropActions() {
        actionGeneration += 1
        approvals = [:]
        actionGrants.dropTemporary(all: true)
        stoppedClients = [:]
        GuideConsentPanel.shared.cancelActions()
        GuideSession.shared.end()
    }

    func removeGrant(id: String) {
        grants.remove(id: id)
        saveGrants()
    }

    /// 断开一个客户端：令牌作废，它的授权全清掉。
    func forget(client: String) {
        AIGuideTokens.shared.revoke(client)
        GuideConsentPanel.shared.cancel(client: client)
        GuideOverlay.shared.clear(client: client)
        grants.removeAll(client: client)
        actionGrants.removeAll(client: client)
        stoppedClients[client] = nil
        readWindows[client] = nil
        snapshots.removeAll { $0.client == client }
        if actingClient == client { actionGeneration += 1 }
        GuideSession.shared.end(client: client)
        saveGrants()
    }

    /// 去掉到点的「允许一小时」（设置页开着时每秒问一次，没变就不发通知）。
    func dropExpiredGrants() {
        var current = grants
        current.dropTemporary()
        if current != grants { grants = current }
        current = actionGrants
        current.dropTemporary()
        if current != actionGrants { actionGrants = current }
    }

    private func saveGrants() {
        UserDefaults.standard.set(try? JSONEncoder().encode(grants.saved), forKey: AIGuideEnv.grantsKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(actionGrants.saved), forKey: AIGuideEnv.actionGrantsKey)
    }

    /// nil = 可以看；否则是给 AI 的回复。
    private func requestAccess(client: String, app: NSRunningApplication, bundleID: String) async -> MCPToolResult? {
        let name = Self.name(of: app)
        if mayLook(client, bundleID) { return nil }
        if grants.decision(client: client, bundleID: bundleID) == .denied {
            return .error("The user does not allow you to look at \(name). They can change this in Baobox settings, Computer Use. Do not ask again.")
        }
        let answer = await GuideConsentPanel.shared.ask(.look(app: name), client: client, icon: app.icon,
                                                        key: ["look", client, bundleID].joined(separator: "\u{1F}")) { [weak self] answer in
            // 等的那一头可能已经超时走了，答案照样记下。
            self?.grants.record(answer, client: client, bundleID: bundleID, appName: name)
            self?.saveGrants()
        }
        // 等的时候关了功能、断开了它：弹窗已经撤了，不是「还没回答」。
        guard isActive(client) else { return Self.inactive }
        switch answer {
        case .hour, .always, .once: return nil
        case .never: return .error("The user declined to let you look at \(name). Do not ask again.")
        case nil:
            return .error("waiting_for_permission: the user has not answered yet. Tell them Baobox is asking whether you may look at \(name), then call look again.")
        }
    }

    // MARK: - look

    private func look(_ arguments: LookArguments, region: GuideRegion?, client: String) async -> MCPToolResult {
        guard Permissions.hasAccessibility else {
            return .error("Baobox has no \(Permissions.accessibilityName) permission, so it cannot read windows. Ask the user to turn it on in Baobox settings, Computer Use.")
        }
        guard let wanted = arguments.app else { return await listApps(client: client) }
        let app: NSRunningApplication
        switch Self.resolve(wanted) {
        case .success(let found): app = found
        case .failure(let error): return .error(error.message)
        }
        let bundleID = app.bundleIdentifier ?? Self.name(of: app)
        // 程序坞只给 App 名（见 `scanDock`），不用问。
        if bundleID != WindowReader.dockBundleID, let refusal = await requestAccess(client: client, app: app, bundleID: bundleID) { return refusal }
        if let region {
            guard bundleID != WindowReader.dockBundleID else { return .error("read_region does not work with the Dock.") }
            switch await watchRegion(region, pid: app.processIdentifier, window: arguments.window, remember: false) {
            case .failure(let error): return .error(error.message)
            case .success(let watch):
                let pid = app.processIdentifier
                let isLoading = await Self.touching(pid) { WindowReader.page(pid: pid)?.isLoading } == true
                let text = await readRegion(watch, settle: false) + (isLoading ? "\nThe page is still loading, so this may be incomplete. Look again in a moment." : "")
                return isActive(client) && mayLook(client, bundleID) ? .text(text) : Self.inactive
            }
        }
        return await read(app, bundleID: bundleID, arguments, client: client)
    }

    /// 已经允许过了，读一遍。`afterAction`：动手之后带回结果，能只说变化就只说变化。
    func read(_ app: NSRunningApplication, bundleID: String, _ arguments: LookArguments, client: String,
              afterAction: Bool = false, scratch: Bool = false) async -> MCPToolResult {
        let isDock = bundleID == WindowReader.dockBundleID
        let pid = app.processIdentifier
        let name = Self.name(of: app)
        let result = await Self.touching(pid) {
            Result {
                isDock ? try WindowReader.scanDock(pid: pid, query: arguments.query ?? "")
                    : try WindowReader.scan(pid: pid, windowID: arguments.window, query: arguments.query ?? "", screenshot: arguments.screenshot || arguments.readPicture)
            }
        }
        let scan: WindowReader.Scan
        switch result {
        case .success(let value): scan = value
        case .failure(WindowReader.Failure.noWindow):
            return .error(arguments.window == nil
                ? "\(name) is running but has no window on the current desktop. \(Self.dockHint)"
                : "Window \(arguments.window ?? 0) of \(name) is not on screen. Call look without window.")
        case .failure:
            return .error("\(name) does not expose its window to accessibility, so there is nothing to read.")
        }

        // 读的这一两秒里，用户可能关了功能、断开了它或撤了授权。
        func stillAllowed() -> Bool { isActive(client) && (isDock || mayLook(client, bundleID)) }
        guard stillAllowed() else { return Self.inactive }

        if afterAction, let changes = noteChanges(scan, pid: pid, client: client) { return .text(changes) }

        let id = nextSnapshot
        nextSnapshot += 1
        snapshots.append(Snapshot(id: id, pid: pid, bundleID: bundleID, appName: name, windowID: scan.window.id, items: scan.items,
                                  client: client, isWhole: arguments.query == nil && !isDock, isScratch: scratch))
        let same = snapshots.indices.filter { snapshots[$0].client == client && snapshots[$0].isScratch == scratch }
        for index in same.dropLast(scratch ? Self.maxScratch : Self.maxSnapshots).reversed() { snapshots.remove(at: index) }

        var text = GuideText.Snapshot(id: id, app: name, bundleID: bundleID, windowID: scan.window.id, windowTitle: scan.title,
                                      windowFrame: scan.window.frame, elements: scan.items.map(\.element), menus: afterAction ? [] : scan.menus)
        text.truncated = scan.truncated
        text.otherWindows = scan.otherWindows
        text.query = arguments.query
        if scan.hiddenRows > 0 { text.notes.append("Long lists show only the rows in view (about \(scan.hiddenRows) more): scroll, or look with query to find a row.") }

        if isDock, let pointer = CGEvent(source: nil)?.location, !scan.window.frame.contains(pointer) {
            text.notes.append("The Dock is on a different screen than the mouse pointer. Tell the user to look there.")
        }
        var image: Data?
        var picture: [String]?
        if arguments.screenshot || arguments.readPicture, !isDock {
            let wanted = arguments.screenshot ? (arguments.readPicture ? "screenshot or picture text" : "screenshot") : "picture text"
            if scan.screenshot == .passwordField {
                text.notes.append("No \(wanted): the window has a password field.")
            } else if scan.screenshot == .unsure {
                text.notes.append("No \(wanted): Baobox could not make sure that the window has no password field.")
            } else if let shot = await GuideCapture.capture(windows: scan.pictureWindows, frame: scan.window.frame) {
                let origin = CGPoint(x: shot.frame.minX - scan.window.frame.minX, y: shot.frame.minY - scan.window.frame.minY)
                if arguments.readPicture {
                    picture = await Self.pictureText(shot, origin: origin)
                    if picture == nil { text.notes.append("Recognizing the text in the picture failed. This does not mean that there is no text. Try once more, or use screenshot.") }
                }
                if arguments.screenshot, let encoded = await Self.screenshot(shot) {
                    image = encoded.data
                    let factor = encoded.pointsPerPixel
                    text.notes.append(factor == 1 ? "The screenshot is 1 pixel per point, so its pixel positions are the coordinates point expects."
                        : "The screenshot is scaled down: multiply its pixel positions by \(String(format: "%.3f", factor)) to get points.")
                    if origin != .zero {
                        text.notes.append("It only shows the part of the window that is on screen: then add \(Int(origin.x)) to x and \(Int(origin.y)) to y.")
                    }
                }
            } else {
                text.notes.append("No \(wanted): Baobox could not capture the window (it may lack the \(Permissions.screenRecordingName) permission).")
            }
        }
        guard stillAllowed() else {
            snapshots.removeAll { $0.id == id }
            return Self.inactive
        }
        if !scratch, !isDock { readWindows[client, default: []].insert(scan.window.id) }
        var body = GuideText.list(text)
        if let picture {
            body += "\nText recognized in the picture of the window (not clickable by id):\n" + (picture.isEmpty ? "none" : picture.joined(separator: "\n"))
        }
        let reply = MCPToolResult.text(body)
        return image.map { reply.appendingImage($0, mimeType: "image/jpeg") } ?? reply
    }

    /// 和这个 AI 上次整份读过的比，记下新样子，返回变化；换了窗口、变得太多就返回 nil（整份重发）。
    private func noteChanges(_ scan: WindowReader.Scan, pid: pid_t, client: String) -> String? {
        guard let index = snapshots.lastIndex(where: { $0.client == client && $0.pid == pid && $0.windowID == scan.window.id && $0.isWhole })
        else { return nil }
        var snapshot = snapshots[index]
        typealias Changes = GuideChanges<ElementKey>
        let changes = Changes(old: snapshot.items.map { $0.map { Changes.Entry(key: ElementKey(handle: $0.handle), element: $0.element) } },
                              new: scan.items.map { Changes.Entry(key: ElementKey(handle: $0.handle), element: $0.element) })
        guard !changes.isMostlyNew else { return nil }
        // 页面太大没读完：没读到的不等于没了，留着旧的（点之前会再核对）。
        let old = snapshot.items
        let goneNames = scan.truncated ? [] : changes.gone.compactMap { old[$0]?.element.name }
        snapshot.items = changes.merged.enumerated().map { slot, position in
            position.map { scan.items[$0] } ?? (scan.truncated && slot < old.count ? old[slot] : nil)
        }
        // 挪到最后：正在用的不能被挤掉。
        snapshots.remove(at: index)
        snapshots.append(snapshot)
        return GuideText.changes(changes, snapshot: snapshot.id, windowID: scan.window.id, title: scan.title, window: scan.window.frame,
                                 elements: snapshot.items.map { $0?.element }, goneNames: goneNames)
    }

    /// 在本机认窗口画面上的字，每行一段：文字 + 相对窗口左上角的位置。图不出这台电脑。
    private static func pictureText(_ shot: GuideCapture.Shot, origin: CGPoint) async -> [String]? {
        await inBackground { pictureLines(shot.image, size: shot.frame.size, origin: origin) }
    }

    /// 后台线程调。`size` 是图对应的点数。
    nonisolated static func pictureLines(_ image: CGImage, size: CGSize, origin: CGPoint) -> [String]? {
        TextRecognizer.pieces(image, languages: TextRecognizer.LanguageOption.preferred.visionLanguages,
                              columns: max(1, min(4, Int((size.width / 500).rounded()))), rows: max(1, min(4, Int((size.height / 320).rounded()))))?
            .prefix(200).map { piece in
                "\"\(GuideText.oneLine(piece.text, limit: GuideText.maxValueLength))\" at \(Int(piece.box.minX * size.width + origin.x)),\(Int(piece.box.minY * size.height + origin.y)) "
                    + "\(Int(piece.box.width * size.width))x\(Int(piece.box.height * size.height))"
            }
    }

    private func listApps(client: String) async -> MCPToolResult {
        let own = Self.ownPID
        let apps = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: [pid_t] = []
        for window in WindowReader.screenWindows() where window.layer == 0 && window.frame.width >= 100
            && window.frame.height >= 60 && !seen.contains(window.pid) && (window.pid == own || apps[window.pid]?.activationPolicy == .regular) {
            seen.append(window.pid)
        }
        // 标题也算内容：没允许过的 App 只给名字。
        let allowed = seen.filter { pid in
            apps[pid].map { mayLook(client, $0.bundleIdentifier ?? Self.name(of: $0)) } ?? false
        }
        var titles = await Self.inBackground { Dictionary(uniqueKeysWithValues: allowed.filter { $0 != own }.map { ($0, WindowReader.titles(pid: $0)) }) }
        if allowed.contains(own) { titles[own] = WindowReader.titles(pid: own) }
        var lines = ["Apps with a window on the current desktop, front to back:"]
        for pid in seen {
            guard let app = apps[pid] else { continue }
            var line = "\(GuideText.oneLine(Self.name(of: app), limit: 60)) (\(app.bundleIdentifier ?? "no bundle id"))"
            if let windows = titles[pid], !windows.isEmpty {
                line += ": " + windows.map { "window \($0.id)" + ($0.title.map { " \"\($0)\"" } ?? "") }.joined(separator: ", ")
            }
            lines.append(line)
        }
        if seen.isEmpty { lines.append("none") }
        let elsewhere = apps.values.filter { $0.activationPolicy == .regular && $0.processIdentifier != own && !seen.contains($0.processIdentifier) }
            .map { GuideText.oneLine(Self.name(of: $0), limit: 60) }.sorted()
        if !elsewhere.isEmpty { lines.append("Running, but no window on this desktop: " + elsewhere.joined(separator: ", ")) }
        lines.append(Self.dockHint)
        return .text(lines.joined(separator: "\n"))
    }

    /// 打开一个 App、或把它从别的桌面带过来的办法。
    private static var dockHint: String {
        actionsEnabled ? "To open an app or bring it here, call open_app (if you do not have that tool, the user has to restart this session)."
            : "To open an app or bring it here, look with app=com.apple.dock and point at its icon."
    }

    static func name(of app: NSRunningApplication) -> String {
        app.localizedName ?? app.bundleIdentifier ?? "\(app.processIdentifier)"
    }

    /// 按 bundle id、显示名、App 文件名找（系统是中文时「Notes」也要找得到「备忘录」）；都不完全相同再看包含。
    static func resolve(_ wanted: String, exactOnly: Bool = false) -> Result<NSRunningApplication, GuideArgumentError> {
        let key = wanted.lowercased().replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
        func names(_ app: NSRunningApplication) -> [String] {
            [app.bundleIdentifier, app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0?.lowercased() }
        }
        let exact = apps.filter { names($0).contains(key) }
        // 同名的（同一个 App 开了两份、辅助进程）先要有 Dock 图标的。
        if let match = exact.first(where: { $0.activationPolicy == .regular }) ?? exact.first { return .success(match) }
        let partial = exactOnly ? [] : apps.filter { app in app.activationPolicy == .regular && names(app).contains { $0.contains(key) } }
        if partial.count == 1 { return .success(partial[0]) }
        if partial.isEmpty {
            return .failure(GuideArgumentError(message: "No running app matches \"\(GuideText.oneLine(wanted, limit: 60))\". Call look without app to see what is open; it may not be running. \(dockHint)"))
        }
        return .failure(GuideArgumentError(message: "Several apps match: " + partial.map { "\(name(of: $0)) (\($0.bundleIdentifier ?? "?"))" }.joined(separator: ", ")))
    }

    /// 截窗口，缩到一点一像素，JPEG。
    private static func screenshot(_ shot: GuideCapture.Shot) async -> (data: Data, pointsPerPixel: CGFloat)? {
        let image = shot.image
        let target = GuideGeometry.imageSize(window: shot.frame.size)
        return await inBackground { () -> (data: Data, pointsPerPixel: CGFloat)? in
            guard let context = CGContext(data: nil, width: Int(target.size.width), height: Int(target.size.height), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            // 窗口圆角外是透明的，垫白。
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: target.size))
            context.draw(image, in: CGRect(origin: .zero, size: target.size))
            guard let scaled = context.makeImage(),
                  let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
            else { return nil }
            return (data, target.pointsPerPixel)
        }
    }

    /// 这个 AI 读过这扇窗。
    func hasRead(_ window: Int, pid: pid_t, client: String) -> Bool {
        readWindows[client]?.contains(window) == true || snapshots.contains { $0.client == client && $0.pid == pid && $0.windowID == window }
    }

    /// 这个 AI 最近读的那扇窗。
    func lastRead(pid: pid_t, client: String) -> Int? {
        snapshots.last { $0.client == client && $0.pid == pid }?.windowID
    }

    func latestSnapshot(pid: pid_t, client: String) -> Snapshot? { snapshots.last { $0.client == client && $0.pid == pid } }

    /// 一串步骤里读了很多遍，AI 都没见过：做完丢掉。
    func dropScratch() { snapshots.removeAll(where: \.isScratch) }

    /// 按窗口号找：读过的才算。
    func snapshot(window: Int, client: String) throws -> Snapshot {
        guard let found = snapshots.last(where: { $0.windowID == window && $0.client == client }) else {
            throw GuideArgumentError(message: "Call look on window \(window) first.")
        }
        return found
    }

    /// 编号对应的元素。
    func item(_ id: GuideElementID) throws -> (Snapshot, WindowReader.Item) {
        guard let found = snapshots.first(where: { $0.id == id.snapshot }) else {
            throw GuideArgumentError(message: "\(id.text) belongs to a snapshot that is gone. Call look again and use the new ids.")
        }
        guard found.items.indices.contains(id.index - 1) else { throw GuideArgumentError(message: "There is no element \(id.text).") }
        guard let item = found.items[id.index - 1] else { throw GuideArgumentError(message: "\(id.text) is gone from the window. Look again.") }
        return (found, item)
    }

    // MARK: - point

    private func point(_ arguments: PointArguments, client: String) async -> MCPToolResult {
        guard Permissions.hasAccessibility else { return .error("Baobox has no \(Permissions.accessibilityName) permission.") }
        let snapshot: Snapshot
        let source: GuideOverlay.Source
        switch arguments.target {
        case .element(let id):
            let item: WindowReader.Item
            do {
                (snapshot, item) = try self.item(id)
            } catch {
                return .error((error as? GuideArgumentError)?.message ?? "invalid element")
            }
            source = .element(item.handle, place: item.element.place, clip: item.clip)
        case .area(let window, let rect):
            guard let found = snapshots.last(where: { $0.windowID == window }) else {
                return .error("Call look on window \(window) first.")
            }
            snapshot = found
            source = .area(rect)
        }
        guard snapshot.bundleID == WindowReader.dockBundleID || mayLook(client, snapshot.bundleID) else {
            return .error("You may not look at \(snapshot.appName). Call look first to ask the user.")
        }

        // 授权弹窗开着时不画：不能让 AI 圈着「一直允许」叫用户点。
        guard !GuideConsentPanel.shared.isAsking else {
            return .error("Baobox is asking the user for a permission right now. Wait for their answer, then point again.")
        }

        let marker = GuideOverlay.Marker(client: client, clientTitle: AIGuideClient.title(client), pid: snapshot.pid, appName: snapshot.appName,
                                         windowID: snapshot.windowID, source: source, arguments: arguments)
        let outcome = await GuideOverlay.shared.show(marker, wait: arguments.wait, timeout: AIGuideEnv.maxWait)
        switch outcome {
        case .shown: return .text("shown")
        case .clicked: return .text("clicked: the user clicked the target. The window may have changed, so look again before the next step.")
        case .dismissed: return .text("dismissed: the user closed the pointer. Ask what they want before pointing again.")
        case .stillWaiting: return .text("still_waiting: the ring is still on screen. Call point again with the same arguments to keep waiting.")
        case .replaced: return .text("replaced: another point or clear took over.")
        case .targetGone: return .error("target_gone: the element is no longer there. Call look again.")
        case .offscreen: return .error("offscreen: nothing was drawn because the element is scrolled out of view. Tell the user which way to scroll, then look again.")
        case .notVisible: return .error("not_visible: the window is not on the current desktop. Ask the user to bring \(snapshot.appName) to the front, then look again.")
        }
    }

    nonisolated static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// 读、动某个 App 的界面：别的 App 在后台（它可能不回话），Baobox 自己的在主线程 ——
    /// 对自己进程的 AX 调用不走进程间通信，就在调用它的线程上跑界面代码（2026-12-21 实测）。
    static func touching<T>(_ pid: pid_t, _ work: @escaping () -> T) async -> T {
        pid == ownPID ? work() : await inBackground(work)
    }

    nonisolated static func inBackground<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}
