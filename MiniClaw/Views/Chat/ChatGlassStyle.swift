import SwiftUI

/// 会话页液态玻璃外观的**唯一来源**：iOS 26+ 用系统 `glassEffect`，iOS 16–25 用材质 + 高光描边 + 阴影近似。
/// 输入胶囊、圆按钮、弹卡都从这里取，改一处全体跟随，不在各视图里各写一套。
enum ChatGlass {
    /// 模态浮层背后统一遮罩：工具卡、提问弹窗、图片快捷预览全部引用这一个值。
    static let scrimOpacity: Double = 0.42

    @ViewBuilder
    static func apply<Content: View>(_ content: Content, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 1) }
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        }
    }
}
