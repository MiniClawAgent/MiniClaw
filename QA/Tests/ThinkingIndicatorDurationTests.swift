import XCTest
@testable import MiniClaw

/// [S188] 思考胶囊的耗时显示：用 reasoning 的起止时间，不再显示字数。
final class ThinkingIndicatorDurationTests: XCTestCase {
    func testThinkingDurationFormatterUsesTenthsBelowTenAndWholeSecondsAbove() {
        XCTAssertEqual(ThinkingDurationFormatter.string(0.6), "0.6s")
        XCTAssertEqual(ThinkingDurationFormatter.string(1.0), "1.0s")
        XCTAssertEqual(ThinkingDurationFormatter.string(1.9), "1.9s")
        XCTAssertEqual(ThinkingDurationFormatter.string(9.9), "9.9s")
        XCTAssertEqual(ThinkingDurationFormatter.string(10.0), "10s")
        XCTAssertEqual(ThinkingDurationFormatter.string(59.9), "59s")
        XCTAssertEqual(ThinkingDurationFormatter.string(60.0), "1m0s")
        XCTAssertEqual(ThinkingDurationFormatter.string(90.0), "1m30s")
        XCTAssertNil(ThinkingDurationFormatter.text(startedAt: nil, endedAt: Date()))
        XCTAssertNil(ThinkingDurationFormatter.text(startedAt: Date(), endedAt: nil))
    }

    func testRowProjectionCarriesReasoningTimesIntoThinkingBadge() {
        let start = Date(timeIntervalSince1970: 1_000)
        let end = start.addingTimeInterval(90)
        let reason = RowSource.Reasoning(id: UUID(), text: String(repeating: "思", count: 1234),
                                         position: 0, order: 1, index: 1,
                                         startedAt: start, endedAt: end)
        let source = RowSource(id: UUID(), role: .assistant, content: "", reasoning: [reason],
                               tools: [], status: nil, headerName: "Assistant", attachments: [])
        let rows = RowProjection.rows(from: [source])
        guard let indicatorRow = rows.first(where: { row in
            if case .indicators = row.kind { return true }
            return false
        }), case .indicators(let indicators) = indicatorRow.kind,
           let thinking = indicators.first(where: { item in
               if case .thinking = item { return true }
               return false
           }) else {
            XCTFail("missing thinking indicator")
            return
        }
        let badge = IndicatorPresentation.badge(for: thinking)
        if case .capsule(let durationText) = badge.layout {
            XCTAssertEqual(durationText, "1m30s")
        } else {
            XCTFail("thinking badge should use a capsule")
        }
    }
}
