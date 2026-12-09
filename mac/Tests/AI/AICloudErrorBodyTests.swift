import Foundation
import XCTest

/// `AICloudErrorBody`：四家错误回复里的原因都能取出来（docs/ai-service/DESIGN.md §4.8）。
final class AICloudErrorBodyTests: XCTestCase {

    private func message(_ json: String) -> String {
        AICloudErrorBody.message(Data(json.utf8))
    }

    func testAnthropicAndOpenAIObjectForm() {
        XCTAssertEqual(message(#"{"type":"error","error":{"type":"not_found_error","message":"model: claude-nope-1"}}"#),
                       "model: claude-nope-1")
        XCTAssertEqual(message(#"{"error":{"message":"Unsupported parameter: 'max_tokens'","type":"invalid_request_error"}}"#),
                       "Unsupported parameter: 'max_tokens'")
    }

    func testOllamaStringForm() {
        XCTAssertEqual(message(#"{"error":"model 'qwen9' not found"}"#), "model 'qwen9' not found")
    }

    /// 2026-12-09 实测：网关名不对回 2001，地址里少了 `/anthropic` 回 2008，原因都在 `error` 数组里。
    func testCloudflareGatewayArrayForm() {
        XCTAssertEqual(message(#"{"success":false,"result":[],"messages":[],"error":[{"code":2001,"message":"Please configure AI Gateway in the Cloudflare dashboard"}],"name":"AiGatewayError","httpCode":400}"#),
                       "Please configure AI Gateway in the Cloudflare dashboard")
        XCTAssertEqual(message(#"{"error":[{"code":2008,"message":"Invalid provider"}]}"#), "Invalid provider")
        XCTAssertEqual(message(#"{"error":[{"code":1},{"code":2,"message":""},{"code":3,"message":"third"}]}"#), "third")
    }

    /// Mistral 把原因放在最外层的 message。
    func testMistralTopLevelMessage() {
        XCTAssertEqual(message(#"{"object":"error","message":"Invalid value for reasoning_effort","type":"invalid_request_error","code":"3051"}"#),
                       "Invalid value for reasoning_effort")
        // error 里有原因时用 error 的（Cloudflare 两处都有，取 error 的那条）。
        XCTAssertEqual(message(#"{"error":[{"code":2008,"message":"Invalid provider"}],"message":"Outer"}"#), "Invalid provider")
    }

    /// Cloudflare REST API（api.cloudflare.com）的 v4 外壳：原因在 errors 数组里。
    func testCloudflareV4Envelope() {
        XCTAssertEqual(message(#"{"result":null,"success":false,"errors":[{"code":10000,"message":"Authentication error"}],"messages":[]}"#),
                       "Authentication error")
        XCTAssertEqual(message(#"{"success":false,"errors":[{"code":1},{"code":2,"message":""},{"code":3,"message":"Second"}]}"#), "Second")
        XCTAssertEqual(message(#"{"success":false,"errors":[],"message":"Outer"}"#), "Outer")
    }

    func testUnparseableOrUnknownShapesGiveEmpty() {
        for json in ["", "not json", "[]", "{}", #"{"error":[]}"#, #"{"error":42}"#, #"{"error":{"message":7}}"#,
                     #"{"error":[1,"x"]}"#, #"{"message":3}"#] {
            XCTAssertEqual(message(json), "", json)
        }
    }
}
