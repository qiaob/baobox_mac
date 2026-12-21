import CoreGraphics
import Foundation

/// 工具参数的解析与校验。出错时抛一句给 AI 看的英文。
struct GuideArgumentError: Error, Equatable {
    let message: String
}

struct LookArguments: Equatable {
    var app: String?
    var window: Int?
    var query: String?
    var screenshot = false
    /// 认画面上的字，只给文字和位置，不给图。
    var readPicture = false

    init(_ raw: [String: Any]) {
        app = GuideArguments.text(raw["app"])
        window = GuideArguments.integer(raw["window"])
        query = GuideArguments.text(raw["query"])
        screenshot = raw["screenshot"] as? Bool ?? false
        readPicture = raw["read_picture"] as? Bool ?? false
    }
}

struct PointArguments: Equatable {
    enum Target: Equatable {
        case element(GuideElementID)
        /// 窗口左上角为原点，单位点。
        case area(window: Int, rect: CGRect)
    }

    static let maxText = 80
    static let maxDetail = 120

    let target: Target
    let text: String
    let detail: String?
    let step: Int?
    let wait: Bool

    init(_ raw: [String: Any]) throws {
        if let id = GuideArguments.text(raw["element"]) {
            guard let parsed = GuideElementID(id) else {
                throw GuideArgumentError(message: "element must be an id from look, like s3e12")
            }
            target = .element(parsed)
        } else if let window = GuideArguments.integer(raw["window"]) {
            guard let x = GuideArguments.number(raw["x"]), let y = GuideArguments.number(raw["y"]),
                  let width = GuideArguments.number(raw["width"]), let height = GuideArguments.number(raw["height"]),
                  width >= 1, height >= 1 else {
                throw GuideArgumentError(message: "with window, also give x, y, width and height (points from the window's top-left corner)")
            }
            target = .area(window: window, rect: CGRect(x: x, y: y, width: width, height: height))
        } else {
            throw GuideArgumentError(message: "give element (an id from look), or window with x, y, width and height")
        }
        let text = GuideText.oneLine(raw["text"] as? String ?? "", limit: Self.maxText)
        guard !text.isEmpty else { throw GuideArgumentError(message: "text is required: one short sentence telling the user what to do") }
        self.text = text
        let detail = GuideText.oneLine(raw["detail"] as? String ?? "", limit: Self.maxDetail)
        self.detail = detail.isEmpty ? nil : detail
        step = GuideArguments.integer(raw["step"]).flatMap { (1...99).contains($0) ? $0 : nil }
        wait = raw["wait"] as? Bool ?? true
    }
}

enum GuideArguments {
    static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// 有的客户端把数字写成字符串，也认；不是有限的数、大得离谱的不认。
    static func number(_ value: Any?) -> Double? {
        let number: Double?
        if let text = value as? String { number = Double(text) } else { number = (value as? NSNumber)?.doubleValue }
        guard let number, number.isFinite, abs(number) < 1_000_000 else { return nil }
        return number
    }

    static func integer(_ value: Any?) -> Int? {
        // 窗口号可能超过一百万，不走 number 的上限。
        if let text = value as? String { return Int(text) }
        guard let number = (value as? NSNumber)?.doubleValue, number.isFinite, abs(number) < 9e15,
              number.rounded() == number else { return nil }
        return Int(number)
    }
}
