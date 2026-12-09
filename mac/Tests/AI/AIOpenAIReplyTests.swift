import Foundation
import XCTest

/// `AIOpenAIReply`：OpenAI 兼容回复的几种写法（docs/ai-service/DESIGN.md §4.3）。
final class AIOpenAIReplyTests: XCTestCase {

    private func json(_ text: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? NSNull()
    }

    private func message(_ text: String) -> [String: Any] {
        json(text) as? [String: Any] ?? [:]
    }

    func testStringContent() {
        XCTAssertEqual(AIOpenAIReply.text(of: message(#"{"role":"assistant","content":"你好"}"#)), "你好")
        XCTAssertEqual(AIOpenAIReply.text(of: message(#"{"role":"assistant","content":""}"#)), "")
    }

    /// Mistral 开着推理：content 是分块数组，只要 text 块。
    func testChunkedContentKeepsOnlyTextChunks() {
        let reply = #"{"role":"assistant","content":[{"type":"thinking","thinking":[{"type":"text","text":"let me think"}]},{"type":"text","text":"Bonjour"},{"type":"text","text":" !"}]}"#
        XCTAssertEqual(AIOpenAIReply.text(of: message(reply)), "Bonjour !")
        // 推理块即使带着顶层 text 也不要（不能把思考过程当回复显示）。
        let reasoning = #"{"content":[{"type":"reasoning","text":"secret thoughts"},{"type":"text","text":"Hi"}]}"#
        XCTAssertEqual(AIOpenAIReply.text(of: message(reasoning)), "Hi")
    }

    func testMissingOrUnusableContentIsNil() {
        for reply in [#"{"role":"assistant","content":null}"#, #"{"role":"assistant"}"#, #"{"content":42}"#,
                      #"{"content":[{"type":"thinking","thinking":[]}]}"#, #"{"content":[]}"#] {
            XCTAssertNil(AIOpenAIReply.text(of: message(reply)), reply)
        }
    }

    func testModelIDsFromDataObject() {
        let list = #"{"object":"list","data":[{"id":"gpt-4o-mini"},{"id":"models/gemini-2.5-flash"},{"id":""},{"name":"no-id"}]}"#
        XCTAssertEqual(AIOpenAIReply.modelIDs(json(list)), ["gpt-4o-mini", "gemini-2.5-flash"])
    }

    /// Together 的 `/models` 直接回数组。
    func testModelIDsFromBareArray() {
        XCTAssertEqual(AIOpenAIReply.modelIDs(json(#"[{"id":"Qwen/Qwen3.5-9B","type":"chat"},{"id":"zai-org/GLM-5.3"}]"#)),
                       ["Qwen/Qwen3.5-9B", "zai-org/GLM-5.3"])
    }

    func testModelIDsUnknownShapeIsNil() {
        for text in [#"{"models":[{"id":"x"}]}"#, #"{"data":"x"}"#, #""x""#, "42"] {
            XCTAssertNil(AIOpenAIReply.modelIDs(json(text)), text)
        }
        XCTAssertEqual(AIOpenAIReply.modelIDs(json(#"{"data":[]}"#)), [])
    }
}
