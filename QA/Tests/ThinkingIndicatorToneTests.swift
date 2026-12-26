import XCTest
@testable import MiniClaw

/// S219：思考中边框用工具指示器同款蓝色（.running），思考完成后才绿色（.success）。
final class ThinkingIndicatorToneTests: XCTestCase {
    func testThinkingToneDependsOnRunningFlag() {
        let id = UUID()
        let running = Indicator.thinking(index: 1, id: id, text: "想", startedAt: nil, endedAt: nil, isRunning: true)
        let finished = Indicator.thinking(index: 1, id: id, text: "想", startedAt: nil, endedAt: nil, isRunning: false)
        XCTAssertEqual(IndicatorPresentation.badge(for: running).tone, .running)
        XCTAssertEqual(IndicatorPresentation.badge(for: finished).tone, .success)
    }

    func testRowProjectionMarksOnlyCurrentThinkingRunning() {
        func reasoning(_ order: Int) -> RowSource.Reasoning {
            RowSource.Reasoning(id: UUID(), text: "think", position: 0, order: order, index: order,
                                startedAt: Date(), endedAt: Date())
        }
        func source(content: String = "", reasoning: [RowSource.Reasoning],
                    tools: [RowSource.Tool] = [], state: RowStatus.State) -> RowSource {
            RowSource(id: UUID(), role: .assistant, content: content, reasoning: reasoning,
                      tools: tools, status: RowStatus(state: state, elapsed: nil, speed: nil),
                      headerName: "Assistant", attachments: [])
        }
        func thinkingRunning(in rows: [Row]) -> Bool? {
            for row in rows {
                guard case .indicators(let indicators) = row.kind else { continue }
                for indicator in indicators {
                    if case .thinking(_, _, _, _, _, let running) = indicator { return running }
                }
            }
            return nil
        }

        let r = reasoning(1)
        XCTAssertEqual(thinkingRunning(in: RowProjection.rows(from: [
            source(reasoning: [r], state: .responding)
        ])), true)
        XCTAssertEqual(thinkingRunning(in: RowProjection.rows(from: [
            source(content: "开始回答", reasoning: [r], state: .responding)
        ])), false)
        XCTAssertEqual(thinkingRunning(in: RowProjection.rows(from: [
            source(reasoning: [r], state: .completed)
        ])), false)

        let t = ToolDetail(id: UUID(), callID: "c", name: "browser", success: false, arguments: "{}",
                           resultText: "", duration: nil, wasInterrupted: false, startedAt: Date(),
                           isRunning: true)
        let tool = RowSource.Tool(id: t.id, name: t.name, success: false, position: 0, order: 2, detail: t)
        XCTAssertEqual(thinkingRunning(in: RowProjection.rows(from: [
            source(reasoning: [r], tools: [tool], state: .responding)
        ])), false)
    }
}
