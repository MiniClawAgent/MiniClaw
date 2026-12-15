import UIKit

/// 行内代码药丸的**唯一装饰描述**：属性串里只放可安全复制的 NSString 值，
/// 由 ChatTextLayoutManager 在 drawBackground 时画圆角底。
enum ChatDecoration {
    static let rawValue = "inlineCode"
}

extension NSAttributedString.Key {
    static let chatDecoration = NSAttributedString.Key("chatDecoration")
    /// 引用深度（NSNumber）：由排版器画竖线；值只用可安全复制/归档的类型。
    static let chatQuoteDepth = NSAttributedString.Key("chatQuoteDepth")
}

/// 只负责「画背景」的排版器：行内代码圆角药丸（圆角 5、上下 padding 2）。
/// 不参与高度计算；usedRect 与文字仍由同一次排版给出。
final class ChatTextLayoutManager: NSLayoutManager {
    var inlineCodeBackground: UIColor = .clear

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>, count: Int,
                                          forCharacterRange charRange: NSRange,
                                          color: UIColor) {
        // 不调 super：方角底改由这里画圆角。
        guard count > 0, let storage = textStorage,
              let ctx = UIGraphicsGetCurrentContext() else { return }
        var decorated = false
        storage.enumerateAttribute(.chatDecoration, in: charRange, options: []) { value, _, stop in
            if let raw = value as? String, raw == ChatDecoration.rawValue {
                decorated = true
                stop.pointee = true
            }
        }
        guard decorated else { return }
        var fontLineHeight: CGFloat = 0
        storage.enumerateAttribute(.font, in: charRange, options: []) { value, _, stop in
            if let font = value as? UIFont {
                fontLineHeight = font.lineHeight
                stop.pointee = true
            }
        }
        ctx.saveGState()
        inlineCodeBackground.setFill()
        for index in 0..<count {
            let raw = rectArray[index]
            let height = min(fontLineHeight + 4, raw.height)
            let y = raw.midY - height / 2 - 0.5
            let rect = CGRect(x: raw.minX - 0.5, y: y, width: raw.width + 1, height: height)
            UIBezierPath(roundedRect: rect, cornerRadius: 5).fill()
        }
        ctx.restoreGState()
    }
}
