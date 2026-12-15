import UIKit
import MiniClawKit

/// 块级 attachment 的**唯一尺寸口径**：排版时的 attachmentBounds 与视图内容共用它。
/// 高度仍只由 TextKit 那一次排版计入 usedRect，这里只回答「占多大」，不改表、不写 offset。
enum ChatAttachmentMetrics {
    static let codeCornerRadius: CGFloat = 8
    /// 顶部「语言 + 复制按钮」那一行沿用参考项目的 28pt，两者中线对齐行中线；
    /// 复制按钮仍是 44pt 命中区，下面只留 0.5pt 细分隔线。
    static let codeCopyButtonSize: CGFloat = 44
    static let codeHeaderHeight: CGFloat = 28
    static let codeHeaderDividerHeight: CGFloat = 0.5
    static let codeBottomPadding: CGFloat = 12
    /// 代码正文离上（分隔线）/下边框的距离同源：上下都 12pt，上下居中。
    static let codeContentTopPadding: CGFloat = codeBottomPadding
    static let codeTopWithLanguage: CGFloat =
        codeHeaderHeight + codeHeaderDividerHeight + codeContentTopPadding
    static let codeMaxHeight: CGFloat = 400
    static let codeLineSpacing: CGFloat = 4

    static let tableCornerRadius: CGFloat = 8
    static let tableCellPaddingH: CGFloat = 16
    static let tableCellPaddingV: CGFloat = 8
    static let tableMinRowHeight: CGFloat = 36

    static let imageMaxWidth: CGFloat = 400
    /// 会话内图片/视频的统一展示框：原始尺寸超过这个框就等比缩进来，不放大。
    static let mediaMaxHeight: CGFloat = 400
    /// 图片/视频缩略图的圆角（文件卡片仍是 8）。
    static let mediaCornerRadius: CGFloat = 16
    static let imagePlaceholderHeight: CGFloat = 200

    nonisolated(unsafe) private static let cache = NSCache<NSString, NSValue>()

    static func size(for content: ChatBlockAttachment.Content, style: ChatTextStyle,
                     maxWidth: CGFloat, sessionID: UUID? = nil) -> CGSize {
        let key = cacheKey(content, style: style, maxWidth: maxWidth,
                           sessionID: sessionID) as NSString
        if let cached = cache.object(forKey: key) { return cached.cgSizeValue }
        let value: CGSize
        switch content {
        case .code(let code, _, let depth):
            value = codeSize(code: code, quoteDepth: depth, style: style, maxWidth: maxWidth)
        case .table(let rows, _, _):
            value = tableSize(rows: rows, style: style, maxWidth: maxWidth)
        case .image(let source, _, let depth):
            value = mediaSize(source: source, quoteDepth: depth, maxWidth: maxWidth,
                              sessionID: sessionID)
        case .math(let latex, let display):
            value = mathSize(latex: latex, display: display, style: style, maxWidth: maxWidth)
        case .rule:
            value = CGSize(width: maxWidth, height: 1)
        }
        cache.setObject(NSValue(cgSize: value), forKey: key)
        return value
    }

    /// 图片/视频用同一个容器口径：按原始像素尺寸等比缩进
    /// min(可用宽, 400) × 400 的框；小图不放大；读不到尺寸/远端源退回 200pt 占位。
    private static func mediaSize(source: String, quoteDepth: Int, maxWidth: CGFloat,
                                  sessionID: UUID?) -> CGSize {
        let kind = mediaKind(source)
        if kind == .image || kind == .video {
            if let url = ChatImageLoader.url(for: source, sessionID: sessionID), url.isFileURL,
               let pixel = kind == .image
                   ? ChatImageLoader.pixelSize(for: url)
                   : ChatImageLoader.videoPixelSize(for: url),
               pixel.width > 0, pixel.height > 0 {
                let boxWidth = min(imageMaxWidth, maxWidth)
                let scale = min(1, boxWidth / pixel.width, mediaMaxHeight / pixel.height)
                // 不能 floor：687×1000 缩到 274×400 会把宽度从 274.8 砍成 274，
                // 容器宽高比和图片差 0.4%，aspectFit 就在上下留出约 0.6pt 的透明缝，
                // 圆角看起来又被削掉一截。按比例取精确值，容器和图片同比例。
                return CGSize(width: max(1, pixel.width * scale),
                              height: max(1, pixel.height * scale))
            }
            return CGSize(width: min(imageMaxWidth, maxWidth), height: imagePlaceholderHeight)
        }
        return CGSize(width: min(imageMaxWidth, maxWidth), height: fileCardHeight)
    }

