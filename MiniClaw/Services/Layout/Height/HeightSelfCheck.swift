//
//  HeightSelfCheck.swift
//  MiniClaw
//
//  [R3 · 2026-12-01] 设备侧自复算：工厂造 attr → HeightEngine 量高度。
//  `actual` 允许为 nil（F 阶段才接布局缓存），此时仍要算出 built —— 否则验的东西被一起跳过。
//

#if DEBUG
import UIKit

enum HeightSelfCheck {

    /// [F10] 明细用的短标签：块短 id + 原文前 40 字（去换行），与渲染侧 `[TruncL] … md=` 对齐。
    static func debugLabel(_ item: MessageListItem, _ md: String) -> (blk: String, md: String) {
        let blk: String
        switch item {
        case .assistantBlock(_, let bid): blk = String(bid.uuidString.prefix(8))
        case .wholeMessage(let mid):      blk = "w" + String(mid.uuidString.prefix(7))
        default:                          blk = "-"
        }
        let oneLine = md.replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                        .replacingOccurrences(of: "\t", with: " ")
        return (blk, String(oneLine.prefix(40)))
    }

    @MainActor
    static func run(items: [MessageListItem],
                    width: CGFloat,
                    markdown: (MessageListItem) -> String?,
                    actual: (MessageListItem) -> CGFloat?,
                    maxSamples: Int = 200) {
        guard width > 1 else {
            AppLogger.shared.warn("[SelfCheck] skip reason=width-invalid width=\(width)", category: "Height")
            return
        }
        AppLogger.shared.warn("[MS] selfcheck enter items=\(items.count) width=\(Int(width))", category: "Height")

        var measured = 0
        var withActual = 0
        var noMarkdown = 0
        var maxDelta: CGFloat = 0
        var params = HeightLayoutParams()
        params.chrome = RowStyle.chrome(for: .assistantText)

        for item in items {
            if measured >= maxSamples { break }
            guard let md = markdown(item) else { noMarkdown += 1; continue }
            let attr = AttributedStringFactory.build(markdown: md)
            guard attr.length > 0 else { noMarkdown += 1; continue }
            let built = HeightEngine.height(for: attr, width: width, params: params,
                                            debug: debugLabel(item, md))
            measured += 1
            if let real = actual(item) {
                withActual += 1
                let d = abs(built - real)
                maxDelta = max(maxDelta, d)
                AppLogger.shared.warn(String(format: "[SelfCheck] built=%.1f actual=%.1f Δ=%.1f len=%d",
                                              built, real, d, attr.length), category: "Height")
            } else if measured <= 3 {
                AppLogger.shared.warn(String(format: "[SelfCheck] built=%.1f (no actual) len=%d",
                                              built, attr.length), category: "Height")
            }
        }

        // [F1] 整表：b/w 走 工厂+引擎，h/f 用常量，其余 0
        // statusRow 基线：caption1 行高 + 上下各 4pt（HStack 无多余 padding）
        let statusRowH = ceil(UIFont.preferredFont(forTextStyle: .caption1).lineHeight) + 8
        AppLogger.shared.warn(String(format: "[StatusRow] h=%.1f", statusRowH), category: "Height")
        let tBuild = CFAbsoluteTimeGetCurrent()
        var ids: [String] = [], heights: [CGFloat] = []
        for (i, item) in items.enumerated() {
            var h: CGFloat = 0
            switch item {
            case .assistantBlock:
                if let md = markdown(item) {
                    h = HeightEngine.height(for: AttributedStringFactory.build(markdown: md),
                                            width: width, params: params,
                                            debug: debugLabel(item, md))
                } else { h = 36 }
            case .wholeMessage:
                if let md = markdown(item), !md.isEmpty {
                    h = HeightEngine.height(for: AttributedStringFactory.build(markdown: md),
                                            width: width, params: params,
                                            debug: debugLabel(item, md))
                } else { h = 48 }
            case .assistantHeader: h = 28
            case .assistantFooter: h = 23   // 终态消息的 statusRow（先用统一值，之后按是否终态分档）
            default: h = 0
            }
            ids.append("\(i)"); heights.append(h)
        }
        let table = HeightTable(ids: ids, heights: heights)
        HeightTableProbe.lastTable = table
        let buildMS = (CFAbsoluteTimeGetCurrent() - tBuild) * 1000
        AppLogger.shared.warn(String(format: "[Table] ms=%.1f rows=%d total=%d", buildMS, table.count, Int(table.total)), category: "Height")
        var fh: UInt64 = 1469598103934665603
        for v in table.heights {
            for b in String(format: "%.2f", v).utf8 { fh = (fh ^ UInt64(b)) &* 1099511628211 }
        }
        AppLogger.shared.warn("[TableHash] rows=\(table.count) total=\(Int(table.total)) h=\(String(fh, radix: 16))", category: "Height")

        AppLogger.shared.warn("[SelfCheck] done measured=\(measured) noMarkdown=\(noMarkdown) withActual=\(withActual) maxΔ=\(String(format: "%.1f", maxDelta))",
                              category: "Height")
    }
}
#endif
