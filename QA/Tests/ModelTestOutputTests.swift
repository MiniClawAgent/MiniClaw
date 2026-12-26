import XCTest
@testable import MiniClaw

/// S207：模型测试页的 SSE 首输出判定。
final class ModelTestOutputTests: XCTestCase {
    func testChatCompletionTextDeltaCounts() {
        let json = #"{"choices":[{"delta":{"content":"OK"}}]}"#
        XCTAssertTrue(ModelTestOutputDetector.hasOutput(Data(json.utf8)))
        XCTAssertTrue(ModelTestOutputDetector.hasOutput(Data(#"{"type":"response.output_text.delta","delta":"hi"}"#.utf8)))
    }

    func testReasoningOnlyDeltaCounts() {
        // DeepSeek 1214 的流可能先/只给 reasoning_content；它仍是模型生成的首个 token。
        let deepseek = #"{"choices":[{"delta":{"content":null,"reasoning_content":"thinking"}}]}"#
        XCTAssertTrue(ModelTestOutputDetector.hasOutput(Data(deepseek.utf8)))
        // Anthropic 思考块使用 thinking 字段。
        let anthropic = #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hmm"}}"#
        XCTAssertTrue(ModelTestOutputDetector.hasOutput(Data(anthropic.utf8)))
    }

    func testEmptyAndFinishEventsDoNotCount() {
        let empty = #"{"choices":[{"delta":{"role":"assistant","content":"   "},"finish_reason":null}]}"#
        let finish = #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#
        XCTAssertFalse(ModelTestOutputDetector.hasOutput(Data(empty.utf8)))
        XCTAssertFalse(ModelTestOutputDetector.hasOutput(Data(finish.utf8)))
    }
}
