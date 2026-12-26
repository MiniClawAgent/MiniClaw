import XCTest
@testable import MiniClaw

/// S215：首页顶部 hue 的随机 seed 与缓慢漂移（不跳、不越界）。
final class HomeHeaderTintTests: XCTestCase {
    func testHueStartsFromRandomSeedAndStaysInRange() {
        // 取正弦零点（整数周期处）验证 seed 原值；旧日期的好坏不该依赖整除巧合。
        let date = Date(timeIntervalSinceReferenceDate: HomeHeaderTint.driftPeriod * 1_000_000)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.10, at: date), 0.10, accuracy: 1e-9)
        for seed in [0.0, 0.5, 0.999] {
            let h = HomeHeaderTint.hue(seed: seed, at: date)
            XCTAssertGreaterThanOrEqual(h, 0)
            XCTAssertLessThan(h, 1)
        }
    }

    func testHueCyclesThroughAllHuesInThirtySeconds() {
        XCTAssertEqual(HomeHeaderTint.driftPeriod, 30)
        XCTAssertEqual(HomeHeaderTint.driftSaturation, 0.62)
        XCTAssertEqual(HomeHeaderTint.driftBrightness, 0.98)
        let start = Date(timeIntervalSinceReferenceDate: 30 * 1_000_000)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.42, at: start), 0.42, accuracy: 1e-9)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.42, at: start.addingTimeInterval(7.5)), 0.67, accuracy: 1e-9)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.42, at: start.addingTimeInterval(15)), 0.92, accuracy: 1e-9)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.42, at: start.addingTimeInterval(22.5)), 0.17, accuracy: 1e-9)
        XCTAssertEqual(HomeHeaderTint.hue(seed: 0.42, at: start.addingTimeInterval(30)), 0.42, accuracy: 1e-9)

        let hues = (0..<300).map { HomeHeaderTint.hue(seed: 0.42, at: start.addingTimeInterval(Double($0) * 0.1)) }
        XCTAssertLessThan(hues.min() ?? 1, 0.02)
        XCTAssertGreaterThan(hues.max() ?? 0, 0.98)
        XCTAssertEqual(Set(hues.map { Int($0 * 12) % 12 }).count, 12, "一个 30s 周期必须覆盖完整色相环")
    }
}
