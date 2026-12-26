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

    func testHueDriftsSlowly() {
        XCTAssertEqual(HomeHeaderTint.driftPeriod, 10)
        XCTAssertEqual(HomeHeaderTint.driftSaturation, 0.62)
        XCTAssertEqual(HomeHeaderTint.driftBrightness, 0.98)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = HomeHeaderTint.hue(seed: 0.42, at: date)
        let b = HomeHeaderTint.hue(seed: 0.42, at: date.addingTimeInterval(1))
        let delta = abs(b - a)
        XCTAssertGreaterThan(delta, 0.001, "应当有缓慢的可见变化")
        // 10s 周期下最大每秒 hue 变化 ≈ 0.07*2π/10 ≈ 0.044（仍远小于一个色相周期）。
        XCTAssertLessThan(delta, 0.05, "每秒变化必须很小，不能是快闪")
        XCTAssertNotEqual(a, b)
    }
}
