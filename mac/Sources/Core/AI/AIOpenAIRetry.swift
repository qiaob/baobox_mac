import Foundation

/// OpenAI 兼容请求回 400 之后改什么再发（docs/ai-service/DESIGN.md §4.3）。只依赖 Foundation，进 `BaoboxTests`。
struct AIOpenAIAttempt: Equatable {
    /// 回复长度上限放在哪个字段：先用 `max_tokens`，新一些的 OpenAI 模型只认 `max_completion_tokens`。
    var tokenField: String
    /// 带不带服务商的「要快」参数（`AICloudProvider.openAIFastExtras`）。
    var fastExtras: Bool

    /// 第一次：`max_tokens`，这个服务有「要快」参数就带上。
    static func first(hasFastExtras: Bool) -> AIOpenAIAttempt {
        AIOpenAIAttempt(tokenField: "max_tokens", fastExtras: hasFastExtras)
    }

    /// 回 400 之后下一次怎么发；nil = 不再重试，照常报错。报错提到 `max_tokens` → 换字段（「要快」参数照带）；
    /// 否则带着「要快」参数的 → 去掉再发（对方不认这些参数，各家报错写法不一，不看内容）。每样只改一次，最多发三次。
    func next(afterBadRequest message: String) -> AIOpenAIAttempt? {
        if tokenField == "max_tokens", message.lowercased().contains("max_tokens") {
            return AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: fastExtras)
        }
        if fastExtras { return AIOpenAIAttempt(tokenField: tokenField, fastExtras: false) }
        return nil
    }
}
