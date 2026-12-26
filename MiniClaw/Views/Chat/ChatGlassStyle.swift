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

/// [S210] 会话页顶部渐变：以会话图标色为基调，从顶栏向下淡出，像系统信息 App 的
/// scroll-edge 渐变。iOS 16–25 一样可用（纯 SwiftUI，无 iOS 26 API）。
struct ChatHeaderBackdrop: View {
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(colorScheme == .dark ? 0.20 : 0.18), location: 0),
                .init(color: tint.opacity(colorScheme == .dark ? 0.08 : 0.06), location: 0.48),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 180)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}
