import XCTest
@testable import MiniClaw

/// S208：易变段从整块重发改为只追加变化行。
final class VolatileSnapshotDeltaTests: XCTestCase {
    func testNoPreviousBaselineFallsBackToFullSnapshot() {
        let current = "## 当前运行环境\n- 当前本地时间：2026-12-26 09:00"
        XCTAssertEqual(VolatileSnapshotDelta.suffix(previous: nil, current: current),
                       APIContextSuffix.volatile(current))
        XCTAssertEqual(VolatileSnapshotDelta.suffix(previous: "", current: current),
                       APIContextSuffix.volatile(current))
    }

    func testIdenticalSnapshotAppendsNothing() {
        let current = "## 当前运行环境\n- 当前本地时间：2026-12-26 09:00"
        XCTAssertEqual(VolatileSnapshotDelta.suffix(previous: current, current: current), "")
    }

    func testChangedTimeSendsOnlyChangedLines() {
        let old = "## 当前运行环境\n- 当前本地时间：2026-12-26 09:00\n- 当前时区：Asia/Shanghai\n- 当前星期：星期六"
        let new = "## 当前运行环境\n- 当前本地时间：2026-12-26 10:00\n- 当前时区：Asia/Shanghai\n- 当前星期：星期六"
        let diff = VolatileSnapshotDelta.lineDiff(previous: old, current: new) ?? ""
        XCTAssertTrue(diff.contains("- - 当前本地时间：2026-12-26 09:00"))
        XCTAssertTrue(diff.contains("+ - 当前本地时间：2026-12-26 10:00"))
        // 行 diff 的增删顺序不固定（先 + 后 - 或反之都可），关键是两条都在且不重发不变行。
        XCTAssertFalse(diff.contains("当前时区"))
        XCTAssertFalse(diff.contains("当前星期"))
        XCTAssertLessThan(diff.count, old.count)
        let suffix = VolatileSnapshotDelta.suffix(previous: old, current: new)
        XCTAssertTrue(suffix.contains(diff))
        XCTAssertFalse(suffix.contains("## 当前运行环境"))
    }

    func testMemoryAppendSendsOnlyAddedLine() {
        let old = "# 每日记忆\n- 会话 A\n- 会话 B\n## 长期记忆\n- 待跟进：兑奖"
        let new = old + "\n- 会话 C（新增）"
        let diff = VolatileSnapshotDelta.lineDiff(previous: old, current: new) ?? ""
        XCTAssertEqual(diff, "+ - 会话 C（新增）")
        let suffix = VolatileSnapshotDelta.suffix(previous: old, current: new)
        XCTAssertTrue(suffix.contains("+ - 会话 C（新增）"))
        XCTAssertFalse(suffix.contains("会话 A"))
        XCTAssertFalse(suffix.contains("待跟进：兑奖"))
    }

    func testVolatileSnapshotRoundTripsThroughDomainMetrics() throws {
        let original = Message(id: UUID(), seq: 9, role: .user, blocks: [], outcome: .completed)
        var message = original
        message.apiVolatileSnapshot = "## 当前运行环境\n- 当前本地时间：2026-12-26 09:00"
        let json = SQLiteStore.domainMetricsJSON(message)
        var restored = original
        SQLiteStore.applyDomainMetrics(json, to: &restored)
        XCTAssertEqual(restored.apiVolatileSnapshot, message.apiVolatileSnapshot)
    }
}
