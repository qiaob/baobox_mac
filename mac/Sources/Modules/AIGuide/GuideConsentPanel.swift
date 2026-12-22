import AppKit
import os
import SwiftUI

/// 「Claude Code 想看『备忘录』的窗口」（docs/ai-guide/DESIGN.md §4）。
/// 不抢焦点、不接键盘（免得正在打字时一个回车就同意了），一次只问一件，后来的排队。
@MainActor
final class GuideConsentPanel {
    static let shared = GuideConsentPanel()

    typealias Answer = GuideGrants.Answer

    enum Question {
        case look(app: String)
        case act(app: String)
        /// 一直允许的 App，刚才被用户叫停过。
        case resume(app: String)
        /// 撤不回来的一个动作。
        case confirm(app: String, action: String)

        var isAction: Bool {
            if case .look = self { return false }
            return true
        }

        /// 写日志用，不带 App 名和动作。
        var kind: String {
            switch self {
            case .look: return "look"
            case .act: return "act"
            case .resume: return "resume"
            case .confirm: return "confirm"
            }
        }

        func title(client: String) -> String {
            switch self {
            case .look(let app): return L("aiguide.consent.title \(client) \(app)")
            case .act(let app): return L("aiguide.consent.actTitle \(client) \(app)")
            case .resume(let app): return L("aiguide.consent.resumeTitle \(client) \(app)")
            case .confirm(let app, let action): return L("aiguide.consent.confirmTitle \(client) \(app) \(action)")
            }
        }

        var detail: String {
            switch self {
            case .look: return L("aiguide.consent.detail")
            case .act: return L("aiguide.consent.actDetail")
            case .resume: return L("aiguide.consent.resumeDetail")
            case .confirm: return L("aiguide.consent.confirmDetail")
            }
        }

        var answers: [(title: String, answer: Answer)] {
            switch self {
            case .look, .act: return [(L("aiguide.consent.hour"), .hour), (L("aiguide.consent.always"), .always)]
            case .resume: return [(L("aiguide.consent.resume"), .once)]
            case .confirm: return [(L("aiguide.consent.once"), .once)]
            }
        }
    }

    @MainActor
    private final class Request {
        let key: String
        /// 客户端 id。
        let client: String
        let question: Question
        let icon: NSImage?
        let onAnswer: (Answer) -> Void
        var waiters: [UUID: CheckedContinuation<Answer?, Never>] = [:]
        /// 没人答的话到这时收起。
        var deadline = Date().addingTimeInterval(GuideConsentPanel.lifetime)

        init(key: String, client: String, question: Question, icon: NSImage?, onAnswer: @escaping (Answer) -> Void) {
            self.key = key
            self.client = client
            self.question = question
            self.icon = icon
            self.onAnswer = onAnswer
        }
    }

    private static let lifetime: TimeInterval = 120
    private static let log = Logger(subsystem: "com.baobox.app", category: "aiguide")
    private var queue: [Request] = []
    private var panel: NSPanel?

    private init() {}

    /// nil = 到 `timeout` 还没答；弹窗留着，答案由 `onAnswer` 记下。
    func ask(_ question: Question, client: String, icon: NSImage?, key: String, timeout: TimeInterval = AIGuideEnv.maxWait,
             onAnswer: @escaping (Answer) -> Void) async -> Answer? {
        let request: Request
        if let waiting = queue.first(where: { $0.key == key }) {
            request = waiting
            request.deadline = Date().addingTimeInterval(Self.lifetime)
        } else {
            request = Request(key: key, client: client, question: question, icon: icon, onAnswer: onAnswer)
            queue.append(request)
            if queue.count == 1 { present(request) }
        }
        return await withCheckedContinuation { continuation in
            let id = UUID()
            request.waiters[id] = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated {
                    request.waiters.removeValue(forKey: id)?.resume(returning: nil)
                }
            }
            expireLater(request)
        }
    }

    var isAsking: Bool { !queue.isEmpty }

    /// 断开一个客户端：它在问的、在排队的都撤掉，不记答案。
    func cancel(client: String) {
        for request in queue where request.client == client { finish(request, nil) }
    }

    /// 用户叫停、关掉「允许操作」：操作类的问题撤掉（`client` 为 nil = 所有客户端），问能不能看的留着。
    func cancelActions(client: String? = nil) {
        for request in queue where request.question.isAction && (client == nil || request.client == client) { finish(request, nil) }
    }

    func cancelAll() {
        let all = queue
        queue = []
        close()
        for request in all { resolve(request, nil) }
    }

    private func expireLater(_ request: Request) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.queue.contains(where: { $0 === request }), Date() >= request.deadline else { return }
                self.finish(request, nil)
            }
        }
    }

    private func finish(_ request: Request, _ answer: Answer?) {
        guard queue.contains(where: { $0 === request }) else { return }
        let wasFront = queue.first === request
        queue.removeAll { $0 === request }
        Self.log.notice("asked the user (\(request.question.kind, privacy: .public)): \(answer.map { "\($0)" } ?? "no answer", privacy: .public)")
        if let answer { request.onAnswer(answer) }
        resolve(request, answer)
        guard wasFront else { return }
        close()
        if let next = queue.first { present(next) }
    }

    private func resolve(_ request: Request, _ answer: Answer?) {
        let waiters = request.waiters.values
        request.waiters = [:]
        waiters.forEach { $0.resume(returning: answer) }
    }

    private func close() {
        panel?.close()
        panel = nil
    }

    private func present(_ request: Request) {
        GuideOverlay.shared.clear()
        let host = GuideHostingView(rootView: GuideConsentView(question: request.question, client: AIGuideClient.title(request.client), icon: request.icon) { [weak self] answer in
            // Baobox 替 AI 点的那一下正好落在刚弹出来的窗上：不算数，只认用户自己点的。
            if NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) { return }
            self?.finish(request, answer)
        })
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 比圈和气泡（.screenSaver）高一层，免得被它们盖住。
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = host
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        // 屏幕上方居中。
        panel.setFrame(NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - size.height - 24).rounded(),
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

struct GuideConsentView: View {
    let question: GuideConsentPanel.Question
    let client: String
    let icon: NSImage?
    let answer: (GuideGrants.Answer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                if let icon { Image(nsImage: icon).resizable().frame(width: 40, height: 40) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: question.title(client: client)).font(.system(size: 14, weight: .semibold))
                    Text(verbatim: question.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("aiguide.consent.never") { answer(.never) }
                Spacer()
                ForEach(question.answers, id: \.answer) { choice in
                    Button { answer(choice.answer) } label: { Text(verbatim: choice.title) }
                }
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor)))
    }
}
