import XCTest
@testable import MiniClaw

/// S223：缩放转场的时长倍率（1.0x 基准，越大越慢）。
final class HeaderZoomTimingTests: XCTestCase {
    func testBaselineDurations() {
        let key = HeaderZoomTiming.durationScaleKey
        let old = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) }
        }
        XCTAssertEqual(HeaderZoomTiming.defaultScale, 1.25)
        XCTAssertEqual(HeaderZoomTiming.transitionEnabledKey, "dev.headerZoomTransition")
        XCTAssertTrue(HeaderZoomTiming.defaultTransitionEnabled)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 1.0), 0.48, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 1.0), 0.38, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true), 0.60, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false), 0.475, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.presets, [0.5, 0.75, 1.0, 1.25, 1.5, 1.75])
        XCTAssertEqual(HeaderZoomTiming.label(for: 0.5), "0.5x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 0.75), "0.75x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 1.0), "1.0x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 1.25), "1.25x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 1.5), "1.5x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 1.75), "1.75x")
    }

    func testMultiplierScalesBothDirections() {
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 0.5), 0.24, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 0.5), 0.19, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 1.5), 0.72, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 1.5), 0.57, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 1.75), 0.84, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 1.75), 0.665, accuracy: 0.0001)
    }

    func testStoredUnsupportedScaleFallsBackToBaseline() {
        let key = HeaderZoomTiming.durationScaleKey
        let old = UserDefaults.standard.object(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(2.0, forKey: key) // 旧 S223 预设，新列表已无
        XCTAssertEqual(HeaderZoomTiming.currentScale, HeaderZoomTiming.defaultScale)
    }
}
