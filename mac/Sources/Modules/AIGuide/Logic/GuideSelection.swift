import Foundation

/// 此刻选中的（或右键点的）是哪几项，确认弹窗里写上（docs/ai-guide/ACTIONS.md §2）。
/// 只写事实「选中的是谁」，不写「会删掉谁」：同一个键在每个 App 里做的事不一样，猜错了比不写更糟。纯逻辑，进 BaoboxTests。
struct GuideSelection: Equatable {
    enum Kind {
        /// 选中的都在这里。
        case all
        /// 只报了看得见的那些（访达的图标视图），屏幕外可能还有。
        case visible
        /// 没有选中，是右键点的那一项。
        case clicked
    }

    /// 弹窗里最多写几个名字。
    static let maxShown = 3

    let kind: Kind
    /// 前 `maxShown` 项的名字；没有字的是 nil。
    let names: [String?]
    let count: Int
    /// 前几项和最后一项是第几行，图标是在列表里的位置：名字一样的两个文件也分得开。
    /// 不用系统给的元素标识：列表一刷新就全变，换了文件夹、同一格的又可能不变。
    let places: [String]

    /// 许可只对这几项有效：换了一项就得重新问。
    var key: String { ([String(count)] + names.map { $0 ?? "" } + places).joined(separator: "\u{1F}") }

    /// 弹窗里写哪几个。有一个读不出名字就都不写，免得以为只有写出来的那几个。
    var shown: [String] {
        let known = names.compactMap { $0 }
        return known.count == names.count ? known.map(Self.short) : []
    }

    /// 太长的从中间省略：文件名的区别常在末尾。
    static func short(_ name: String) -> String {
        name.count <= 50 ? name : name.prefix(30) + "…" + name.suffix(19)
    }

    /// 这串键现在不能按的理由；nil = 可以问用户了。
    func refusal(_ keys: [GuideKey]) -> String? {
        // 前面的键会换掉选中的，后面的键可能删到下一项：弹窗里写的就不对了。
        if count > 0 { return keys.count == 1 ? nil : "Nothing was pressed. Press cmd+delete on its own, so that the user can see what is selected." }
        // ⌥⌘⌫ 在表格软件里是删行，不用先选中整行。
        return keys.contains(where: \.option) ? nil
            : "Nothing is selected in the list, so there is nothing to delete. Nothing was pressed. Click the item first; if it is selected, use the app's menu instead."
    }
}
