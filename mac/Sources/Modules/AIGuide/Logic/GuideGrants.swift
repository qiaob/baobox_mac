import Foundation

/// 哪个 AI 能看哪个 App（docs/ai-guide/DESIGN.md §4）。
/// 「允许一小时」只在内存里，到点或 Baobox 退出就没了；「一直允许」和「不允许」落盘，设置里能删。
struct GuideGrants: Equatable {
    enum Answer: String, Codable { case hour, always, never }
    enum Decision: Equatable { case allowed, denied, ask }

    struct Entry: Codable, Equatable, Identifiable {
        let client: String
        let bundleID: String
        /// 显示用的 App 名。
        var appName: String
        var allowed: Bool

        var id: String { client + "\u{1F}" + bundleID }
    }

    /// 落盘的那些，按加进来的先后。
    private(set) var saved: [Entry] = []
    /// 「允许一小时」：钥匙 → 到什么时候为止。
    private var temporary: [String: Date] = [:]
    static let temporaryLifetime: TimeInterval = 3600

    init(saved: [Entry] = []) { self.saved = saved }

    func decision(client: String, bundleID: String, now: Date = Date()) -> Decision {
        let key = Self.key(client, bundleID)
        if let entry = saved.first(where: { $0.id == key }) { return entry.allowed ? .allowed : .denied }
        return temporary[key].map { now < $0 } == true ? .allowed : .ask
    }

    mutating func record(_ answer: Answer, client: String, bundleID: String, appName: String, now: Date = Date()) {
        let key = Self.key(client, bundleID)
        saved.removeAll { $0.id == key }
        temporary[key] = nil
        switch answer {
        case .hour: temporary[key] = now.addingTimeInterval(Self.temporaryLifetime)
        case .always, .never:
            saved.append(Entry(client: client, bundleID: bundleID, appName: appName, allowed: answer == .always))
        }
    }

    mutating func remove(id: String) {
        saved.removeAll { $0.id == id }
        temporary[id] = nil
    }

    /// 断开一个客户端：它的临时授权和落盘的都清掉。
    mutating func removeAll(client: String) {
        saved.removeAll { $0.client == client }
        temporary = temporary.filter { !$0.key.hasPrefix(client + "\u{1F}") }
    }

    private static func key(_ client: String, _ bundleID: String) -> String { client + "\u{1F}" + bundleID }
}
