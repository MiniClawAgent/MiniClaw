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

/// [S211] 会话页顶部 scroll-edge：材质高斯模糊 + 会话图标色渐隐，整体向下淡到完全透明。
/// 放在列表**上层**、导航栏按钮/标题下层，才能真的把滚到顶部的消息内容模糊掉；
/// `.allowsHitTesting(false)` 不拦滚动和点击。iOS 16+ 的 ultraThinMaterial 均可用。
struct ChatHeaderBackdrop: View {
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                stops: [
                    .init(color: tint.opacity(colorScheme == .dark ? 0.20 : 0.18), location: 0),
                    .init(color: tint.opacity(colorScheme == .dark ? 0.08 : 0.06), location: 0.48),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(height: 165)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.92), location: 0.32),
                    .init(color: .black.opacity(0.42), location: 0.70),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}

/// [S213] 首页/会话页共用的顶部标题胶囊：标题在上、模型在下，各自 ChatGlass。
/// iOS26 走官方 glassEffect；iOS16–25 走 ultraThinMaterial 兜底。
struct AppHeaderTitlePills: View {
    let title: String
    let model: String
    let onTitleTap: () -> Void
    let onModelTap: () -> Void
    /// [S221] 转场所需的源胶囊 global frame；首页不传（nil）则不参与测量。
    var onTitleFrame: ((CGRect) -> Void)? = nil
    var onModelFrame: ((CGRect) -> Void)? = nil
    /// [MCL] 远程会话只有状态摘要，不打开本机设置；隐藏可点击提示并改为静态胶囊。
    var isInteractive: Bool = true

    var body: some View {
        VStack(spacing: 2) {
            pill(title: title,
                 font: .system(size: 13, weight: .semibold),
                 horizontalPadding: 10, verticalPadding: 4,
                 action: onTitleTap, onFrame: onTitleFrame, showsChevron: isInteractive)
            pill(title: model,
                 font: .system(size: 10, weight: .medium),
                 horizontalPadding: 8, verticalPadding: 2.5,
                 action: onModelTap, onFrame: onModelFrame, showsChevron: isInteractive)
        }
        .transaction { $0.animation = nil }
    }

    private func pill(title: String, font: Font,
                      horizontalPadding: CGFloat, verticalPadding: CGFloat,
                      action: @escaping () -> Void,
                      onFrame: ((CGRect) -> Void)?,
                      showsChevron: Bool) -> some View {
        let label = ChatGlass.apply(
            HStack(spacing: 3) {
                Text(title)
                    .font(font)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .contentShape(Capsule()),
            cornerRadius: 14)
        return Group {
            if isInteractive {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isButton)
            } else {
                label
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
            }
        }
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { onFrame?(proxy.frame(in: .global)) }
                .onChange(of: proxy.frame(in: .global)) { frame in onFrame?(frame) }
        })
    }
}

extension View {
    /// [S213] 隐藏 iOS26 系统 scroll edge 的顶部硬材质；旧系统是 no-op。
    /// 首页 SwiftUI List 与手工 ChatHeaderBackdrop 配合用，避免两层/硬分界。
    @ViewBuilder
    func hideTopScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}

/// [S215] 首页顶部的随机取色+缓慢变色。每次进入由 HomeView 重掷 seed；
/// 颜色本身用正弦在基础 hue 上下约 25° 缓慢摆动（Cycle 10s），不是快闪/全彩虹轮播。
enum HomeHeaderTint {
    /// [S231] 唐唐要「循环所有颜色」：不再正弦来回，线性走完整圈色相。
    /// [S246] 周期从 10s 调为 30s（seed 是进入首页的随机起点，hue = seed + t/30，模 1），饱和度/亮度不变。
    static let driftPeriod: TimeInterval = 30

    /// HSV 固定参数：饱和度 0.62，亮度 0.98（只有 hue 在循环）。
    static let driftSaturation: Double = 0.62
    static let driftBrightness: Double = 0.98

    static func hue(seed: Double, at date: Date) -> Double {
        normalized(seed + date.timeIntervalSinceReferenceDate / driftPeriod)
    }

    static func color(seed: Double, at date: Date) -> Color {
        Color(hue: hue(seed: seed, at: date),
              saturation: driftSaturation, brightness: driftBrightness)
    }

    static func normalized(_ value: Double) -> Double {
        let v = value.truncatingRemainder(dividingBy: 1)
        return v < 0 ? v + 1 : v
    }
}

/// [S215] 首页专用：材质 blur + 随机色渐变；[S231/S246] 30s 走完全色相，用 30fps 时间线平滑推进。
struct HomeHeaderBackdrop: View {
    let seed: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            ChatHeaderBackdrop(tint: HomeHeaderTint.color(seed: seed, at: context.date))
        }
        .allowsHitTesting(false)
    }
}
