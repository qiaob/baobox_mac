import Foundation
import Security

/// 能接 AI 操作电脑的客户端。三家能一键接入，其余的共用「其他」这个身份。
struct AIGuideClient: Identifiable, Equatable {
    let id: String
    let title: String

    static let other = "other"

    static func title(_ id: String) -> String {
        MCPClientRegistration.Client(rawValue: id)?.title ?? L("aiguide.client.other")
    }
}

/// 每个客户端一个令牌（docs/ai-guide/DESIGN.md §4）：请求带着它才放行，也靠它认出是哪个 AI。
/// 存钥匙串，内存里留一份给连接的后台队列查（加锁）。
final class AIGuideTokens: @unchecked Sendable {
    static let shared = AIGuideTokens()

    private static let service = "com.baobox.app"
    static let clientIDs = MCPClientRegistration.Client.allCases.map(\.rawValue) + [AIGuideClient.other]

    private let lock = NSLock()
    /// 令牌 → 客户端 id。
    private var clients: [String: String] = [:]

    /// 从钥匙串读进内存（起服务前调）。
    func load() {
        // 读钥匙串也在锁里：读到一半时「断开」，不能把作废的令牌又放回内存。
        lock.lock()
        defer { lock.unlock() }
        var loaded: [String: String] = [:]
        for id in Self.clientIDs {
            if let token = Self.read(id) { loaded[token] = id }
        }
        clients = loaded
    }

    func client(for token: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return clients[token]
    }

    /// 给它发过令牌、还没作废。查内存，先 `load()`。
    func has(_ client: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return clients.values.contains(client)
    }

    /// 已有的令牌；没有就新发一个。钥匙串存不进去返回 nil。
    func ensure(_ client: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let token = Self.read(client) {
            remember(token, client)
            return token
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        guard Self.write(token, client) else { return nil }
        remember(token, client)
        return token
    }

    /// 作废。之后拿旧令牌来的一律 401。
    func revoke(_ client: String) {
        lock.lock()
        defer { lock.unlock() }
        SecItemDelete(Self.query(client) as CFDictionary)
        clients = clients.filter { $0.value != client }
    }

    /// 拿着锁调。
    private func remember(_ token: String, _ client: String) {
        clients = clients.filter { $0.value != client }
        clients[token] = client
    }

    // MARK: - 钥匙串（做法同 `AIKeychain`）

    private static func query(_ client: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "aiguide.token.\(client)",
        ]
    }

    private static func read(_ client: String) -> String? {
        var query = query(client)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }

    private static func write(_ token: String, _ client: String) -> Bool {
        SecItemDelete(query(client) as CFDictionary)
        var attributes = query(client)
        attributes[kSecAttrLabel as String] = "Baobox Computer Use token (\(client))"
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = Data(token.utf8)
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
}
