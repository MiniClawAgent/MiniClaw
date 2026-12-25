import XCTest
@testable import MiniClaw

/// [S198] 模型选项刷新按钮左侧的“上次刷新”快照时间与 provider 持久化。
final class ModelRefreshTimestampTests: XCTestCase {
    func testDateFormatIsYearMonthDayHourMinute() {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = .current
        comps.year = 2026; comps.month = 12; comps.day = 23; comps.hour = 18; comps.minute = 23
        let date = comps.date!
        XCTAssertEqual(ModelRefreshTimestamp.formatted(date), "2026-12-23 18:23")
        XCTAssertTrue(ModelRefreshTimestamp.text(for: date).contains("2026-12-23 18:23"))
        XCTAssertEqual(ModelRefreshTimestamp.text(for: nil),
                       String(localized: "model_options_not_refreshed_yet"))
    }

    func testLastModelRefreshAtSurvivesProviderCodable() throws {
        var provider = LLMProvider()
        let date = Date(timeIntervalSince1970: 1_782_000_000)
        provider.lastModelRefreshAt = date
        let data = try JSONEncoder().encode(provider)
        let decoded = try JSONDecoder().decode(LLMProvider.self, from: data)
        XCTAssertEqual(decoded.lastModelRefreshAt?.timeIntervalSince1970 ?? 0,
                       date.timeIntervalSince1970,
                       accuracy: 0.01)
    }
}
