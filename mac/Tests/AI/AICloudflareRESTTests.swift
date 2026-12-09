import Foundation
import XCTest

/// `AICloudflareREST`：Cloudflare REST API 地址的识别与模型名改写（docs/ai-service/DESIGN.md §4.8）。
final class AICloudflareRESTTests: XCTestCase {

    private let endpoint = "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/messages"

    private func messages(_ text: String) throws -> String? {
        AICloudflareREST.messagesURL(try XCTUnwrap(URL(string: text)))?.absoluteString
    }

    /// 面板「Anthropic Messages」里复制的完整地址，和只填到 /ai/v1、/ai 的，都发到同一个接口。
    func testDashboardAddressAndShorterFormsAllPostToMessages() throws {
        for text in [
            endpoint,
            endpoint + "/",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai",
            "https://API.Cloudflare.com/client/v4/accounts/0123abcd/ai/v1/messages",
            endpoint + "#section",
        ] {
            XCTAssertEqual(try messages(text), endpoint, text)
        }
    }

    func testQueryIsKept() throws {
        XCTAssertEqual(try messages(endpoint + "?trace=1"), endpoint + "?trace=1")
    }

    /// 网关地址、同域名下别的接口（不是 Anthropic 格式）、少了账户 ID 的都不认。
    func testOtherAddressesAreNotREST() throws {
        for text in [
            "https://gateway.ai.cloudflare.com/v1/0123abcd/main/anthropic",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/run",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/chat/completions",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/responses",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd/ai/v1/messages/v1/messages",
            "https://api.cloudflare.com/client/v4/accounts/ai/v1/messages",
            "https://api.cloudflare.com/client/v4/zones/0123abcd/ai/v1/messages",
            "https://api.cloudflare.com/client/v4/accounts/0123abcd",
            "https://api.cloudflare.com/",
            "https://api.cloudflare.com.evil.example/client/v4/accounts/0123abcd/ai/v1/messages",
            "https://api.deepseek.com/anthropic",
        ] {
            XCTAssertNil(try messages(text), text)
        }
    }

    /// Anthropic 写法的 Claude 模型名改写成 REST API 要的 anthropic/…，版本号用点。
    func testClaudeModelNamesAreRewritten() {
        let cases: [(String, String)] = [
            ("claude-haiku-5-5", "anthropic/claude-haiku-5.5"),
            ("claude-sonnet-5-5", "anthropic/claude-sonnet-5.5"),
            ("claude-opus-5-5", "anthropic/claude-opus-5.5"),
            ("claude-fable-5-1", "anthropic/claude-fable-5.1"),
            ("claude-haiku-4-5", "anthropic/claude-haiku-4.5"),
            ("claude-opus-5", "anthropic/claude-opus-5"),
            ("claude-haiku-4-5-20251001", "anthropic/claude-haiku-4.5"),
            ("claude-opus-4-20250514", "anthropic/claude-opus-4"),
            ("  claude-haiku-5-5 ", "anthropic/claude-haiku-5.5"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(AICloudflareREST.modelName(input), expected, input)
        }
    }

    /// 已经是「作者/模型」的、认不出的 claude-…、不是 Claude 的：不乱改。
    func testOtherModelNamesAreLeftAlone() {
        XCTAssertEqual(AICloudflareREST.modelName("anthropic/claude-sonnet-5.5"), "anthropic/claude-sonnet-5.5")
        XCTAssertEqual(AICloudflareREST.modelName("custom/support-fast"), "custom/support-fast")
        XCTAssertEqual(AICloudflareREST.modelName("claude-3-5-haiku-20241022"), "anthropic/claude-3-5-haiku-20241022")
        XCTAssertEqual(AICloudflareREST.modelName("claude-haiku-latest"), "anthropic/claude-haiku-latest")
        XCTAssertEqual(AICloudflareREST.modelName("claude-haiku-5-5-preview"), "anthropic/claude-haiku-5-5-preview")
        XCTAssertEqual(AICloudflareREST.modelName("gpt-5"), "gpt-5")
        XCTAssertEqual(AICloudflareREST.modelName(""), "")
    }
}
