import XCTest
@testable import MiniClaw

/// S214：首页列表相对时间（<1分→1分钟内；<1小时→整分钟；其他沿用原 relative）。
final class SessionListTimeDisplayTests: XCTestCase {
    func testWithinMinuteBucket() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SessionListTimeDisplay.at(date: now, now: now), .withinMinute)
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-59), now: now), .withinMinute)
        // 时钟小幅回拨也不能出现负数/空白。
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(30), now: now), .withinMinute)
    }

    func testMinuteBucketBoundaries() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-60), now: now), .minutes(1))
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-61), now: now), .minutes(1))
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-22 * 60 - 23), now: now), .minutes(22))
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-3599), now: now), .minutes(59))
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-3600), now: now), .systemRelative)
        XCTAssertEqual(SessionListTimeDisplay.at(date: now.addingTimeInterval(-90 * 60), now: now), .systemRelative)
    }
}
