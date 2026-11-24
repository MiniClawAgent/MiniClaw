//
//  StreamingHeightContractTests.swift
//  MiniClawTests
//
//  [B5 · 2026-11-24] 流式收口的**可证部分**：
//   ① 流式行的高度"只长不缩"（估高不得把正在流式的行压矮）；
//   ② `StreamPipeline` 的代际单调、`isFinal` 只出现一次。
//
//  说明：方案 §8-B5 的另一半"接 `isFinal` 到快照应用点、丢弃陈旧帧"**未接线**
//（没有可用的真实流式会话做端到端验证），记入暂定决策 D6；这里先把能证的不变量钉住。
//

import XCTest
import UIKit
@testable import MiniClaw

final class StreamingHeightContractTests: XCTestCase {

    @MainActor
    func testStreamingCellRejectsShrinkButAcceptsGrowth() {
        let layout = MessageListLayout()
        let msg = UUID(), blk = UUID()
        layout.setOrder([.assistantBlock(msg, blk)])
        layout.setContentKey("b:contract", at: 0)
        layout.streamingCellRanges = [0..<1]

        layout.applyHeight(100, source: .measured, provenance: "test.seed", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 100)

        // 估高收缩：流式期必须被拒（否则正文会被压矮 → 裁尾/跳位）
        layout.applyHeight(40, source: .estimated, provenance: "test.shrink", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 100, "流式行不许被估高收缩")

        // 实测增长：放行
        layout.applyHeight(160, source: .measured, provenance: "test.grow", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 160, "实测增长必须放行")

        // 流式结束：收缩恢复正常（新实测值可以变矮）
        layout.streamingCellRanges = []
        layout.applyHeight(70, source: .measured, provenance: "test.after", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 70, "流式结束后实测收缩应被接受")
    }

    /// 流式行**没有**被标记时，估高收缩照常走等级闸门（不被"只长不缩"误伤）。
    @MainActor
    func testNonStreamingRowIsNotBlockedByStreamingGate() {
        let layout = MessageListLayout()
        let msg = UUID(), blk = UUID()
        layout.setOrder([.assistantBlock(msg, blk)])
        layout.setContentKey("b:contract2", at: 0)
        layout.streamingCellRanges = []

        layout.applyHeight(100, source: .estimated, provenance: "test.a", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 100)
        // 同等级的估高可以改写（等级闸门只拦"低覆盖高"）
        layout.applyHeight(60, source: .estimated, provenance: "test.b", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 60)
    }

    /// 代际单调 + isFinal 只出现一次（终态后不再产出快照）。
    @MainActor
    func testStreamPipelineGenerationIsMonotonic() {
        var received: [StreamPipeline.Snapshot] = []
        let pipeline = StreamPipeline(window: 0.01) { snap in received.append(snap) }

        pipeline.request()
        pipeline.request()
        let emitted = expectation(description: "至少产出一帧")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { emitted.fulfill() }
        wait(for: [emitted], timeout: 2)

        pipeline.finish()
        let finished = expectation(description: "终态帧")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { finished.fulfill() }
        wait(for: [finished], timeout: 2)

        XCTAssertFalse(received.isEmpty, "request()/finish() 必须产出快照")
        let generations = received.map(\.generation)
        XCTAssertEqual(generations, generations.sorted(), "代际必须单调不减")
        XCTAssertEqual(Set(generations).count, generations.count, "代际不得重复")
        XCTAssertEqual(received.filter(\.isFinal).count, 1, "isFinal 只能出现一次")
        XCTAssertEqual(received.last?.isFinal, true, "最后一帧必须是终态")
    }
}