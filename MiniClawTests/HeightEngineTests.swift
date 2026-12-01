//
//  HeightEngineTests.swift
//  [D1 · C1] HeightEngine 纯函数单测（离线，不接 layout）
//

import XCTest
import UIKit
@testable import MiniClaw

final class HeightEngineTests: XCTestCase {

    private let font = UIFont.systemFont(ofSize: 16)
    private func params(chrome: CGFloat = 4) -> HeightLayoutParams {
        var p = HeightLayoutParams()
        p.chrome = chrome
        return p
    }

    /// 1 短文本
    func testShortText() {
        let h = HeightEngine.height(for: "你好", font: font, width: 360, params: params())
        XCTAssertGreaterThan(h, 16)
        XCTAssertLessThan(h, 60, "单行短文本不该超过 60pt")
    }

    /// 2 长文本
    func testLongText() {
        let long = String(repeating: "这是一段用来测量折行的长文本。", count: 40)
        let short = HeightEngine.height(for: "短", font: font, width: 360, params: params())
        let h = HeightEngine.height(for: long, font: font, width: 360, params: params())
        XCTAssertGreaterThan(h, short * 5)
    }

    /// 3 代码块
    func testCodeBlock() {
        let code = """
        func measure(_ text: String, width: CGFloat) -> CGFloat {
            let storage = NSTextStorage(string: text)
            return storage.length > 0 ? 1 : 0
        }
        """
        let h = HeightEngine.height(for: code, font: .monospacedSystemFont(ofSize: 14, weight: .regular),
                                    width: 340, params: params(chrome: 12))
        XCTAssertGreaterThan(h, 40)
    }

    /// 4 表格
    func testTable() {
        let table = """
        | 列 A | 列 B |
        |---|---|
        | 1 | 2 |
        | 3 | 4 |
        """
        let h = HeightEngine.height(for: table, font: .monospacedSystemFont(ofSize: 14, weight: .regular),
                                    width: 340, params: params())
        XCTAssertGreaterThan(h, 50)
    }

    /// 5 空块：只剩 inset + chrome
    func testEmptyContent() {
        var p = params(chrome: 8)
        p.insetTop = 2; p.insetBottom = 3
        let h = HeightEngine.height(for: NSAttributedString(string: ""), width: 340, params: p)
        XCTAssertEqual(h, 13, accuracy: 0.01, "空块 = insetTop + insetBottom + chrome")
    }

    /// 6 超长单行
    func testVeryLongSingleLine() {
        let text = String(repeating: "a", count: 400)
        let wide = HeightEngine.height(for: text, font: font, width: 4000, params: params())
        let narrow = HeightEngine.height(for: text, font: font, width: 120, params: params())
        XCTAssertLessThan(wide, narrow / 3, "宽容器应显著矮于窄容器")
    }

    /// 7 宽度单调性
    func testWidthMonotonicity() {
        let text = "宽度变化时，折行数增加，高度必须单调不降。"
        let hs = [360.0, 300.0, 240.0, 180.0].map {
            HeightEngine.height(for: text, font: font, width: $0, params: params())
        }
        for i in 1..<hs.count { XCTAssertGreaterThanOrEqual(hs[i], hs[i-1]) }
    }

    /// 8 chrome 线性加成
    func testChromeAddsLinearly() {
        let text = "固定内容"
        let a = HeightEngine.height(for: text, font: font, width: 360, params: params(chrome: 0))
        let b = HeightEngine.height(for: text, font: font, width: 360, params: params(chrome: 10))
        XCTAssertEqual(b - a, 10, accuracy: 0.01)
    }

    /// 9 占位不变量：placeholder ≤ engine（INV-D1），扫 len 1..1200 步进 + 多宽度
    func testPlaceholderNeverExceedsEngine() {
        for len in [1, 5, 10, 20, 50, 100, 200, 400, 800, 1200] {
          for w in [200.0, 340.0, 390.0] {
            let text = String(repeating: "字", count: len)
            let engine = HeightEngine.height(for: text, font: font, width: w, params: params())
            let ph = HeightEngine.placeholder(minConstant: 36, textLength: len, width: w)
            XCTAssertLessThanOrEqual(ph, engine + 0.01, "占位 \(ph) 不得超过引擎 \(engine)（len=\(len) w=\(w)）")
          }
        }
    }

    /// 10 确定性
    func testDeterminism() {
        let text = String(repeating: "确定性测试。", count: 20)
        let a = HeightEngine.height(for: text, font: font, width: 300, params: params())
        let b = HeightEngine.height(for: text, font: font, width: 300, params: params())
        XCTAssertEqual(a, b, accuracy: 0.0001)
    }
}
