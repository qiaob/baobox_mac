import CoreGraphics
import Foundation

/// 给 AI 看的文字（一律英文）。纯逻辑，进 BaoboxTests。
enum GuideText {
    static let maxValueLength = 100
    static let maxNameLength = 80
    static let maxMenuPaths = 150

    /// 去掉换行、控制字符，截到 `limit`。屏幕上的名字、AI 给的说明都过一遍。
    static func oneLine(_ text: String, limit: Int) -> String {
        let cleaned = text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            // 控制符、换行、双向控制符这类看不见的都换成空格（零宽连接符要留着，不然表情会散开）。
            case .control, .lineSeparator, .paragraphSeparator: return " "
            case .format where scalar.value != 0x200D: return " "
            default: return Character(scalar)
            }
        }
        let joined = String(cleaned).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return joined.count <= limit ? joined : String(joined.prefix(limit - 1)) + "…"
    }

    /// 比较前后两次窗口标题用。副标题跟在「 – 」后面，来了新邮件，里面的封数自己会变（「收件箱 – 12 封未读」），不算。
    /// 别的数都算：日期、页码、订单号变了，就是换了东西。
    static func steadyTitle(_ title: String) -> String {
        guard let dash = title.range(of: " – ", options: .backwards) else { return title }
        return title[..<dash.upperBound] + title[dash.upperBound...].replacingOccurrences(of: mailCount, with: "#", options: [.regularExpression, .caseInsensitive])
    }

    /// 「第 3 封」是哪一封，不是有几封。
    private static let mailCount = "(?<![0-9,第])(?<!第 )[0-9][0-9,]*\\s?(封|[条则个條則個]?(未读|未讀|新消息|新邮件)|unread( (messages?|emails?))?\\b|(new )?(messages?|emails?)\\b)"

    struct Snapshot {
        var id: Int
        var app: String
        var bundleID: String
        var windowID: Int
        var windowTitle: String?
        /// 窗口矩形，CG 全局坐标。
        var windowFrame: CGRect
        var elements: [GuideElement]
        var menus: [GuideMenuPath]
        var truncated = false
        /// 同一个 App 的其他窗口。
        var otherWindows: [(id: Int, title: String?)] = []
        /// 附带说明（截图倍率、没给截图的原因……）。
        var notes: [String] = []
        /// 过滤词；只影响列出来的行，编号不变。
        var query: String?
    }

    static func list(_ snapshot: Snapshot) -> String {
        let window = snapshot.windowFrame
        var lines = ["snapshot s\(snapshot.id) · \(snapshot.app) (\(snapshot.bundleID)) · window \(snapshot.windowID)"
            + (snapshot.windowTitle.map { " \(quoted($0))" } ?? "") + " · \(Int(window.width))x\(Int(window.height))",
            "Coordinates are points from the window's top-left corner: x,y widthxheight."]
        lines += snapshot.notes

        let query = snapshot.query?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var shown = 0
        for (offset, element) in snapshot.elements.enumerated() where matches(name: element.name, value: element.value, query) {
            shown += 1
            lines.append(line(element, id: GuideElementID(snapshot: snapshot.id, index: offset + 1), window: window))
        }
        if shown == 0 {
            lines.append(query.isEmpty ? "No readable elements in this window. Try screenshot=true and point by coordinates."
                                       : "No element matches \(quoted(query)).")
        }
        if snapshot.truncated {
            lines.append(query.isEmpty ? "(truncated: the window has more elements; look again with query to find a specific one)"
                                       : "(the window is very large and was not read to the end, so there may be more matches)")
        }

        let paths = snapshot.menus.filter { query.isEmpty || $0.text.lowercased().contains(query) }
        if query.isEmpty, !paths.isEmpty {
            // 菜单里有历史记录、书签这些：没问到就不给，也省字数。
            lines.append("(\(paths.count) closed menu items are not listed; look with query to find one, e.g. query=\"export\")")
        } else if !paths.isEmpty {
            lines.append("Closed menu items (no position yet: point at the first part in the menu bar, then look again once it is open):")
            lines += paths.prefix(maxMenuPaths).map { oneLine($0.text, limit: 160) }
            if paths.count > maxMenuPaths { lines.append("(\(paths.count - maxMenuPaths) more menu items; use query)") }
        }
        if !snapshot.otherWindows.isEmpty {
            lines.append("Other windows of this app: " + snapshot.otherWindows.map { other in
                "\(other.id)" + (other.title.map { " \(quoted($0))" } ?? "")
            }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    /// 过滤词比对，不分大小写；空词什么都算。扫描时也用它：不匹配的不占名额。
    static func matches(name: String?, value: String?, _ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty || (name ?? "").lowercased().contains(query) || (value ?? "").lowercased().contains(query)
    }

    static func line(_ element: GuideElement, id: GuideElementID, window: CGRect) -> String {
        var parts = [id.text, GuideElement.shortRole(element.role)]
        parts.append(element.name.map { quoted(oneLine($0, limit: maxNameLength)) } ?? "unnamed")
        if element.secure {
            parts.append("(password, content hidden)")
        } else if let value = element.value, !value.isEmpty {
            parts.append("value \(quoted(oneLine(value, limit: maxValueLength)))")
        }
        switch element.place {
        case .window: parts.append(position(element.frameCG, window: window))
        case .offscreen: parts.append("offscreen (scroll to it)")
        case .menuBar: parts.append("in the menu bar")
        case .openMenu: parts.append("in the open menu")
        case .dock: parts.append("in the Dock")
        }
        if !element.enabled { parts.append("disabled") }
        return parts.joined(separator: " ")
    }

    private static func position(_ frame: CGRect, window: CGRect) -> String {
        "at \(Int((frame.minX - window.minX).rounded())),\(Int((frame.minY - window.minY).rounded())) "
            + "\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
    }

    private static func quoted(_ text: String) -> String {
        "\"" + oneLine(text, limit: maxValueLength).replacingOccurrences(of: "\"", with: "'") + "\""
    }
}
