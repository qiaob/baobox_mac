import Foundation

/// 地址填得像不像样的提示（docs/ai-service/DESIGN.md §4.8、§4.9）。只用来在地址下面提示，不拦着保存。
/// 只依赖 Foundation，进 `BaoboxTests`。末尾的 `/` 都不算。
enum AICloudBaseURLHint {
    /// Cloudflare 预设认的两种地址：面板里「Anthropic Messages」那条 REST API 地址（`AICloudflareREST`），
    /// 或填到 `/anthropic` 这一层的网关地址（Baobox 再拼 `/v1/messages`）。网关地址常见的填错是把整条
    /// `…/anthropic/v1/messages` 复制进来，或者只填到网关名。
    static func isCloudflareAddress(_ url: URL) -> Bool {
        AICloudflareREST.messagesURL(url) != nil || isCloudflareAnthropicPath(url.path)
    }

    static func isCloudflareAnthropicPath(_ path: String) -> Bool {
        trimmed(path).lowercased().hasSuffix("/anthropic")
    }

    /// Claude 协议的地址填到 `/v1/messages` 前面那一层（Baobox 再拼 `/v1/messages`）。末尾已经是 `/v1`、`/v1/messages`
    /// 或 `/messages` 的，拼出来就成了 `…/v1/v1/messages`：多半是照 OpenAI 兼容的习惯填到了 `/v1`，或者整条接口地址复制进来了。
    static func includesClaudeEndpoint(_ path: String) -> Bool {
        let path = trimmed(path).lowercased()
        return path.hasSuffix("/v1") || path.hasSuffix("/messages")
    }

    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
