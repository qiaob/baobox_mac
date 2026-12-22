import CoreGraphics
import Foundation

/// `run_steps` 的一步（docs/ai-guide/STEPS.md）。纯逻辑，进 BaoboxTests。
struct GuideStep: Equatable {
    /// 动哪个元素。
    struct Target: Equatable {
        enum Which: Equatable {
            case id(GuideElementID)
            case name(String)
        }

        let which: Which
        var role: String?
        /// 从 1 数。
        var nth: Int?

        var label: String {
            switch which {
            case .id(let id): return id.text
            case .name(let name): return "\"\(GuideText.oneLine(name, limit: 60))\""
            }
        }
    }

    enum Action: Equatable {
        case click(Target)
        /// `target` 为 nil = 打在光标处。
        case type(Target?, text: String, replace: Bool, enter: Bool)
        case check(Target, on: Bool)
        case choose(Target, option: String)
        case press(keys: String)
        case wait(text: String, gone: Bool, seconds: Double)
    }

    static let maxCount = 30
    static let maxWait: Double = 30

    let action: Action

    var label: String {
        switch action {
        case .click(let target): return "click \(target.label)"
        case .type(let target, _, _, _): return "type into \(target?.label ?? "the cursor position")"
        case .check(let target, let on): return "\(on ? "check" : "uncheck") \(target.label)"
        case .choose(let target, let option): return "choose \"\(GuideText.oneLine(option, limit: 60))\" in \(target.label)"
        case .press(let keys): return "press \(GuideText.oneLine(keys, limit: 60))"
        case .wait(let text, let gone, _): return "wait for \"\(GuideText.oneLine(text, limit: 60))\"\(gone ? " to go away" : "")"
        }
    }

    /// 先把整串都看一遍再动手：第 9 步写错了，不能做完 8 步才发现。
    static func parse(_ raw: Any?) throws -> [GuideStep] {
        let list = raw as? [Any] ?? (raw as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [Any] }
        guard let list, !list.isEmpty else { throw GuideArgumentError(message: "steps must be a list of steps") }
        guard list.count <= maxCount else { throw GuideArgumentError(message: "at most \(maxCount) steps at a time") }
        return try list.enumerated().map { index, item in
            do {
                guard let step = item as? [String: Any] else { throw GuideArgumentError(message: "must be an object") }
                return try GuideStep(step)
            } catch let error as GuideArgumentError {
                throw GuideArgumentError(message: "Nothing was done. Step \(index + 1): \(error.message)")
            }
        }
    }

    init(_ raw: [String: Any]) throws {
        func text(_ key: String) throws -> String {
            guard let text = GuideArguments.text(raw[key]) else { throw GuideArgumentError(message: "\(key) is required") }
            return text
        }
        func target() throws -> Target {
            guard let found = try Self.target(raw) else { throw GuideArgumentError(message: "give name or element") }
            return found
        }
        switch GuideArguments.text(raw["do"])?.lowercased() {
        case "click": action = .click(try target())
        case "type":
            guard let text = raw["text"] as? String else { throw GuideArgumentError(message: "text is required") }
            guard text.count <= TypeArguments.maxLength else { throw GuideArgumentError(message: "text is too long") }
            let target = try Self.target(raw)
            action = .type(target, text: text, replace: raw["replace"] as? Bool ?? (target != nil), enter: raw["enter"] as? Bool ?? false)
        case "check": action = .check(try target(), on: raw["on"] as? Bool ?? true)
        case "choose": action = .choose(try target(), option: try text("option"))
        case "press":
            let keys = try text("keys")
            _ = try GuideKey.sequence(keys)
            action = .press(keys: keys)
        case "wait":
            let seconds = GuideArguments.number(raw["seconds"]) ?? 10
            action = .wait(text: try text("text"), gone: raw["gone"] as? Bool ?? false, seconds: min(max(seconds, 0), Self.maxWait))
        default: throw GuideArgumentError(message: "do must be click, type, check, choose, press or wait")
        }
    }

    private static func target(_ raw: [String: Any]) throws -> Target? {
        let which: Target.Which
        if let id = GuideArguments.text(raw["element"]) {
            guard let parsed = GuideElementID(id) else { throw GuideArgumentError(message: "element must be an id from look, like s3e12") }
            which = .id(parsed)
        } else if let name = GuideArguments.text(raw["name"]) {
            which = .name(name)
        } else {
            return nil
        }
        let nth = GuideArguments.integer(raw["nth"])
        if let nth, nth < 1 { throw GuideArgumentError(message: "nth counts from 1") }
        return Target(which: which, role: GuideArguments.text(raw["role"])?.lowercased(), nth: nth)
    }
}

/// 按名字在读到的元素里找。
enum GuideFinder {
    enum Want: Equatable { case any, field, toggle, popup, option }
    enum Found: Equatable {
        case one(Int)
        case none
        /// 同样合适的好几个：不猜。
        case several([Int])
    }

