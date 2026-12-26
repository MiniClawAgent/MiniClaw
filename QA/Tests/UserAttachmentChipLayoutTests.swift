import XCTest
import CoreGraphics
@testable import MiniClaw

/// S210：用户发送的附件 chip 行整组靠右，单个/多个/overflow 都以行右缘收齐。
final class UserAttachmentChipLayoutTests: XCTestCase {
    func testSingleAndMultipleChipsRightAligned() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 36)
        let one = UserAttachmentChipLayout.items(paths: ["a.pdf"], in: rect)
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0].frame.maxX, rect.maxX, accuracy: 0.001)

        let two = UserAttachmentChipLayout.items(paths: ["a.pdf", "b.png"], in: rect)
        XCTAssertEqual(two.count, 2)
        XCTAssertEqual(two.last?.frame.maxX ?? -1, rect.maxX, accuracy: 0.001)
        XCTAssertEqual(two[0].frame.minX, 54, accuracy: 0.001)
        XCTAssertGreaterThan(two[1].frame.minX, two[0].frame.maxX)
    }

    func testOverflowChipRightAligned() {
        let rect = CGRect(x: 0, y: 0, width: 500, height: 36)
        let items = UserAttachmentChipLayout.items(paths: ["a.pdf", "b.pdf", "c.pdf", "d.pdf"], in: rect)
        XCTAssertEqual(items.count, 4)
        XCTAssertNil(items.last?.path)
        XCTAssertEqual(items.last?.frame.width ?? 0, 36, accuracy: 0.001)
        XCTAssertEqual(items.last?.frame.maxX ?? -1, rect.maxX, accuracy: 0.001)
    }
}
