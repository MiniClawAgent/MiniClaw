import XCTest
import UIKit
@testable import MiniClaw

/// 轻量 QA 套件：行表的纯函数不变量。只需宿主编译出的代码，不启动完整界面。
final class HeightAuthorityTests: XCTestCase {
    private let width: CGFloat = 343

    private func style() -> ChatTextStyle {
        ChatTextStyle(
            bodyFont: .systemFont(ofSize: 17),
            codeFont: .monospacedSystemFont(ofSize: 14, weight: .regular),
            bodyLineSpacing: 4.25,
            userTextColor: .label,
            assistantTextColor: .label,
            linkColor: .systemBlue,
            userBubbleColor: .tertiarySystemFill,
            codeBackground: .secondarySystemBackground,
            codePlainColor: .label,
            inlineCodeBackground: .secondarySystemFill,
            inlineCodeColor: .label
        )
    }

    private func row(id: String, messageID: UUID = UUID(), role: RowRole = .assistant,
                     kind: RowKind = .assistantText, markdown: String = "") -> Row {
        Row(id: id, messageID: messageID, role: role, kind: kind, markdown: markdown)
    }

    private func table() -> RowTable {
        let rows: [Row] = [
            row(id: "u0", role: .user, kind: .userText, markdown: "一条用户消息"),
            row(id: "h0", kind: .header(name: "Assistant")),
            row(id: "a0", markdown: "这是一段用来测量高度的 Assistant 文本。\n\n第二段内容。"),
            row(id: "i0", kind: .indicators([])),
            row(id: "a1", markdown: "还有一行。"),
            row(id: "s0", kind: .status(RowStatus(state: .completed, elapsed: 1, speed: 2))),
        ]
        return HeightAuthority.buildTable(rows: rows, textWidth: width, style: style())
    }

    func testBuildTableIsDeterministicAndOffsetsFollowGaps() {
        let first = table()
        let second = table()

        XCTAssertEqual(first.rows.map(\.id), second.rows.map(\.id))
        XCTAssertEqual(first.heights, second.heights)
        XCTAssertEqual(first.offsets, second.offsets)
        XCTAssertEqual(first.total, second.total)
        XCTAssertEqual(first.layouts.count, first.rows.count)
        XCTAssertEqual(first.layouts.compactMap { $0 }.count, 3, "只有 userText/assistantText 有文本排版")

        XCTAssertEqual(first.offsets.first, 0)
        for i in 1..<first.offsets.count {
            XCTAssertEqual(first.offsets[i] - first.offsets[i - 1],
                           first.heights[i - 1] + ChatLayoutMetrics.rowSpacing,
                           accuracy: 0.0001, "offset 必须由前一行高度 + 唯一间距推出")
        }
        XCTAssertEqual(first.total, (first.offsets.last ?? 0) + (first.heights.last ?? 0),
                       accuracy: 0.0001)
        XCTAssertTrue(first.heights.allSatisfy { $0 > 0 })
    }

    func testPatchReusesUnchangedTextLayoutAndRemeasuresChangedText() {
        let old = table()
        var rows = old.rows
        // Final text row changes; intermediate a0 stays byte-identical.
        rows[4] = Row(id: "a1", messageID: rows[4].messageID, role: .assistant,
                      kind: .assistantText, markdown: "还有一行。\n追加新段落\n\n以及第二段。")

        let patched = HeightAuthority.patch(table: old, rows: rows, style: style())

        XCTAssertEqual(patched.rows.map(\.id), rows.map(\.id))
        XCTAssertEqual(patched.diagnostics.reusedFlags.count, rows.count)
        XCTAssertEqual(patched.diagnostics.reusedFlags[2], true, "未变的正文继续复用排版")
        XCTAssertEqual(patched.diagnostics.reusedFlags[4], false, "改过的正文必须重排")
        XCTAssertEqual(patched.diagnostics.reusedTextRows, 2)
        XCTAssertEqual(patched.diagnostics.measuredTextRows, 1)
        for (i, reused) in patched.diagnostics.reusedFlags.enumerated() {
            if case .userText = rows[i].kind { XCTAssertEqual(reused, true) }
            if case .assistantText = rows[i].kind, i != 4 { XCTAssertEqual(reused, true) }
            if case .status = rows[i].kind { XCTAssertFalse(reused) }
        }
        XCTAssertGreaterThan(patched.heights[4], old.heights[4])
        XCTAssertEqual(patched.total, patched.offsets.last! + patched.heights.last!, accuracy: 0.0001)
    }

    func testCompactedContextMarkerHasItsOwnHeightAndSpacing() {
        let base = table()
        let marker = row(id: "anchor:compactedContext", kind: .compactedContext)
        let withMarker = base.rows + [marker]
        let after = HeightAuthority.buildTable(rows: withMarker, textWidth: width, style: style())

        XCTAssertEqual(after.heights.last, ChatLayoutMetrics.compactedContextRowHeight)
        XCTAssertEqual(after.total - base.total,
                       ChatLayoutMetrics.rowSpacing + ChatLayoutMetrics.compactedContextRowHeight,
                       accuracy: 0.0001)

        // [S232] 预压缩指示器与已压缩指示器共用同一行高/行距。
        let pre = row(id: "anchor:preCompactingContext", kind: .preCompactingContext)
        let withPre = HeightAuthority.buildTable(rows: base.rows + [pre], textWidth: width, style: style())
        XCTAssertEqual(withPre.heights.last, ChatLayoutMetrics.compactedContextRowHeight)
        XCTAssertEqual(withPre.total - base.total,
                       ChatLayoutMetrics.rowSpacing + ChatLayoutMetrics.compactedContextRowHeight,
                       accuracy: 0.0001)
    }

    func testIndexAtYMatchesOffsets() {
        let t = table()
        XCTAssertEqual(t.index(atY: -100), 0)
        for i in t.offsets.indices {
            let mid = i + 1 < t.offsets.count
                ? (t.offsets[i] + t.offsets[i + 1]) / 2
                : t.offsets[i] + t.heights[i] / 2
            XCTAssertEqual(t.index(atY: mid), i, "y=\(mid) 应命中第 \(i) 行")
        }
        XCTAssertEqual(t.index(atY: t.total + 100), t.rows.count - 1)
    }

    func testTextContainerWidthUsesTheSingleMetricsSource() {
        let user = row(id: "u", role: .user, kind: .userText)
        let assistant = row(id: "a", kind: .assistantText)
        let expectedUser = width - (ChatLayoutMetrics.bubbleLeadingSpacer + 2 * ChatLayoutMetrics.bubblePaddingH)

        XCTAssertEqual(HeightAuthority.textContainerWidth(for: user, tableWidth: width), expectedUser)
        XCTAssertEqual(HeightAuthority.textContainerWidth(for: assistant, tableWidth: width), width)
        XCTAssertEqual(ChatLayoutMetrics.textWidth(containerWidth: width + 2 * ChatLayoutMetrics.horizontalInset), width)
    }

    func testEmptyTableIsWellFormed() {
        let empty = HeightAuthority.buildTable(rows: [], textWidth: width, style: style())
        XCTAssertTrue(empty.heights.isEmpty)
        XCTAssertTrue(empty.offsets.isEmpty)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.index(atY: 0), 0)
    }
}
