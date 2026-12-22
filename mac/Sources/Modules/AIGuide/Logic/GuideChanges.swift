import CoreGraphics
import Foundation

/// 动手之后只告诉 AI 变了什么（docs/ai-guide/ACTIONS.md §1）。纯逻辑，进 BaoboxTests。
/// 没变的元素沿用旧编号，新的接在后面，没了的留个空位：AI 手里的编号一直能用，不用每次重读整扇窗。
struct GuideChanges<Key: Hashable> {
    struct Entry {
        let key: Key
        let element: GuideElement
    }

    /// 合并后的一份，下标 + 1 = 编号；nil = 已经没了。值是它在新清单里的下标。
    private(set) var merged: [Int?]
    private(set) var added: [Int] = []
    private(set) var changed: [Int] = []
    private(set) var gone: [Int] = []

    init(old: [Entry?], new: [Entry]) {
        var slots: [Key: Int] = [:]
        for (index, entry) in old.enumerated() { if let entry, slots[entry.key] == nil { slots[entry.key] = index } }
        merged = Array(repeating: nil, count: old.count)
        for (position, entry) in new.enumerated() {
            guard let slot = slots.removeValue(forKey: entry.key), let before = old[slot]?.element else {
                merged.append(position)
                added.append(merged.count - 1)
                continue
            }
            merged[slot] = position
            if !Self.same(before, entry.element) { changed.append(slot) }
        }
        gone = old.indices.filter { old[$0] != nil && merged[$0] == nil }
    }

    /// 只是挪了位置不算变：点的时候会重新量。
    private static func same(_ a: GuideElement, _ b: GuideElement) -> Bool {
        a.role == b.role && a.name == b.name && a.value == b.value && a.place == b.place && a.enabled == b.enabled && a.secure == b.secure
    }

    /// 变得太多（换了一页），不如整份重发。
    var isMostlyNew: Bool {
        let kept = merged.count - added.count - gone.count
        return added.count + changed.count > max(40, kept)
    }
}

extension GuideText {
    static let nothingChanged = "Nothing changed"

    /// `elements` 是合并后的，nil = 没了。
    static func changes<Key>(_ changes: GuideChanges<Key>, snapshot: Int, windowID: Int, title: String?, window: CGRect,
                             elements: [GuideElement?], goneNames: [String]) -> String {
        var lines = ["Window \(windowID)" + (title.map { " \"\(oneLine($0, limit: maxValueLength))\"" } ?? "")
            + ", only what changed (all other s\(snapshot) ids stay valid):"]
        var hidden = 0
        for index in (changes.changed + changes.added).sorted() {
            guard let element = elements[index] else { continue }
            if element.place == .offscreen { hidden += 1; continue }
            lines.append(line(element, id: GuideElementID(snapshot: snapshot, index: index + 1), window: window))
        }
        if hidden > 0 { lines.append("\(hidden) more are scrolled out of view.") }
        if !goneNames.isEmpty {
            let names = goneNames.prefix(8).map { "\"\(oneLine($0, limit: 40))\"" }.joined(separator: ", ")
            lines.append("Gone: " + names + (goneNames.count > 8 ? " and \(goneNames.count - 8) more" : ""))
        }
        if lines.count == 1 { return "\(nothingChanged) in the text of window \(windowID). If you expected a change, it may still be loading: look again." }
        return lines.joined(separator: "\n")
    }
}
