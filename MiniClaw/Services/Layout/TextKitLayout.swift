import UIKit

/// 行文本 → NSAttributedString 的**唯一构造点**。
/// 助手正文走 cmark-gfm，用户气泡保持纯文本；测量与绘制都只消费它的产物。
enum RowTextBuilder {
    static func build(markdown: String, style: ChatTextStyle, role: RowRole,
                      width: CGFloat, sessionID: UUID? = nil) -> NSAttributedString {
        if role == .user {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = style.bodyLineSpacing
            return NSAttributedString(string: markdown, attributes: [
                .font: style.bodyFont,
                .foregroundColor: style.userTextColor,
                .paragraphStyle: paragraph
            ])
        }
        return MarkdownAttributedString.make(markdown, style: style, width: width,
                                             sessionID: sessionID)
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
    /// [S137] 建排版时的 NSTextContainer 宽；选中宿主复制同一排版时附件占位也读这份。
    let containerWidth: CGFloat

    private let storage: NSTextStorage
    private let manager: ChatTextLayoutManager
    private let container: NSTextContainer

    /// 代码块内部内容高度的**唯一测量**：与视图的 UITextView 同字体/行距/不换行规则。
    /// usedRect(for:) 全库只在本文件出现（单权威门禁）。
    static func measureCodeHeight(_ code: String, style: ChatTextStyle) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = ChatAttachmentMetrics.codeLineSpacing
        p.lineBreakMode = .byClipping
        let storage = NSTextStorage(string: code, attributes: [
            .font: ChatAttachmentMetrics.codeFont(style), .paragraphStyle: p
        ])
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: CGSize(width: 100_000,
                                                    height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = NSLineBreakMode.byClipping
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    init(markdown: String, width: CGFloat, style: ChatTextStyle, role: RowRole,
         sessionID: UUID? = nil) {
        let attributed = RowTextBuilder.build(markdown: markdown, style: style,
                                             role: role, width: width, sessionID: sessionID)
        let storage = NSTextStorage(attributedString: attributed)
        let manager = ChatTextLayoutManager()
        manager.allowsNonContiguousLayout = false
        manager.inlineCodeBackground = style.inlineCodeBackground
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
        self.containerWidth = width
        self.usedWidth = ceil(used.width)
        self.height = ceil(used.height) + 2 * ChatLayoutMetrics.textVerticalInset
    }

    /// [S126] 命中文字所在行的顶部 y（相对本 layout 顶，已含绘制时加的 textVerticalInset）。
    /// 只读同一份 NSLayoutManager 的 lineFragmentRect，不参与高度/绘制（不改排版）。
    /// 用于搜索定位到**正文行内命中词的那一行**，而不是大段正文的行首（题 2026-12-19）。
    func topOffsetOfFirstMatch(_ needle: String) -> CGFloat? {
        let query = needle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let ns = attributedString.string as NSString
        let range = ns.range(of: query, options: .caseInsensitive)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        let glyphIndex = manager.glyphIndexForCharacter(at: range.location)
        guard glyphIndex < manager.numberOfGlyphs else { return nil }
        let line = manager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        return ChatLayoutMetrics.textVerticalInset + line.minY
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

    /// 块级 attachment 在行矩形里的位置：用 NSLayoutManager 的 boundingRect，
    /// 与 drawGlyphs 同一个原点偏移，视图与文字不会错位。
    func attachmentFrames(in rect: CGRect) -> [(frame: CGRect, attachment: ChatBlockAttachment)] {
        var result: [(CGRect, ChatBlockAttachment)] = []
        let full = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.attachment, in: full, options: []) { value, range, _ in
            guard let attachment = value as? ChatBlockAttachment else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let used = manager.boundingRect(forGlyphRange: glyphs, in: container)
            let inset = CGFloat(attachment.quoteDepth) * ChatLayoutMetrics.quoteIndentPerLevel
            let frame = CGRect(x: rect.minX + inset + used.minX,
                               y: rect.minY + ChatLayoutMetrics.textVerticalInset + used.minY,
                               width: max(0, used.width - inset),
                               height: used.height)
            result.append((frame, attachment))
        }
        return result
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
