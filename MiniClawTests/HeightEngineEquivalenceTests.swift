//
//  HeightEngineEquivalenceTests.swift
//  MiniClawTests
//
//  [B1-4b · 2026-11-24] "量画不同源"取证：同一份富文本，
//  用**屏上测量引擎（TextKit）** 与 **CoreText** 各量一次，比较高度差。
//
//  为什么需要：方案 R1 说两条测量路径差 12.3pt，但一直是"注释转引"。
//  这里把它变成可复跑的断言，不再靠日志考古。
//

import XCTest
import CoreText
import UIKit
@testable import MiniClaw

final class HeightEngineEquivalenceTests: XCTestCase {

    /// 用与屏上同源的 TextKit 配置测量（与 `measureAttributedStringHeight` 同参）
    private func measureTextKit(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: attr)
        let lm = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: container)
        return lm.usedRect(for: container).height
    }

    /// 用 CoreText 测量（对应 `precalc.ct` 那条路径）
    private func measureCoreText(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var total: CGFloat = 0
        for line in lines {
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            total += bounds.height
        }
        return total
    }

    @MainActor private func makeAttributed(_ text: String, fontSize: CGFloat = 16.5) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let scaled = FontSettings.shared.scaledMessage(fontSize)
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: scaled),
            .paragraphStyle: paragraph,
        ])
    }

    /// 同一段长文本，两条引擎的高度差。
    @MainActor func testTextKitAndCoreTextAgreeOnSameText() {
        let text = String(repeating: "高度必须只有一个事实来源，否则改一处另一处照旧在跑。\n", count: 20)
        let attr = makeAttributed(text)
        let width: CGFloat = 343

        let tk = measureTextKit(attr, width: width)
        let ct = measureCoreText(attr, width: width)
        let delta = ct - tk

        print("[B1-4b] TextKit=\(tk) CoreText=\(ct) delta=\(delta)")
        // 已知缺陷（B1-4 要收敛）：两条引擎对同一文本量出的高度不一致。
        // 说明：本测试的 CoreText 写法是**自建对照**，可能与 app 内 `precalc.ct` 的具体实现有出入，
        // 因此这里只作为"方向性证据"（差距确实存在且不小），最终以 B1-4 把测量收成一条路径后的
        // 像素/断言结果为准。用 XCTExpectFailure 记录，避免套件长期红。
        XCTExpectFailure("量画不同源：两条引擎高度不一致，B1-4 收敛为单一测量路径后应变为 0")
        XCTAssertEqual(delta, 0, accuracy: 1.0,
                       "量画不同源：TextKit 与 CoreText 对同一文本高度不一致（delta=\(delta)）")
    }

    /// [B1-4c] 用 **app 内真实的** CT 快路径（`MarkdownView.ctFramesetterHeight`）与 TextKit 比。
    @MainActor func testAppCoreTextPathVsTextKit() {
        let text = String(repeating: "高度必须只有一个事实来源，否则改一处另一处照旧在跑。\n", count: 20)
        let attr = makeAttributed(text)
        let width: CGFloat = 343

        let tk = measureTextKit(attr, width: width)
        let appCT = MarkdownView.ctFramesetterHeight(for: attr, width: width)
        let delta = appCT - tk
        print("[B1-4c] TextKit=\(tk) appCT=\(appCT) delta=\(delta)")
        XCTExpectFailure("量画不同源（app 内 CT 快路径）：与 TextKit 实测不一致，B1-4 收敛后应为 0")
        XCTAssertEqual(delta, 0, accuracy: 1.0,
                       "app 内 CT 快路径与 TextKit 实测不一致（delta=\(delta)）")
    }
}
