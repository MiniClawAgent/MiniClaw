//
//  OutcomeDecodingTests.swift
//  MiniClawTests
//
//  [R7a · 2026-11-24] `Outcome` 解码兜底：未知原始值降级成 `.completed`，不再整条抛错。
//
//  为什么这条比它看起来重要：给 `Outcome` 加新值（如 `paused`）是**落盘格式变更**。
//  没有兜底时，**旧包读新库**会 throw ⇒ 整条会话打不开；有兜底才是"少一个状态"而非"数据打不开"。
//

import XCTest
@testable import MiniClaw

final class OutcomeDecodingTests: XCTestCase {

    func testUnknownRawValueDegradesToCompleted() throws {
        let before = Outcome.unknownRawCount
        let data = Data("\"level99\"".utf8)
        let decoded = try JSONDecoder().decode(Outcome.self, from: data)
        XCTAssertEqual(decoded, .completed, "未知 outcome 必须降级成 completed")
        XCTAssertEqual(Outcome.unknownRawCount, before + 1, "降级次数必须可观测（日志同源）")
        XCTAssertEqual(Outcome.lastUnknownRaw, "level99", "原始值要留痕，便于定位是哪个版本写的")
    }

    func testAllKnownOutcomesRoundTrip() throws {
        for value in Outcome.allCases {
            let data = try JSONEncoder().encode(value)
            let decoded = try JSONDecoder().decode(Outcome.self, from: data)
            XCTAssertEqual(decoded, value, "已知值必须原样往返：\(value)")
        }
    }

    /// 兜底必须在**容器**里也成立（不只是在裸枚举上）：解码整包不抛错。
    private struct Wrapper: Codable { let outcome: Outcome }

    func testUnknownOutcomeInsideContainerDoesNotThrow() throws {
        let data = Data(#"{"outcome":"level99"}"#.utf8)
        let decoded = try JSONDecoder().decode(Wrapper.self, from: data)
        XCTAssertEqual(decoded.outcome, .completed, "容器里的未知 outcome 同样降级，不整包失败")
    }
}