    private static let fields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let toggles: Set<String> = ["AXCheckBox", "AXSwitch", "AXRadioButton"]
    private static let popups: Set<String> = ["AXPopUpButton", "AXMenuButton", "AXComboBox"]
    /// 光是字、是图，不是给人点的。
    private static let plain: Set<String> = ["AXStaticText", "AXImage"]

    /// 能点的一整块：里面常有同名的按钮，让按钮先来。
    private static let loose: Set<String> = ["AXImage", "AXGroup", "AXRow", "AXCell"]

    static func isToggle(_ role: String) -> Bool { toggles.contains(role) }

    static func find(_ target: GuideStep.Target, want: Want, in elements: [GuideElement?]) -> Found {
        guard case .name(let raw) = target.which else { return .none }
        let name = normal(raw)
        func suits(_ element: GuideElement) -> Bool {
            if element.place == .dock { return false }
            if let role = target.role, GuideElement.shortRole(element.role) != role { return false }
            switch want {
            case .any: return true
            case .field: return fields.contains(element.role)
            case .toggle: return toggles.contains(element.role) || element.role == "AXMenuItem"
            case .popup: return popups.contains(element.role)
            case .option: return element.place != .menuBar && !fields.contains(element.role) && !popups.contains(element.role)
            }
        }
        /// 越小越合适；nil = 对不上。
        func rank(_ element: GuideElement) -> [Int]? {
            let own = normal(element.name ?? "")
            let match = own == name ? 0 : (own.contains(name) ? 1 : nil)
            guard let match else { return nil }
            // 刚打开的菜单在最上面，先算它；其次是控件、整块的区域，最后才是光秃秃的字。
            let kind = element.place == .openMenu ? 0 : (element.role == "AXStaticText" ? 3 : (loose.contains(element.role) ? 2 : 1))
            return [match, kind, element.place == .offscreen ? 1 : 0]
        }
        var best: [Int]?, matches: [Int] = []
        for (index, element) in elements.enumerated() {
            guard let element, suits(element), let rank = rank(element) else { continue }
            if let current = best, current.lexicographicallyPrecedes(rank) { continue }
            if rank != best {
                best = rank
                matches = []
            }
            matches.append(index)
        }
        if matches.isEmpty, want == .field || want == .popup || want == .toggle {
            matches = byLabel(name, role: target.role, elements, suits: suits)
        }
        if let nth = target.nth { return matches.indices.contains(nth - 1) ? .one(matches[nth - 1]) : .none }
        return matches.count > 1 ? .several(matches) : matches.first.map(Found.one) ?? .none
    }

    /// 同名的好几个，靠同一行的字分清是哪个（表格里每行都有「编辑」）。
    static func rowText(of element: GuideElement, in elements: [GuideElement?]) -> String {
        let texts = elements.compactMap { $0 }.filter { other in
            other.role == "AXStaticText" && other.name != element.name && other.place != .offscreen
                && other.frameCG.midY > element.frameCG.minY && other.frameCG.midY < element.frameCG.maxY
        }.sorted { $0.frameCG.minX < $1.frameCG.minX }.prefix(3).compactMap(\.name)
        return GuideText.oneLine(texts.joined(separator: " | "), limit: 80)
    }

    /// 控件自己没有名字：找写着这个名字的字，取它右边同一行最近的，没有再取正下方最近的（勾选框的字在右边，也看左边）。
    private static func byLabel(_ name: String, role: String?, _ elements: [GuideElement?], suits: (GuideElement) -> Bool) -> [Int] {
        let labels = elements.compactMap { $0 }.filter { element in
            plain.contains(element.role) && normal(element.name ?? "") == name && element.place != .offscreen
        }
        let candidates = elements.enumerated().compactMap { index, element in
            element.flatMap { suits($0) && ($0.name ?? "").isEmpty && $0.place != .offscreen ? (index: index, element: $0) : nil }
        }
        var found: [Int] = []
        for label in labels {
            let from = label.frameCG
            func gap(_ frame: CGRect, toggle: Bool) -> CGFloat? {
                if from.midY >= frame.minY - 4, from.midY <= frame.maxY + 4 {
                    if frame.minX >= from.maxX - 4, frame.minX - from.maxX < 260 { return max(0, frame.minX - from.maxX) }
                    if toggle, frame.maxX <= from.minX + 4, from.minX - frame.maxX < 40 { return max(0, from.minX - frame.maxX) }
                }
                if !toggle, frame.minY >= from.maxY - 4, frame.minY - from.maxY < 40, frame.minX < from.maxX, frame.maxX > from.minX {
                    return 1000 + max(0, frame.minY - from.maxY)
                }
                return nil
            }
            let nearest = candidates.compactMap { candidate in
                gap(candidate.element.frameCG, toggle: isToggle(candidate.element.role)).map { (index: candidate.index, gap: $0) }
            }.min { $0.gap < $1.gap }
            if let nearest, !found.contains(nearest.index) { found.append(nearest.index) }
        }
        return found
    }

    /// 不分大小写，不管首尾的冒号、星号（「姓名：*」）。
    private static func normal(_ text: String) -> String {
        GuideText.oneLine(text, limit: GuideText.maxNameLength).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " :：*…"))
    }
}
