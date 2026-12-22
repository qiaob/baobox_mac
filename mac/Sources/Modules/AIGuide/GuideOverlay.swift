import AppKit
import ApplicationServices
import SwiftUI

/// 屏幕上的那个标记：描边 + 气泡（docs/ai-guide/DESIGN.md §3）。同一时刻只有一个。
/// 描边窗整扇鼠标穿透，用户点到的就是下面真正的按钮；点没点到靠全局鼠标监听（只听，不拦）。
@MainActor
final class GuideOverlay: ObservableObject {
    static let shared = GuideOverlay()

    enum Source {
        /// `clip` 是能看见它的范围，相对窗口左上角；菜单里的为 nil。
        case element(AXUIElement, place: GuideElement.Place, clip: CGRect?)
        /// 相对窗口左上角。
        case area(CGRect)
    }

    struct Marker {
        let client: String
        let clientTitle: String
        let pid: pid_t
        let appName: String
        let windowID: Int
        let source: Source
        let arguments: PointArguments
    }

    enum Outcome { case shown, clicked, dismissed, stillWaiting, replaced, targetGone, offscreen, notVisible }

    /// 屏幕上有标记（菜单「清除标记」据此置灰）。
    @Published private(set) var isShowing = false

    private struct Waiter {
        let id = UUID()
        let continuation: CheckedContinuation<Outcome, Never>
    }

    @MainActor
    private final class Session {
        let id = UUID()
        let marker: Marker
        let ring = GuideRingWindow()
        let bubble: GuideBubblePanel
        var waiter: Waiter?
        /// 目标此刻的矩形（AppKit 坐标）；看不见时为 nil，这时点哪都不算。
        var targetAK: NSRect?
        /// 连着几次读不到了。
        var misses = 0
        var probing = false
        /// 没人等了，到这时自动消失。
        var idleDeadline = Date().addingTimeInterval(GuideOverlay.idleTime)

        init(marker: Marker) {
            self.marker = marker
            bubble = GuideBubblePanel(marker: marker)
        }
    }

    private static let idleTime: TimeInterval = 120
    private var session: Session?
    private var timer: Timer?
    private var monitors: [Any] = []
    /// 最新一次 `show` 的号：读位置要等后台，等回来时可能已经有更新的了。
    private var latestRequest = 0
    private var latestClient: String?
    /// 没人等的时候结束的那一次：AI 随后用同样的参数再来，直接告诉它结果，不重新画。
    private var unclaimed: (client: String, arguments: PointArguments, outcome: Outcome, at: Date)?

    private init() {}

    // MARK: - 显示

    func show(_ marker: Marker, wait: Bool, timeout: TimeInterval) async -> Outcome {
        if let done = unclaimed {
            unclaimed = nil
            if done.client == marker.client, done.arguments == marker.arguments, Date().timeIntervalSince(done.at) < Self.idleTime {
                return done.outcome
            }
        }
        // 同一个标记还在：接着等，不重画。
        if let session, session.marker.client == marker.client, session.marker.arguments == marker.arguments {
            return wait ? await self.wait(on: session, timeout: timeout) : .shown
        }
        latestRequest += 1
        latestClient = marker.client
        let request = latestRequest
        let sight = await Self.look(marker.source, pid: marker.pid, windowID: marker.windowID)
        guard request == latestRequest else { return .replaced }
        switch sight {
        case .gone: return .targetGone
        case .scrolledOff: return .offscreen
        case .windowHidden: return .notVisible
        case .visible, .covered, .dockHidden: break
        }
        finish(.replaced)
        let session = Session(marker: marker)
        session.bubble.onClose = { [weak self] in self?.finish(.dismissed) }
        self.session = session
        isShowing = true
        apply(sight, to: session)
        startWatching()
        return wait ? await self.wait(on: session, timeout: timeout) : .shown
    }

