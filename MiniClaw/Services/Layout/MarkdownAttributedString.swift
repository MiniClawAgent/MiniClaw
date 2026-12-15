import Foundation
import UIKit
import cmark_gfm
import cmark_gfm_extensions

/// cmark-gfm → NSAttributedString 的**唯一实现**。
///
/// 纯函数：只吃「markdown 原文 + 风格 + 排版宽度」，不读视图、不落缓存、不产生高度。
/// 公式先由 MarkdownMath 抽出，解析后还原成 NSTextAttachment；测量与绘制共用这份产物。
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
        var inlineCode = false
        var quoteDepth = 0
        var listDepth = 0
    }

    /// 一次构造的上下文：风格、排版宽度、抽出的公式表，沿节点遍历传递（同一引用）。
    private final class Context {
        let style: ChatTextStyle
        let width: CGFloat
        let math: MarkdownMath.Extraction
        let source: String
        let sessionID: UUID?
        init(style: ChatTextStyle, width: CGFloat, math: MarkdownMath.Extraction,
             source: String, sessionID: UUID?) {
            self.style = style
            self.width = width
            self.math = math
            self.source = source
            self.sessionID = sessionID
        }
    }

    static func make(_ markdown: String, style: ChatTextStyle, width: CGFloat,
                     sessionID: UUID? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.bodyLineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.paragraphSpacing = ChatLayoutMetrics.paragraphSpacing
        let base = Traits(font: style.bodyFont, color: style.assistantTextColor,
                          paragraph: paragraph)
        // 先抽公式占位符，再跑预处理链：ZWSP 等改写只作用于正文，不会插进 LaTeX。
        let math = MarkdownMath.extract(from: markdown)
        let context = Context(style: style, width: width, math: math,
                              source: MarkdownPrep.prepare(math.markdown),
                              sessionID: sessionID)

        cmark_gfm_core_extensions_ensure_registered()
        let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_STRIKETHROUGH_DOUBLE_TILDE)
        defer { cmark_parser_free(parser) }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let ext = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }
        cmark_parser_feed(parser, context.source, context.source.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return NSAttributedString() }
        defer { cmark_node_free(document) }

        let out = NSMutableAttributedString()
        append(document, into: out, context: context, traits: base)
        trimTrailingNewlines(out)
        return out
    }

    // MARK: - 节点遍历

    private static func append(_ node: Node?, into out: NSMutableAttributedString,
                               context: Context, traits: Traits) {
        guard let node else { return }
        switch type(of: node) {
        case "text", "code", "html_inline", "html_block":
            var t = traits
            if type(of: node) == "code" {
                t.font = context.style.codeFont
                t.color = context.style.inlineCodeColor
                t.background = context.style.inlineCodeBackground
                t.inlineCode = true
            }
            // 左右发丝空格撑开药丸（参考实现），不改变文字内容。
            let text = type(of: node) == "code"
                ? "\u{200A}\(breakableInlineCode(literal(of: node)))\u{200A}"
                : literal(of: node)
            appendText(text, into: out, context: context, traits: t)
        case "code_block":
            appendCodeBlock(node, into: out, context: context, traits: traits)
        case "softbreak":
            appendText(" ", into: out, context: context, traits: traits)
        case "linebreak":
            appendText("\n", into: out, context: context, traits: traits)
        case "emph":
            var t = traits
            t.font = withTraits(traits.font, .traitItalic)
            appendChildren(node, into: out, context: context, traits: t)
        case "strong":
            var t = traits
            t.font = withTraits(traits.font, .traitBold)
            appendChildren(node, into: out, context: context, traits: t)
        case "strikethrough":
            var t = traits
            t.strikethrough = true
            appendChildren(node, into: out, context: context, traits: t)
        case "link", "image":
            var t = traits
            let url = url(of: node)
            if type(of: node) == "link" {
                t.link = url
                t.color = context.style.linkColor
                t.underline = true
                appendChildren(node, into: out, context: context, traits: t)
            } else {
                appendBlock(.image(source: url ?? "", alt: plainText(node),
                                   quoteDepth: t.quoteDepth),
                            into: out, context: context, traits: traits)
            }
        case "heading":
            var t = traits
            t.font = headingFont(level: Int(cmark_node_get_heading_level(node)), style: context.style)
            t.paragraph = headingParagraph(style: context.style)
            appendChildren(node, into: out, context: context, traits: t)
            appendText("\n", into: out, context: context, traits: traits)
        case "paragraph", "table_cell":
            appendChildren(node, into: out, context: context, traits: traits)
            // 图片段落里的块级 attachment 自己已经写了结尾换行；
            // 再补一个会多出一个空段落，表现是图片下方空白比上方大。
            if type(of: node) == "paragraph", !out.string.hasSuffix("\n") {
                appendText("\n", into: out, context: context, traits: traits)
            }
        case "item", "tasklist":
            appendText(listPrefix(node, depth: traits.listDepth),
                       into: out, context: context, traits: traits)
            appendChildren(node, into: out, context: context, traits: traits)
        case "table":
            appendTable(node, into: out, context: context, traits: traits)
        case "list":
            var t = traits
            t.listDepth = listNesting(of: node)
            appendChildren(node, into: out, context: context, traits: t)
        case "table_row", "table_header":
            appendChildren(node, into: out, context: context, traits: traits)
            appendText("\n", into: out, context: context, traits: traits)
        case "block_quote":
            var t = traits
            t.color = .secondaryLabel
            t.quoteDepth += 1
            appendChildren(node, into: out, context: context, traits: t)
        case "thematic_break":
            appendBlock(.rule, into: out, context: context, traits: traits)
        default:
            appendChildren(node, into: out, context: context, traits: traits)
        }
    }

    private static func appendChildren(_ node: Node, into out: NSMutableAttributedString,
                                        context: Context, traits: Traits) {
        var child = cmark_node_first_child(node)
        while let current = child {
            append(current, into: out, context: context, traits: traits)
            child = cmark_node_next(current)
        }
    }

    /// 列表嵌套深度：从根数到该 list 的父链，depth0 列表返回 0。
    private static func listNesting(of node: Node) -> Int {
        var count = 0
        var current: Node? = node
        while let c = current {
            if type(of: c) == "list" { count += 1 }
            current = cmark_node_parent(c)
        }
        return max(0, count - 1)
    }

    /// 列表项前缀：无序按深度给 •/◦/▪，有序给真实编号，任务列表给勾选框。
    private static func listPrefix(_ node: Node, depth: Int) -> String {
        if type(of: node) == "tasklist" {
            return cmark_gfm_extensions_get_tasklist_item_checked(node) ? "☑ " : "☐ "
        }
        guard let parent = cmark_node_parent(node),
              cmark_node_get_list_type(parent) == CMARK_ORDERED_LIST else {
            let bullets = ["• ", "◦ ", "▪ "]
            return bullets[min(depth, bullets.count - 1)]
        }
        var index = 0
        var cursor: Node? = node
        while let previous = cursor.flatMap({ cmark_node_previous($0) }) {
            index += 1
            cursor = previous
        }
        return "\(Int(cmark_node_get_list_start(parent)) + index). "
    }

    /// 行内代码长 token 在 / _ - . 后可断行（U+200B 不可见），避免窄屏药丸包住半行空白。
    private static func breakableInlineCode(_ text: String) -> String {
        var out = ""
        for ch in text {
            out.append(ch)
            if "/_-.".contains(ch) { out.append("\u{200B}") }
        }
        return out
    }

    // MARK: - 属性与取值

    /// 表格整块交给子视图（列宽/边框/横滚/单元格由视图负责）。
    private static func appendTable(_ node: Node, into out: NSMutableAttributedString,
                                    context: Context, traits: Traits) {
        let alignments = tableAlignments(node)
        let rows = tableRows(node, alignments: alignments, context: context, traits: traits)
        guard !rows.isEmpty else {
            appendChildren(node, into: out, context: context, traits: traits)
            return
        }
        appendBlock(.table(rows: rows, alignments: alignments, quoteDepth: traits.quoteDepth),
                    into: out, context: context, traits: traits)
    }

    /// cmark-gfm 的分隔行（`:---` / `:---:` / `---:`）决定每列段落对齐；缺省列按左对齐。
    private static func tableAlignments(_ node: Node) -> [NSTextAlignment] {
        let columns = Int(cmark_gfm_extensions_get_table_columns(node))
        guard columns > 0, let bytes = cmark_gfm_extensions_get_table_alignments(node) else {
            return []
        }
        return (0..<columns).map { column in
            switch bytes[column] {
            case UInt8(ascii: "c"): return .center
            case UInt8(ascii: "r"): return .right
            default: return .left
            }
        }
    }

    /// 块级 attachment 的唯一写入点：段前/段后间距写进该段的 paragraphSpacing，
    /// 由 TextKit 统一按「上一段段后 vs 本段段前取大」结算（与参考 RenderedBlock 同口径）。
    /// 不再额外塞空段落——那会凭空多出一整行的高度。
    private static func appendBlock(_ content: ChatBlockAttachment.Content,
                                    into out: NSMutableAttributedString,
                                    context: Context, traits: Traits) {
        let attachment = ChatBlockAttachment(content: content, style: context.style,
                                            maxWidth: context.width,
                                            sessionID: context.sessionID)
        let margins = ChatAttachmentMetrics.blockMargins(for: content, style: context.style)
        let paragraph = NSMutableParagraphStyle()
        // 块级 attachment 是单行段落：lineSpacing 会钻进行高让 usedRect 多出 4.125pt
        // （400 → 404.125），视图 frame 被拉高、图片按 aspectFit 后上下多一层透明缝，
        // 圆角就只剩被切过的上半段，看着曲率不对。参考实现这里也是默认 0。
        paragraph.lineSpacing = 0
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.paragraphSpacingBefore = margins.top
        paragraph.paragraphSpacing = margins.bottom
        var attributes: [NSAttributedString.Key: Any] = [
            .attachment: attachment,
            .font: context.style.bodyFont,
            .paragraphStyle: paragraph
        ]
        if traits.quoteDepth > 0 {
            attributes[.chatQuoteDepth] = NSNumber(value: traits.quoteDepth)
        }
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        attributes.removeValue(forKey: .attachment)
        out.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    private static func tableRows(_ node: Node, alignments: [NSTextAlignment], context: Context,
                                  traits: Traits) -> [[NSAttributedString]] {
        var rows: [[NSAttributedString]] = []
        var row = cmark_node_first_child(node)
        var rowIndex = 0
        while let current = row {
            var cells: [NSAttributedString] = []
            var cell = cmark_node_first_child(current)
            var columnIndex = 0
            while let c = cell {
                var t = traits
                if rowIndex == 0 {
                    t.font = .systemFont(ofSize: context.style.bodyFont.pointSize, weight: .semibold)
                }
                // 对齐走段落属性这条唯一路径；单元格和参考一样用默认行距（不继承正文行距/段距）。
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = columnIndex < alignments.count ? alignments[columnIndex] : .left
                t.paragraph = paragraph
                let rendered = NSMutableAttributedString()
                appendInlineChildren(c, into: rendered, context: context, traits: t)
                cells.append(rendered)
                cell = cmark_node_next(c)
                columnIndex += 1
            }
            if !cells.isEmpty { rows.append(cells) }
            rowIndex += 1
            row = cmark_node_next(current)
        }
        return rows
    }

    /// 表格单元格内联渲染：粗斜/删除线/行内代码/链接/软换行，公式与图片降级为文本。
    /// 与正文共用 appendText/appendPlain，所以颜色、圆角药丸、缩进口径都同源。
    private static func appendInlineChildren(_ node: Node, into out: NSMutableAttributedString,
                                             context: Context, traits: Traits) {
        var child = cmark_node_first_child(node)
        while let c = child {
            appendInline(c, into: out, context: context, traits: traits)
            child = cmark_node_next(c)
        }
    }

    private static func appendInline(_ node: Node, into out: NSMutableAttributedString,
                                     context: Context, traits: Traits) {
        switch type(of: node) {
        case "text", "html_inline":
            appendText(literal(of: node), into: out, context: context,
                       traits: traits, cellMode: true)
        case "code":
            var t = traits
            t.font = context.style.codeFont
            t.color = context.style.inlineCodeColor
            t.background = context.style.inlineCodeBackground
            t.inlineCode = true
            appendText("\u{200A}\(breakableInlineCode(literal(of: node)))\u{200A}",
                       into: out, context: context, traits: t, cellMode: true)
        case "emph":
            var t = traits
            t.font = withTraits(traits.font, .traitItalic)
            appendInlineChildren(node, into: out, context: context, traits: t)
        case "strong":
            var t = traits
            t.font = withTraits(traits.font, .traitBold)
            appendInlineChildren(node, into: out, context: context, traits: t)
        case "strikethrough":
            var t = traits
            t.strikethrough = true
            appendInlineChildren(node, into: out, context: context, traits: t)
        case "link":
            var t = traits
            t.link = url(of: node)
            t.color = context.style.linkColor
            t.underline = true
            appendInlineChildren(node, into: out, context: context, traits: t)
        case "softbreak":
            appendText(" ", into: out, context: context, traits: traits, cellMode: true)
        case "image":
            appendText(plainText(node), into: out, context: context,
                       traits: traits, cellMode: true)
        default:
            appendInlineChildren(node, into: out, context: context, traits: traits)
        }
    }

    private static func plainText(_ node: Node) -> String {
        switch type(of: node) {
        case "text", "code": return literal(of: node)
        case "softbreak": return " "
        default:
            var result = ""
            var child = cmark_node_first_child(node)
            while let c = child {
                result += plainText(c)
                child = cmark_node_next(c)
            }
            return result
        }
    }

    /// 代码块：整块交给子视图（语言标签/滚动/复制/限高由视图负责）。
    private static func appendCodeBlock(_ node: Node, into out: NSMutableAttributedString,
                                        context: Context, traits: Traits) {
        let info = cmark_node_get_fence_info(node).map { String(cString: $0) } ?? ""
        let language = info.split(separator: " ").first.map(String.init) ?? ""
        let code = literal(of: node)
        let trimmed = code.hasSuffix("\n") ? String(code.dropLast()) : code
        appendBlock(.code(code: trimmed, language: language.isEmpty ? "text" : language,
                          quoteDepth: traits.quoteDepth),
                    into: out, context: context, traits: traits)
    }
    /// 文本字面量里可能夹着公式占位符；切段后逐段写属性或插入公式 attachment。
    private static func appendText(_ text: String, into out: NSMutableAttributedString,
                                   context: Context, traits: Traits,
                                   cellMode: Bool = false) {
        guard !text.isEmpty else { return }
        var cursor = text.startIndex
        while let hit = text[cursor...].range(of: MarkdownMath.tokenPrefix) {
            appendPlain(String(text[cursor..<hit.lowerBound]), into: out,
                        context: context, traits: traits)
            var j = hit.upperBound
            while j < text.endIndex, text[j].isNumber { j = text.index(after: j) }
            guard j < text.endIndex, text[j] == MarkdownMath.tokenSuffix,
                  let index = Int(text[hit.upperBound..<j]),
                  index < context.math.formulas.count else {
                appendPlain(String(text[hit.lowerBound..<j]), into: out,
                            context: context, traits: traits)
                cursor = j
                continue
            }
            let formula = context.math.formulas[index]
            if cellMode {
                appendPlain(formula.latex, into: out, context: context, traits: traits)
            } else if let art = MarkdownMath.attributed(for: formula, style: context.style,
                                                        maxWidth: context.width,
                                                        sessionID: context.sessionID) {
                out.append(art)
            } else {
                appendPlain(formula.latex, into: out, context: context, traits: traits)
            }
            cursor = text.index(after: j)
        }
        appendPlain(String(text[cursor...]), into: out, context: context, traits: traits)
    }

    private static func appendPlain(_ text: String, into out: NSMutableAttributedString,
                                    context: Context, traits: Traits) {
        guard !text.isEmpty else { return }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: traits.font,
            .foregroundColor: traits.color,
            .paragraphStyle: traits.paragraph
        ]
        // 只有绝对 URL 才进 .link 交互路径；中文/空格先幂等编码；
        // `#`、相对写法只保留蓝色下划线外观，避免 UIKit 构造非法交互而崩溃。
        if let link = traits.link, let url = normalizedURL(link) {
            attributes[.link] = url
        }
        if traits.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if traits.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let background = traits.background { attributes[.backgroundColor] = background }
        if traits.inlineCode { attributes[.chatDecoration] = ChatDecoration.rawValue as NSString }
        if traits.quoteDepth > 0 {
            attributes[.chatQuoteDepth] = NSNumber(value: traits.quoteDepth)
        }
        // 引用 13pt/层 + 列表 24pt/层，列表项续行再悬挂 24pt（与参考实现同规则）。
        let indent = CGFloat(traits.quoteDepth) * ChatLayoutMetrics.quoteIndentPerLevel
            + CGFloat(traits.listDepth) * ChatLayoutMetrics.listIndentPerLevel
        if indent > 0 || traits.listDepth > 0 {
            let indented = NSMutableParagraphStyle()
            indented.setParagraphStyle(traits.paragraph)
            indented.firstLineHeadIndent = indent
            indented.headIndent = indent + (traits.listDepth > 0 ? ChatLayoutMetrics.listIndentPerLevel : 0)
            attributes[.paragraphStyle] = indented
        }
        let piece = NSMutableAttributedString(string: text, attributes: attributes)
        detectBareLinks(in: text, into: piece, linkColor: context.style.linkColor)
        out.append(piece)
    }

    /// 参考实现同款兜底：cmark 漏掉的裸 URL（CJK 紧邻、全角标点）补 .link。
    private static func detectBareLinks(in text: String, into piece: NSMutableAttributedString,
                                        linkColor: UIColor) {
        guard text.contains("http") || text.contains("www."),
              let detector = linkDetector else { return }
        let range = NSRange(location: 0, length: (text as NSString).length)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url, url.scheme != nil else { continue }
            piece.addAttribute(.link, value: url, range: match.range)
            piece.addAttribute(.foregroundColor, value: linkColor, range: match.range)
            piece.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                               range: match.range)
        }
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// 幂等编码：已是合法绝对 URL 直接用，否则补百分号编码再试。
    private static func normalizedURL(_ raw: String) -> URL? {
        if let url = URL(string: raw), url.scheme != nil { return url }
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: encoded), url.scheme != nil else { return nil }
        return url
    }

    private static func headingParagraph(style: ChatTextStyle) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 0
        p.lineBreakMode = .byWordWrapping
        p.paragraphSpacingBefore = ChatLayoutMetrics.headingMargin
        p.paragraphSpacing = ChatLayoutMetrics.headingMargin
        return p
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
