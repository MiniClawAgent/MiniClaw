import XCTest
@testable import MiniClaw

/// [S180] 纯音频用户消息 → 可点击播放的 audioMessage 行；其它附件消息保持旧 attachments 行。
final class VoiceAudioMessageRowTests: XCTestCase {
    private func user(content: String, attachments: [String]) -> RowSource {
        RowSource(id: UUID(), role: .user, content: content, reasoning: [], tools: [],
                  status: nil, headerName: "", attachments: attachments)
    }

    func testAudioOnlyUserMessageProjectsToAudioMessageRow() {
        let paths = ["attachments/abc_语音消息.wav"]
        let rows = RowProjection.rows(from: [user(content: "", attachments: paths)])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].kind, .audioMessage(paths))
    }

    func testTextWithAudioKeepsTextAndAttachmentChipRows() {
        let paths = ["attachments/abc_语音消息.wav"]
        let rows = RowProjection.rows(from: [user(content: "听一下", attachments: paths)])
        XCTAssertEqual(rows.map(\.kind), [.userText, .attachments(paths)])
    }

    func testMixedAudioAndImageIsNotAudioOnly() {
        let paths = ["attachments/abc_语音消息.wav", "attachments/def_照片.jpg"]
        let rows = RowProjection.rows(from: [user(content: "", attachments: paths)])
        XCTAssertEqual(rows.map(\.kind), [.attachments(paths)])
    }

    func testNonAudioEmptyBodyKeepsAttachmentsRow() {
        let paths = ["attachments/def_照片.jpg"]
        let rows = RowProjection.rows(from: [user(content: "", attachments: paths)])
        XCTAssertEqual(rows.map(\.kind), [.attachments(paths)])
    }
}
