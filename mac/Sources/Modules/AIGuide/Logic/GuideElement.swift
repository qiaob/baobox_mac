import CoreGraphics
import Foundation

/// `look` 读到的一个元素（docs/ai-guide/DESIGN.md §2）。矩形是 CG 全局坐标。
struct GuideElement: Equatable {
    enum Place: Equatable {
        /// 在窗口里，看得见。
        case window
        /// 滚动到外面去了。
        case offscreen
        /// 菜单栏上的一项。
        case menuBar
        /// 已经展开的菜单里的一项。
        case openMenu
        /// 程序坞里的一个图标。
        case dock
    }

    let role: String
    let name: String?
    /// 输入框内容、开关状态；密码框永远是 nil。
    var value: String?
    let frameCG: CGRect
    var place: Place = .window
    var enabled = true
    var secure = false

    /// AX 角色的短名（给 AI 看）。
    static func shortRole(_ role: String) -> String {
        switch role {
        case "AXStaticText": return "text"
        case "AXPopUpButton": return "popup"
        case "AXTextField", "AXComboBox": return "field"
        case "AXTextArea": return "textarea"
        case "AXCheckBox", "AXSwitch": return "checkbox"
        case "AXRadioButton": return "radio"
        case "AXMenuButton": return "menubutton"
        case "AXMenuItem", "AXMenuBarItem": return "menuitem"
        case "AXTabButton": return "tab"
        case "AXDockItem": return "icon"
        case "AXDisclosureTriangle": return "disclosure"
        default:
            return role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role.lowercased()
        }
    }
}

/// 没展开的菜单里的一项：只有路径，没有位置。
struct GuideMenuPath: Equatable {
    let path: [String]
    let enabled: Bool

    var text: String { path.joined(separator: " > ") + (enabled ? "" : " (disabled)") }
}

/// 编号 `s3e12`：第 3 次 `look` 的第 12 个元素。带快照号，旧编号不会指到新元素上。
struct GuideElementID: Equatable {
    let snapshot: Int
    let index: Int

    var text: String { "s\(snapshot)e\(index)" }

    init(snapshot: Int, index: Int) {
        self.snapshot = snapshot
        self.index = index
    }

    init?(_ text: String) {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard lower.hasPrefix("s"), let e = lower.firstIndex(of: "e"),
              let snapshot = Int(lower[lower.index(after: lower.startIndex)..<e]),
              let index = Int(lower[lower.index(after: e)...]), snapshot > 0, index > 0 else { return nil }
        self.init(snapshot: snapshot, index: index)
    }
}
