import AppKit
import Carbon.HIToolbox
import SwiftUI

/// AI 正在操作的这一段（docs/ai-guide/ACTIONS.md §3）：屏幕上方的状态条、Esc / 「停止」、用户动没动鼠标键盘、动手前圈一下。
@MainActor
final class GuideSession {
    static let shared = GuideSession()

    /// 停了多久没动作就收起状态条。
    private static let lifetime: TimeInterval = 30
    /// 用户停手这么久才算让出来。
    private static let quietTime: TimeInterval = 1
    /// 修饰键的状态这么久没变，就当没人按着。
    private static let heldTime: TimeInterval = 10

    /// 用户叫停；参数是客户端 id。
    var onStop: (String) -> Void = { _ in }

    private var client: String?
    private var pill: NSPanel?
    private var pillText = ""
    private var ring: GuideRingWindow?
    private var monitors: [Any] = []
    private var lastUserInput = Date.distantPast
    /// 用户上一次在每个 App 里点鼠标、按键、滚动的时间。只在 `listen` 的那段时间里靠得住。
    private var presses: [pid_t: Date] = [:]
    private var lastScroll = Date.distantPast
    /// 状态条收起了，也听到这个时候。
    private var listenUntil = Date.distantPast
    private var endWork: DispatchWorkItem?

    private init() {}

