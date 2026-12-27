import UIKit

/// 不可变行表：ids / heights / offsets / spacing / total 一次算出，布局只读它。
///
/// `layouts[i]` 是文本行的**同一次排版**产物：绘制直接用，不再测量。
struct RowTable {
    let rows: [Row]
    let textWidth: CGFloat
    let spacing: CGFloat
    let heights: [CGFloat]
    /// 每行顶部的 y（已含 spacing），长度为 rows.count。
    let offsets: [CGFloat]
    let total: CGFloat
    let layouts: [TextKitLayout?]
    /// [S157] 本次组装的一次性实测信息：供渲染诊断读取，不参与高度/布局判定。
    let diagnostics: Diagnostics

    /// [S157] 一次 HeightAuthority 组装的真实统计。
    struct Diagnostics {
        /// 新构造 TextKitLayout 的文本行数（= 缓存未命中）。
        let measuredTextRows: Int
        /// 复用了旧 TextKitLayout 的文本行数（= 缓存命中）。
        let reusedTextRows: Int
        /// 仅用于诊断的建表耗时（ms）。
        let durationMs: Double
        /// 与 rows 等长：该行是否复用了上一次的排版。
        let reusedFlags: [Bool]
    }

    /// y → 行下标（二分）。y 小于首行返回 0，超过末尾返回 rows.count - 1。
    func index(atY y: CGFloat) -> Int {
        guard !offsets.isEmpty else { return 0 }
        var lo = 0
        var hi = offsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

/// **唯一高度权威**：给定行、唯一宽度、风格，纯函数产出整张表。
/// 不读视图、不读布局回调、不落盘；给定相同输入可离线复算出同一张表。
enum HeightAuthority {
    /// 文本容器宽度由唯一表宽派生（气泡内边距属于行内装饰，不是第二个宽度源）。
    static func textContainerWidth(for row: Row, tableWidth: CGFloat) -> CGFloat {
        let inner: CGFloat
        if case .userText = row.kind {
            inner = ChatLayoutMetrics.bubbleLeadingSpacer + 2 * ChatLayoutMetrics.bubblePaddingH
        } else { inner = 0 }
        return max(1, tableWidth - inner)
    }

    static func buildTable(rows: [Row], textWidth: CGFloat, style: ChatTextStyle,
                           sessionID: UUID? = nil) -> RowTable {
        return assemble(rows: rows, textWidth: textWidth, style: style, reusing: nil,
                        sessionID: sessionID)
    }

    /// 流式增量：逐行内容指纹（id + markdown）命中则复用旧排版，只重算变化的行。
    /// offsets / total 始终整表重算，保证仍是唯一一张表。
    static func patch(table old: RowTable, rows: [Row], style: ChatTextStyle,
                      sessionID: UUID? = nil) -> RowTable {
        return assemble(rows: rows, textWidth: old.textWidth, style: style, reusing: old,
                        sessionID: sessionID)
    }

    private static func assemble(rows: [Row], textWidth: CGFloat, style: ChatTextStyle,
                                reusing old: RowTable?, sessionID: UUID?) -> RowTable {
        let startedAt = CFAbsoluteTimeGetCurrent()
        var heights: [CGFloat] = []
        var layouts: [TextKitLayout?] = []
        var offsets: [CGFloat] = []
        var measuredTextRows = 0
        var reusedTextRows = 0
        var reusedFlags: [Bool] = []
        heights.reserveCapacity(rows.count)
        layouts.reserveCapacity(rows.count)
        offsets.reserveCapacity(rows.count)

        var y: CGFloat = 0
        let spacing = ChatLayoutMetrics.rowSpacing
        for (index, row) in rows.enumerated() {
            let reusable = old.flatMap { table -> (CGFloat, TextKitLayout?)? in
                guard index < table.rows.count,
                      table.rows[index].id == row.id,
                      table.rows[index].markdown == row.markdown else { return nil }
                return (table.heights[index], table.layouts[index])
            }
            // 命中则沿用同一次排版；否则只给这一行排版一次。
            let cachedLayout = reusable?.1
            let layout = cachedLayout ?? makeLayout(for: row, textWidth: textWidth, style: style,
                                                   sessionID: sessionID)
            let height = reusable?.0 ?? height(of: row, layout: layout)
            let isText = isTextKind(row.kind)
            let didReuse = isText && cachedLayout != nil
            if isText {
                if didReuse { reusedTextRows += 1 }
                else if layout != nil { measuredTextRows += 1 }
            }
            reusedFlags.append(didReuse)
            if index > 0 { y += spacing }
            heights.append(height)
            layouts.append(layout)
            offsets.append(y)
            y += height
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000
        return RowTable(rows: rows, textWidth: textWidth, spacing: spacing,
                        heights: heights, offsets: offsets, total: y, layouts: layouts,
                        diagnostics: RowTable.Diagnostics(measuredTextRows: measuredTextRows,
                                                 reusedTextRows: reusedTextRows,
                                                 durationMs: elapsedMs,
                                                 reusedFlags: reusedFlags))
    }

    private static func isTextKind(_ kind: RowKind) -> Bool {
        switch kind {
        case .userText, .assistantText: return true
        case .attachments, .audioMessage, .header, .remoteHeader, .indicators, .status,
             .compactedContext, .preCompactingContext: return false
        }
    }

    private static func height(of row: Row, layout: TextKitLayout?) -> CGFloat {
        switch row.kind {
        case .userText, .assistantText:
            return (layout?.height ?? 0)
                + (row.kind == .userText ? 2 * ChatLayoutMetrics.bubblePaddingV : 0)
        case .indicators:
            return ChatLayoutMetrics.indicatorSize
        case .attachments(let paths):
            // [S216] 图片/视频附件与面板快捷选图同 78pt 方形；其它文件仍是旧芯片高。
            return UserAttachmentMediaPolicy.isVisualOnly(paths)
                ? ChatLayoutMetrics.attachmentThumbnailSize
                : ChatLayoutMetrics.queueRowHeight
        case .audioMessage(let paths):
            let count = CGFloat(max(1, paths.count))
            return count * ChatLayoutMetrics.voiceAudioRowHeight
                + CGFloat(max(0, paths.count - 1)) * ChatLayoutMetrics.queueRowSpacing
        case .header, .remoteHeader:
            return ChatLayoutMetrics.headerRowHeight
        case .status:
            return ChatLayoutMetrics.statusRowHeight
        case .compactedContext, .preCompactingContext:
            return ChatLayoutMetrics.compactedContextRowHeight
        }
    }

    private static func makeLayout(for row: Row, textWidth: CGFloat, style: ChatTextStyle,
                                   sessionID: UUID?) -> TextKitLayout? {
        switch row.kind {
        case .userText, .assistantText:
            return TextKitLayout(markdown: row.markdown,
                                 width: textContainerWidth(for: row, tableWidth: textWidth),
                                 style: style, role: row.role, sessionID: sessionID)
        case .indicators, .header, .remoteHeader, .status, .attachments, .audioMessage,
             .compactedContext, .preCompactingContext:
            return nil
        }
    }
}
