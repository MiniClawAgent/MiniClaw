import Foundation
import UIKit
import cmark_gfm
import cmark_gfm_extensions

/// cmark-gfm → NSAttributedString 的**唯一实现**。
///
/// 纯函数：只吃「markdown 原文 + 风格」，不读视图、不落缓存、不产生高度。
/// 测量与绘制都消费它的产物，所以排版只有一次口径。
enum MarkdownAttributedString {
    private typealias Node = UnsafeMutablePointer<cmark_node>

    private struct Traits {
        var font: UIFont
        var color: UIColor
        var paragraph: NSParagraphStyle
        var link: String?
        var underline = false
        var strikethrough = false
        var background: UIColor?
    }

    static func make(_ markdown: String, style: ChatTextStyle) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.bodyLineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let base = Traits(font: style.bodyFont, color: style.assistantTextColor,
                          paragraph: paragraph)

        cmark_gfm_core_extensions_ensure_registered()
        let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_STRIKETHROUGH_DOUBLE_TILDE)
        defer { cmark_parser_free(parser) }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let ext = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return NSAttributedString() }
        defer { cmark_node_free(document) }

        let out = NSMutableAttributedString()
        append(document, into: out, style: style, traits: base)
        trimTrailingNewlines(out)
        return out
    }

    // MARK: - 节点遍历

    private static func append(_ node: Node?, into out: NSMutableAttributedString,
                               style: ChatTextStyle, traits: Traits) {
        guard let node else { return }
        switch type(of: node) {
        case "text", "code", "html_inline", "html_block":
            var t = traits
            if type(of: node) == "code" {
                t.font = style.codeFont
                t.color = .systemOrange
                t.background = UIColor(white: 0.23, alpha: 1)
            }
            appendText(literal(of: node), into: out, traits: t)
        case "code_block":
            var t = traits
            t.font = style.codeFont
            t.color = UIColor(red: 0.55, green: 0.95, blue: 0.55, alpha: 1)
            t.background = UIColor(white: 0.15, alpha: 1)
            appendText(literal(of: node), into: out, traits: t)
            appendText("\n", into: out, traits: traits)
        case "softbreak":
            appendText(" ", into: out, traits: traits)
        case "linebreak":
            appendText("\n", into: out, traits: traits)
        case "emph":
            var t = traits
            t.font = withTraits(traits.font, .traitItalic)
            appendChildren(node, into: out, style: style, traits: t)
        case "strong":
            var t = traits
            t.font = withTraits(traits.font, .traitBold)
            appendChildren(node, into: out, style: style, traits: t)
        case "strikethrough":
            var t = traits
            t.strikethrough = true
            appendChildren(node, into: out, style: style, traits: t)
        case "link", "image":
            var t = traits
            let url = url(of: node)
            if type(of: node) == "link" {
                t.link = url
                t.color = style.linkColor
                t.underline = true
                appendChildren(node, into: out, style: style, traits: t)
            } else {
                appendText("📃 " + (url ?? ""), into: out, traits: t)
            }
        case "heading":
            var t = traits
            t.font = headingFont(level: Int(cmark_node_get_heading_level(node)), style: style)
            appendChildren(node, into: out, style: style, traits: t)
            appendText("\n\n", into: out, traits: traits)
        case "paragraph", "table_cell":
            appendChildren(node, into: out, style: style, traits: traits)
            if type(of: node) == "paragraph" { appendText("\n\n", into: out, traits: traits) }
        case "item":
            appendText("• ", into: out, traits: traits)
            appendChildren(node, into: out, style: style, traits: traits)
        case "list", "table_row", "table":
            appendChildren(node, into: out, style: style, traits: traits)
            if type(of: node) == "table_row" { appendText("\n", into: out, traits: traits) }
        case "block_quote":
            var t = traits
            t.color = .secondaryLabel
            appendChildren(node, into: out, style: style, traits: t)
        case "thematic_break":
            appendText("───\n\n", into: out, traits: traits)
        default:
            appendChildren(node, into: out, style: style, traits: traits)
        }
    }

    private static func appendChildren(_ node: Node, into out: NSMutableAttributedString,
                                       style: ChatTextStyle, traits: Traits) {
        var child = cmark_node_first_child(node)
        while let current = child {
            append(current, into: out, style: style, traits: traits)
            child = cmark_node_next(current)
        }
    }

    // MARK: - 属性与取值

    private static func appendText(_ text: String, into out: NSMutableAttributedString, traits: Traits) {
        guard !text.isEmpty else { return }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: traits.font,
            .foregroundColor: traits.color,
            .paragraphStyle: traits.paragraph
        ]
        if let link = traits.link { attributes[.link] = link }
        if traits.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if traits.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let background = traits.background { attributes[.backgroundColor] = background }
        out.append(NSAttributedString(string: text, attributes: attributes))
    }

    private static func headingFont(level: Int, style: ChatTextStyle) -> UIFont {
        let scales: [CGFloat] = [1.5, 1.3, 1.15, 1.0, 0.875, 0.85]
        let scale = scales[min(max(level, 1), scales.count) - 1]
        return .systemFont(ofSize: style.bodyFont.pointSize * scale,
                           weight: level <= 2 ? .bold : .semibold)
    }

    private static func withTraits(_ font: UIFont, _ symbolic: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(symbolic) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private static func type(of node: Node) -> String {
        String(cString: cmark_node_get_type_string(node))
    }

    private static func literal(of node: Node) -> String {
        cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
    }

    private static func url(of node: Node) -> String? {
        cmark_node_get_url(node).map { String(cString: $0) }
    }

    private static func trimTrailingNewlines(_ out: NSMutableAttributedString) {
        while out.string.hasSuffix("\n") {
            out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        }
    }
}
