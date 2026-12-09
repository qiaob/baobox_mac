import Foundation
import XCTest

/// `AIOpenAIAttempt.next`：OpenAI 兼容请求回 400 之后改什么再发（docs/ai-service/DESIGN.md §4.3）。
final class AIOpenAIRetryTests: XCTestCase {

    private let maxTokens = "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."
    private let unknownField = "Unrecognized request argument supplied: thinking"

    func testFirstAttempt() {
        XCTAssertEqual(AIOpenAIAttempt.first(hasFastExtras: true), AIOpenAIAttempt(tokenField: "max_tokens", fastExtras: true))
        XCTAssertEqual(AIOpenAIAttempt.first(hasFastExtras: false), AIOpenAIAttempt(tokenField: "max_tokens", fastExtras: false))
    }

    /// 没有「要快」参数的服务（OpenAI 等）：和以前一样，只有提到 max_tokens 才换字段重发一次。
    func testWithoutExtrasOnlyTheTokenFieldRetry() {
        let first = AIOpenAIAttempt.first(hasFastExtras: false)
        XCTAssertEqual(first.next(afterBadRequest: maxTokens), AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: false))
        XCTAssertNil(first.next(afterBadRequest: unknownField))
        XCTAssertNil(first.next(afterBadRequest: ""))
        XCTAssertNil(AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: false).next(afterBadRequest: maxTokens))
    }

    /// 带「要快」参数的：对方不认（报错没提 max_tokens）就去掉再发；换字段时照带。
    func testExtrasDroppedOnOtherBadRequests() {
        let first = AIOpenAIAttempt.first(hasFastExtras: true)
        XCTAssertEqual(first.next(afterBadRequest: unknownField), AIOpenAIAttempt(tokenField: "max_tokens", fastExtras: false))
        XCTAssertEqual(first.next(afterBadRequest: ""), AIOpenAIAttempt(tokenField: "max_tokens", fastExtras: false))
        XCTAssertEqual(first.next(afterBadRequest: maxTokens), AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: true))
    }

    /// 每样只改一次：最多发三次，不会来回打转。
    func testRetriesTerminate() {
        for messages in [[maxTokens, unknownField, maxTokens, unknownField], [unknownField, maxTokens, maxTokens], ["", "", "", ""]] {
            var attempt: AIOpenAIAttempt? = .first(hasFastExtras: true)
            var sends = 0
            for message in messages {
                guard let current = attempt else { break }
                sends += 1
                attempt = current.next(afterBadRequest: message)
            }
            if attempt != nil { sends += 1 }
            XCTAssertLessThanOrEqual(sends, 3, "\(messages)")
        }
    }
}