    /// 块级 attachment 的段前/段后间距，对齐参考 RenderedBlock 的 margin 口径：
    /// 代码 6/4，表格 baseFont×0.6，分隔线 16/16，图片按普通段落（0/12），
    /// 公式块沿用正文字距。段间由 TextKit 对相邻两者的 margin 取大。
    static func blockMargins(for content: ChatBlockAttachment.Content,
                             style: ChatTextStyle) -> (top: CGFloat, bottom: CGFloat) {
        switch content {
        case .code:
            return (6, 4)
        case .table:
            let margin = style.bodyFont.pointSize * 0.6
            return (margin, margin)
        case .image:
            return (0, ChatLayoutMetrics.paragraphSpacing)
        case .math(_, let display):
            return display ? (style.bodyLineSpacing, style.bodyLineSpacing) : (0, 0)
        case .rule:
            return (16, 16)
        }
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
    static func tableLayout(rows: [[NSAttributedString]], style: ChatTextStyle,
                            maxWidth: CGFloat) -> (widths: [CGFloat], heights: [CGFloat], total: CGFloat) {
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return ([], [], 0) }
        var widths = [CGFloat](repeating: 80, count: columns)
        for row in rows {
            for (index, cell) in row.enumerated() {
                let w = cell.boundingRect(with: CGSize(width: 100_000, height: 100),
                                          options: [.usesLineFragmentOrigin], context: nil).width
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
        for row in rows {
            var rowHeight = tableMinRowHeight
            for (column, cell) in row.enumerated() {
                let available = max(1, widths[column] - tableCellPaddingH * 2)
                let rect = cell.boundingRect(
                    with: CGSize(width: available, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil)
                rowHeight = max(rowHeight, ceil(rect.height) + tableCellPaddingV * 2)
            }
            heights.append(rowHeight)
        }
        return (widths, heights, sum)
    }

    private static func codeSize(code: String, quoteDepth: Int,
                                 style: ChatTextStyle, maxWidth: CGFloat) -> CGSize {
        let top = codeTopWithLanguage
        let limit = codeMaxHeight - top - codeBottomPadding
        let content = min(TextKitLayout.measureCodeHeight(code, style: style), limit)
        let width = max(1, maxWidth - CGFloat(quoteDepth) * ChatLayoutMetrics.quoteIndentPerLevel)
        return CGSize(width: width, height: top + content + codeBottomPadding)
    }

    private static func tableSize(rows: [[NSAttributedString]], style: ChatTextStyle,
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

    /// 媒体种类沿用现有 FilePreviewView 的 `MediaType.classify` 单一事实来源。
    static func mediaKind(_ source: String) -> MediaType? {
        MediaType.classify(url: source)
    }
    static let fileCardHeight: CGFloat = 40

    private static func cacheKey(_ content: ChatBlockAttachment.Content,
                                 style: ChatTextStyle, maxWidth: CGFloat,
                                 sessionID: UUID?) -> String {
        let base: String
        switch content {
        case .code(let code, let language, let depth):
            base = "c:\(depth):\(language ?? ""):\(code)"
        case .table(let rows, let alignments, let depth):
            let columns = alignments.map { String($0.rawValue) }.joined(separator: ",")
            base = "t:\(depth):\(columns):\(rows.flatMap { $0.map(\.string) }.joined(separator: "|"))"
        case .image(let source, let alt, let depth):
            base = "i:\(depth):\(sessionID?.uuidString ?? "-"):\(source):\(alt)"
        case .math(let latex, let display):
            base = "m:\(display):\(latex)"
        case .rule:
            base = "r"
        }
        return "\(Int(style.bodyFont.pointSize)):\(Int(maxWidth)):\(base)"
    }
}
