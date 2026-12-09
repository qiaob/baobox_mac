import Foundation

/// 云端请求怎么带凭据（docs/ai-service/DESIGN.md §4.8）。只依赖 Foundation，进 `BaoboxTests`。
enum AICloudAuth: Equatable {
    /// Anthropic：`x-api-key: <Key>`。
    case apiKeyHeader
    /// Cloudflare AI Gateway，Anthropic 的 Key 存在网关上（BYOK）：`cf-aig-authorization: Bearer <网关令牌>`，
    /// **不发 `x-api-key`** —— 请求里带了服务商自己的鉴权头，网关就改用请求里的 Key、不用存着的那把（Cloudflare 文档「BYOK」）。
    case cloudflareGateway
    /// OpenAI 兼容：`Authorization: Bearer <Key>`。
    case bearer
    /// 自定义 Claude 协议：`x-api-key` 和 `Authorization: Bearer` 都带同一把 Key（发给同一个地址）。别家接口认的不一样：
    /// 有的只写了 `x-api-key`（火山方舟），有的只写了 Bearer（Kimi，对应 Claude Code 的 `ANTHROPIC_AUTH_TOKEN`）。
    case apiKeyAndBearer

    /// 这次请求要带的鉴权头（头名 → 值）。Key 为空（指向本机的 OpenAI 兼容服务可以不填）时一个都不带。
    func headers(key: String) -> [String: String] {
        guard !key.isEmpty else { return [:] }
        switch self {
        case .apiKeyHeader: return ["x-api-key": key]
        case .cloudflareGateway: return ["cf-aig-authorization": "Bearer \(key)"]
        case .bearer: return ["Authorization": "Bearer \(key)"]
        case .apiKeyAndBearer: return ["x-api-key": key, "Authorization": "Bearer \(key)"]
        }
    }
}
