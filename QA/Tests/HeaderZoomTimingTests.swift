import XCTest
@testable import MiniClaw

/// S223：缩放转场的时长倍率（1.0x 基准，越大越慢）。
final class HeaderZoomTimingTests: XCTestCase {
    func testBaselineDurations() {
        XCTAssertEqual(HeaderZoomTiming.defaultScale, 1.0)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 1.0), 0.48, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 1.0), 0.38, accuracy: 0.0001)
        XCTAssertTrue(HeaderZoomTiming.presets.contains(1.5))
        XCTAssertTrue(HeaderZoomTiming.presets.contains(2.0))
    }

    func testMultiplierMakesBothDirectionsSlower() {
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 1.5), 0.72, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 1.5), 0.57, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: true, scale: 2.0), 0.96, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.duration(isPresenting: false, scale: 2.0), 0.76, accuracy: 0.0001)
        XCTAssertEqual(HeaderZoomTiming.label(for: 1.5), "1.5x")
        XCTAssertEqual(HeaderZoomTiming.label(for: 2.0), "2.0x")
    }
}
