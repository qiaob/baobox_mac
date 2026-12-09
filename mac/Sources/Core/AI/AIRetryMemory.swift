import Foundation

/// 上次退到了哪一档（docs/ai-service/DESIGN.md §4.2、§4.3）：同一个「账号 + 地址 + 模型」下次直接从这档发，不再每次先吃一次 400
/// （Opus / Sonnet 不让关思考、别家不认「要快」参数、只认 `max_completion_tokens` 的，以前每句字幕都多一个来回；
/// 自定义 Claude 协议配置错了时一次要发三遍）。只放内存：重启、改了地址或模型就从头试。只依赖 Foundation，进 `BaoboxTests`。
final class AIRetryMemory: @unchecked Sendable {
    static let shared = AIRetryMemory()

    private let lock = NSLock()
    private var claude: [String: AIClaudeTuning] = [:]
    private var openAI: [String: AIOpenAIAttempt] = [:]

    static func key(accountID: String, baseURL: URL, model: String) -> String {
        [accountID, baseURL.absoluteString, model].joined(separator: "\n")
    }

    func claudeTuning(for key: String) -> AIClaudeTuning? {
        lock.lock(); defer { lock.unlock() }
        return claude[key]
    }

    func remember(_ tuning: AIClaudeTuning, for key: String) {
        lock.lock(); defer { lock.unlock() }
        claude[key] = tuning
    }

    func openAIAttempt(for key: String) -> AIOpenAIAttempt? {
        lock.lock(); defer { lock.unlock() }
        return openAI[key]
    }

    func remember(_ attempt: AIOpenAIAttempt, for key: String) {
        lock.lock(); defer { lock.unlock() }
        openAI[key] = attempt
    }
}
