import Foundation
import Security

/// 云端接口的两种协议。
enum AICloudAPI {
    /// Anthropic Messages API。
    case anthropic
    /// OpenAI Chat Completions（各家兼容接口都走这条）。
    case openAI
}

/// 服务预设（docs/ai-service/DESIGN.md §4.4）：Claude（直连 / 经 Cloudflare AI Gateway），一组常用的 OpenAI 兼容服务
/// （预填地址和默认模型），本机 Ollama，以及自定义地址（OpenAI 兼容 / Claude 协议）。添加服务商账号时选一个，账号存它的 rawValue。
enum AICloudProvider: String, CaseIterable, Identifiable {
    case anthropic
    /// 经 Cloudflare AI Gateway 调 Claude：Anthropic 的 Key 存在网关上，这里存的是网关令牌（§4.8）。
    case cloudflareAnthropic
    // 预填了地址的 OpenAI 兼容服务，按菜单顺序：大模型公司（海外 → 国内），再是聚合 / 推理平台。
    case openai
    case gemini
    case xai
    case mistral
    case deepseek
    case qwen
    case moonshot
    case zhipu
    case volcengine
    case minimax
    case qianfan
    case hunyuan
    case stepfun
    case openrouter
    case together
    case fireworks
    case siliconflow
    case groq
    case ollama
    case lmstudio
    /// 自定义 OpenAI 兼容地址。
    case openAICompatible
    /// 自定义 Claude 协议（Anthropic Messages API）地址：别家给 Claude Code 用的接口、LiteLLM 这类代理、公司网关（§4.9）。
    case anthropicCompatible

    var id: String { rawValue }

    var api: AICloudAPI {
        switch self {
        case .anthropic, .cloudflareAnthropic, .anthropicCompatible: return .anthropic
        default: return .openAI
        }
    }

    /// Claude 请求回 400、报错里又没认出原因时，也去掉「要快」的参数再试一次（`AIClaudeTuning.next`）。只给自定义 Claude 协议：
    /// 别家接口不一定认 `effort` / 关思考，报错的写法也各不一样；Anthropic 自己（直连或经 Cloudflare）报错写得清楚，不多发一次。
    var lenientClaudeRetry: Bool { self == .anthropicCompatible }

    /// OpenAI 兼容请求里额外带的「要快」参数（§4.3）：这些服务的主力模型默认开着思考，字幕、划词每次只给几百 token，
    /// 思考一开就把 token 用光、回复被截断。能关思考的关掉，关不掉的调到最低档。对方不认回 400 时去掉再发一次
    /// （`AIOpenAIAttempt.next`）。只写官方文档里有的参数；空 = 不带。
    var openAIFastExtras: [String: Any] {
        switch self {
        case .volcengine, .hunyuan: return ["thinking": ["type": "disabled"]]
        case .mistral, .fireworks: return ["reasoning_effort": "none"]
        case .stepfun, .minimax: return ["reasoning_effort": "low"]
        default: return [:]
        }
    }

    /// 请求怎么带凭据（§4.8）：Claude 发 `x-api-key`，Cloudflare 网关发 `cf-aig-authorization`，自定义 Claude 协议两种都带，
    /// 其余 `Authorization: Bearer`。
    var auth: AICloudAuth {
        switch self {
        case .anthropic: return .apiKeyHeader
        case .anthropicCompatible: return .apiKeyAndBearer
        case .cloudflareAnthropic: return .cloudflareGateway
        default: return .bearer
        }
    }

    /// 菜单里的名字：品牌名照原样，带中文说明的走本地化。
    var title: String {
        switch self {
        case .anthropic: return "Anthropic Claude"
        case .cloudflareAnthropic: return "Cloudflare AI Gateway (Claude)"
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .xai: return "xAI Grok"
        case .mistral: return "Mistral AI"
        case .deepseek: return "DeepSeek"
        case .qwen: return L("ai.provider.qwen")
        case .moonshot: return L("ai.provider.moonshot")
        case .zhipu: return L("ai.provider.zhipu")
        case .volcengine: return L("ai.provider.volcengine")
        case .minimax: return "MiniMax"
        case .qianfan: return L("ai.provider.qianfan")
        case .hunyuan: return L("ai.provider.hunyuan")
        case .stepfun: return L("ai.provider.stepfun")
        case .openrouter: return "OpenRouter"
        case .together: return "Together AI"
        case .fireworks: return "Fireworks AI"
        case .siliconflow: return L("ai.provider.siliconflow")
        case .groq: return "Groq"
        case .ollama: return L("ai.provider.ollama")
        case .lmstudio: return L("ai.provider.lmstudio")
        case .openAICompatible: return L("ai.provider.openAI")
        case .anthropicCompatible: return L("ai.provider.anthropicCompatible")
        }
    }

