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
            let built = HeightEngine.height(for: attr, width: width, params: params)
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
        var ids: [String] = [], heights: [CGFloat] = []
        for (i, item) in items.enumerated() {
            var h: CGFloat = 0
            switch item {
            case .assistantBlock:
                if let md = markdown(item) {
                    h = HeightEngine.height(for: AttributedStringFactory.build(markdown: md),
                                            width: width, params: params)
                } else { h = 36 }
            case .wholeMessage:
                if let md = markdown(item), !md.isEmpty {
                    h = HeightEngine.height(for: AttributedStringFactory.build(markdown: md),
                                            width: width, params: params)
                } else { h = 48 }
            case .assistantHeader: h = 28
            case .assistantFooter: h = 4
            default: h = 0
            }
            ids.append("\(i)"); heights.append(h)
        }
        let table = HeightTable(ids: ids, heights: heights)
        HeightTableProbe.lastTable = table
        AppLogger.shared.warn("[Table] rows=\(table.count) total=\(Int(table.total))", category: "Height")

        AppLogger.shared.warn("[SelfCheck] done measured=\(measured) noMarkdown=\(noMarkdown) withActual=\(withActual) maxΔ=\(String(format: "%.1f", maxDelta))",
                              category: "Height")
    }
}
#endif
