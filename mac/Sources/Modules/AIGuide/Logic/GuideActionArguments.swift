import CoreGraphics
import Foundation

/// 操作类工具的参数（docs/ai-guide/ACTIONS.md §1）。
struct ClickArguments: Equatable {
    enum Target: Equatable {
        case element(GuideElementID)
        /// 没有元素可点的地方（游戏、图表）：相对窗口左上角，单位点。
        case spot(window: Int, CGPoint)
    }

    let target: Target
    let right: Bool
    let double: Bool
    /// 做完只读这一块。
    let region: GuideRegion?

    init(_ raw: [String: Any]) throws {
        if raw["element"] == nil, let window = GuideArguments.integer(raw["window"]) {
            guard let x = GuideArguments.number(raw["x"]), let y = GuideArguments.number(raw["y"]) else {
                throw GuideArgumentError(message: "with window, also give x and y (points from the window's top-left corner)")
            }
            target = .spot(window: window, CGPoint(x: x, y: y))
        } else {
            target = .element(try GuideArguments.element(raw))
        }
        right = GuideArguments.text(raw["button"])?.lowercased() == "right"
        double = raw["double"] as? Bool ?? false
        region = try GuideRegion.parse(raw)
        guard !(right && double) else { throw GuideArgumentError(message: "double only works with the left button") }
    }
}

struct TypeArguments: Equatable {
    static let maxLength = 5000

    enum Target: Equatable {
        case element(GuideElementID)
        /// 光标在哪就打在哪。
        case cursor(app: String)
    }

    let target: Target
    /// 只打进这扇窗（和 `app` 一起用）。
    let window: Int?
    let text: String
    /// 打完按回车。
    let enter: Bool
    /// 先把原有内容全选，再写。
    let replace: Bool

    init(_ raw: [String: Any]) throws {
        if raw["element"] == nil, let app = GuideArguments.text(raw["app"]) {
            target = .cursor(app: app)
        } else {
            target = .element(try GuideArguments.element(raw))
        }
        window = GuideArguments.integer(raw["window"])
        enter = raw["enter"] as? Bool ?? false
        // 换行、制表符留着，别的控制字符不要。
        let text = String(String.UnicodeScalarView((raw["text"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars
            .filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }))
        guard !text.isEmpty else { throw GuideArgumentError(message: "text is required") }
        guard text.count <= Self.maxLength else { throw GuideArgumentError(message: "text is too long: at most \(Self.maxLength) characters") }
        self.text = text
        replace = raw["replace"] as? Bool ?? false
    }
}

struct PressArguments: Equatable {
    let app: String
    /// 只按给这扇窗；不给 = 最前面那扇。
    let window: Int?
    let keys: [GuideKey]
    /// 按完只读这一块。
    let region: GuideRegion?

    init(_ raw: [String: Any]) throws {
        guard let app = GuideArguments.text(raw["app"]) else { throw GuideArgumentError(message: "app is required") }
        self.app = app
        window = GuideArguments.integer(raw["window"])
        keys = try GuideKey.sequence(raw["keys"] as? String ?? "")
        region = try GuideRegion.parse(raw)
    }
}

struct ScrollArguments: Equatable {
    static let maxAmount = 5000

    let element: GuideElementID
    /// 内容往哪边走，单位点：`down` = 看下面的，dy < 0（滚轮方向）。
    let dx: Int
    let dy: Int

    init(_ raw: [String: Any]) throws {
        element = try GuideArguments.element(raw)
        let amount = GuideArguments.integer(raw["amount"]) ?? 500
        guard (1...Self.maxAmount).contains(amount) else { throw GuideArgumentError(message: "amount must be 1 to \(Self.maxAmount) points") }
        switch GuideArguments.text(raw["direction"])?.lowercased() ?? "down" {
        case "down": (dx, dy) = (0, -amount)
        case "up": (dx, dy) = (0, amount)
        case "right": (dx, dy) = (-amount, 0)
        case "left": (dx, dy) = (amount, 0)
        default: throw GuideArgumentError(message: "direction must be up, down, left or right")
        }
    }
}

extension GuideArguments {
    static func element(_ raw: [String: Any]) throws -> GuideElementID {
        guard let id = text(raw["element"]).flatMap(GuideElementID.init) else {
            throw GuideArgumentError(message: "element is required: an id from look, like s3e12")
        }
        return id
    }
}
