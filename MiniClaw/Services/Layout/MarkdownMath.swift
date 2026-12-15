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
    /// 渲染失败负缓存：流式每帧都会重排，不能让同一条坏公式反复渲染刷日志。
    nonisolated(unsafe) private static let failures = NSCache<NSString, NSString>()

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
                    if looksLikeMath(latex) {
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
                    let latex = String(cs[start..<end])
                    if looksLikeMath(latex) {
                        token(latex, display: display)
                        i = end + 2
                        continue
                    }
                }
            }

            out.append(c)
            if c == "\n" { lineStart = true }
            i += 1
        }
        return Extraction(markdown: out, formulas: formulas)
    }

    /// 公式判定：排除中文示例/价格符号，要求含数学结构记号。
    /// `\[不是链接\]`、`` `$HOME` ``、`$5 和 $10` 这类都不能被抽成公式。
    private static func looksLikeMath(_ latex: String) -> Bool {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsCJK(trimmed) else { return false }
        let marks: Set<Character> = ["\\", "^", "_", "{", "}", "=", "+", "-", "/", "*",
                                     "(", ")", "∫", "∑", "∏", "√", "<", ">"]
        return trimmed.contains(where: { marks.contains($0) })
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3000...0x303F).contains(v)      // 中文标点
                || (0x4E00...0x9FFF).contains(v)      // 汉字
                || (0xFF00...0xFFEF).contains(v)      // 全角字符
        }
    }

    /// 渲染成 attachment 属性串；失败时返回 nil，调用方退回 LaTeX 原文。
    static func attributed(for formula: Formula, style: ChatTextStyle,
                           maxWidth: CGFloat, sessionID: UUID? = nil) -> NSAttributedString? {
        let failureKey = ((formula.display ? "D:" : "I:") + formula.latex) as NSString
        guard failures.object(forKey: failureKey) == nil else { return nil }
        let fontSize = style.bodyFont.pointSize
        let renderable = SwiftMathRenderer.render(latex: formula.latex,
                                                  displayMode: formula.display,
                                                  fontSize: fontSize)
            ?? SwiftMathRenderer.renderFallback(latex: formula.latex,
                                                displayMode: formula.display,
                                                fontSize: fontSize)
        guard renderable != nil else {
            failures.setObject("failed", forKey: failureKey)
            AppLogger.shared.warning("[Math] 渲染失败，退回原文: \(formula.latex.prefix(60))",
                                     category: "Math")
            return nil
        }
        // 图片交给 ChatBlockAttachment 子视图渲染（与代码块/表格同源），占位尺寸由 metrics 给。
        let attachment = ChatBlockAttachment(
            content: .math(latex: formula.latex, display: formula.display),
            style: style, maxWidth: maxWidth, sessionID: sessionID)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.bodyLineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = formula.display ? .center : .left
        paragraph.paragraphSpacing = formula.display ? style.bodyLineSpacing : 0
        return NSAttributedString(string: "\u{FFFC}", attributes: [
            .attachment: attachment,
            .font: style.bodyFont,
            .paragraphStyle: paragraph
        ])
    }
}
