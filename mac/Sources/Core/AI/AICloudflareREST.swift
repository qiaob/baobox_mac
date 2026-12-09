import Foundation

/// Cloudflare AI Gateway 的 REST API 地址（docs/ai-service/DESIGN.md §4.8）。2026-05 起 Cloudflare 面板里网关的页面只显示这种：
/// `POST https://api.cloudflare.com/client/v4/accounts/<账户 ID>/ai/v1/messages`（Anthropic Messages 格式），
/// 用 `cf-aig-gateway-id` 请求头选网关，模型名写成 `anthropic/claude-haiku-5.5`。旧的网关地址
/// （`gateway.ai.cloudflare.com/v1/<账户 ID>/<网关名>/anthropic`）照样能用，走原来的路子。只依赖 Foundation，进 `BaoboxTests`。
enum AICloudflareREST {
    static let host = "api.cloudflare.com"

    /// 地址是 REST API 的就返回要 POST 的接口地址（`…/accounts/<账户 ID>/ai/v1/messages`），否则 nil。
    /// 认面板「Anthropic Messages」里那条完整地址，也认只填到 `/ai/v1` 或 `/ai` 的；末尾的 `/`、域名大小写不算，原有的查询参数保留。
    /// 同一个域名下别的接口（`/ai/run`、`/ai/v1/chat/completions`……）不认：那些不是 Anthropic 的格式。
    static func messagesURL(_ base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == host else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count >= 5, parts[0] == "client", parts[1] == "v4", parts[2] == "accounts", parts[4] == "ai" else {
            return nil
        }
        let rest = Array(parts.dropFirst(5))
        guard rest.isEmpty || rest == ["v1"] || rest == ["v1", "messages"] else { return nil }
        components.host = host
        components.path = "/client/v4/accounts/\(parts[3])/ai/v1/messages"
        components.fragment = nil
        return components.url
    }

    /// 发给 REST API 的模型名。它要「作者/模型」，版本号用点：`anthropic/claude-haiku-5.5`。没带「作者/」的 Claude 模型名
    /// （Anthropic 自己的写法 `claude-haiku-5-5`，内置的常用模型和用户以前加的都是这种）自动改写，带了的原样发。
    /// - `claude-<系列>-<主>-<次>` → `anthropic/claude-<系列>-<主>.<次>`；`claude-<系列>-<主>` → `anthropic/claude-<系列>-<主>`
    /// - 末尾带日期的（`claude-haiku-4-5-20251001`）去掉日期再按上面两条认
    /// - 认不出的 `claude-…` 只加 `anthropic/`；不是 `claude-` 开头的原样发
    static func modelName(_ model: String) -> String {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.contains("/"), model.hasPrefix("claude-") else { return model }
        var parts = model.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) { parts.removeLast() }
        guard parts.count >= 3, !parts[1].isEmpty, parts[1].allSatisfy(\.isLetter), isVersion(parts[2]) else {
            return "anthropic/" + model
        }
        if parts.count == 3 { return "anthropic/claude-\(parts[1])-\(parts[2])" }
        if parts.count == 4, isVersion(parts[3]) { return "anthropic/claude-\(parts[1])-\(parts[2]).\(parts[3])" }
        return "anthropic/" + model
    }

    /// 版本号的一段：一两位数字（日期那种八位的不算）。
    private static func isVersion(_ part: String) -> Bool {
        (1...2).contains(part.count) && part.allSatisfy(\.isNumber)
    }
}
