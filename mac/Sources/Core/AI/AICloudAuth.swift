import Foundation

/// 云端请求怎么带凭据（docs/ai-service/DESIGN.md §4.8）。只依赖 Foundation，进 `BaoboxTests`。
enum AICloudAuth: Equatable {
    /// Anthropic：`x-api-key: <Key>`。
    case apiKeyHeader
    /// Cloudflare AI Gateway，Anthropic 的 Key 存在网关上（BYOK）：`cf-aig-authorization: Bearer <网关令牌>`，
    /// **不发 `x-api-key`** —— 请求里带了服务商自己的鉴权头，网关就改用请求里的 Key、不用存着的那把（Cloudflare 文档「BYOK」）。
    case cloudflareGateway
    /// Cloudflare 的 REST API（`api.cloudflare.com/…/ai/v1/messages`，`AICloudflareREST`）：`Authorization: Bearer <Cloudflare 令牌>`，
    /// 再用 `cf-aig-gateway-id` 选网关（空 = 不带，走账户的 default 网关）。同样不发 `x-api-key`。
    case cloudflareREST(gateway: String)
    /// OpenAI 兼容：`Authorization: Bearer <Key>`。
    case bearer
    /// 自定义 Claude 协议：`x-api-key` 和 `Authorization: Bearer` 都带同一把 Key（发给同一个地址）。别家接口认的不一样：
    /// 有的只写了 `x-api-key`（火山方舟），有的只写了 Bearer（Kimi，对应 Claude Code 的 `ANTHROPIC_AUTH_TOKEN`）。
    case apiKeyAndBearer

    /// 这次请求要带的鉴权头（头名 → 值）。Key 为空（指向本机的 OpenAI 兼容服务可以不填）时一个都不带。
    func headers(key rawKey: String) -> [String: String] {
        let key = Self.bare(rawKey)
        guard !key.isEmpty else { return [:] }
        switch self {
        case .apiKeyHeader: return ["x-api-key": key]
        case .cloudflareGateway: return ["cf-aig-authorization": "Bearer \(key)"]
        case .cloudflareREST(let gateway):
            let gateway = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            var headers = ["Authorization": "Bearer \(key)"]
            if !gateway.isEmpty { headers["cf-aig-gateway-id"] = gateway }
            return headers
        case .bearer: return ["Authorization": "Bearer \(key)"]
        case .apiKeyAndBearer: return ["x-api-key": key, "Authorization": "Bearer \(key)"]
        }
    }

    /// 粘贴时连「Bearer 」一起贴进来的（Cloudflare 面板的示例就写着 `cf-aig-authorization: Bearer <令牌>`）去掉前缀，
    /// 否则发出去是 `Bearer Bearer …`、被当成 Key 无效。前后空白也去掉。
    static func bare(_ key: String) -> String {
        // 先只去掉开头的空白再认前缀：只贴了「Bearer 」的，整个去掉之后就是空的，不能先把末尾空格去掉、变成一把叫「Bearer」的 Key。
        let leading = String(key.drop(while: { $0.isWhitespace }))
        let rest = leading.lowercased().hasPrefix("bearer ") ? String(leading.dropFirst("bearer ".count)) : leading
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