    /// 没填 Base URL 时用的地址（OpenAI 兼容的都到 `/v1` 这一层，请求再拼 `/chat/completions`）。
    /// 通义千问、Kimi 用国内站；海外账号把地址改成各自的国际站即可。
    var defaultBaseURL: String {
        switch self {
        case .anthropic: return "https://api.anthropic.com"
        case .cloudflareAnthropic: return ""
        case .openai: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .xai: return "https://api.x.ai/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .moonshot: return "https://api.moonshot.cn/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .volcengine: return "https://ark.cn-beijing.volces.com/api/v3"
        case .minimax: return "https://api.minimax.cn/v1"
        case .qianfan: return "https://qianfan.baidubce.com/v2"
        case .hunyuan: return "https://tokenhub.tencentmaas.com/v1"
        case .stepfun: return "https://api.stepfun.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .together: return "https://api.together.ai/v1"
        case .fireworks: return "https://api.fireworks.ai/inference/v1"
        case .siliconflow: return "https://api.siliconflow.cn/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .ollama: return "http://localhost:11434/v1"
        case .lmstudio: return "http://localhost:1234/v1"
        case .openAICompatible, .anthropicCompatible: return ""
        }
    }

    /// 地址输入框的占位示例：有默认地址的就是默认地址；Cloudflare 网关和自定义没有默认地址，给个样子。
    var baseURLExample: String {
        switch self {
        case .cloudflareAnthropic: return "https://gateway.ai.cloudflare.com/v1/<account-id>/<gateway>/anthropic"
        case .openAICompatible: return "https://example.com/v1"
        case .anthropicCompatible: return "https://example.com/anthropic"
        default: return defaultBaseURL
        }
    }

    /// 没填模型时用的模型：各家响应快、便宜的那档。Ollama 和自定义各人装的不一样，必须自己填。
    var defaultModel: String {
        switch self {
        case .anthropic, .cloudflareAnthropic: return "claude-haiku-5-5"
        case .openai: return "gpt-4o-mini"
        case .gemini: return "gemini-2.5-flash"
        case .xai: return "grok-4.3"
        case .mistral: return "mistral-small-latest"
        case .deepseek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .moonshot: return "moonshot-v1-8k"
        case .zhipu: return "glm-4-flash"
        case .volcengine: return "doubao-seed-2-0-mini-260428"
        case .minimax: return "MiniMax-M3.1-Flash"
        case .qianfan: return "ernie-5.5-flash-preview"
        case .hunyuan: return "hy4-flash"
        case .stepfun: return "step-3.5-flash"
        case .openrouter: return "openai/gpt-4o-mini"
        case .together: return "Qwen/Qwen3.5-9B"
        case .fireworks: return "accounts/fireworks/models/glm-5p3-flash"
        case .siliconflow: return "Qwen/Qwen2.5-7B-Instruct"
        case .groq: return "llama-3.1-8b-instant"
        case .ollama, .lmstudio, .openAICompatible, .anthropicCompatible: return ""
        }
    }

