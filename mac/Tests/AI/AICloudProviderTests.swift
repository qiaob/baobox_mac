import Foundation
import XCTest

/// `AICloudProvider`：存储用的 rawValue、每个服务商的协议、鉴权、重试和「要快」参数（docs/ai-service/DESIGN.md §4.3、§4.4、§4.8、§4.9）。
final class AICloudProviderTests: XCTestCase {

    /// rawValue 存在用户的设置里：以前发布过的一个都不能改名、不能删。
    func testStoredRawValuesNeverChange() {
        let shipped = ["anthropic", "openai", "gemini", "deepseek", "qwen", "moonshot", "zhipu", "openrouter", "siliconflow",
                       "groq", "ollama", "openAICompatible"]
        let added20261209 = ["cloudflareAnthropic", "anthropicCompatible", "xai", "mistral", "volcengine", "minimax", "qianfan",
                             "hunyuan", "stepfun", "together", "fireworks", "lmstudio"]
        for raw in shipped + added20261209 {
            XCTAssertNotNil(AICloudProvider(rawValue: raw), raw)
        }
        XCTAssertEqual(Set(AICloudProvider.allCases.map(\.rawValue)), Set(shipped + added20261209))
    }

    /// Cloudflare 网关只能用网关鉴权头（带了 x-api-key，网关就不用存在它那里的 Key）。
    func testAuthPerProvider() {
        XCTAssertEqual(AICloudProvider.cloudflareAnthropic.auth, .cloudflareGateway)
        XCTAssertEqual(AICloudProvider.anthropic.auth, .apiKeyHeader)
        XCTAssertEqual(AICloudProvider.anthropicCompatible.auth, .apiKeyAndBearer)
        for provider in AICloudProvider.allCases where provider.api == .openAI {
            XCTAssertEqual(provider.auth, .bearer, provider.rawValue)
        }
    }

    /// 只有 Cloudflare 按地址切换：REST API 地址用 Authorization + 网关 id，网关地址照旧；别的服务商填了 api.cloudflare.com 也不变。
    func testCloudflareAuthFollowsTheAddress() throws {
        let rest = try XCTUnwrap(URL(string: "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/messages"))
        let gatewayURL = try XCTUnwrap(URL(string: "https://gateway.ai.cloudflare.com/v1/0123abcd/main/anthropic"))
        XCTAssertEqual(AICloudProvider.cloudflareAnthropic.auth(baseURL: rest, gateway: "main"), .cloudflareREST(gateway: "main"))
        XCTAssertEqual(AICloudProvider.cloudflareAnthropic.auth(baseURL: gatewayURL, gateway: "main"), .cloudflareGateway)
        for provider in AICloudProvider.allCases where provider != .cloudflareAnthropic {
            XCTAssertEqual(provider.auth(baseURL: rest, gateway: "main"), provider.auth, provider.rawValue)
        }
    }

    func testProtocolPerProvider() {
        let claude: Set<AICloudProvider> = [.anthropic, .cloudflareAnthropic, .anthropicCompatible]
        for provider in AICloudProvider.allCases {
            XCTAssertEqual(provider.api == .anthropic, claude.contains(provider), provider.rawValue)
        }
    }

    /// 只有自定义 Claude 协议放宽重试；Anthropic 自己（直连 / 经 Cloudflare）不放宽。
    func testLenientRetryOnlyForCustomClaude() {
        for provider in AICloudProvider.allCases {
            XCTAssertEqual(provider.lenientClaudeRetry, provider == .anthropicCompatible, provider.rawValue)
        }
    }

    /// 「要快」参数：只给文档里写了的几家；以前就有的服务商一律不带（请求和以前一模一样）。
    func testFastExtras() {
        func extras(_ provider: AICloudProvider) -> NSDictionary { provider.openAIFastExtras as NSDictionary }
        XCTAssertEqual(extras(.volcengine), ["thinking": ["type": "disabled"]])
        XCTAssertEqual(extras(.hunyuan), ["thinking": ["type": "disabled"]])
        XCTAssertEqual(extras(.mistral), ["reasoning_effort": "none"])
        XCTAssertEqual(extras(.fireworks), ["reasoning_effort": "none"])
        XCTAssertEqual(extras(.stepfun), ["reasoning_effort": "low"])
        XCTAssertEqual(extras(.minimax), ["reasoning_effort": "low"])
        let none: [AICloudProvider] = [.anthropic, .cloudflareAnthropic, .anthropicCompatible, .openai, .gemini, .deepseek, .qwen,
                                       .moonshot, .zhipu, .openrouter, .siliconflow, .groq, .ollama, .openAICompatible, .xai,
                                       .qianfan, .together, .lmstudio]
        for provider in none { XCTAssertTrue(provider.openAIFastExtras.isEmpty, provider.rawValue) }
    }

    /// 默认地址：要么空（必填），要么 https；http 只给本机服务。预填了地址的云端服务都有默认模型和申请 Key 的页面。
    func testPresetDefaultsAreSane() {
        for provider in AICloudProvider.allCases {
            let base = provider.defaultBaseURL
            if base.isEmpty {
                XCTAssertTrue([.cloudflareAnthropic, .openAICompatible, .anthropicCompatible].contains(provider), provider.rawValue)
                continue
            }
            guard let url = URL(string: base), let scheme = url.scheme, url.host != nil else {
                XCTFail("bad default URL for \(provider.rawValue)"); continue
            }
            let local = url.host == "localhost"
            XCTAssertEqual(scheme, local ? "http" : "https", provider.rawValue)
            XCTAssertFalse(base.hasSuffix("/"), provider.rawValue)
            if !local {
                XCTAssertFalse(provider.defaultModel.isEmpty, provider.rawValue)
                XCTAssertNotNil(provider.keyPageURL, provider.rawValue)
                XCTAssertEqual(provider.suggestedModels.first, provider.defaultModel, provider.rawValue)
            }
        }
    }
}
