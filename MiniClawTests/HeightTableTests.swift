//
//  HeightTableTests.swift
//  [R1] HeightTable 的离线单测：前缀和、二分查找、边界。
//

import XCTest
import CoreGraphics
@testable import MiniClaw

final class HeightTableTests: XCTestCase {

    /// 1 空表：total=0，index(atY:) 返回 0，不崩
    func testEmpty() {
        let t = HeightTable.empty
        XCTAssertEqual(t.count, 0)
        XCTAssertEqual(t.total, 0)
        XCTAssertEqual(t.index(atY: 0), 0)
        XCTAssertEqual(t.index(atY: 999), 0)
        XCTAssertEqual(t.y(at: 0), 0)
    }

    /// 2 单行：offset=[0,h]、total=h；y 在 [0,h) 内都命中第 0 行
    func testSingleRow() {
        let t = HeightTable(ids: ["a"], heights: [44])
        XCTAssertEqual(t.offsets, [0, 44])
        XCTAssertEqual(t.total, 44)
        XCTAssertEqual(t.index(atY: 0), 0)
        XCTAssertEqual(t.index(atY: 43.9), 0)
        XCTAssertEqual(t.index(atY: 44), 0)   // 边界：落在最后一行底边
        XCTAssertEqual(t.index(atY: 100), 0)
    }

    /// 3 多行：offsets 是前缀和
    func testMultiRowOffsets() {
        let t = HeightTable(ids: ["a", "b", "c"], heights: [10, 20, 30])
        XCTAssertEqual(t.offsets, [0, 10, 30, 60])
        XCTAssertEqual(t.total, 60)
        XCTAssertEqual(t.height(at: 1), 20)
    }

    /// 4 index(atY:) 边界：0 / 行交界 / total / 超出
    func testIndexAtBoundaries() {
        let t = HeightTable(ids: ["a", "b", "c"], heights: [10, 20, 30])
        XCTAssertEqual(t.index(atY: 0), 0)
        XCTAssertEqual(t.index(atY: 9.9), 0)
        XCTAssertEqual(t.index(atY: 10), 1)     // 正好在第二行顶边
        XCTAssertEqual(t.index(atY: 29.9), 1)
        XCTAssertEqual(t.index(atY: 30), 2)
        XCTAssertEqual(t.index(atY: 59.9), 2)
        XCTAssertEqual(t.index(atY: 60), 2)     // total：夹到最后一行
        XCTAssertEqual(t.index(atY: 1000), 2)
    }

    /// 5 y(at:) 与 offsets 一致
    func testYMatchesOffsets() {
        let t = HeightTable(ids: ["a", "b", "c"], heights: [10, 20, 30])
        for i in 0..<t.count {
            XCTAssertEqual(t.y(at: i), t.offsets[i])
        }
        XCTAssertEqual(t.y(at: t.count), t.total)
    }

    /// 6 前缀和单调不减（高度非负）
    func testOffsetsMonotonic() {
        let t = HeightTable(ids: ["a", "b", "c", "d"], heights: [0, 5, 5, 100])
        for i in 1..<t.offsets.count {
            XCTAssertGreaterThanOrEqual(t.offsets[i], t.offsets[i-1])
        }
        XCTAssertEqual(t.total, 110)
    }
}