    /// 撤掉标记（`clear`、菜单、关掉功能）。
    func clear() {
        latestRequest += 1
        unclaimed = nil
        finish(.replaced)
        unclaimed = nil
    }

    /// 只撤这个客户端的（断开它时）。
    func clear(client: String) {
        guard session?.marker.client == client || latestClient == client || unclaimed?.client == client else { return }
        clear()
    }

    private func wait(on session: Session, timeout: TimeInterval) async -> Outcome {
        await withCheckedContinuation { continuation in
            // 上一个还挂着的（客户端断线重来）先放走。
            session.waiter?.continuation.resume(returning: .stillWaiting)
            let waiter = Waiter(continuation: continuation)
            session.waiter = waiter
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated {
                    guard session.waiter?.id == waiter.id else { return }
                    session.waiter = nil
                    session.idleDeadline = Date().addingTimeInterval(Self.idleTime)
                    waiter.continuation.resume(returning: .stillWaiting)
                }
            }
        }
    }

    /// 收掉当前标记并告诉在等的 AI。`delay`：点中以后留点时间给界面变化，AI 接着看才看得到新的样子。
    private func finish(_ outcome: Outcome, delay: TimeInterval = 0) {
        guard let session else { return }
        self.session = nil
        isShowing = false
        stopWatching()
        session.ring.close()
        session.bubble.close()
        guard let waiter = session.waiter else {
            // 被顶掉的不算结果：AI 再指它就是真的要再指一次。
            if outcome != .replaced { unclaimed = (session.marker.client, session.marker.arguments, outcome, Date()) }
            return
        }
        session.waiter = nil
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { waiter.continuation.resume(returning: outcome) }
        } else {
            waiter.continuation.resume(returning: outcome)
        }
    }

    // MARK: - 跟踪

    private func startWatching() {
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // 菜单开着的时候也要跟。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown(at: NSEvent.mouseLocation) }
        }) { monitors.append(monitor) }
        // 指着 Baobox 自己的窗口时，点击只有本地监听看得到。
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDown(at: NSEvent.mouseLocation) }
            return event
        }) { monitors.append(monitor) }
        // 展开的菜单可以按住拖过去再松手，那样只有「松开」落在目标上。
        if case .element(_, .openMenu, _)? = session?.marker.source,
           let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
               MainActor.assumeIsolated { self?.mouseDown(at: NSEvent.mouseLocation) }
           }) { monitors.append(monitor) }
        // Esc 只听不拦：前台 App 照样收到。
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.finish(.dismissed) }
        }) { monitors.append(monitor) }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func mouseDown(at point: NSPoint) {
        guard let target = session?.targetAK, GuideGeometry.isHit(point, target: target) else { return }
        // 点程序坞常常要切到别的桌面，动画走完窗口才算在。
        var delay = 0.5
        if case .element(_, .dock, _)? = session?.marker.source { delay = 1.5 }
        finish(.clicked, delay: delay)
    }

    private func tick() {
        guard let session else { return }
        if session.waiter == nil, Date() > session.idleDeadline {
            finish(.dismissed)
            unclaimed = nil
            return
        }
        guard !session.probing else { return }
        session.probing = true
        Task { @MainActor [weak self] in
            let sight = await Self.look(session.marker.source, pid: session.marker.pid, windowID: session.marker.windowID)
            session.probing = false
            guard let self, self.session === session else { return }
            self.apply(sight, to: session)
        }
    }

    private func apply(_ sight: Sight, to session: Session) {
        if case .gone = sight { session.misses += 1 } else { session.misses = 0 }
        switch sight {
        case .visible(let frameCG):
            let target = Geometry.appKitRect(fromCG: frameCG)
            session.targetAK = target
            session.ring.show(around: target)
            session.bubble.show(hint: nil, near: target)
        case .covered(let frameCG):
            session.targetAK = nil
            session.ring.orderOut(nil)
            session.bubble.show(hint: L("aiguide.bubble.switchTo \(session.marker.appName)"), near: Geometry.appKitRect(fromCG: frameCG))
        case .dockHidden(let edgeCG):
            session.targetAK = nil
            session.ring.orderOut(nil)
            session.bubble.show(hint: L("aiguide.bubble.showDock"), near: Geometry.appKitRect(fromCG: edgeCG))
        case .scrolledOff:
            session.targetAK = nil
            session.ring.orderOut(nil)
            session.bubble.show(hint: L("aiguide.bubble.scrollBack"), near: nil)
        case .windowHidden:
            session.targetAK = nil
            session.ring.orderOut(nil)
            session.bubble.orderOut(nil)
        case .gone:
            session.targetAK = nil
            session.ring.orderOut(nil)
            // 偶尔一次没读到（App 正忙）不算。
            if session.misses >= 3 { finish(.targetGone) }
        }
    }

    // MARK: - 目标此刻在哪（后台）

    enum Sight {
        /// 看得见；矩形是 CG 全局坐标。
        case visible(CGRect)
        /// 被别的窗口挡着。
        case covered(CGRect)
        case scrolledOff
        /// 程序坞自动隐藏了；矩形是它会冒出来的那条屏幕边上。
        case dockHidden(CGRect)
        /// 窗口不在当前桌面上。
        case windowHidden
        case gone
    }

    static func look(_ source: Source, pid: pid_t, windowID: Int) async -> Sight {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return await AIGuideService.touching(pid) { sight(source, pid: pid, windowID: windowID, frontmost: frontmost) }
    }

    private nonisolated static func sight(_ source: Source, pid: pid_t, windowID: Int, frontmost: pid_t?) -> Sight {
        let windows = WindowReader.screenWindows()
        let window = WindowReader.window(windowID, in: windows)
        let frame: CGRect
        switch source {
        case .area(let rect):
            guard let window else { return .windowHidden }
            guard let part = GuideGeometry.visiblePart(rect.offsetBy(dx: window.frame.minX, dy: window.frame.minY), in: window.frame)
            else { return .scrolledOff }
            frame = part
        case .element(let handle, let place, let clip):
            guard let live = WindowReader.frame(of: handle), live.width > 1, live.height > 1 else { return .gone }
            let center = CGPoint(x: live.midX, y: live.midY)
            switch place {
            case .menuBar:
                return frontmost == pid ? .visible(live) : .covered(live)
            case .dock:
                // 程序坞在所有普通窗口上面，不用管遮挡；藏起来时图标在屏幕外面。
                guard let screen = WindowReader.nearestScreen(to: live) else { return .gone }
                if let part = GuideGeometry.visiblePart(live, in: screen) { return .visible(part) }
                return .dockHidden(GuideGeometry.edgeRect(of: live, in: screen))
            case .openMenu:
                // 菜单收起后，有的 App 还报着原来的位置：要真有一扇菜单窗口盖着那里才算。
                // 只认弹出菜单那一层：程序坞常年有一扇盖满主屏的透明窗口（第 20 层）。
                let open = windows.contains { $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) && $0.frame.contains(center) }
                return open ? .visible(live) : .gone
            case .window, .offscreen:
                guard let window else { return .windowHidden }
                guard let clip else {
                    frame = live
                    break
                }
                guard let part = GuideGeometry.visiblePart(live, in: clip.offsetBy(dx: window.frame.minX, dy: window.frame.minY))
                else { return .scrolledOff }
                frame = part
            }
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        // 最上面那扇普通窗口是不是这个 App 的（它自己弹的面板、弹窗也算）。
        let top = windows.first { $0.layer == 0 && $0.frame.contains(center) }
        if let top, top.pid != pid { return .covered(frame) }
        return .visible(frame)
    }
}

