import UIKit

/// 代码块语法着色的**唯一纯函数**：把代码切成 (文本, 颜色) 片段，不碰排版与高度。
/// 覆盖注释 / 字符串 / 数字 / 关键字 / 标识符，够日常语言用且不引第三方 JS 引擎。
enum CodeSyntax {
    struct Segment {
        let text: String
        let color: UIColor
    }

    private static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "class", "struct",
        "enum", "protocol", "extension", "import", "guard", "switch", "case", "default",
        "break", "continue", "self", "init", "deinit", "throw", "try", "catch", "async",
        "await", "public", "private", "internal", "static", "final", "override", "typealias",
        "def", "from", "with", "as", "pass", "lambda", "yield", "None", "True", "False",
        "in", "is", "not", "and", "or", "elif", "print", "range", "len", "self",
        "function", "const", "new", "this", "export", "default", "null", "undefined",
        "true", "false", "typeof", "instanceof", "interface", "type", "implements",
        "public", "void", "int", "float", "double", "bool", "string", "char", "package",
        "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "ORDER", "GROUP",
        "echo", "cd", "ls", "sudo", "npm", "git", "curl", "make", "docker"
    ]

    static func highlight(_ code: String, language: String?,
                          style: ChatTextStyle) -> [Segment] {
        let hashComment = ["py", "python", "sh", "bash", "zsh", "ruby", "yaml", "yml", "toml"]
            .contains((language ?? "").lowercased())
        var out: [Segment] = []
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            scan(String(line), hashComment: hashComment, style: style, into: &out)
            if index < lines.count - 1 {
                out.append(Segment(text: "\n", color: style.codePlainColor))
            }
        }
        return out
    }

    private static func scan(_ line: String, hashComment: Bool, style: ChatTextStyle,
                             into out: inout [Segment]) {
        let cs = Array(line)
        var i = 0
        var plainStart = 0
        func flush(_ end: Int) {
            if end > plainStart {
                out.append(Segment(text: String(cs[plainStart..<end]),
                                   color: style.codePlainColor))
            }
        }
        while i < cs.count {
            let c = cs[i]
            // 行注释
            let lineComment = (c == "/" && i + 1 < cs.count && cs[i + 1] == "/")
                || (hashComment && c == "#")
            if lineComment {
                flush(i)
                out.append(Segment(text: String(cs[i...]), color: style.codeCommentColor))
                return
            }
            // 字符串 / 字符
            if c == "\"" || c == "'" || c == "`" {
                flush(i)
                var j = i + 1
                while j < cs.count, cs[j] != c { j += 1 }
                let end = min(j + 1, cs.count)
                out.append(Segment(text: String(cs[i..<end]), color: style.codeStringColor))
                i = end
                plainStart = i
                continue
            }
            // 数字
            if c.isNumber {
                flush(i)
                var j = i
                while j < cs.count, cs[j].isNumber || cs[j] == "." || cs[j] == "_" { j += 1 }
                out.append(Segment(text: String(cs[i..<j]), color: style.codeNumberColor))
                i = j
                plainStart = i
                continue
            }
            // 标识符 / 关键字
            if c.isLetter || c == "_" {
                flush(i)
                var j = i
                while j < cs.count, cs[j].isLetter || cs[j].isNumber || cs[j] == "_" { j += 1 }
                let word = String(cs[i..<j])
                out.append(Segment(text: word,
                                   color: keywords.contains(word) ? style.codeKeywordColor
                                                                  : style.codePlainColor))
                i = j
                plainStart = i
                continue
            }
            i += 1
        }
        flush(cs.count)
    }
}
