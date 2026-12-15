import UIKit

/// 行文本 → NSAttributedString 的**唯一构造点**。
/// 助手正文走 cmark-gfm，用户气泡保持纯文本；测量与绘制都只消费它的产物。
enum RowTextBuilder {
    static func build(markdown: String, style: ChatTextStyle, role: RowRole,
                      width: CGFloat) -> NSAttributedString {
        if role == .user {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = style.bodyLineSpacing
            return NSAttributedString(string: markdown, attributes: [
                .font: style.bodyFont,
                .foregroundColor: style.userTextColor,
                .paragraphStyle: paragraph
            ])
        }
        return MarkdownAttributedString.make(markdown, style: style, width: width)
    }
}

/// 一次 TextKit 排版同时给出**高度**和**绘制能力**。
///
/// `HeightAuthority` 用它取高度，RowView 用它画字，二者共用一个 NSLayoutManager
/// ⇒ 不存在「量一遍、画一遍」两套口径。
final class TextKitLayout {
    let attributedString: NSAttributedString
    let height: CGFloat
    /// 这次排版实际用到的文本宽度（用户气泡按它收窄，不另做测量）。
    let usedWidth: CGFloat

    private let storage: NSTextStorage
    private let manager: ChatTextLayoutManager
    private let container: NSTextContainer

    init(markdown: String, width: CGFloat, style: ChatTextStyle, role: RowRole) {
        let attributed = RowTextBuilder.build(markdown: markdown, style: style,
                                             role: role, width: width)
        let storage = NSTextStorage(attributedString: attributed)
        let manager = ChatTextLayoutManager()
        manager.allowsNonContiguousLayout = false
        manager.cornerRadius = style.codeCornerRadius
        manager.decorationBackground = { decoration in
            switch decoration {
            case .inlineCode: return style.inlineCodeBackground
            case .codeBlock: return style.codeBackground
            }
        }
        let container = NSTextContainer(size: CGSize(width: max(1, width),
                                                    height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)

        let used = manager.usedRect(for: container)
        self.attributedString = attributed
        self.storage = storage
        self.manager = manager
        self.container = container
        self.usedWidth = ceil(used.width)
        self.height = ceil(used.height) + 2 * ChatLayoutMetrics.textVerticalInset
    }

    /// 在给定行矩形内绘制（不测量、不回报高度）。
    func draw(in rect: CGRect) {
        guard manager.numberOfGlyphs > 0 else { return }
        let origin = CGPoint(x: rect.origin.x,
                             y: rect.origin.y + ChatLayoutMetrics.textVerticalInset)
        // drawGlyphs 只画字形；背景（行内代码/代码块卡片）由 drawBackground 触发
        // NSLayoutManager.fillBackgroundRectArray，必须在字形之前调用。
        manager.drawBackground(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs),
                               at: origin)
        // 竖线在字形之前画：附件图片会盖在竖线上，与参考项目「子视图盖在 draw 之上」一致。
        drawQuoteBars(in: rect)
        manager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs),
                           at: origin)
    }

    /// 引用竖线：按属性串里的深度合并连续 span，每个 span 画 depth 根并行竖线。
    /// 高度取逐行 fragment 的 usedRect 并集（不把段落间距算进去），与参考实现同算法。
    private func drawQuoteBars(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        struct Span { var depth: Int; var minY: CGFloat; var maxY: CGFloat }
        var spans: [Span] = []
        let full = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.chatQuoteDepth, in: full, options: []) { value, range, _ in
            guard let depth = (value as? NSNumber)?.intValue, depth > 0 else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            var spanRect: CGRect = .null
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                spanRect = spanRect.isNull ? used : spanRect.union(used)
            }
            guard !spanRect.isNull, !spanRect.isEmpty else { return }
            if let last = spans.last, last.depth == depth,
               spanRect.minY <= last.maxY + 2 {
                spans[spans.count - 1].maxY = spanRect.maxY
            } else {
                spans.append(Span(depth: depth, minY: spanRect.minY, maxY: spanRect.maxY))
            }
        }
        guard !spans.isEmpty else { return }
        ctx.saveGState()
        ctx.setFillColor(ChatLayoutMetrics.quoteBarColor.cgColor)
        for span in spans where span.maxY > span.minY {
            for level in 0..<span.depth {
                let bar = CGRect(x: rect.origin.x + CGFloat(level) * ChatLayoutMetrics.quoteIndentPerLevel + 1,
                                 y: rect.origin.y + ChatLayoutMetrics.textVerticalInset + span.minY,
                                 width: ChatLayoutMetrics.quoteBarWidth,
                                 height: span.maxY - span.minY)
                ctx.addPath(UIBezierPath(roundedRect: bar, cornerRadius: 2).cgPath)
            }
        }
        ctx.fillPath()
        ctx.restoreGState()
    }
}
