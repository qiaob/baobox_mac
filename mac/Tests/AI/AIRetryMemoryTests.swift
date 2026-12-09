import Foundation
import XCTest

/// `AIRetryMemory`：同一个账号 + 地址 + 模型记住退到哪一档，换了任何一样就从头试（docs/ai-service/DESIGN.md §4.2、§4.3）。
final class AIRetryMemoryTests: XCTestCase {

    private let base = URL(string: "https://api.example.com/anthropic")

    func testRemembersPerAccountURLAndModel() throws {
        let memory = AIRetryMemory()
        let url = try XCTUnwrap(base)
        let key = AIRetryMemory.key(accountID: "a1", baseURL: url, model: "claude-opus-5-5")
        XCTAssertNil(memory.claudeTuning(for: key))
        memory.remember(.effortOnly, for: key)
        XCTAssertEqual(memory.claudeTuning(for: key), .effortOnly)
        memory.remember(.plain, for: key)
        XCTAssertEqual(memory.claudeTuning(for: key), .plain)

        let otherModel = AIRetryMemory.key(accountID: "a1", baseURL: url, model: "claude-haiku-5-5")
        let otherAccount = AIRetryMemory.key(accountID: "a2", baseURL: url, model: "claude-opus-5-5")
        let otherURL = AIRetryMemory.key(accountID: "a1", baseURL: try XCTUnwrap(URL(string: "https://api.example.com/v2")),
                                         model: "claude-opus-5-5")
        for other in [otherModel, otherAccount, otherURL] {
            XCTAssertNotEqual(other, key)
            XCTAssertNil(memory.claudeTuning(for: other))
        }
    }

    func testOpenAIAttemptsAreSeparateFromClaude() throws {
        let memory = AIRetryMemory()
        let key = AIRetryMemory.key(accountID: "a1", baseURL: try XCTUnwrap(base), model: "m")
        memory.remember(AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: false), for: key)
        XCTAssertEqual(memory.openAIAttempt(for: key), AIOpenAIAttempt(tokenField: "max_completion_tokens", fastExtras: false))
        XCTAssertNil(memory.claudeTuning(for: key))
    }

    func testConcurrentUseIsSafe() throws {
        let memory = AIRetryMemory()
        let url = try XCTUnwrap(base)
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let key = AIRetryMemory.key(accountID: "a\(i % 7)", baseURL: url, model: "m")
            memory.remember(i % 2 == 0 ? .effortOnly : .plain, for: key)
            _ = memory.claudeTuning(for: key)
        }
        XCTAssertNotNil(memory.claudeTuning(for: AIRetryMemory.key(accountID: "a0", baseURL: url, model: "m")))
    }
}
