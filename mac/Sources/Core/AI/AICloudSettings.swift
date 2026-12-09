import Foundation
import Security

extension AICloudProvider {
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
