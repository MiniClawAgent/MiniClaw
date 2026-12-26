import XCTest
@testable import MiniClaw

/// S209：极短解码窗口（成块下发）不得进入速度快照/会话速度。
final class OutputSpeedSamplePolicyTests: XCTestCase {
    func testBurstWindowRejected() {
        // S208 实测：52 output / 4ms = 14141.9 tok/s，是成块下发的假速度。
        XCTAssertFalse(OutputSpeedSamplePolicy.isUsable(decodeMs: 4, outputTokens: 52))
        XCTAssertFalse(OutputSpeedSamplePolicy.isUsable(decodeMs: 0, outputTokens: 52))
        XCTAssertFalse(OutputSpeedSamplePolicy.isUsable(decodeMs: 99.9, outputTokens: 52))
        XCTAssertFalse(OutputSpeedSamplePolicy.isUsable(decodeMs: 500, outputTokens: 0))
    }

    func testNormalWindowAccepted() {
        XCTAssertTrue(OutputSpeedSamplePolicy.isUsable(decodeMs: 100, outputTokens: 52))
        XCTAssertTrue(OutputSpeedSamplePolicy.isUsable(decodeMs: 178, outputTokens: 2))
        XCTAssertTrue(OutputSpeedSamplePolicy.isUsable(decodeMs: 1808, outputTokens: 543))
    }
}
