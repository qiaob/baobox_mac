import Foundation

/// 用户点了「允许这一次」、还没做成的那一下（docs/ai-guide/ACTIONS.md §2）。
/// 是给哪一个的，在 `approvals` 的键里（App、动作、位置、菜单管的是谁、窗口标题）；这里管它什么时候还算数。
struct GuideApproval {
    static let lifetime: TimeInterval = 120

    let client: String
    let pid: Int32
    /// 菜单里的那一项：点了哪几下才看得到它。别的动作是空的。
    let path: [String]
    let at: Date

    /// `lastPress`：用户上一次自己在这个 App 里点鼠标、按键、滚动的时间。答完之后动过，可能换了一条，就不算了。
    func isValid(path: [String]?, lastPress: Date?, now: Date = Date()) -> Bool {
        now.timeIntervalSince(at) < Self.lifetime && path == self.path && (lastPress ?? .distantPast) <= at
    }

    /// 又做成了一个动作，它还留不留。照原样重新打开菜单的那几下（`clicks`）不算别的动作；别的 AI 在别的 App 里做的，和它无关。
    func survives(clicks: [String], client: String, pid: Int32) -> Bool {
        GuideActionPolicy.isReopening(clicks, approved: path) || (client != self.client && pid != self.pid)
    }
}
