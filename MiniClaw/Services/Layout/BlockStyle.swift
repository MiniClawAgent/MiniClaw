//
//  BlockStyle.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P2] 会话行视觉常量**唯一容器**。
//
//  为什么要有这个文件：这些数值此前散落在视图（`BridgedCellViews` / `AssistantBlockView`）、
//  布局（`MessageListLayout` / `MessageListInfrastructure`）、测量（`MessageCollectionCoordinator+Heights`）
//  三处，各自硬编码。高度服务需要「生产者按视图常量算高度」，一旦两边各写一份就会漂移
//  （历史事故：测量按 402 宽、渲染 370 宽，尾部半行被裁）。
//
//  **本文件只做常量容器，不改任何视图。** 视图侧接线由根代理分阶段进行；
//  在接线完成前，这里与视图里的字面量必须逐字相等，改任何一处都要同步另一处。
//
//  ⚠️ 改本文件任何数值 ⇒ 必须递增 `HeightRendererVersion.current`（HeightPlan.swift），
//     否则旧指纹会继续命中旧高度。
//

import CoreGraphics

public enum BlockStyle {

    // MARK: - 列表 / cell 级

    /// 相邻 item 的间距。
    /// 出处：`MessageListInfrastructure.swift:116` — `messageListLayout.itemSpacing = 8`
    public static let itemSpacing: CGFloat = 8

    /// 块内容左右内边距（**单侧**）。内容宽 = cell 宽 − 2 × 本值。
    /// 出处：`BridgedCellViews.swift:12` — `private let blockHPadding: CGFloat = 16`
    public static let blockHPadding: CGFloat = 16

    /// 块上下 chrome 合计（内容高度之外多出来的垂直量）。
    /// 出处：`MessageListInfrastructure.swift:680` — `static let assistantBlockVerticalChrome: CGFloat = 4`
    /// （测量端用它换算：`uH + assistantBlockVerticalChrome`，见 `MessageCollectionCoordinator+Heights.swift:399`）
    public static let blockVerticalChrome: CGFloat = 4

    // MARK: - 固定高度行（视图自己声明的 authored 高度）

    /// 会话页底部状态行统一高度（回复中 / 已完成 / 已停止 / 暂停横幅共用一个高度）。
    /// 出处：`BridgedCellViews.swift:169-171` — `ChatFooterMetrics.height = 24`
    public static let assistantFooterHeight: CGFloat = 24

    /// 工具胶囊高度。
    /// 出处：`AssistantBlockView.swift:307` — `.frame(height: 36)`（`ToolCapsuleView` 自己的声明）
    public static let toolBadgeHeight: CGFloat = 36

    /// 文件行高度（单文件一条，一条一行）。
    /// 出处：`AssistantBlockView.swift:694` — `.frame(height: 40)`
    public static let fileRowHeight: CGFloat = 40

    // MARK: - thinking 块（公式见 HeightProducers.ThinkingHeightProducer）

    /// 折叠态标题行高度。
    /// 出处：`MessageCollectionCoordinator+Heights.swift:407` — `let headerH: CGFloat = 40`
    public static let thinkingHeaderHeight: CGFloat = 40

    /// 正文字号。出处：`AssistantBlockView.swift:509` — `.font(.system(size: 13))`
    public static let thinkingFontSize: CGFloat = 13

    /// 正文行距。出处：`AssistantBlockView.swift:511` — `.lineSpacing(3)`
    public static let thinkingLineSpacing: CGFloat = 3

    /// 正文左右内边距（单侧）。出处：`AssistantBlockView.swift:514` — `.padding(.horizontal,12)`
    public static let thinkingHPadding: CGFloat = 12

    /// 正文底部内边距。出处：`AssistantBlockView.swift:515` — `.padding(.bottom,10)`
    public static let thinkingBottomPadding: CGFloat = 10

    /// 正文滚动区高度上限。出处：`AssistantBlockView.swift:519` — `.frame(maxHeight: 300)`
    public static let thinkingMaxBodyHeight: CGFloat = 300

    /// 折叠/展开统一圆角（半高 18 = 折叠态半圆）。
    /// 出处：`AssistantBlockView.swift:421-423` — `RoundedRectangle(cornerRadius: 18, style: .continuous)`
    public static let thinkingCornerRadius: CGFloat = 18
}