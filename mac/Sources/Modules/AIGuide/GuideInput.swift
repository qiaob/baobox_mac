import AppKit
import ApplicationServices
import os

/// 真的点、按、滚（docs/ai-guide/ACTIONS.md §1）。**经 `AIGuideService.touching` 调用**。要不要做、能不能做由 `AIGuideActions` 先判断。
enum GuideInput {
    /// 真的动过几次手（点、按、滚、放光标）。动作中途报错退出时，靠它知道在那之前动没动过。
    static var count: Int { sent.withLock { $0 } }
    private static let sent = OSAllocatedUnfairLock(initialState: 0)
    private static func note() { sent.withLock { $0 += 1 } }

    /// 点这个位置会不会点到它：那里最上面的元素得是它、它里面的，或者只能认到它外面那层（有的 App 认不细）。
    /// 同一个 App 的另一扇窗、网页里后弹出来的遮罩盖住它时返回 false。
    static func hits(_ point: CGPoint, _ handle: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(handle, &pid) == .success, !isCovered(point, pid: pid) else { return false }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(WindowReader.application(pid), Float(point.x), Float(point.y), &found) == .success, let found else { return false }
        AXUIElementSetMessagingTimeout(found, 0.5)
        if WindowReader.contains(handle, found) || WindowReader.contains(found, handle) { return true }
        // 盖在它上面的一行字、一个图标（同一扇窗、不超出它、自己不能点）：点下去还是它。
        guard !WindowReader.canPress(found), let inner = WindowReader.frame(of: found), let outer = WindowReader.frame(of: handle),
              outer.insetBy(dx: -2, dy: -2).contains(inner),
              let window = WindowReader.window(of: found), let own = WindowReader.window(of: handle) else { return false }
        return CFEqual(window, own)
    }

    /// 按坐标点：那里最上面的就是这扇窗。
    static func hits(_ point: CGPoint, pid: pid_t, windowID: Int) -> Bool {
        !isCovered(point, pid: pid) && WindowReader.frontWindow(at: point, pid: pid) == windowID
    }

    private static func isCovered(_ point: CGPoint, pid: pid_t) -> Bool {
        // 别的 App 的窗口盖着：普通窗口，或者浮在上面的小窗（画中画之类；盖满屏幕的透明窗不算）。
        // 不问系统级元素「这里是谁」：那里要是 Baobox 自己的窗口（宠物），会在后台线程跑到自己的界面代码里。
        for window in WindowReader.screenWindows() where window.frame.contains(point) {
            // 列表是从前到后的：先碰到它自己的，就没被盖住。
            if window.pid == pid { return false }
            let isFloating = (1..<Int(CGWindowLevelForKey(.dockWindow))).contains(window.layer) && window.pid != AIGuideService.ownPID
                && WindowReader.nearestScreen(to: window.frame).map { window.frame.width < $0.width * 0.9 || window.frame.height < $0.height * 0.9 } ?? false
            if window.layer == 0 || isFloating || isPopover(window) { return true }
        }
        return true
    }

    /// 别的 App 从菜单栏弹出来的小面板：层级很高，点下去是给它的。系统的（程序坞、通知中心）有盖满屏幕的透明窗，不算。
    private static func isPopover(_ window: WindowReader.ScreenWindow) -> Bool {
        guard window.layer >= Int(CGWindowLevelForKey(.dockWindow)), window.pid != AIGuideService.ownPID,
              let screen = WindowReader.nearestScreen(to: window.frame), window.frame.width < screen.width * 0.6, window.frame.height < screen.height * 0.8,
              let owner = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier else { return false }
        return !owner.hasPrefix("com.apple.")
    }

    /// 把 App 带到前台，并把这扇窗提到最上面。
    static func bringForward(pid: pid_t, window: AXUIElement?) {
        let app = WindowReader.application(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        guard let window else { return }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    /// 让滚出去的元素露出来（不是每个 App 都支持）。
    static func scrollToVisible(_ element: AXUIElement) {
        AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
    }

    /// 不动鼠标地按一下；false = 它不支持「按」。别的错误也当按过了：App 弹出菜单、对话框时会一直不回话，
    /// 按钮跟着对话框一起没了时会报错，再补一下就点到底下去了。
    static func press(_ element: AXUIElement) -> Bool {
        guard AXUIElementPerformAction(element, kAXPressAction as CFString) != .actionUnsupported else { return false }
        note()
        return true
    }

    static func click(at point: CGPoint, right: Bool, double: Bool) {
        note()
        let source = CGEventSource(stateID: .combinedSessionState)
        let button: CGMouseButton = right ? .right : .left
        func post(_ type: CGEventType, count: Int64) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
            event?.flags = []
            if count > 0 { event?.setIntegerValueField(.mouseEventClickState, value: count) }
            event?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
        post(.mouseMoved, count: 0)
        for count in 1...(double ? 2 : 1) {
            post(right ? .rightMouseDown : .leftMouseDown, count: Int64(count))
            post(right ? .rightMouseUp : .leftMouseUp, count: Int64(count))
        }
    }

    /// 按下、拖动、松开各发一个：按住和拖动要在中间能停。
    static func mouse(_ type: CGEventType, at point: CGPoint) {
        let event = CGEvent(mouseEventSource: CGEventSource(stateID: .combinedSessionState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = []
        if type != .mouseMoved {
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            note()
        }
        event?.post(tap: .cghidEventTap)
    }

    /// 滚轮发给鼠标底下的窗口：先把鼠标挪过去，滚完放回原处。
    static func scroll(at point: CGPoint, dx: Int, dy: Int) {
        note()
        let back = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .combinedSessionState)
        CGWarpMouseCursorPosition(point)
        usleep(50_000)
        var left = (x: dx, y: dy)
        while left.x != 0 || left.y != 0 {
            let step = (x: max(-120, min(120, left.x)), y: max(-120, min(120, left.y)))
            CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(step.y), wheel2: Int32(step.x), wheel3: 0)?
                .post(tap: .cghidEventTap)
            left = (left.x - step.x, left.y - step.y)
            usleep(12_000)
        }
        usleep(150_000)
        if let back { CGWarpMouseCursorPosition(back) }
    }

    /// 按键直接交给目标 App，不走系统通道：不会碰到 Baobox 和系统的全局快捷键，焦点变了也不会跑到别的 App。
    static func press(_ key: GuideKey, pid: pid_t) {
        note()
        let source = CGEventSource(stateID: .privateState)
        var flags: CGEventFlags = []
        if key.command { flags.insert(.maskCommand) }
        if key.shift { flags.insert(.maskShift) }
        if key.option { flags.insert(.maskAlternate) }
        if key.control { flags.insert(.maskControl) }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: down)
            // 方向键、功能键自带的标记（数字键盘 / Fn）要留着。
            event?.flags = (event?.flags ?? []).union(flags)
            event?.postToPid(pid)
            usleep(20_000)
        }
        usleep(40_000)
    }

    static func focus(_ element: AXUIElement) {
        note()
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
}