// MARK: - 描边窗

/// 只比目标大一圈的透明窗，鼠标穿透。
final class GuideRingWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 要盖得住展开的菜单（.popUpMenu）。
        level = .screenSaver
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = GuideRingView()
    }

    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(around target: NSRect) {
        let frame = GuideGeometry.ringRect(target: target).insetBy(dx: -GuideGeometry.glowMargin, dy: -GuideGeometry.glowMargin)
        if self.frame != frame { setFrame(frame, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}

private final class GuideRingView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let ring = bounds.insetBy(dx: GuideGeometry.glowMargin, dy: GuideGeometry.glowMargin)
        guard ring.width > 0, ring.height > 0 else { return }
        let radius = min(10, ring.height / 2, ring.width / 2)
        let glow = NSBezierPath(roundedRect: ring.insetBy(dx: -4, dy: -4), xRadius: radius + 3, yRadius: radius + 3)
        glow.lineWidth = 6
        GuideColors.accent.withAlphaComponent(0.28).setStroke()
        glow.stroke()
        // 白色细边垫底：目标自己也是青绿色时还看得出圈。
        let path = NSBezierPath(roundedRect: ring, xRadius: radius, yRadius: radius)
        path.lineWidth = 5
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.stroke()
        path.lineWidth = 3
        GuideColors.accent.setStroke()
        path.stroke()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
}

/// 设计令牌（docs/design/ui-design-v1.html）。
enum GuideColors {
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x2B / 255, green: 0xC4 / 255, blue: 0xB8 / 255, alpha: 1)
            : NSColor(srgbRed: 0x17 / 255, green: 0xA3 / 255, blue: 0x98 / 255, alpha: 1)
    }
}

