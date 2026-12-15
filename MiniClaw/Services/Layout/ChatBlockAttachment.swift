import UIKit

/// 块级内容的**唯一数据描述**：由 MarkdownAttributedString 写进属性串，
/// TextKit 用 attachmentBounds 占位，ChatAttachmentViews 按同一份数据造视图。
/// 视图只读数据、不回报高度、不改表——高度始终来自那一次排版。
final class ChatBlockAttachment: NSTextAttachment {
    enum Content {
        case code(code: String, language: String?, quoteDepth: Int)
        case table(rows: [[NSAttributedString]], alignments: [NSTextAlignment], quoteDepth: Int)
        case image(source: String, alt: String, quoteDepth: Int)
        case math(latex: String, display: Bool)
        case rule
    }

    let content: Content
    let style: ChatTextStyle
    let maxWidth: CGFloat
    /// 图片 `miniclaw://` 资源按会话解析（会话独享目录隔离），绝不跨会话扫。
    let sessionID: UUID?

    /// 稳定内容指纹：流式每帧重建属性串时靠它复用子视图。
    let key: String

    /// 引用内块级内容的左缩进（3pt 竖线 + 10pt 内边距，每层 13pt）。
    var quoteDepth: Int {
        switch content {
        case .code(_, _, let depth), .table(_, _, let depth), .image(_, _, let depth): return depth
        case .math, .rule: return 0
        }
    }

    init(content: Content, style: ChatTextStyle, maxWidth: CGFloat, sessionID: UUID? = nil) {
        self.content = content
        self.style = style
        self.maxWidth = maxWidth
        self.sessionID = sessionID
        self.key = Self.makeKey(content, sessionID: sessionID)
        super.init(data: nil, ofType: nil)
        // 1×1 透明占位，真正尺寸由 attachmentBounds 给。
        image = ChatBlockAttachment.transparent
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func attachmentBounds(for textContainer: NSTextContainer?,
                                   proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint,
                                   characterIndex charIndex: Int) -> CGRect {
        let size = ChatAttachmentMetrics.size(for: content, style: style, maxWidth: maxWidth,
                                              sessionID: sessionID)
        let width = min(size.width, lineFrag.width > 0 ? lineFrag.width : size.width)
        // 块级：底边贴基线向上撑开；行内公式按 cap-height 中线对齐。
        let y: CGFloat
        if case .math(_, let display) = content, !display {
            y = -(size.height - style.bodyFont.capHeight) / 2
        } else {
            y = 0
        }
        return CGRect(x: 0, y: y, width: width, height: size.height)
    }

    private static func makeKey(_ content: Content, sessionID: UUID?) -> String {
        switch content {
        case .code(let code, let language, let depth):
            return "code:\(depth):\(language ?? ""):\(code)"
        case .table(let rows, let alignments, let depth):
            let columns = alignments.map { String($0.rawValue) }.joined(separator: ",")
            return "table:\(depth):\(columns):\(rows.flatMap { $0.map(\.string) }.joined(separator: "|"))"
        case .image(let source, let alt, let depth):
            return "image:\(depth):\(sessionID?.uuidString ?? "-"):\(source):\(alt)"
        case .math(let latex, let display):
            return "math:\(display ? "D" : "I"):\(latex)"
        case .rule:
            return "rule"
        }
    }

    private static let transparent: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()
}
