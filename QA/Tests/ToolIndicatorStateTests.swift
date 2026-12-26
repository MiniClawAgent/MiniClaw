import XCTest
@testable import MiniClaw

/// S220：溢出只显示 +N；工具失败一落定就不再是 running。
final class ToolIndicatorStateTests: XCTestCase {
    func testOverflowBadgeIsCountOnly() {
        let details = (0..<5).map { index in
            ToolDetail(id: UUID(), callID: "call-\(index)", name: "shell", success: true,
                       arguments: "{}", resultText: "", duration: 0.1,
                       wasInterrupted: false, startedAt: Date(), isRunning: false)
        }
        let badge = IndicatorPresentation.overflow(details)
        XCTAssertEqual(badge.label, "+5")
        XCTAssertEqual(badge.layout, .overflow(count: 5))
        XCTAssertFalse(badge.showsSymbol)
    }

    func testFinishedFailedToolIsNoLongerRunning() {
        let exec = ToolExecution(name: "shell", callID: "call-which", eventID: UUID())
        let before = exec.toEvent(position: 0, timelineOrder: 1)
        XCTAssertTrue(before.isRunning)
        XCTAssertFalse(before.success)

        exec.finish(ToolResult(success: false, text: "which: not found"), duration: 0.12)
        let after = exec.toEvent(position: 0, timelineOrder: 1)
        XCTAssertFalse(after.isRunning)
        XCTAssertFalse(after.success)
    }
}
