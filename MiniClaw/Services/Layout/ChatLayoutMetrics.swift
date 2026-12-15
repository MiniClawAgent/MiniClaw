import UIKit

/// 会话页布局常量与文本风格的**唯一来源**（数值对齐旧 UI 视觉规格）。
///
/// 别处不许再出现 `containerWidth - 32`、`spacing: 8`、行高数字之类的字面量：
/// 宽度走 `textWidth(containerWidth:)`，行距走 `rowSpacing`，高度只由 `HeightAuthority` 产出。
enum ChatLayoutMetrics {
    static let horizontalInset: CGFloat = 16
    /// 全局唯一行距：任意相邻两行之间都是它，不再有 footer hug / 特例。
    static let rowSpacing: CGFloat = 8
    static let bubblePaddingH: CGFloat = 14
    static let bubblePaddingV: CGFloat = 10
    static let bubbleCornerRadius: CGFloat = 18
    /// 用户气泡右侧保留的左侧空档（旧 UI 的 Spacer(minLength:60)）。
    static let bubbleLeadingSpacer: CGFloat = 60
    static let textVerticalInset: CGFloat = 4

    /// 指示器的**唯一外观口径**：行高、每个 badge 的高宽、间距、字号、平铺上限。
    /// 思考、工具、+N 全部读这一组值，改这里四种指示器一起变。
    static let indicatorSize: CGFloat = 36
    static let indicatorSpacing: CGFloat = 6
    /// 思考胶囊（图标 + 深度思考 + 字数）的宽度；工具圆球宽度即 indicatorSize。
    static let indicatorCapsuleWidth: CGFloat = 150
    static let indicatorSymbolSize: CGFloat = 15
    static let indicatorLabelSize: CGFloat = 11
    static let indicatorCountSize: CGFloat = 11
    static let indicatorMaxVisible = 3
    /// 状态行固定高（不参与文本测量）。
    static let statusRowHeight: CGFloat = 24
    /// 每条助手消息的 ✨ 身份头行高（旧 UI 实测约 26pt）。
    static let headerRowHeight: CGFloat = 26
    /// 输入胶囊单行高度（参考形态：胶囊 + 外侧圆按钮），实测高度另由 ChatInputBar 回传。
    static let inputBarHeight: CGFloat = 46
    static let inputBarCornerRadius: CGFloat = 22
    static let inputBarButtonSize: CGFloat = 36
    /// 内容底边与输入栏顶边之间的固定间距（唯一来源）。
    static let inputBarGap: CGFloat = 4
    /// 引用缩进：每层 13pt = 3pt 竖线 + 10pt 文字内边距（对齐参考实现）。
    static let quoteIndentPerLevel: CGFloat = 13
    static let quoteBarWidth: CGFloat = 3
    static let quoteBarColor = UIColor.systemOrange.withAlphaComponent(0.5)
    /// 列表每层悬挂缩进（参考实现 24pt）。
    static let listIndentPerLevel: CGFloat = 24
    /// 输入框内附件正方形缩略图边长。
    static let attachmentThumbnailSize: CGFloat = 44
    /// 排队气泡行高与间距：配件带高度由同一组常量算，绘制也读它。
    static let queueRowHeight: CGFloat = 36
    static let queueRowSpacing: CGFloat = 6
    /// 排队带最多平铺几行，超出滚动；带高与绘制都读它。
    static let queueMaxVisibleRows = 3

    static let baseFontSize: CGFloat = 16.5
    static let accentColor = UIColor(red: 0.098, green: 0.549, blue: 0.996, alpha: 1)

    /// 唯一宽度口径：投影、测量、绘制、布局四处都用同一个返回值。
    static func textWidth(containerWidth: CGFloat) -> CGFloat {
        max(0, containerWidth - 2 * horizontalInset)
    }
}

/// 排版风格快照（值类型，纯函数的入参）。
struct ChatTextStyle {
    let bodyFont: UIFont
    let codeFont: UIFont
    let bodyLineSpacing: CGFloat
    let userTextColor: UIColor
    let assistantTextColor: UIColor
    let linkColor: UIColor
    let userBubbleColor: UIColor
    /// 代码与行内代码配色：唯一风格来源，渲染件不改常量。
    let codeBackground: UIColor
    let codePlainColor: UIColor
    let codeKeywordColor: UIColor
    let codeStringColor: UIColor
    let codeCommentColor: UIColor
    let codeNumberColor: UIColor
    let inlineCodeBackground: UIColor
    let inlineCodeColor: UIColor
    let codeCornerRadius: CGFloat

    /// 唯一构造点：字号统一走 `FontSettings.scaledMessage`。
    @MainActor
    static func current() -> ChatTextStyle {
        let size = FontSettings.shared.scaledMessage(ChatLayoutMetrics.baseFontSize)
        return ChatTextStyle(
            bodyFont: .systemFont(ofSize: size),
            codeFont: .monospacedSystemFont(ofSize: size * 0.845, weight: .regular),
            bodyLineSpacing: size * 0.25,
            userTextColor: .label,
            assistantTextColor: .label,
            linkColor: .systemBlue,
            userBubbleColor: .tertiarySystemFill,
            codeBackground: UIColor(white: 0.15, alpha: 1),
            codePlainColor: UIColor(red: 0.55, green: 0.95, blue: 0.55, alpha: 1),
            codeKeywordColor: UIColor(red: 0.98, green: 0.55, blue: 0.72, alpha: 1),
            codeStringColor: UIColor(red: 0.98, green: 0.78, blue: 0.45, alpha: 1),
            codeCommentColor: UIColor(red: 0.55, green: 0.60, blue: 0.65, alpha: 1),
            codeNumberColor: UIColor(red: 0.62, green: 0.80, blue: 0.98, alpha: 1),
            inlineCodeBackground: UIColor(white: 0.23, alpha: 1),
            inlineCodeColor: .systemOrange,
            codeCornerRadius: 8
        )
    }
}
