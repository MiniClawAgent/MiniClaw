import Foundation

/// Markdown 渲染前预处理链。
///
/// cmark-gfm 是严格的 CommonMark 实现，而模型输出常常越界：表格行后面直接跟正文、
/// `1)` / `•` 这类非标准列表符号、CJK 标点紧贴 `**`（flanking 规则失效）、散文里
/// 散落的 `~~`。这一层只做纯字符串改写，不碰 UIKit，可以在流式热路径上反复调用。
enum MarkdownPrep {
    /// 对外唯一入口。顺序固定：表格补空行 → 列表符号规范化 → CJK 强调配对 → 删除线收紧。
    static func prepare(_ markdown: String) -> String {
        strictifyStrikethrough(
            fixEmphasisPairsForCJK(
                normalizeMarkdownListSyntax(
                    insertBlankLineAfterTable(markdown))))
    }

    // MARK: - 表格结束符

    /// [TableTerminator] GFM 允许表格在下一行不以 `|` 开头时隐式结束，但 swift-cmark
    /// 需要显式空行——否则紧随表格的正文会被贪婪地当成表格的额外一行（单列），表现为
    /// 「表格末尾凭空多出一行长句、列宽被撑爆」。
    ///
    /// 只对**以 `|` 开头**（可带前导空白）的行触发，避免正文里的行内 `|` 把段落误升级
    /// 成表格。围栏代码块整段跳过。
    private static func insertBlankLineAfterTable(_ markdown: String) -> String {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count > 1 else { return markdown }
        var inFence = false
        var fenceMarker = ""
        var result: [String] = []
        result.reserveCapacity(lines.count + 4)
        func isTableLine(_ s: String) -> Bool {
            s.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("|")
        }
        func isBlank(_ s: String) -> Bool {
            s.allSatisfy { $0 == " " || $0 == "\t" }
        }
        for i in 0..<lines.count {
            let line = lines[i]
            result.append(line)
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if !inFence {
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    inFence = true
                    fenceMarker = String(trimmed.prefix(3))
                    continue
                }
            } else {
                if isFenceClose(trimmed, marker: fenceMarker) {
                    inFence = false
                }
                continue
            }
            guard isTableLine(line), i + 1 < lines.count else { continue }
            let next = lines[i + 1]
            if !isBlank(next) && !isTableLine(next) {
                result.append("")
            }
        }
        return result.joined(separator: "\n")
    }

    // MARK: - 列表符号规范化

    /// 把 `1)`、`•` / `·` / `●` 这类非标准列表符号改写成 CommonMark 认识的
    /// `1.` / `-`，让列表的间距与缩进样式统一生效。围栏代码块内不动。
    private static func normalizeMarkdownListSyntax(_ markdown: String) -> String {
        let orderedParenRegex = MarkdownPrepRegex.orderedParen
        let bulletGlyphRegex = MarkdownPrepRegex.bulletGlyph

        var inCodeFence = false
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var normalized: [String] = []
        normalized.reserveCapacity(lines.count)

        for raw in lines {
            var line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                normalized.append(line)
                continue
            }
            if inCodeFence {
                normalized.append(line)
                continue
            }
            line = orderedParenRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: (line as NSString).length),
                withTemplate: "$1$2. "
            )
            line = bulletGlyphRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: (line as NSString).length),
                withTemplate: "$1- "
            )
            normalized.append(line)
        }

        return normalized.joined(separator: "\n")
    }

    // MARK: - CJK 强调配对  [T-md-cjk-emphasis-pairs]

    /// CommonMark 的 flanking 规则让 `**` 在「前接文字、后接标点」时无法开标记，
    /// 在「前接标点、后接文字」时无法闭标记。西文里这种组合很少，CJK 行文里遍地都是
    /// （`建一个**"标题"**提醒`、`**要点：**内容`），所以模型输出经常把星号原样漏出来。
    ///
    /// 这一遍：
    ///   1. 跳过围栏代码块、行内代码、`\*` 转义、链接目标 `](…)`——这些区域永不改动；
    ///   2. 按行用**宽松** flanking（只判空白）模拟配对，再拿**严格** CommonMark 规则核对；
    ///   3. 只有当「宽松能配上、严格配不上」——即失败纯粹由标点相邻造成——才在定界符和
    ///      相邻标点之间插入零宽空格（U+200B，在 cmark 里属 letter 类，渲染不可见）。
    ///
    /// 本来就能解析的配对保持逐字节不变；落单的 `**`（`2**8`、`a ** b`）永不改写。
    /// 该过程幂等：插入 ZWSP 后配对已满足严格规则，重复调用是空操作。
    private static func fixEmphasisPairsForCJK(_ markdown: String) -> String {
        guard markdown.contains("*") else { return markdown }
        var out: [String] = []
        var inFence = false
        var fenceMarker = ""
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineStr = String(line)
            let trimmed = lineStr.drop(while: { $0 == " " || $0 == "\t" })
            if !inFence, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence = true
                fenceMarker = String(trimmed.prefix(3))
                out.append(lineStr)
                continue
            } else if inFence {
                if isFenceClose(trimmed, marker: fenceMarker) {
                    inFence = false
                }
                out.append(lineStr)
                continue
            }
            out.append(fixEmphasisPairsInLine(lineStr))
        }
        return out.joined(separator: "\n")
    }

    private static func fixEmphasisPairsInLine(_ line: String) -> String {
        guard line.contains("*") else { return line }
        let chars = Array(line)
        let n = chars.count

        // Pass 1 — 标记保护区域：转义、行内代码（反引号按等长配对，遵循 CommonMark）、
        // 链接目标 `](…)`。
        var isProtected = [Bool](repeating: false, count: n)
        var i = 0
        while i < n {
            let c = chars[i]
            if c == "\\", i + 1 < n {
                isProtected[i] = true
                isProtected[i + 1] = true
                i += 2
                continue
            }
            if c == "`" {
                var j = i
                while j < n, chars[j] == "`" { j += 1 }
                let runLen = j - i
                var k = j
                var closeStart = -1
                while k < n {
                    if chars[k] == "`" {
                        var m = k
                        while m < n, chars[m] == "`" { m += 1 }
                        if m - k == runLen { closeStart = k; break }
                        k = m
                    } else {
                        k += 1
                    }
                }
                if closeStart >= 0 {
                    for p in i..<(closeStart + runLen) { isProtected[p] = true }
                    i = closeStart + runLen
                } else {
                    for p in i..<j { isProtected[p] = true }
                    i = j
                }
                continue
            }
            if c == "]", i + 1 < n, chars[i + 1] == "(" {
                var depth = 0
                var j = i + 1
                var end = -1
                while j < n {
                    if chars[j] == "(" { depth += 1 }
                    else if chars[j] == ")" { depth -= 1; if depth == 0 { end = j; break } }
                    j += 1
                }
                if end > 0 {
                    for p in (i + 1)...end { isProtected[p] = true }
                    i = end + 1
                    continue
                }
            }
            i += 1
        }

        // Pass 2 — 收集未被保护的 `*` 连续段及其两侧分类。ZWSP（U+200B）属 Cf：
        // 既不是空白也不是标点，即 letter 类——这既是它修得好 flanking 的原因，
        // 也是「已修复过的行会重新归类为严格通过」（幂等）的原因。
        struct Run {
            let start: Int
            let len: Int
            let openStrict: Bool
            let closeStrict: Bool
            let openRelaxed: Bool
            let closeRelaxed: Bool
            let punctAfter: Bool
            let punctBefore: Bool
        }
        func isWS(_ c: Character?) -> Bool { c.map { $0.isWhitespace } ?? true }
        func isPunct(_ c: Character?) -> Bool { c.map { $0.isPunctuation || $0.isSymbol } ?? false }
        var runs: [Run] = []
        i = 0
        while i < n {
            if chars[i] == "*", !isProtected[i] {
                var j = i
                while j < n, chars[j] == "*", !isProtected[j] { j += 1 }
                let prev: Character? = i > 0 ? chars[i - 1] : nil
                let next: Character? = j < n ? chars[j] : nil
                let nWS = isWS(next), pWS = isWS(prev)
                let nP = isPunct(next), pP = isPunct(prev)
                runs.append(Run(
                    start: i, len: j - i,
                    openStrict: !nWS && (!nP || pWS || pP),
                    closeStrict: !pWS && (!pP || nWS || nP),
                    openRelaxed: !nWS,
                    closeRelaxed: !pWS,
                    punctAfter: nP,
                    punctBefore: pP
                ))
                i = j
            } else {
                i += 1
            }
        }
        guard runs.count >= 2 else { return line }

        // Pass 3 — 宽松贪心配对；只为「唯一失败原因是标点相邻」的配对排队插入 ZWSP。
        var insertPositions: [Int] = []
        var openers: [Int] = []
        for (ri, r) in runs.enumerated() {
            if r.closeRelaxed, let oi = openers.last,
               runs[oi].start + runs[oi].len < r.start {   // 内容非空
                let o = runs[oi]
                openers.removeLast()
                if !(o.openStrict && r.closeStrict) {
                    var pairInserts: [Int] = []
                    var fixable = true
                    if !o.openStrict {
                        if o.punctAfter { pairInserts.append(o.start + o.len) } else { fixable = false }
                    }
                    if !r.closeStrict {
                        if r.punctBefore { pairInserts.append(r.start) } else { fixable = false }
                    }
                    if fixable { insertPositions.append(contentsOf: pairInserts) }
                }
                continue
            }
            if r.openRelaxed { openers.append(ri) }
        }
        guard !insertPositions.isEmpty else { return line }

        var result = chars
        for pos in insertPositions.sorted(by: >) {
            result.insert("\u{200B}", at: pos)
        }
        return String(result)
    }

    // MARK: - 删除线收紧  [T-strikethrough-strict]

    /// 把两侧都不挨空白 / 行边界的 `~~` 转义成 `\~\~`，避免 cmark-gfm 把密集文本里的
    /// 两个 `~~`（数字区间、类表格散文）配成一对删除线，出现「中间一大段全被划掉」的
    /// 可见故障。
    ///
    /// 规则：只有两侧都为空白、串首、串尾或标点（cmark 对 emphasis 类 run 也接受标点
    /// 相邻）时，`~~` 才被当作删除线定界符；否则转义成字面量。`**bold**`、`*italic*`、
    /// `` `code` `` 一律不动；围栏代码块和行内代码保持原样。
    private static func strictifyStrikethrough(_ markdown: String) -> String {
        guard markdown.contains("~~") else { return markdown }
        var inFence = false
        var fenceMarker = ""
        var out = String()
        out.reserveCapacity(markdown.count)
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        func isBoundaryChar(_ ch: Character?) -> Bool {
            guard let ch else { return true } // 串首 / 串尾
            if ch.isWhitespace || ch.isNewline { return true }
            if ch.isPunctuation || ch.isSymbol { return true }
            return false
        }
        for (idx, line) in lines.enumerated() {
            let lineStr = String(line)
            let trimmed = lineStr.drop(while: { $0 == " " || $0 == "\t" })
            if !inFence, (trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")) {
                inFence = true
                fenceMarker = String(trimmed.prefix(3))
                out.append(lineStr)
                if idx < lines.count - 1 { out.append("\n") }
                continue
            } else if inFence {
                if isFenceClose(trimmed, marker: fenceMarker) {
                    inFence = false
                }
                out.append(lineStr)
                if idx < lines.count - 1 { out.append("\n") }
                continue
            }
            let chars = Array(lineStr)
            var i = 0
            var lineOut = String()
            lineOut.reserveCapacity(lineStr.count)
            var inInlineCode = false
            while i < chars.count {
                let ch = chars[i]
                if ch == "`" {
                    inInlineCode.toggle()
                    lineOut.append(ch)
                    i += 1
                    continue
                }
                if !inInlineCode, ch == "~", i + 1 < chars.count, chars[i + 1] == "~" {
                    let prev: Character? = i > 0 ? chars[i - 1] : nil
                    let next: Character? = i + 2 < chars.count ? chars[i + 2] : nil
                    if isBoundaryChar(prev) || isBoundaryChar(next) {
                        lineOut.append("~~")     // 像真的定界符，交给 cmark 配对
                    } else {
                        lineOut.append("\\~\\~") // 词中 `~~`，转义两个字面波浪号
                    }
                    i += 2
                    continue
                }
                lineOut.append(ch)
                i += 1
            }
            out.append(lineOut)
            if idx < lines.count - 1 { out.append("\n") }
        }
        return out
    }

    // MARK: - 围栏收尾判定

    /// 收尾围栏：以同种标记开头，且去掉标记字符后只剩空白 / 制表符。
    private static func isFenceClose(_ trimmed: Substring, marker: String) -> Bool {
        guard let first = marker.first, trimmed.hasPrefix(marker) else { return false }
        return trimmed.drop(while: { $0 == first }).allSatisfy { $0 == " " || $0 == "\t" }
    }
}

// MARK: - 编译好的正则缓存
//
// 这些正则在流式热路径上被反复引用（每个 token 都会重算一次 SwiftUI body）。
// 每次调用重新编译 NSRegularExpression 在 Instruments 里能占到约 22% CPU，
// 缓存编译好的实例后只剩执行开销。force_try 是安全的：模式都是静态字面量，
// 首次使用即校验，写错会立刻暴露。
private enum MarkdownPrepRegex {
    // normalizeMarkdownListSyntax
    static let orderedParen = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\)\s+"#)
    static let bulletGlyph = try! NSRegularExpression(pattern: #"^(\s*)[•·●]\s+"#)
}
