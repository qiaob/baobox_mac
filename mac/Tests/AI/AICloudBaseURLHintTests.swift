import Foundation
import XCTest

/// `AICloudBaseURLHint`：地址下面那行橙色提示什么时候出（docs/ai-service/DESIGN.md §4.8、§4.9）。
final class AICloudBaseURLHintTests: XCTestCase {

    func testCloudflarePathMustStopAtAnthropic() {
        let good = [
            "/v1/0123abcd/main/anthropic",
            "/v1/0123abcd/main/anthropic/",
            "/v1/0123abcd/main/anthropic//",
            "/v1/0123abcd/main/Anthropic",
        ]
        let bad = [
            "/v1/0123abcd/main/anthropic/v1/messages", // 整条接口地址复制进来了
            "/v1/0123abcd/main/anthropic/v1",
            "/v1/0123abcd/main", // 只填到网关名
            "/v1/0123abcd/main/openai",
            "/v1/0123abcd/main/xanthropic",
            "",
            "/",
        ]
        for path in good { XCTAssertTrue(AICloudBaseURLHint.isCloudflareAnthropicPath(path), path) }
        for path in bad { XCTAssertFalse(AICloudBaseURLHint.isCloudflareAnthropicPath(path), path) }
    }

    /// Cloudflare 预设认两种地址：面板里的 REST API 地址，或到 /anthropic 的网关地址；别的（比如 REST 的 /ai/run）提示不对。
    func testCloudflareAcceptsRESTOrGatewayAddress() throws {
        let good = [
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/messages",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai",
            "https://gateway.ai.cloudflare.com/v1/0123abcd/main/anthropic",
        ]
        let bad = [
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/run",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/chat/completions",
            "https://gateway.ai.cloudflare.com/v1/0123abcd/main/anthropic/v1/messages",
            "https://gateway.ai.cloudflare.com/v1/0123abcd/main",
        ]
        for text in good { XCTAssertTrue(AICloudBaseURLHint.isCloudflareAddress(try XCTUnwrap(URL(string: text))), text) }
        for text in bad { XCTAssertFalse(AICloudBaseURLHint.isCloudflareAddress(try XCTUnwrap(URL(string: text))), text) }
    }

    /// Claude 协议的地址填到 `/v1/messages` 前面；带了 `/v1` 或整条接口地址的，拼出来是 `…/v1/v1/messages`。
    func testClaudeBaseMustNotIncludeTheEndpoint() {
        let fine = [
            "",
            "/",
            "/anthropic",
            "/anthropic/",
            "/api/anthropic",
            "/v1/0123abcd/main/anthropic",
            "/v1beta", // 只是长得像
            "/proxy/v10",
        ]
        let flagged = [
            "/v1",
            "/v1/",
            "/anthropic/v1",
            "/anthropic/V1",
            "/anthropic/v1/messages",
            "/v1/messages/",
            "/messages",
        ]
        for path in fine { XCTAssertFalse(AICloudBaseURLHint.includesClaudeEndpoint(path), path) }
        for path in flagged { XCTAssertTrue(AICloudBaseURLHint.includesClaudeEndpoint(path), path) }
    }
}
