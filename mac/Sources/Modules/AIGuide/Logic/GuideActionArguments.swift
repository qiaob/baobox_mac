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
    /// 按住这么多秒再松开；nil = 普通点击。
    let hold: Double?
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
        hold = GuideArguments.number(raw["hold"])
        if let hold {
            guard (0.2...10).contains(hold) else { throw GuideArgumentError(message: "hold must be 0.2 to 10 seconds") }
            guard !right, !double else { throw GuideArgumentError(message: "hold only works with a single left click") }
        }
        guard !(right && double) else { throw GuideArgumentError(message: "double only works with the left button") }
    }
}

/// 按住拖到另一处再松开，只在同一扇窗里。
struct DragArguments: Equatable {
    enum End: Equatable {
        case element(GuideElementID)
        /// 相对窗口左上角，单位点。
        case spot(CGPoint)
    }

    let from: ClickArguments.Target
    let to: End
    let seconds: Double
    let region: GuideRegion?

    init(_ raw: [String: Any]) throws {
        from = try ClickArguments(raw.filter { ["element", "window", "x", "y"].contains($0.key) }).target
        if raw["to_element"] != nil {
            guard let id = GuideArguments.text(raw["to_element"]).flatMap(GuideElementID.init) else {
                throw GuideArgumentError(message: "to_element must be an id from look, like s3e12")
            }
            to = .element(id)
        } else if let x = GuideArguments.number(raw["to_x"]), let y = GuideArguments.number(raw["to_y"]) {
            to = .spot(CGPoint(x: x, y: y))
        } else {
            throw GuideArgumentError(message: "say where to: to_element, or to_x and to_y (points from the window's top-left corner)")
        }
        seconds = GuideArguments.number(raw["seconds"]) ?? 0.5
        guard (0.2...5).contains(seconds) else { throw GuideArgumentError(message: "seconds must be 0.2 to 5") }
        region = try GuideRegion.parse(raw)
    }
}

/// 滑块的把手在哪：元素的矩形是整条轨道，拖它的正中多半拖不到把手。竖的最大值在上面。
enum GuideSlider {
    static func knob(in frame: CGRect, value: Double, min low: Double, max high: Double) -> CGPoint? {
        guard high > low, value.isFinite, low.isFinite, high.isFinite, frame.width > 0, frame.height > 0 else { return nil }
        let part = Swift.min(Swift.max((value - low) / (high - low), 0), 1)
        // 把手大约和轨道的短边一样大，两头各缩进半个。
        if frame.width >= frame.height {
            return CGPoint(x: frame.minX + frame.height / 2 + (frame.width - frame.height) * part, y: frame.midY)
        }
        return CGPoint(x: frame.midX, y: frame.maxY - frame.width / 2 - (frame.height - frame.width) * part)
    }
}

/// 列表的一行从哪里抓：正中间多半是空白，在那里按住再拖，访达当成框选（2026-12-22 实测）。放下不用挑地方，行的正中间就行。
enum GuideGrip {
    /// 第一段字，没有就第一个图标，再没有就开头滚出去了的字；都没有为 nil。只露出一截的，抓露着的那截。
    /// 文字的框可能比字宽得多，所以靠着开头抓。
    static func point(in visible: CGRect, texts: [CGRect], images: [CGRect]) -> CGPoint? {
        func shown(_ frames: [CGRect]) -> CGRect? { frames.map { $0.intersection(visible) }.first { $0.width > 0 && $0.height > 0 } }
        func start(_ part: CGRect) -> CGPoint { CGPoint(x: part.minX + min(part.width / 2, 12), y: part.midY) }
        return shown(texts.filter { $0.minX >= visible.minX }).map(start)
            ?? shown(images).map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? shown(texts).map(start)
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
