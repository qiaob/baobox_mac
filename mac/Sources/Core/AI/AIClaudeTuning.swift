import Foundation

/// Claude 请求里带多少「要快」的参数，以及回 400 之后退到哪一档（docs/ai-service/DESIGN.md §4.2、§4.9）。
/// 只依赖 Foundation，进 `BaoboxTests`。
enum AIClaudeTuning: Equatable {
    /// `effort: low` + 关思考（翻译、纠错要快；Haiku 5.5 在 high 档及以下可以关思考）。
    case fast
    /// 只带 `effort: low`：Opus 5.5、Sonnet 5.5 不允许关思考，低档思考仍然快。
    case effortOnly
    /// 都不带：模型连 effort 都不认。
    case plain

    /// 回 400 之后下一次用哪档；nil = 不再重试，照常报错。
    /// - 报错提到 thinking → 去掉 thinking、**保留** effort（Opus / Sonnet 5.5 的报错可能同时提到 effort，不能因此把 effort 也丢掉）。
    /// - 提到 effort / output_config → 两项都去掉。
    /// - `lenient`（自定义 Claude 协议接口）：各家报错写法不一样，没认出原因也退到都不带，再试一次。
    func next(afterBadRequest message: String, lenient: Bool) -> AIClaudeTuning? {
        guard self != .plain else { return nil }
        let message = message.lowercased()
        if self == .fast, message.contains("thinking") { return .effortOnly }
        if message.contains("effort") || message.contains("output_config") { return .plain }
        return lenient ? .plain : nil
    }
}
