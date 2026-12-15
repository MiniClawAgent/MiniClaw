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
        manager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs),
                           at: origin)
        drawQuoteBars(in: rect)
    }

    /// 引用竖线：只读属性串里的深度与 layout manager 的行片段，不新算高度/宽度。
    private func drawQuoteBars(in rect: CGRect) {
        let full = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.chatQuoteDepth, in: full, options: []) { value, range, _ in
            guard let depth = (value as? NSNumber)?.intValue, depth > 0 else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, lineGlyphs, _ in
                // 附件（表格/公式卡片）那一行不画竖线，与旧版「从条带挖掉」同规则。
                let chars = self.manager.characterRange(forGlyphRange: lineGlyphs,
                                                        actualGlyphRange: nil)
                var hasAttachment = false
                self.storage.enumerateAttribute(.attachment, in: chars, options: []) { value, _, stop in
                    if value != nil { hasAttachment = true; stop.pointee = true }
                }
                guard !hasAttachment else { return }
                let bar = CGRect(x: rect.origin.x + CGFloat(depth - 1) * 13 + 1,
                                 y: rect.origin.y + ChatLayoutMetrics.textVerticalInset + used.minY,
                                 width: 3, height: used.height)
                UIColor.systemOrange.withAlphaComponent(0.5).setFill()
                UIBezierPath(roundedRect: bar, cornerRadius: 2).fill()
            }
        }
    }
}
