//
//  MarkdownTheme.swift
//  MiniClaw
//
//  [F55] 从 MarkdownView.swift 原样搬出（只搬类型，字段与默认值未改）。
//

import UIKit

struct MarkdownTheme {
    let baseFontSize: CGFloat
    let codeBlockCornerRadius: CGFloat = 8
    let inlineCodeCornerRadius: CGFloat = 5

    init(baseFontSize: CGFloat? = nil) {
        self.baseFontSize = baseFontSize ?? 16.5
    }

    var baseFont: UIFont {
#if MINICLAW_HEIGHT_CLI
        // [F56] Catalyst 上 .systemFont 解析到 SF Pro Display 变体（行片段比 iOS 高 ~0.3pt/行）；
        // 用 SF Pro Text（与 iOS 同族，ascender/descender 逐位相同）对齐设备测量。
        if let f = UIFont(name: "SFProText-Regular", size: baseFontSize) { return f }
#endif
        return .systemFont(ofSize: baseFontSize)
    }
    var labelColor: UIColor { .label }
    var secondaryLabelColor: UIColor { .secondaryLabel }

    /// 正文反色外阴影（2026-09-07，全局强制）：
    /// 深色模式文字为亮色 → 黑影；浅色模式文字为暗色 → 白影。
    /// 用 dynamic UIColor 与 .label 同机制（绘制时按 trait 解析，深浅色切换自动生效）。
    /// offset .zero 的阴影是纯绘制效果，不占布局空间，对高度估算/实测零影响；
    /// 同色系背景上阴影自然隐形（黑底黑影/白底白影），复杂背景图上承担可读性兜底。
    /// ⚠️ 刻意不用 .strokeWidth 描边（2026-09-07 真机教训）：stroke 是中心线描边，
    /// 一半侵入笔画内侧——16.5pt 中文字笔画仅 1~1.5pt，1.5pt 白描边直接把黑字
    /// 吃成灰字（整页发糊）。可读性兜底只靠下层光晕，永远不碰字形本身。
    /// 正文阴影（最终定稿 2026-09-08）：浅色反色白晕 / 深色黑影，dynamic 随深浅色切换。
    var textShadow: NSShadow {
        let s = NSShadow()
        s.shadowColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0, alpha: 0.8)
                : UIColor(white: 1, alpha: 1.0)
        }
        s.shadowBlurRadius = 3
        s.shadowOffset = .zero
        return s
    }
    var accentColor: UIColor { .systemOrange }
    var linkColor: UIColor { .systemBlue }
    var codeBlockBackground: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.15,alpha: 1) : .black }
    }
    var codeBlockTextColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.55,green: 0.95,blue: 0.55,alpha: 1) : .systemGreen }
    }
    var inlineCodeBackground: UIColor { miniClawInlineCodeBackgroundColor }
    var inlineCodeColor: UIColor { .systemOrange }
    var blockquoteBarColor: UIColor { UIColor.systemOrange.withAlphaComponent(0.5) }
    var tableBorderColor: UIColor { UIColor.label.withAlphaComponent(0.25) }

    func headingFont(level: Int) -> UIFont {
        let size: CGFloat
        let weight: UIFont.Weight
        switch level {
        case 1: size = baseFontSize*1.5; weight = .bold
        case 2: size = baseFontSize*1.3; weight = .bold
        case 3: size = baseFontSize*1.15; weight = .semibold
        case 5: size = baseFontSize*0.875; weight = .semibold
        case 6: size = baseFontSize*0.85; weight = .semibold
        default: size = baseFontSize; weight = .semibold // H4 and fallback
        }
        return .systemFont(ofSize: size,weight: weight)
    }

    var inlineCodeFont: UIFont {
        let size = baseFontSize*0.845
        if let menlo = UIFont(name: "Menlo", size: size) {
            let descriptor = menlo.fontDescriptor.addingAttributes([
                .cascadeList: [UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])]
            ])
            return UIFont(descriptor: descriptor,size: size)
        }
        return .monospacedSystemFont(ofSize: size,weight: .regular)
    }

    var codeBlockFont: UIFont {
        let size = baseFontSize*0.85
        if let menlo = UIFont(name: "Menlo", size: size) {
            let descriptor = menlo.fontDescriptor.addingAttributes([
                .cascadeList: [UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])]
            ])
            return UIFont(descriptor: descriptor,size: size)
        }
        return .monospacedSystemFont(ofSize: size,weight: .regular)
    }
}