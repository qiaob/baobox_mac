import Foundation

/// JSON-RPC 那一层：一条请求该怎么回（不管网络）。纯 Foundation，进 `BaoboxTests`。
///
/// 只说带 `initialize` 握手的几版协议。2026-07-28 版去掉了握手，规范让新客户端遇到旧服务时退回旧握手，
/// 所以认不出的方法照旧回 -32601（docs/ai-guide/DESIGN.md §5）。
enum MCPProtocol {
    /// 支持的协议版本，新的在前。
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    /// 客户端要的版本我们有就用它的，没有（或没说）就回最老的那版，和以前一样。
    static func negotiate(_ requested: String?) -> String {
        guard let requested, supportedVersions.contains(requested) else { return "2024-11-05" }
        return requested
    }

    static func initializeResult(requested: String?, name: String, instructions: String?) -> [String: Any] {
        var result: [String: Any] = [
            "protocolVersion": negotiate(requested),
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": name, "version": "1.0"],
        ]
        if let instructions { result["instructions"] = instructions }
        return result
    }

    /// `Authorization: Bearer xxx` 里的 xxx；没有或不是 Bearer 为 nil。
    static func bearer(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }
}
