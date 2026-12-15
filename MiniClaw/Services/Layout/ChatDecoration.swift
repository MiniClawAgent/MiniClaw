import UIKit

/// 富文本装饰的**唯一描述**：由 MarkdownAttributedString 写入属性串，
/// 由 ChatTextLayoutManager 在 drawGlyphs 时画背景，文字仍由 NSLayoutManager 画。
enum ChatDecoration {
    case inlineCode
    case codeBlock(language: String?)

    /// 属性值只用可安全复制/归档的 NSString：UIKit 在链接交互、菜单、复制时
    /// 会复制属性字典，自定义 NSObject 会触发 copyWithZone: 崩溃。
    var rawValue: String {
        switch self {
        case .inlineCode: return "inlineCode"
        case .codeBlock(let language): return "codeBlock:\(language ?? "")"
        }
    }

    init?(rawValue: String) {
        if rawValue == "inlineCode" { self = .inlineCode }
        else if rawValue.hasPrefix("codeBlock:") {
            let language = String(rawValue.dropFirst("codeBlock:".count))
            self = .codeBlock(language: language.isEmpty ? nil : language)
        } else { return nil }
    }
}

extension NSAttributedString.Key {
    static let chatDecoration = NSAttributedString.Key("chatDecoration")
    /// 引用深度（NSNumber）：由排版器画竖线；值只用可安全复制/归档的类型。
    static let chatQuoteDepth = NSAttributedString.Key("chatQuoteDepth")
}

/// 只负责「画背景」的排版器：行内代码圆角药丸、代码块整块圆角卡片。
/// 不参与高度计算；`usedRect` 与文字仍由同一次排版给出。
final class ChatTextLayoutManager: NSLayoutManager {
    var decorationBackground: (ChatDecoration) -> UIColor = { _ in .clear }
    var cornerRadius: CGFloat = 8

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>, count: Int,
                                          forCharacterRange charRange: NSRange,
                                          color: UIColor) {
        // 不调 super：方角底改由这里按 decoration 画圆角。
        guard count > 0, let storage = textStorage else { return }
        var kind: ChatDecoration?
        storage.enumerateAttribute(.chatDecoration, in: charRange, options: []) { value, _, stop in
            if let raw = value as? String, let decoration = ChatDecoration(rawValue: raw) {
                kind = decoration
                stop.pointee = true
            }
        }
        guard let kind else { return }
        let rects = (0..<count).map { rectArray[$0] }
        let fill = decorationBackground(kind)
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        fill.setFill()
        switch kind {
        case .inlineCode:
            for rect in rects {
                let padded = rect.insetBy(dx: -2, dy: -2)
                UIBezierPath(roundedRect: padded, cornerRadius: 5).fill()
            }
        case .codeBlock:
            // 行片段按 y 连续性分组：相邻行才属于同一张卡片，
            // 避免多个代码块被 union 成一张贯穿全文的大背景。
            let sorted = rects.sorted { $0.minY < $1.minY }
            var group: [CGRect] = []
            for rect in sorted {
                if let last = group.last,
                   rect.minY - last.maxY > last.height * 1.5 {
                    fillGroup(group)
                    group = []
                }
                group.append(rect)
            }
            fillGroup(group)
        }
        ctx.restoreGState()
    }

    private func fillGroup(_ group: [CGRect]) {
        guard let first = group.first else { return }
        let union = group.reduce(first) { $0.union($1) }.insetBy(dx: -8, dy: -8)
        UIBezierPath(roundedRect: union, cornerRadius: cornerRadius).fill()
    }
}
