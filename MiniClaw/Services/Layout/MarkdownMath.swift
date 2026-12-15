import UIKit
import MiniClawKit

/// Markdown 公式的**唯一识别与渲染**：cmark 解析前抽出 LaTeX、换成占位符；
/// 解析后把占位符换成 NSTextAttachment（图片由 SwiftMath 同步渲染并缓存）。
///
/// cmark-gfm 没有公式扩展，LaTeX 里的 `\`、`_`、`*` 会被它吃掉，所以必须先抽后还原。
/// attachment 由 TextKit 当成 glyph 排版，`usedRect` 自动含它 ⇒ 高度权威仍是那一次排版。
enum MarkdownMath {
    struct Formula {
        let latex: String
        let display: Bool
    }

    struct Extraction {
        let markdown: String
        let formulas: [Formula]
    }

    /// 占位符用纯 ASCII，cmark 不会改写；`0` 是公式在 formulas 里的下标。
    static let tokenPrefix = "MCMF"
    static let tokenSuffix: Character = "Z"

    static func extract(from markdown: String) -> Extraction {
        let cs = Array(markdown)
        var out = String()
        var formulas: [Formula] = []
        var i = 0
        var inFence = false
        var inInlineCode = false
        var lineStart = true

        func token(_ latex: String, display: Bool) {
            let index = formulas.count
            formulas.append(Formula(latex: latex, display: display))
            if display { out += "\n\n" }
            out += "\(tokenPrefix)\(index)\(tokenSuffix)"
            if display { out += "\n\n" }
        }

        func closing(_ chars: [Character], from start: Int,
                     delimiter: [Character], multiline: Bool) -> Int? {
            var j = start
            while j + delimiter.count <= chars.count {
                if Array(chars[j..<(j + delimiter.count)]) == delimiter {
                    // 行内公式闭合前不允许空格，且不跨行。
                    if !multiline, j > start, chars[j - 1] == " " { return nil }
                    return j
                }
                if !multiline, chars[j] == "\n" { return nil }
                j += 1
            }
            return nil
        }

        while i < cs.count {
            let c = cs[i]
            // 行首 ``` / ~~~ 切换围栏，整行原样复制（代码里的 $ 不是公式）。
            if lineStart, (c == "`" || c == "~"),
               i + 2 < cs.count, cs[i + 1] == c, cs[i + 2] == c {
                inFence.toggle()
                while i < cs.count, cs[i] != "\n" {
                    out.append(cs[i])
                    i += 1
                }
                continue
            }
            lineStart = false
            if c == "\\", i + 1 < cs.count, cs[i + 1] == "$" {
                out.append("\\"); out.append("$")
                i += 2
                continue
            }
            if c == "`", !inFence {
                inInlineCode.toggle()
                out.append(c)
                i += 1
                continue
            }
            if inFence || inInlineCode {
                out.append(c)
                if c == "\n" { lineStart = true }
                i += 1
                continue
            }

            if c == "$" {
                let display = i + 1 < cs.count && cs[i + 1] == "$"
                let delimiter: [Character] = display ? ["$", "$"] : ["$"]
                let start = i + delimiter.count
                if let end = closing(cs, from: start, delimiter: delimiter, multiline: display) {
                    let latex = String(cs[start..<end])
                    if display || looksLikeMath(latex) {
                        token(latex, display: display)
                        i = end + delimiter.count
                        continue
                    }
                }
            } else if c == "\\", i + 1 < cs.count, cs[i + 1] == "[" || cs[i + 1] == "(" {
                let display = cs[i + 1] == "["
                let closeChar: Character = display ? "]" : ")"
                let start = i + 2
                if let end = closing(cs, from: start,
                                     delimiter: ["\\", closeChar], multiline: display) {
                    token(String(cs[start..<end]), display: display)
                    i = end + 2
                    continue
                }
            }

            out.append(c)
            if c == "\n" { lineStart = true }
            i += 1
        }
        return Extraction(markdown: out, formulas: formulas)
    }

    /// 单个 `$` 太容易是价格符号，要求含典型数学记号或足够长。
    private static func looksLikeMath(_ latex: String) -> Bool {
        guard !latex.isEmpty, !latex.contains("\n") else { return false }
        let marks: Set<Character> = ["\\", "^", "_", "{", "}", "∫", "∑", "∏", "√", "="]
        return latex.count > 2 || latex.contains(where: { marks.contains($0) })
    }

    /// 渲染成 attachment 属性串；失败时返回 nil，调用方退回 LaTeX 原文。
    static func attributed(for formula: Formula, style: ChatTextStyle,
                           maxWidth: CGFloat) -> NSAttributedString? {
        let fontSize = style.bodyFont.pointSize
        let result = SwiftMathRenderer.render(latex: formula.latex,
                                              displayMode: formula.display,
                                              fontSize: fontSize)
            ?? SwiftMathRenderer.renderFallback(latex: formula.latex,
                                                displayMode: formula.display,
                                                fontSize: fontSize)
        guard let result else {
            AppLogger.shared.warning("[Math] 渲染失败，退回原文: \(formula.latex.prefix(60))",
                                     category: "Math")
            return nil
        }
        let image = result.image
        let scale = min(1, maxWidth / max(1, image.size.width))
        let width = ceil(image.size.width * scale)
        let height = ceil(image.size.height * scale)

        let attachment = NSTextAttachment()
        attachment.image = image
        // 行内公式按 cap-height 中线对齐基线；块级独占一行、居中。
        attachment.bounds = CGRect(x: 0,
                                   y: formula.display ? 0 : -(height - style.bodyFont.capHeight) / 2,
                                   width: width, height: height)
        let out = NSMutableAttributedString(string: "\u{FFFC}", attributes: [
            .attachment: attachment,
            .font: style.bodyFont,
            .paragraphStyle: paragraph(style: style, display: formula.display)
        ])
        return out
    }

    private static func paragraph(style: ChatTextStyle, display: Bool) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = style.bodyLineSpacing
        p.lineBreakMode = .byWordWrapping
        p.alignment = display ? .center : .left
        return p
    }
}
