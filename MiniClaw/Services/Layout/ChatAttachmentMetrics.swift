import UIKit
import MiniClawKit

/// 块级 attachment 的**唯一尺寸口径**：排版时的 attachmentBounds 与视图内容共用它。
/// 高度仍只由 TextKit 那一次排版计入 usedRect，这里只回答「占多大」，不改表、不写 offset。
enum ChatAttachmentMetrics {
    static let codeCornerRadius: CGFloat = 8
    static let codeTopWithLanguage: CGFloat = 28
    static let codeTopPlain: CGFloat = 12
    static let codeBottomPadding: CGFloat = 12
    static let codeMaxHeight: CGFloat = 400
    static let codeLineSpacing: CGFloat = 4

    static let tableCornerRadius: CGFloat = 8
    static let tableCellPaddingH: CGFloat = 16
    static let tableCellPaddingV: CGFloat = 8
    static let tableMinRowHeight: CGFloat = 36

    static let imageMaxWidth: CGFloat = 400
    static let imagePlaceholderHeight: CGFloat = 200

    nonisolated(unsafe) private static let cache = NSCache<NSString, NSValue>()

    static func size(for content: ChatBlockAttachment.Content, style: ChatTextStyle,
                     maxWidth: CGFloat) -> CGSize {
        let key = cacheKey(content, style: style, maxWidth: maxWidth) as NSString
        if let cached = cache.object(forKey: key) { return cached.cgSizeValue }
        let value: CGSize
        switch content {
        case .code(let code, let language, let depth):
            value = codeSize(code: code, language: language, quoteDepth: depth,
                             style: style, maxWidth: maxWidth)
        case .table(let rows, _):
            value = tableSize(rows: rows, style: style, maxWidth: maxWidth)
        case .image:
            value = CGSize(width: min(imageMaxWidth, maxWidth), height: imagePlaceholderHeight)
        case .math(let latex, let display):
            value = mathSize(latex: latex, display: display, style: style, maxWidth: maxWidth)
        case .rule:
            value = CGSize(width: maxWidth, height: 33) // 1pt 线 + 上下各 16pt
        }
        cache.setObject(NSValue(cgSize: value), forKey: key)
        return value
    }

    static func codeFont(_ style: ChatTextStyle) -> UIFont {
        let size = style.bodyFont.pointSize * 0.85
        if let menlo = UIFont(name: "Menlo", size: size) {
            let descriptor = menlo.fontDescriptor.addingAttributes([
                .cascadeList: [UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])]
            ])
            return UIFont(descriptor: descriptor, size: size)
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// 表格列宽：单行测量 + 单列 5× 软上限，窄表铺满、宽表横向滚动（对齐参考实现）。
    static func tableLayout(rows: [[String]], style: ChatTextStyle,
                            maxWidth: CGFloat) -> (widths: [CGFloat], heights: [CGFloat], total: CGFloat) {
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return ([], [], 0) }
        let head = UIFont.systemFont(ofSize: style.bodyFont.pointSize, weight: .semibold)
        var widths = [CGFloat](repeating: 80, count: columns)
        for row in rows {
            for (index, cell) in row.enumerated() {
                let w = (cell as NSString).size(withAttributes: [.font: head]).width
                let requested = ceil(w) + tableCellPaddingH * 2 + 12
                widths[index] = min(maxWidth * 5, max(widths[index], requested))
            }
        }
        var sum = widths.reduce(0, +)
        let total = max(maxWidth, sum)
        if total > sum {
            widths[columns - 1] += total - sum
            sum = total
        }
        var heights: [CGFloat] = []
        for (rowIndex, row) in rows.enumerated() {
            let font = rowIndex == 0 ? head : style.bodyFont
            var rowHeight = tableMinRowHeight
            for (column, cell) in row.enumerated() {
                let available = max(1, widths[column] - tableCellPaddingH * 2)
                let rect = (cell as NSString).boundingRect(
                    with: CGSize(width: available, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font], context: nil)
                rowHeight = max(rowHeight, ceil(rect.height) + tableCellPaddingV * 2)
            }
            heights.append(rowHeight)
        }
        return (widths, heights, sum)
    }

    private static func codeSize(code: String, language: String?, quoteDepth: Int,
                                 style: ChatTextStyle, maxWidth: CGFloat) -> CGSize {
        let top = language?.isEmpty == false ? codeTopWithLanguage : codeTopPlain
        let limit = codeMaxHeight - top - codeBottomPadding
        let content = min(TextKitLayout.measureCodeHeight(code, style: style), limit)
        let width = max(1, maxWidth - CGFloat(quoteDepth) * ChatLayoutMetrics.quoteIndentPerLevel)
        return CGSize(width: width, height: top + content + codeBottomPadding)
    }

    private static func tableSize(rows: [[String]], style: ChatTextStyle,
                                  maxWidth: CGFloat) -> CGSize {
        let layout = tableLayout(rows: rows, style: style, maxWidth: maxWidth)
        return CGSize(width: maxWidth, height: layout.heights.reduce(0, +))
    }

    private static func mathSize(latex: String, display: Bool, style: ChatTextStyle,
                                 maxWidth: CGFloat) -> CGSize {
        let fontSize = style.bodyFont.pointSize
        let result = SwiftMathRenderer.render(latex: latex, displayMode: display, fontSize: fontSize)
            ?? SwiftMathRenderer.renderFallback(latex: latex, displayMode: display, fontSize: fontSize)
        guard let result else {
            return CGSize(width: display ? maxWidth : 40, height: display ? 44 : 20)
        }
        let scale = min(1, maxWidth / max(1, result.size.width))
        return CGSize(width: display ? maxWidth : ceil(result.size.width * scale),
                      height: ceil(result.size.height * scale))
    }

    private static func cacheKey(_ content: ChatBlockAttachment.Content,
                                 style: ChatTextStyle, maxWidth: CGFloat) -> String {
        let base: String
        switch content {
        case .code(let code, let language, let depth):
            base = "c:\(depth):\(language ?? ""):\(code)"
        case .table(let rows, let depth):
            base = "t:\(depth):\(rows.flatMap { $0 }.joined(separator: "|"))"
        case .image(let source, let alt, let depth):
            base = "i:\(depth):\(source):\(alt)"
        case .math(let latex, let display):
            base = "m:\(display):\(latex)"
        case .rule:
            base = "r"
        }
        return "\(Int(style.bodyFont.pointSize)):\(Int(maxWidth)):\(base)"
    }
}