    /// 内置的常用模型（模型名下拉框在拉到服务商的列表之前显示，docs/ai-service/DESIGN.md §3.4）。只是起步建议、可能过时，
    /// 以服务商返回的列表为准。Ollama 和自定义不内置：Ollama 的列表就是本机装了哪些。
    var suggestedModels: [String] {
        switch self {
        case .anthropic, .cloudflareAnthropic: return ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-1", "claude-haiku-4-5"]
        case .openai: return ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1", "gpt-5-mini", "gpt-5"]
        case .gemini: return ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro"]
        case .xai: return ["grok-4.3", "grok-4.20-0309-non-reasoning", "grok-4.7", "grok-4.6"]
        case .mistral: return ["mistral-small-latest", "ministral-8b-latest", "ministral-14b-latest", "mistral-large-4-0"]
        case .deepseek: return ["deepseek-chat", "deepseek-reasoner"]
        case .qwen: return ["qwen-plus", "qwen-turbo", "qwen-max"]
        case .moonshot: return ["moonshot-v1-8k", "moonshot-v1-32k", "moonshot-v1-128k", "kimi-latest"]
        case .zhipu: return ["glm-4-flash", "glm-4-air", "glm-4-plus", "glm-4.5-air", "glm-4.5"]
        case .volcengine: return ["doubao-seed-2-0-mini-260428", "doubao-seed-2-1-lite-260915", "doubao-seed-2-0-lite-260428",
                                  "doubao-seed-2-1-pro-260915", "deepseek-v4-1-flash-261017"]
        case .minimax: return ["MiniMax-M3.1-Flash", "MiniMax-M4", "MiniMax-M3"]
        case .qianfan: return ["ernie-5.5-flash-preview", "ernie-5.1", "ernie-light-dt-1.0", "deepseek-v4.1-flash"]
        case .hunyuan: return ["hy4-flash", "hy4", "hy3"]
        case .stepfun: return ["step-3.5-flash", "step-3.7-flash", "step-5"]
        case .openrouter: return ["openai/gpt-4o-mini", "google/gemini-2.5-flash", "deepseek/deepseek-chat"]
        case .together: return ["Qwen/Qwen3.5-9B", "zai-org/GLM-5.3-Flash", "deepseek-ai/DeepSeek-V4.1-Flash-1017",
                                "MiniMaxAI/MiniMax-M3.1-Flash", "zai-org/GLM-5.3"]
        case .fireworks: return ["accounts/fireworks/models/glm-5p3-flash", "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b",
                                 "accounts/fireworks/models/minimax-m3", "accounts/fireworks/models/glm-5p3"]
        case .siliconflow: return ["Qwen/Qwen2.5-7B-Instruct", "Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"]
        case .groq: return ["llama-3.1-8b-instant", "llama-3.3-70b-versatile", "openai/gpt-oss-20b", "openai/gpt-oss-120b"]
        case .ollama, .lmstudio, .openAICompatible, .anthropicCompatible: return []
        }
    }

    /// 模型输入框的占位示例（没有默认模型时给个样子）。
    var modelExample: String {
        switch self {
        case .ollama: return "qwen2.5:7b"
        case .openAICompatible: return "gpt-4o-mini"
        case .anthropicCompatible: return "claude-haiku-5-5"
        default: return defaultModel
        }
    }

    /// 去哪儿申请 Key（设置页「获取 API Key」链接；Cloudflare 网关是建网关、开鉴权、建令牌的那页）；本机服务和自定义没有。
    var keyPageURL: URL? {
        let text: String
        switch self {
        case .anthropic: text = "https://console.anthropic.com/settings/keys"
        case .cloudflareAnthropic: text = "https://dash.cloudflare.com/?to=/:account/ai/ai-gateway"
        case .openai: text = "https://platform.openai.com/api-keys"
        case .gemini: text = "https://aistudio.google.com/apikey"
        case .xai: text = "https://console.x.ai/team/default/api-keys"
        case .mistral: text = "https://console.mistral.ai/api-keys"
        case .deepseek: text = "https://platform.deepseek.com/api_keys"
        case .qwen: text = "https://bailian.console.aliyun.com/?apiKey=1"
        case .moonshot: text = "https://platform.moonshot.cn/console/api-keys"
        case .zhipu: text = "https://open.bigmodel.cn/usercenter/apikeys"
        case .volcengine: text = "https://ark.volcengine.com/region:cn-beijing/apiKey"
        case .minimax: text = "https://platform.minimax.cn/user-center/basic-information/interface-key"
        case .qianfan: text = "https://console.bce.baidu.com/iam/#/iam/apikey/list"
        case .hunyuan: text = "https://console.cloud.tencent.com/tokenhub/apikey"
        case .stepfun: text = "https://platform.stepfun.com/interface-key"
        case .openrouter: text = "https://openrouter.ai/keys"
        case .together: text = "https://api.together.ai/settings/projects/~current/api-keys"
        case .fireworks: text = "https://app.fireworks.ai/settings/users/api-keys"
        case .siliconflow: text = "https://cloud.siliconflow.cn/account/ak"
        case .groq: text = "https://console.groq.com/keys"
        case .ollama, .lmstudio, .openAICompatible, .anthropicCompatible: return nil
        }
        return URL(string: text)
    }
}

