import Foundation
import XCTest

/// `AIClaudeTuning.next`：Claude 请求回 400 之后退到哪一档（docs/ai-service/DESIGN.md §4.2、§4.9）。
final class AIClaudeTuningTests: XCTestCase {

    private let thinking = "thinking.type: disabled is not supported for this model. Use output_config.effort to control thinking."
    private let effort = "output_config: Extra inputs are not permitted"
    private let other = "messages.0.content: field required"

    /// Anthropic 自己（直连 / 经 Cloudflare）：只认得出原因时退；thinking 优先，报错里同时提到 effort 也保留 effort。
    func testStrictRetriesOnlyOnRecognizedReasons() {
        XCTAssertEqual(AIClaudeTuning.fast.next(afterBadRequest: thinking, lenient: false), .effortOnly)
        XCTAssertEqual(AIClaudeTuning.fast.next(afterBadRequest: effort, lenient: false), .plain)
        XCTAssertEqual(AIClaudeTuning.effortOnly.next(afterBadRequest: effort, lenient: false), .plain)
        XCTAssertEqual(AIClaudeTuning.effortOnly.next(afterBadRequest: "Unknown parameter: EFFORT", lenient: false), .plain)
        XCTAssertNil(AIClaudeTuning.fast.next(afterBadRequest: other, lenient: false))
        XCTAssertNil(AIClaudeTuning.fast.next(afterBadRequest: "", lenient: false))
        XCTAssertNil(AIClaudeTuning.effortOnly.next(afterBadRequest: thinking.replacingOccurrences(of: "output_config.effort", with: "budget"), lenient: false))
    }

    /// 自定义 Claude 协议：认不出原因也退到都不带，再试一次。
    func testLenientFallsBackToPlainOnAnyBadRequest() {
        XCTAssertEqual(AIClaudeTuning.fast.next(afterBadRequest: thinking, lenient: true), .effortOnly)
        XCTAssertEqual(AIClaudeTuning.fast.next(afterBadRequest: other, lenient: true), .plain)
        XCTAssertEqual(AIClaudeTuning.fast.next(afterBadRequest: "", lenient: true), .plain)
        XCTAssertEqual(AIClaudeTuning.effortOnly.next(afterBadRequest: other, lenient: true), .plain)
    }

    /// 已经什么都不带了：不管怎样都不再重试，最多发三次（fast → effortOnly → plain）。
    func testPlainNeverRetries() {
        for message in [thinking, effort, other, ""] {
            XCTAssertNil(AIClaudeTuning.plain.next(afterBadRequest: message, lenient: false), message)
            XCTAssertNil(AIClaudeTuning.plain.next(afterBadRequest: message, lenient: true), message)
        }
    }
}