    /// 开始（或接着）一段。`pid` = 正在操作的 App。
    func begin(client: String, app: String, pid: pid_t) {
        if monitors.isEmpty { startMonitors() }
        self.client = client
        showPill(L("aiguide.session.acting \(AIGuideClient.title(client)) \(app)"))
        movePill(toScreenOf: pid)
        endWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { GuideSession.shared.end() } }
        endWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime, execute: work)
    }

    func end() {
        endWork?.cancel()
        endWork = nil
        client = nil
        hideRing()
        pill?.close()
        pill = nil
        stopMonitors()
    }

    /// 只收掉这个客户端的。
    func end(client: String) {
        if self.client == client { end() }
    }

    private func stopByUser() {
        guard let client else { return }
        end()
        onStop(client)
    }

    // MARK: - 用户在不在动

    var userIsQuiet: Bool {
        // 别的工具合成的快捷键会让系统一直以为 ⌘ 按着：标记很久没变过，就不是真的按着。
        if !NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged) < Self.heldTime { return false }
        // 光标在密码框里时系统不把按键给监听看：改问系统离上一次按键多久。
        if IsSecureEventInputEnabled(), CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < Self.quietTime { return false }
        return Date().timeIntervalSince(lastUserInput) >= Self.quietTime
    }

    /// 等用户停手；一直在动就返回 false。
    func waitUntilQuiet(timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !userIsQuiet {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }

    /// 手里有用户的许可：从现在起听这么久，看用户自己有没有在那个 App 里动手。系统只说得出上次点击在多久以前，说不出点在谁那里。
    func listen(for seconds: TimeInterval) {
        if monitors.isEmpty { startMonitors() }
        listenUntil = Date().addingTimeInterval(seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { MainActor.assumeIsolated { GuideSession.shared.stopMonitors() } }
    }

    func lastPress(in pid: pid_t) -> Date? {
        guard IsSecureEventInputEnabled() else { return presses[pid] }
        // 有密码框开着时，按键不给监听看，说不出按在了哪个 App 里：都当成这个。系统记的时间会晚一点点。
        let key = Date().addingTimeInterval(-CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) - 0.3)
        return max(presses[pid] ?? .distantPast, key)
    }

    /// 用户在这之后点过鼠标、按过键。直接问系统：监听在状态条收起后就停了，弹窗可以等更久。
    static func userPressed(since date: Date) -> Bool {
        // 我们自己刚点的那一下，系统记的时间会晚一点点。
        let span = Date().timeIntervalSince(date) - 0.3
        return [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].contains { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < span }
    }

    private func stopMonitors() {
        guard client == nil, Date() >= listenUntil else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        presses = [:]
    }

    private func startMonitors() {
        // 监听开始之前的那一下也算：取各类输入里最近的一次。
        let idle = [CGEventType.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        lastUserInput = Date().addingTimeInterval(-idle)
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { GuideSession.shared.handle(event) }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { GuideSession.shared.handle(event) }
            return event
        }) { monitors.append(monitor) }
    }

    private func handle(_ event: NSEvent) {
        // AI 正在动手时，Baobox 发的（点击、滚动、粘贴）不是用户。别的时候是用户借 Baobox 动的手（键盘点击、粘贴历史），照样算。
        let isOwn = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
        if isOwn, AIGuideService.shared.actingClient != nil { return }
        lastUserInput = Date()
        if event.type == .keyDown, event.keyCode == 53, !isOwn { stopByUser() }
        if isPress(event), let pid = Self.target(of: event) { presses[pid] = lastUserInput }
    }

    /// 可能换掉选中的、翻到另一张的那几种。
    private func isPress(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel else { return [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].contains(event.type) }
        // 松手后的惯性不算。滚动一秒来上百个，查是谁的窗口要点时间：隔一会儿看一个就够。
        guard event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0,
              lastUserInput.timeIntervalSince(lastScroll) > 0.2 else { return false }
        lastScroll = lastUserInput
        return true
    }

    /// 这一下是给哪个 App 的；nil = 不算在谁头上。
    private static func target(of event: NSEvent) -> pid_t? {
        // Baobox 自己的窗口。和授权弹窗、状态条一样高的不算：点「允许」不是在动哪个 App 里的东西。
        if let window = event.window { return window.level.rawValue < NSWindow.Level.screenSaver.rawValue ? AIGuideService.ownPID : nil }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // ⌘Tab 是要换到别的 App 去，不是在这个 App 里动手。
        if event.type == .keyDown { return Int(event.keyCode) == kVK_Tab && event.modifierFlags.contains(.command) ? nil : front }
        let number = NSWindow.windowNumber(at: event.locationInWindow, belowWindowWithWindowNumber: 0)
        guard let window = WindowReader.screenWindows().first(where: { $0.id == number }) else { return front }
        // 菜单栏是系统的窗口，里面的菜单是最前面那个 App 的。
        return window.layer == Int(CGWindowLevelForKey(.mainMenuWindow)) ? front : window.pid
    }

    // MARK: - 圈

    func showRing(around rectCG: CGRect) {
        let target = Geometry.appKitRect(fromCG: rectCG)
        let ring = self.ring ?? GuideRingWindow()
        self.ring = ring
        ring.show(around: target)
        movePill(awayFrom: target)
    }

    func hideRing() {
        ring?.close()
        ring = nil
    }

    // MARK: - 状态条

    private func showPill(_ text: String) {
        guard pill == nil || pillText != text else { return }
        pillText = text
        pill?.close()
        let host = GuideHostingView(rootView: GuideSessionPill(text: text) { GuideSession.shared.stopByUser() })
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = host
        pill = panel
        panel.setFrame(NSRect(origin: .zero, size: host.fittingSize), display: false)
        place(panel, on: NSScreen.main, bottom: false)
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel, on screen: NSScreen?, bottom: Bool) {
        guard let area = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(), y: bottom ? area.minY + 12 : area.maxY - size.height - 12))
    }

    /// 接了几块屏幕时，跟到这个 App 的窗口所在的那块：没有圈的时候（等待、按键），用户也得在那儿看见它、停得下来。
    /// 已经在那块上就不动，免得来回跳。
    private func movePill(toScreenOf pid: pid_t) {
        guard let pill, NSScreen.screens.count > 1,
              let window = WindowReader.screenWindows().first(where: { $0.pid == pid && $0.layer == 0 && $0.frame.width >= 100 }) else { return }
        let frame = Geometry.appKitRect(fromCG: window.frame)
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }), !screen.frame.intersects(pill.frame) else { return }
        place(pill, on: screen, bottom: false)
    }

    /// 跟到目标那块屏幕上；要是正好盖住目标，换到下边。
    private func movePill(awayFrom target: NSRect) {
        guard let pill else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: target.midX, y: target.midY)) } ?? NSScreen.main
        place(pill, on: screen, bottom: false)
        if pill.frame.intersects(target.insetBy(dx: -12, dy: -12)) { place(pill, on: screen, bottom: true) }
    }
}

private struct GuideSessionPill: View {
    let text: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color(nsColor: GuideColors.accent)).frame(width: 8, height: 8)
            Text(verbatim: text).font(.system(size: 13, weight: .medium))
            Button(action: stop) { Text("aiguide.session.stop") }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
        .fixedSize()
    }
}
