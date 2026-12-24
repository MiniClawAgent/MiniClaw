import XCTest
@testable import MiniClaw

/// S166 语音听写：听写文本并入草稿的纯规则（不碰麦克风/权限）。
final class VoiceTranscriptComposerTests: XCTestCase {
    func testEmptyDraftTakesTranscriptTrimmed() {
        XCTAssertEqual(VoiceTranscriptComposer.append("  你好世界\n", to: ""), "你好世界")
        XCTAssertEqual(VoiceTranscriptComposer.append("hello", to: "   "), "hello")
    }

    func testNonEmptyDraftKeepsExistingTextAndAddsSeparator() {
        XCTAssertEqual(VoiceTranscriptComposer.append("你好", to: "今天天气"), "今天天气 你好")
        XCTAssertEqual(VoiceTranscriptComposer.append("hello", to: "draft"), "draft hello")
    }

    func testExistingTrailingWhitespaceIsReused() {
        XCTAssertEqual(VoiceTranscriptComposer.append("你好", to: "今天天气 "), "今天天气 你好")
        XCTAssertEqual(VoiceTranscriptComposer.append("hello", to: "draft\n"), "draft\nhello")
    }

    func testEmptyTranscriptDoesNotChangeDraft() {
        XCTAssertEqual(VoiceTranscriptComposer.append("  \n", to: "draft"), "draft")
        XCTAssertEqual(VoiceTranscriptComposer.append("", to: ""), "")
    }

    func testEmojiAndCJKCharactersAreKept() {
        XCTAssertEqual(VoiceTranscriptComposer.append("🦊 好可爱", to: "看"), "看 🦊 好可爱")
    }
}
