import Foundation

/// 云端请求出错。`AIService` 据此决定退回本地（docs/ai-service/DESIGN.md §4.3）。
enum AICloudError: LocalizedError {
    case notConfigured
    /// 本机的每分钟次数上限到了（没发出去）。
    case rateLimited
    /// 本机的每天请求上限到了（没发出去，见 `AIUsageMeter`）。
    case dailyLimit
    case timeout
    case offline(String)
    /// 401 / 403：Key 不对或没权限。
    case unauthorized
    /// 429：服务方限流 / 额度用完。
    case throttled
    case http(Int, String)
    case refused
    case badResponse
    /// 回复写到长度上限被截断（Claude `stop_reason: max_tokens`、OpenAI `finish_reason: length`）：半截译文不当完整结果用。
    case truncated

    var errorDescription: String? {
        switch self {
        case .notConfigured: return L("ai.error.notConfigured")
        case .rateLimited: return L("ai.error.rateLimited")
        case .dailyLimit: return L("ai.error.dailyLimit")
        case .timeout: return L("ai.error.timeout")
        case .offline(let detail):
            let base = L("ai.error.offline")
            return detail.isEmpty ? base : base + "\n" + detail
        case .unauthorized: return L("ai.error.unauthorized")
        case .throttled: return L("ai.error.throttled")
        case .http(let status, let detail):
            let base = L("ai.error.http \(status)")
            return detail.isEmpty ? base : base + "\n" + detail
        case .refused: return L("ai.error.refused")
        case .badResponse: return L("ai.error.badResponse")
        case .truncated: return L("ai.error.truncated")
        }
    }
}

/// 一次云端请求要的配置（主线程从 `AIModelStore` 取好再交过来，请求本身在后台跑）。
struct AICloudConfig {
    let provider: AICloudProvider
    let baseURL: URL
    let model: String
    /// OpenAI 兼容指向本机（Ollama）时可以为空。
    let apiKey: String
    /// 哪个账号（出服务级错误时按账号冷却）。
    let accountID: String
    /// Cloudflare REST API 用哪个网关（`cf-aig-gateway-id`）；空 = 账户的 default 网关。别的服务商不用。
    var gateway = ""

    /// Cloudflare 预设填的是 REST API 地址时，要 POST 的接口地址（`AICloudflareREST`）；其余 nil。
    var cloudflareRESTURL: URL? {
        provider == .cloudflareAnthropic ? AICloudflareREST.messagesURL(baseURL) : nil
    }
}

/// 一次回复：文字 + 服务方报的 token 数（没报就是 0）。
struct AICloudCompletion {
    let text: String
    let inputTokens: Int
    let outputTokens: Int
}

/// 云端 HTTP 客户端：Claude Messages API / OpenAI Chat Completions，一问一答、不流式（流式是 P1）。
/// 只用 `URLSession` 的 async 接口，不在主线程同步等待；日志里不记 Key、不记内容。
struct AICloudClient {
    let config: AICloudConfig

    private static let anthropicVersion = "2026-10-21"

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// `system` 可为空；`maxTokens` 已由调用方按用户上限截好。
    func complete(system: String?, user: String, maxTokens: Int, timeout: TimeInterval) async throws
        -> AICloudCompletion {
        switch config.provider.api {
        case .anthropic:
            return try await anthropic(system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                                       tuning: AIRetryMemory.shared.claudeTuning(for: retryKey) ?? .fast)
        case .openAI:
            let first = AIOpenAIAttempt.first(hasFastExtras: !config.provider.openAIFastExtras.isEmpty)
            return try await openAI(system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                                    attempt: AIRetryMemory.shared.openAIAttempt(for: retryKey) ?? first)
        }
    }

    // MARK: - Claude

