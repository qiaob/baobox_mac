import Foundation

/// OpenAI 兼容回复的解析（docs/ai-service/DESIGN.md §4.3）：各家写法不完全一样。只依赖 Foundation，进 `BaoboxTests`。
enum AIOpenAIReply {
    /// `choices[0].message.content` 里的文字。一般是字符串；Mistral 开着推理时是分块数组（`thinking` 块 + `text` 块），
    /// 只取 `text` 块拼起来。null（推理把 token 用完了）、类型不对返回 nil。
    static func text(of message: [String: Any]) -> String? {
        if let content = message["content"] as? String { return content }
        guard let chunks = message["content"] as? [[String: Any]] else { return nil }
        let texts = chunks.compactMap { chunk -> String? in
            guard (chunk["type"] as? String) == "text" else { return nil }
            return chunk["text"] as? String
        }
        return texts.isEmpty ? nil : texts.joined()
    }

    /// 模型列表里的模型名。一般是 `{"data": [{"id": …}]}`（Claude 的 `/v1/models` 也是），有的服务（Together）直接回数组。
    /// Gemini 的 OpenAI 兼容接口返回「models/gemini-…」，对话接口要不带前缀的名字。两种写法都不是返回 nil。
    static func modelIDs(_ object: Any) -> [String]? {
        let list: [[String: Any]]
        if let dict = object as? [String: Any], let data = dict["data"] as? [[String: Any]] {
            list = data
        } else if let array = object as? [[String: Any]] {
            list = array
        } else {
            return nil
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return id.hasPrefix("models/") ? String(id.dropFirst("models/".count)) : id
        }
    }
}
