import UIKit

/// 富内容图片的**唯一 attachment 构造点**：公式、表格等都走这里。
/// 尺寸从图片实测并按排版宽度缩放，TextKit 会把它当 glyph 计入 usedRect。
enum MarkdownArtwork {
    static func attachmentString(image: UIImage, style: ChatTextStyle,
                                 maxWidth: CGFloat, display: Bool) -> NSAttributedString {
        let scale = min(1, maxWidth / max(1, image.size.width))
        let width = ceil(image.size.width * scale)
        let height = ceil(image.size.height * scale)
        let attachment = NSTextAttachment()
        attachment.image = image
        // 行内按 cap-height 中线对齐基线；块级独占一行、居中。
        attachment.bounds = CGRect(x: 0,
                                   y: display ? 0 : -(height - style.bodyFont.capHeight) / 2,
                                   width: width, height: height)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.bodyLineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = display ? .center : .left
        return NSAttributedString(string: "\u{FFFC}", attributes: [
            .attachment: attachment,
            .font: style.bodyFont,
            .paragraphStyle: paragraph
        ])
    }

}
