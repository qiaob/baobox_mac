import Foundation

/// 按下鼠标那一刻的光标。「I」形 = 在文字上拖，就是在选文字。
enum SelectionCursorKind: Equatable {
    case iBeam
    case other
    /// 系统没给（SDK 注明以后的 macOS 会一直返回空）。
    case unknown
}

/// 自动弹出借剪贴板时，连续拷出的都不是文字（Finder 选文件、设计软件拖图层）就先停一阵
/// （docs/selection-translate/DESIGN.md §2.1）。
///
/// 按「App + 窗口标题」记、到时间自动恢复。以前按 App 记、整个运行期都停：浏览器里某个网页
/// 连拷 3 次非文字，之后所有网页都不弹，直到重启 Baobox（2026-11-29 在 Brave 里遇到）。
struct SelectionBorrowPause {
    struct Key: Hashable {
        let pid: Int32
        /// 窗口标题；浏览器里就是当前网页的标题。读不到为空串。
        let window: String
    }

    static let limit = 3
    /// 光标明确不是「I」形（拖文件、图片、图层）：停 5 分钟，不影响选文字 —— 「I」形的手势不查也不计。
    static let duration: TimeInterval = 5 * 60
    /// 读不到光标，分不清是不是在选文字：只停 30 秒。
    static let unknownCursorDuration: TimeInterval = 30

    private struct Entry {
        var strikes: Int
        var lastAt: Date
        var duration: TimeInterval
    }
    private var entries: [Key: Entry] = [:]

    /// 这个 App 有没有记录：没有就不必去读窗口标题。
    func hasEntries(pid: Int32) -> Bool {
        entries.keys.contains { $0.pid == pid }
    }

    func isPaused(_ key: Key, cursor: SelectionCursorKind, now: Date) -> Bool {
        guard cursor != .iBeam, let entry = entries[key], !Self.isExpired(entry, now: now) else { return false }
        return entry.strikes >= Self.limit
    }

    /// 又拷出一次非文字。返回 true = 正好从这一次起停。
    mutating func recordNotText(_ key: Key, cursor: SelectionCursorKind, now: Date) -> Bool {
        guard cursor != .iBeam else { return false }
        entries = entries.filter { !Self.isExpired($0.value, now: now) }
        let strikes = (entries[key]?.strikes ?? 0) + 1
        entries[key] = Entry(strikes: strikes, lastAt: now,
                             duration: cursor == .unknown ? Self.unknownCursorDuration : Self.duration)
        return strikes == Self.limit
    }

    /// 拷到了文字：这个 App 的记录全清。
    mutating func recordText(pid: Int32) {
        entries = entries.filter { $0.key.pid != pid }
    }

    private static func isExpired(_ entry: Entry, now: Date) -> Bool {
        now.timeIntervalSince(entry.lastAt) >= entry.duration
    }
}