    /// 回 400 时按 `AIClaudeTuning.next` 退一档再发（docs/ai-service/DESIGN.md §4.2；自定义 Claude 协议接口没认出原因也退，§4.9）。
    /// 采样参数（temperature 等）新版 API 一律不收，不发。
    private func anthropic(system: String?, user: String, maxTokens: Int, timeout: TimeInterval,
                           tuning: AIClaudeTuning) async throws -> AICloudCompletion {
        // Cloudflare 的 REST API 地址本身就是接口（不再拼 /v1/messages），模型名要写成 anthropic/claude-haiku-5.5。
        let rest = config.cloudflareRESTURL
        var request = URLRequest(url: rest ?? config.baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &request)
        request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        var body: [String: Any] = [
            "model": rest == nil ? config.model : AICloudflareREST.modelName(config.model),
            "max_tokens": maxTokens,
            "messages": [["role": "user", "content": user]],
        ]
        if let system, !system.isEmpty { body["system"] = system }
        switch tuning {
        case .fast:
            body["output_config"] = ["effort": "low"]
            body["thinking"] = ["type": "disabled"]
        case .effortOnly:
            body["output_config"] = ["effort": "low"]
        case .plain:
            break
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try await send(request)
        // 放宽的（自定义 Claude 协议）也认 422：有的代理（FastAPI 一类）拿 422 拒不认识的字段。
        let lenient = config.provider.lenientClaudeRetry
        if status == 400 || (status == 422 && lenient),
           let next = tuning.next(afterBadRequest: Self.errorMessage(data), lenient: lenient) {
            AIRetryMemory.shared.remember(next, for: retryKey)
            return try await anthropic(system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                                       tuning: next)
        }
        try Self.check(status: status, data: data)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AICloudError.badResponse
        }
        switch object["stop_reason"] as? String {
        case "refusal": throw AICloudError.refused
        case "max_tokens": throw AICloudError.truncated
        default: break
        }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            return block["text"] as? String
        }.joined()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AICloudError.badResponse }
        // 输入 = 普通 + 写缓存 + 读缓存（我们不用缓存，后两项一般没有）。
        let usage = object["usage"] as? [String: Any] ?? [:]
        let input = Self.count(usage["input_tokens"]) + Self.count(usage["cache_creation_input_tokens"])
            + Self.count(usage["cache_read_input_tokens"])
        return AICloudCompletion(text: trimmed, inputTokens: input, outputTokens: Self.count(usage["output_tokens"]))
    }

    // MARK: - OpenAI 兼容

    /// 第一次带上服务商的「要快」参数（`AICloudProvider.openAIFastExtras`）；回 400 时按 `AIOpenAIAttempt.next` 改了再发：
    /// 提到 max_tokens 换成 `max_completion_tokens`，否则去掉「要快」参数（docs/ai-service/DESIGN.md §4.3）。
    private func openAI(system: String?, user: String, maxTokens: Int, timeout: TimeInterval,
                        attempt: AIOpenAIAttempt) async throws -> AICloudCompletion {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &request)
        var messages: [[String: String]] = []
        if let system, !system.isEmpty { messages.append(["role": "system", "content": system]) }
        messages.append(["role": "user", "content": user])
        var body: [String: Any] = [
            "model": config.model,
            "messages": messages,
            attempt.tokenField: maxTokens,
            "stream": false,
        ]
        if attempt.fastExtras {
            for (field, value) in config.provider.openAIFastExtras { body[field] = value }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try await send(request)
        // 带着「要快」参数时也认 422（有的服务拿 422 拒不认识的字段）。
        if status == 400 || (status == 422 && attempt.fastExtras),
           let next = attempt.next(afterBadRequest: Self.errorMessage(data)) {
            AIRetryMemory.shared.remember(next, for: retryKey)
            return try await openAI(system: system, user: user, maxTokens: maxTokens, timeout: timeout, attempt: next)
        }
        try Self.check(status: status, data: data)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first else {
            throw AICloudError.badResponse
        }
        // 先看截断：推理模型把 token 用完时 content 是 null，也算截断，不算回复坏了。
        if (choice["finish_reason"] as? String) == "length" { throw AICloudError.truncated }
        guard let message = choice["message"] as? [String: Any],
              let content = AIOpenAIReply.text(of: message) else {
            throw AICloudError.badResponse
        }
        let cleaned = OfflinePrompt.clean(content)
        guard !cleaned.isEmpty else { throw AICloudError.badResponse }
        // 有的兼容服务不回 usage，那就记 0。
        let usage = object["usage"] as? [String: Any] ?? [:]
        return AICloudCompletion(text: cleaned, inputTokens: Self.count(usage["prompt_tokens"]),
                                 outputTokens: Self.count(usage["completion_tokens"]))
    }

    // MARK: - 模型列表

    /// 服务商的模型 id（docs/ai-service/DESIGN.md §3.4）：Claude `GET /v1/models`，OpenAI 兼容 `GET {base}/models`
    /// （Ollama 返回本机已安装的模型）。不过滤、不排序，交给 `AIModelCatalog`。Cloudflare 的 REST API 没有列模型的接口，
    /// `AIModelCatalog` 不会来拉（`cloudflareRESTURL` 不为 nil 时）。
    func listModels() async throws -> [String] {
        var request: URLRequest
        switch config.provider.api {
        case .anthropic:
            var components = URLComponents(url: config.baseURL.appendingPathComponent("v1/models"),
                                           resolvingAgainstBaseURL: false)
            // 加在地址原有的查询参数后面（有的代理要靠它鉴权或分流），不覆盖。
            let existing = components?.queryItems ?? []
            components?.queryItems = existing + [URLQueryItem(name: "limit", value: "1000")]
            guard let url = components?.url else { throw AICloudError.badResponse }
            request = URLRequest(url: url)
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .openAI:
            request = URLRequest(url: config.baseURL.appendingPathComponent("models"))
        }
        applyAuth(to: &request)
        request.timeoutInterval = 15
        let (data, status) = try await send(request)
        try Self.check(status: status, data: data)
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let ids = AIOpenAIReply.modelIDs(object) else {
            throw AICloudError.badResponse
        }
        return ids
    }

    /// Ollama 各模型的文件大小（字节），用它的原生接口 `GET {根地址}/api/tags`（`/v1` 去掉就是根地址）。
    /// 只对指向本机的服务调用（docs/local-models/DESIGN.md §6）。
    func ollamaSizes() async throws -> [String: Int64] {
        guard var components = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false) else {
            throw AICloudError.badResponse
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path.removeLast(3) }
        components.path = path + "/api/tags"
        components.query = nil
        guard let url = components.url else { throw AICloudError.badResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let (data, status) = try await send(request)
        try Self.check(status: status, data: data)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else {
            throw AICloudError.badResponse
        }
        var sizes: [String: Int64] = [:]
        for model in models {
            guard let name = model["name"] as? String ?? model["model"] as? String,
                  let size = (model["size"] as? NSNumber)?.int64Value else { continue }
            sizes[name] = size
        }
        return sizes
    }

    // MARK: - 公共

    /// 退档记在哪（`AIRetryMemory`）：同一个账号、地址、模型共用一档。
    private var retryKey: String {
        AIRetryMemory.key(accountID: config.accountID, baseURL: config.baseURL, model: config.model)
    }

    /// 鉴权头按服务商来（`AICloudAuth`，docs/ai-service/DESIGN.md §4.8）：Claude `x-api-key`，Cloudflare 网关地址只发
    /// `cf-aig-authorization`、REST API 地址发 `Authorization` + `cf-aig-gateway-id`（都不发 `x-api-key`，网关才会用存在它那里的 Key），
    /// 自定义 Claude 协议两种都带，OpenAI 兼容 `Authorization: Bearer`；Key 为空时一个都不带。
    private func applyAuth(to request: inout URLRequest) {
        for (field, value) in config.provider.auth(baseURL: config.baseURL, gateway: config.gateway).headers(key: config.apiKey) {
            request.setValue(value, forHTTPHeaderField: field)
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await Self.session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AICloudError.timeout
            default: throw AICloudError.offline(error.localizedDescription)
            }
        }
    }

    private static func check(status: Int, data: Data) throws {
        switch status {
        case 200: return
        case 401, 403: throw AICloudError.unauthorized
        case 429: throw AICloudError.throttled
        default: throw AICloudError.http(status, String(errorMessage(data).prefix(200)))
        }
    }

    /// 回复里的 token 数；缺了或类型不对算 0。
    private static func count(_ value: Any?) -> Int {
        max(0, (value as? NSNumber)?.intValue ?? 0)
    }

    /// 错误回复里的原因，见 `AICloudErrorBody`（Claude / OpenAI 兼容 / Ollama / Cloudflare AI Gateway 四种写法）。
    private static func errorMessage(_ data: Data) -> String {
        AICloudErrorBody.message(data)
    }
}