/// 云端的全局设置（docs/ai-service/DESIGN.md §4.6）：用量上限对所有云端模型合计；账号与模型在 `AIModelStore`。
enum AICloudSettings {
    static let maxTokensKey = "ai.cloud.maxTokens"
    static let perMinuteKey = "ai.cloud.perMinute"

    /// 单次回复长度上限（token）的可调范围与出厂值。纪要一次要 900、听写润色最多 2048，出厂给 4096 免得被截断。
    static let maxTokensRange = 128...8192
    static let defaultMaxTokens = 4096
    /// 每分钟请求次数上限的可调范围与出厂值。实时字幕每分钟要几十次（定稿逐句 + 降频后的草稿），出厂给 120。
    static let perMinuteRange = 10...600
    static let defaultPerMinute = 120

    /// 地址为什么不能用（设置页提示用）。
    enum URLProblem: Error {
        /// 不像网址（或自定义没填）。
        case invalid
        /// 明文 http 指向别的机器：Key 和发出去的内容会明文经过网络（#100）。只有本机服务（Ollama 这类）能用 http。
        case insecure
    }

    /// 实际用的地址：没填用 `fallback`（服务的默认地址）；不能用时返回 nil，原因见 `urlProblem`。
    static func validatedURL(_ stored: String, fallback: String) -> URL? {
        try? parseURL(stored, fallback: fallback).get()
    }

    /// 地址不能用的原因；能用为 nil。
    static func urlProblem(_ stored: String, fallback: String) -> URLProblem? {
        if case .failure(let problem) = parseURL(stored, fallback: fallback) { return problem }
        return nil
    }

    private static func parseURL(_ stored: String, fallback: String) -> Result<URL, URLProblem> {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = trimmed.isEmpty ? fallback : trimmed
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return .failure(.invalid) }
        if scheme == "http", !isLocalHost(url) { return .failure(.insecure) }
        return .success(url)
    }

    /// 这个服务、这个地址可以不填 Key：OpenAI 兼容或自定义 Claude 协议的地址指向本机（Ollama、本机跑的 LiteLLM 这类），内容也不出本机。
    static func keyOptional(_ provider: AICloudProvider, baseURL: URL) -> Bool {
        (provider.api == .openAI || provider == .anthropicCompatible) && isLocalHost(baseURL)
    }

    /// localhost、::1 和整段 127.0.0.0/8（都是本机回环，不出这台 Mac）。
    static func isLocalHost(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    static var maxTokens: Int {
        get {
            let value = UserDefaults.standard.object(forKey: maxTokensKey) as? Int ?? defaultMaxTokens
            return min(max(value, maxTokensRange.lowerBound), maxTokensRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: maxTokensKey) }
    }

    static var perMinute: Int {
        get {
            let value = UserDefaults.standard.object(forKey: perMinuteKey) as? Int ?? defaultPerMinute
            return min(max(value, perMinuteRange.lowerBound), perMinuteRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: perMinuteKey) }
    }
}

/// 服务商账号的 API Key：存钥匙串（generic password，照 `ClipboardCrypto` 的做法），不进 UserDefaults、不写日志。
/// 一个账号一份（account `ai.account.<账号 id>.apiKey`）。
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`：解锁后才读得到、不同步 iCloud、不随备份迁走。
enum AIKeychain {
    private static let service = "com.baobox.app"

    private static func account(_ accountID: String) -> String {
        "ai.account.\(accountID).apiKey"
    }

    static func load(accountID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(accountID),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// 先删后加（钥匙串里同名项不能直接 Add）。`label` 是钥匙串访问里看到的名字。返回是否存成功。
    static func save(_ key: String, accountID: String, label: String) -> Bool {
        guard !key.isEmpty, let data = key.data(using: .utf8) else { return false }
        delete(accountID: accountID)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(accountID),
            kSecAttrLabel as String: "Baobox AI API Key (\(label))",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete(accountID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(accountID),
        ]
        SecItemDelete(query as CFDictionary)
    }
}
