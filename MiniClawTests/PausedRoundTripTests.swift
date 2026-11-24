//
//  PausedRoundTripTests.swift
//  MiniClawTests
//
//  [R7b · 2026-11-24] 暂停态的**投影往返**：内存 → 落盘 → 读回。
//
//  这是 R7 的核心断点：写投影把 paused 抹成 completed，读投影又只有两态。
//  这里把"往返不丢"钉成断言，防止以后再被某个 `if` 顺手压平。
//

import XCTest
@testable import MiniClaw

final class PausedRoundTripTests: XCTestCase {

    private func domainMessage(_ outcome: Outcome?) -> Message {
        var m = Message(id: UUID(), seq: 1, role: .assistant, blocks: [], outcome: outcome)
        m.createdAt = Date(timeIntervalSince1970: 0)
        return m
    }

    /// ① 暂停 → 落盘：写投影必须给出 `.paused`（且优先于 stopped/interrupted）。
    @MainActor
    func testPausedWritesAsPaused() {
        let m = ChatMessage(role: .assistant, content: "半截回复")
        m.setPhase(.paused)
        XCTAssertEqual(SessionToDomain.outcome(from: m), .paused)
    }

    /// ② 暂停且同时带"已停止"标记时，仍以暂停为准（用户还能继续）。
    @MainActor
    func testPausedWinsOverStoppedFlag() {
        let m = ChatMessage(role: .assistant, content: "半截回复")
        m.setPhase(.paused)
        m.wasStopped = true
        XCTAssertEqual(SessionToDomain.outcome(from: m), .paused, "暂停优先：被 stopped 覆盖就等于终止")
    }

    /// ③ 读回：`.paused` 必须还原成 `Phase.paused`（「继续」入口靠它）。
    @MainActor
    func testPausedReadsBackAsPaused() {
        let back = DomainProjection.message(from: domainMessage(.paused))
        XCTAssertTrue(back.isPaused, "读回必须还是暂停态")
        XCTAssertFalse(back.isStreaming)
    }

    /// ④ 继续 → 完成：phase 变回 finished 后 outcome 必须是 completed，不能残留 paused。
    @MainActor
    func testResumedMessageBecomesCompleted() {
        let m = ChatMessage(role: .assistant, content: "写完了")
        m.setPhase(.finished)
        XCTAssertEqual(SessionToDomain.outcome(from: m), .completed)
        XCTAssertFalse(m.isPaused)
    }

    /// ⑤ 四条老路径不受影响。
    @MainActor
    func testLegacyOutcomesUnchanged() {
        let stopped = ChatMessage(role: .assistant, content: "x"); stopped.setPhase(.finished); stopped.wasStopped = true
        XCTAssertEqual(SessionToDomain.outcome(from: stopped), .stopped)

        let interrupted = ChatMessage(role: .assistant, content: "x"); interrupted.setPhase(.finished); interrupted.wasInterrupted = true
        XCTAssertEqual(SessionToDomain.outcome(from: interrupted), .interrupted)

        let streaming = ChatMessage(role: .assistant, content: "x"); streaming.setPhase(.streaming)
        XCTAssertNil(SessionToDomain.outcome(from: streaming))

        for value in [Outcome.completed, .stopped, .interrupted, .error, .paused] {
            let back = DomainProjection.message(from: domainMessage(value))
            XCTAssertEqual(back.isPaused, value == .paused, "只有 paused 才投影成暂停态：\(value)")
            XCTAssertEqual(back.isStreaming, false)
        }
    }
}