// MARK: - 气泡窗

@MainActor
private final class GuideBubbleModel: ObservableObject {
    let marker: GuideOverlay.Marker
    @Published var hint: String?
    var onClose: () -> Void = {}

    init(marker: GuideOverlay.Marker) { self.marker = marker }
}

/// 不抢焦点的小窗，只有 ✕ 能点。
private final class GuideBubblePanel: NSPanel {
    private let model: GuideBubbleModel
    private let host: NSHostingView<GuideBubbleView>

    var onClose: () -> Void {
        get { model.onClose }
        set { model.onClose = newValue }
    }

    init(marker: GuideOverlay.Marker) {
        model = GuideBubbleModel(marker: marker)
        host = GuideHostingView(rootView: GuideBubbleView(model: model))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// `target` 为 nil = 原地不动，只换提示。
    func show(hint: String?, near target: NSRect?) {
        if model.hint != hint {
            model.hint = hint
            host.layoutSubtreeIfNeeded()
        }
        let size = host.fittingSize
        if let target {
            let center = NSPoint(x: target.midX, y: target.midY)
            let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let origin = GuideGeometry.bubbleOrigin(size: size, target: target, visible: visible)
                place(NSRect(origin: origin, size: size))
            }
        } else {
            // 高度变了时顶边不动。
            place(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height))
        }
        if !isVisible { orderFrontRegardless() }
    }

    private func place(_ rect: NSRect) {
        guard frame != rect else { return }
        setFrame(rect, display: true)
        invalidateShadow()
    }
}

/// 面板不是 key，第一下点击也要直接生效。
final class GuideHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct GuideBubbleView: View {
    @ObservedObject var model: GuideBubbleModel

    var body: some View {
        let arguments = model.marker.arguments
        HStack(alignment: .top, spacing: 8) {
            if let step = arguments.step {
                Text(verbatim: "\(step)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Circle().fill(Color(nsColor: GuideColors.accent)))
            }
            VStack(alignment: .leading, spacing: 3) {
                if let hint = model.hint {
                    Text(verbatim: hint).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(nsColor: .systemOrange))
                }
                Text(verbatim: arguments.text).font(.system(size: 14, weight: .semibold))
                if let detail = arguments.detail {
                    Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text(verbatim: model.marker.clientTitle).font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 230, alignment: .leading)
            Button { model.onClose() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("aiguide.bubble.close"))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
        .fixedSize()
    }
}
