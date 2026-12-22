import CoreGraphics
import Foundation

/// 锁屏（docs/focus-health/TECH_DESIGN.md §5.6）：休息结束 30 秒没人用 Touch ID 确认时，交给系统锁屏。
///
/// 只用公开 API：替用户按系统「锁定屏幕」快捷键 ⌃⌘Q（CGEvent 发到 HID 层，需要辅助功能权限 —— Baobox 本来就要）。
/// 2026-11-08 探针：macOS 14 没有了 `CGSession -suspend`；用户的「熄屏后多久要密码」是 4 小时，靠熄屏不安全；
/// 私有的 `SACLockScreenImmediate` 不用（项目只用公开 API）。
enum ScreenLock {
    /// 按 ⌃⌘Q。
    static func lockNow() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyQ: CGKeyCode = 12
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyQ, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyQ, keyDown: false)
        down?.flags = [.maskControl, .maskCommand]
        // 抬起时不带修饰键：带着的话，系统会以为 ⌃⌘ 一直按着。
        up?.flags = []
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// 屏幕现在锁着没有（登录会话信息里的 `CGSSessionScreenIsLocked`）。
    static var isLocked: Bool {
        sessionState().locked
    }

    /// 当前登录会话不在控制台上（快速切换到了别的 macOS 用户：`kCGSSessionOnConsoleKey`）。
    static var isSessionInactive: Bool {
        sessionState().sessionInactive
    }

    /// 一次查询拿到锁屏与控制台会话状态（`CGSSessionScreenIsLocked` 与 `kCGSSessionOnConsoleKey`）。
    static func sessionState() -> (locked: Bool, sessionInactive: Bool) {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return (false, false) }
        let locked: Bool
        if let flag = info["CGSSessionScreenIsLocked"] as? Bool {
            locked = flag
        } else {
            locked = (info["CGSSessionScreenIsLocked"] as? Int) == 1
        }
        let sessionInactive: Bool
        if let onConsole = info["kCGSSessionOnConsoleKey"] as? Bool {
            sessionInactive = !onConsole
        } else if let onConsole = info["kCGSSessionOnConsoleKey"] as? Int {
            sessionInactive = onConsole == 0
        } else {
            sessionInactive = false
        }
        return (locked, sessionInactive)
    }
}
