import Foundation

/// 一次工具调用的结果：若干段内容（文字、图片）。
struct MCPToolResult {
    var content: [[String: Any]]
    var isError = false

    static func text(_ text: String) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": text]])
    }

    static func error(_ text: String) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": text]], isError: true)
    }

    /// 接一张图（MCP 的 image 内容块，base64）。
    func appendingImage(_ data: Data, mimeType: String) -> MCPToolResult {
        var copy = self
        copy.content.append(["type": "image", "data": data.base64EncodedString(), "mimeType": mimeType])
        return copy
    }

    /// `tools/call` 的 result。成功时不带 `isError`（和以前一样）。
    var payload: [String: Any] {
        isError ? ["content": content, "isError": true] : ["content": content]
    }
}

/// 一个本地 MCP 服务提供的工具。在各连接自己的后台队列上被调；`reply` 可以晚些再调、在哪个线程都行，但必须调且只调一次。
protocol MCPToolHandler {
    /// `tools/list` 的工具表（name / description / inputSchema）。
    var tools: [[String: Any]] { get }
    /// 给模型看的用法说明（`initialize` 的 instructions）；nil = 不带。
    var instructions: String? { get }
    /// 要不要放行。不需要令牌的返回 `.allowed(client: nil)`；`bearer` 是 `Authorization: Bearer` 后面那段。
    func authorize(bearer: String?) -> MCPAuthorization
    func call(name: String, arguments: [String: Any], client: String?, reply: @escaping (MCPToolResult) -> Void)
}

enum MCPAuthorization: Equatable {
    /// 放行；`client` 是按令牌认出的客户端 id，不用令牌的服务为 nil。
    case allowed(client: String?)
    case denied
}

extension MCPToolHandler {
    var instructions: String? { nil }
    func authorize(bearer: String?) -> MCPAuthorization { .allowed(client: nil) }
}
