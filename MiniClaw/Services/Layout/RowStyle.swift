//
//  RowStyle.swift
//  MiniClaw
//
//  [B1-1 · 2026-11-24] 会话渲染的**视觉常量唯一来源**。
//
//  为什么要它：行高与绘制用的这些数字（头部内边距、图标字号、页脚高度、块竖直留白、
//  思考块行高/行距）原来散在 4~6 个文件里，改一处视觉要改多处，且"量"和"画"容易各用一份。
//  收进来之后：**改视觉只改这里**；测量与绘制都从这里取，从结构上同源。
//
//  注意：本文件只做"搬家"，数值与搬家前逐字节一致（B1-1 验收：像素基线 diff=0）。
//

import UIKit

enum RowStyle {

    // MARK: - 块外壳竖直留白（行高的一部分）

    /// 行高 = 文本高 + chrome。chrome 是"块外壳"的竖直留白，因块类型而异，
    /// 所以测量时必须显式传，不能写死（2026-11-28 H2 前置，见 H2-重做方案 §2）。
    enum ChromeKind {
        case assistantText      // 助手正文块：.padding(.vertical,2)×2
        case tool               // 工具胶囊：无外壳留白
        case attachment         // 附件块：暂按 0（如实测有留白再补）
        case other              // 头部/页脚等：由各自布局负责，这里不计
    }

    /// **唯一取 chrome 的入口**。数值与视图定义同源：
    /// `assistantText` 直接引用 `SelfSizingCell.assistantBlockVerticalChrome`，不再复制字面量。
    static func chrome(for kind: ChromeKind) -> CGFloat {
        switch kind {
        case .assistantText: return SelfSizingCell.assistantBlockVerticalChrome
        case .tool, .attachment, .other: return 0
        }
    }

    // MARK: - 缓存键指纹

    /// 字体签名：随"动态字体缩放"变化。
    ///
    /// 为什么需要：行高缓存原来的键只有「内容 + 块 id + 字数」，
    /// **不含字体**。用户把系统字号调大后，键不变 ⇒ 命中旧高度 ⇒ 文字被裁。
    /// 把它拼进键里，字号一变就自动 miss、重新测量。
    static var fontSignature: String {
        let scaled = UIFontMetrics.default.scaledValue(for: thinkingFontSize)
        return String(format: "f%.1f", scaled)
    }

    // MARK: - 助手头部（✨ + 名字）

    /// 头部图标（✨）字号。出处：`MessageCollectionView.swift` 的 `.font(.system(size: 18))`
    static let headerEmojiSize: CGFloat = 18

    /// 头部顶部内边距。出处：`BridgedAssistantHeader` 的 `.padding(.top, 4)`
    static let headerTopPadding: CGFloat = 4

    /// 头部估高 = max(✨行高, 正文行高) + 顶部内边距（与视图定义同源）
    @MainActor static var headerHeightSeed: CGFloat {
        let emoji = FontSettings.shared.scaledMessage(UIFont.systemFont(ofSize: headerEmojiSize).lineHeight)
        let body = FontSettings.shared.scaledMessage(UIFont.preferredFont(forTextStyle: .body).lineHeight)
        return max(emoji, body) + headerTopPadding
    }

    // MARK: - 助手页脚（已完成/已停止/回复中）

    /// 页脚固定高度。出处：`BridgedCellViews.swift` 的 `ChatFooterMetrics.height`
    static let footerHeight: CGFloat = 24

    // MARK: - 块

    /// 块上下竖直留白（测量与绘制共用）。出处：`MessageListInfrastructure.swift:680`
    static let blockVerticalChrome: CGFloat = 4

    // MARK: - 思考块

    /// 思考块正文字号。出处：`AssistantBlockView` 的 `.font(.system(size: 13))`
    static let thinkingFontSize: CGFloat = 13
    /// 思考块行距。出处：`.lineSpacing(3)`
    static let thinkingLineSpacing: CGFloat = 3
    /// 思考块**估高**用的单行高度。
    ///
    /// ⚠️ 这里刻意保留历史公式 `字号 × 1.4 + 行距 = 21.2`，**没有**改成真实行高
    /// （`UIFont.lineHeight + 3 ≈ 18.5`）。原因：B1-1 只允许"搬常量"，一旦顺手改成真实值，
    /// 思考块的估高会整体变矮 2.7pt/行，像素基线就不是 diff=0，无法证明"行为未变"。
    /// 这个 2.7pt/行的差，正是 B1-2 影子对账要拿数据说话的靶子。
    /// 思考块**真实**行高（字号行高 + 行距）。B1-2 影子对账用它与 21.2 比较，暂不接管。
    static var thinkingRealLineHeight: CGFloat {
        UIFont.systemFont(ofSize: thinkingFontSize).lineHeight + thinkingLineSpacing
    }

    static var thinkingEstimatedLineHeight: CGFloat {
        thinkingFontSize * 1.4 + thinkingLineSpacing
    }
}
