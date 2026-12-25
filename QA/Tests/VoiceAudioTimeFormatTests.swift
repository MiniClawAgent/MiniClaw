import XCTest
@testable import MiniClaw

/// [S199] 未播放的输入框语音条 / 会话音频卡也必须直接显示 0:00 / 总时长。
final class VoiceAudioTimeFormatTests: XCTestCase {
    func testUnplayedAudioShowsZeroStartAndTotal() {
        XCTAssertEqual(VoiceAudioTimeFormat.progress(current: 0, total: 5), "0:00 / 0:05")
        XCTAssertEqual(VoiceAudioTimeFormat.progress(current: 1, total: 5), "0:01 / 0:05")
        XCTAssertEqual(VoiceAudioTimeFormat.progress(current: 65, total: 125), "1:05 / 2:05")
    }

    func testProgressClampsNegativeAndPastEnd() {
        XCTAssertEqual(VoiceAudioTimeFormat.progress(current: -1, total: 5), "0:00 / 0:05")
        XCTAssertEqual(VoiceAudioTimeFormat.progress(current: 99, total: 5), "0:05 / 0:05")
    }
}
