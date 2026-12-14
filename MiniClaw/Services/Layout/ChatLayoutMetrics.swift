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

    /// 指示器圆点直径 = 指示器行高（同一常量，不参与文本测量）。
    static let indicatorSize: CGFloat = 36
    static let indicatorSpacing: CGFloat = 6
    /// 思考条宽度（与指示器同一行的左侧元素）。
    static let thinkingBarWidth: CGFloat = 120
    /// 状态行固定高（不参与文本测量）。
    static let statusRowHeight: CGFloat = 24
    /// 每条助手消息的 ✨ 身份头行高（旧 UI 实测约 26pt）。
    static let headerRowHeight: CGFloat = 26
    /// 输入栏单行高度（悬浮条本身，不含外边距与安全区）。
    static let inputBarHeight: CGFloat = 53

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
            userBubbleColor: .tertiarySystemFill
        )
    }
}
