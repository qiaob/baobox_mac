import Foundation

/// 从云端的错误回复里取出原因（只依赖 Foundation，进 `BaoboxTests`）。取不出来返回空串，决不 crash。
enum AICloudErrorBody {
    /// - Claude、OpenAI 兼容：`{"error": {"message": "..."}}`
    /// - Ollama：`{"error": "..."}`
    /// - Cloudflare AI Gateway 自己拦下的（网关名不对、地址里少了服务商这一段……）：`{"error": [{"code": 2001, "message": "..."}]}`
    /// - Mistral：`{"object": "error", "message": "...", "type": ..., "code": "3051"}`（原因在最外层）
    /// - Cloudflare REST API（api.cloudflare.com 的 v4 外壳）：`{"success": false, "errors": [{"code": 10000, "message": "..."}]}`
    static func message(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let error = object["error"] as? [String: Any] {
            return error["message"] as? String ?? ""
        }
        if let errors = object["error"] as? [[String: Any]] {
            return errors.lazy.compactMap { $0["message"] as? String }.first { !$0.isEmpty } ?? ""
        }
        if let error = object["error"] as? String { return error }
        if let errors = object["errors"] as? [[String: Any]],
           let first = errors.lazy.compactMap({ $0["message"] as? String }).first(where: { !$0.isEmpty }) {
            return first
        }
        return object["message"] as? String ?? ""
    }
}
