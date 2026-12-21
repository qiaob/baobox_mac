import AppKit
import ApplicationServices

/// 真的点、按、滚（docs/ai-guide/ACTIONS.md §1）。**后台线程调用**。要不要做、能不能做由 `AIGuideActions` 先判断。
enum GuideInput {
    /// 这个点上最上面的元素是不是这个 App 的。网页内容可能属于浏览器的子进程，所以也认它所在的窗口。
    static func hits(_ point: CGPoint, pid: pid_t) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found else { return false }
        if owner(of: found) == pid { return true }
        return WindowReader.window(of: found).map { owner(of: $0) == pid } ?? false
    }

    private static func owner(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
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

    /// 不动鼠标地按一下。App 弹出菜单、对话框时会一直不回话，超时也算按到了。
    static func press(_ element: AXUIElement) -> Bool {
        let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return status == .success || status == .cannotComplete
    }

    static func click(at point: CGPoint, right: Bool, double: Bool) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let button: CGMouseButton = right ? .right : .left
        func post(_ type: CGEventType, count: Int64) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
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

    /// 滚轮发给鼠标底下的窗口：先把鼠标挪过去，滚完放回原处。
    static func scroll(at point: CGPoint, dx: Int, dy: Int) {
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
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
}
