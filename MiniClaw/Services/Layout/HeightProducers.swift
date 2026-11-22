//
//  HeightProducers.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P2 · 高度服务 第 2/3 层：生产]
//
//  每一种行类型对应一个生产者。生产者只回答一个问题：「在不看屏幕的前提下，我能不能给出
//  这个行的高度，以及我凭什么这么给（`HeightSource`）」。
//
//  ★ 硬约束（本次重构的核心，不许妥协）：
//    **文字行（`text`）不允许估算兜底。** `TextHeightProducer.plan(for:)` 恒返回 `nil`，
//    高度只能由「对账 / 实测」（cell 自 sizing、`MessageListLayout` 的 measured 条目）提供。
//    理由：旧的 `estimatedItemHeight = 200`、`est.literal28` 这类兜底与真值差多少完全不可预测，
//    差额变成用户看到的空白/裁切；而且它**长得像数据**（有 source、有高度），出问题时无法归因。
//    「没有高度」是**可观测且安全**的状态（等一次测量），「猜一个高度」是**不可观测的错误**。
//
//  每类行的归属：
//    userBubble / assistantHeader → nil（SwiftUI/Kit 自己布局，只能实测）
//    assistantFooter / toolBadge / file → authored（视图自己声明的固定高度）
//    thinking → engine（与视图常量同源的公式）
//    text / media / math → nil（内容决定高度，必须实测；media/math 还依赖渲染后的排版）
//    unknown → nil（未识别的行类型禁止猜）
//

import CoreGraphics
import Foundation
import UIKit

/// 会话行的视觉类别。**新增行类型必须同时决定它的 producer**（见 `HeightProducerRegistry`）。
public enum HeightRowKind: String, Sendable, CaseIterable {
    case userBubble
    case assistantHeader
    case assistantFooter
    case text
    case thinking
    case toolBadge
    case file
    case media
    case math
    case unknown
}

/// 生产者的输入。
///
/// 全部字段都是「渲染高度真正依赖的东西」：内容、内容宽、字号口径、行类型、以及会改变布局的
/// 三个开关（附件 / 思考展开 / 流式中）。**不包含行号、不包含 index** —— 高度必须按身份算。
public struct HeightProducerContext: Sendable {
    /// 内容版本键（由调用方编码：块 id + 文本 hash / 展开态等）。
    public let contentKey: String
    /// **内容宽度**（已扣左右内边距）；`<= 0` 表示未知宽度。
    public let width: CGFloat
    /// 字号口径（含动态字体缩放后的磅值）。
    public let fontSignature: String
    public let rowKind: HeightRowKind
    public let hasAttachments: Bool
    public let isThinkingExpanded: Bool
    public let isStreaming: Bool
    /// 正文原文。**只给 engine 级生产者用**（thinking 需要量行）；`text` 行故意忽略它。
    public let bodyText: String?
    public let rendererVersion: Int

    public init(contentKey: String,
                width: CGFloat,
                fontSignature: String,
                rowKind: HeightRowKind,
                hasAttachments: Bool = false,
                isThinkingExpanded: Bool = false,
                isStreaming: Bool = false,
                bodyText: String? = nil,
                rendererVersion: Int = HeightRendererVersion.current) {
        self.contentKey = contentKey
        self.width = width
        self.fontSignature = fontSignature
        self.rowKind = rowKind
        self.hasAttachments = hasAttachments
        self.isThinkingExpanded = isThinkingExpanded
        self.isStreaming = isStreaming
        self.bodyText = bodyText
        self.rendererVersion = rendererVersion
    }

    /// 指纹 = 内容键 + 宽度 + 字号 + 渲染口径，**外加会改变布局的状态位**。
    ///
    /// 为什么展开态/流式要进键：旧实现只按 `contentKey` 存，于是「思考块折叠态量到的 40pt」
    /// 在展开后被当成同一份内容的高度读回 ⇒ 340pt 的内容被裁成一行
    /// （`MessageCollectionCoordinator+Heights.swift:311-316` 记录的真机实证 A2/A3）。
    public var fingerprint: HeightFingerprint {
        HeightFingerprint(contentKey: statefulContentKey,
                          width: max(0, Int(width.rounded())),
                          fontSignature: fontSignature,
                          rendererVersion: rendererVersion)
    }

    /// 带状态位的实际内容键。
    public var statefulContentKey: String {
        var key = "\(rowKind.rawValue)|\(contentKey)"
        switch rowKind {
        case .thinking:
            key += isThinkingExpanded ? "|exp" : "|col"
        default:
            break
        }
        if isStreaming { key += "|streaming" }
        return key
    }
}

// MARK: - 协议

/// 高度生产者。返回 `nil` = **我这一层不生产**（必须由对账/实测提供），**不是**"失败"。
public protocol HeightProducing {
    func plan(for ctx: HeightProducerContext) -> HeightPlan?
}

// MARK: - authored：视图自己声明的固定高度

/// 固定高度行。这些数值不依赖内容/宽度，是视图 body 里写死的 `.frame(height:)`，
/// 因此**播种值 = 声明值 = 渲染值**，不可能偏高（无空白），也不需要测量。
///
/// 出处：`BlockStyle.toolBadgeHeight / fileRowHeight / assistantFooterHeight`
/// （分别对应 `AssistantBlockView.swift:307`、`:694`、`BridgedCellViews.swift:169`）
public struct AuthoredHeightProducer: HeightProducing {
    public init() {}

    public func plan(for ctx: HeightProducerContext) -> HeightPlan? {
        guard let height = Self.authoredHeight(for: ctx) else { return nil }
        return HeightPlan(fingerprint: ctx.fingerprint,
                          height: height,
                          source: .authored,
                          provisional: false)
    }

    static func authoredHeight(for ctx: HeightProducerContext) -> CGFloat? {
        switch ctx.rowKind {
        case .toolBadge: return BlockStyle.toolBadgeHeight
        case .file: return BlockStyle.fileRowHeight
        case .assistantFooter: return BlockStyle.assistantFooterHeight
        default: return nil
        }
    }
}

// MARK: - text：禁止估算（恒 nil）

/// 正文行。**恒返回 nil**，这是硬约束，不是未实现。
///
/// 想要"先给个大概再说"的冲动必须压住：文本高度取决于 Markdown 渲染后的最终排版
/// （标题/列表/表格/代码块/图片），任何 `行数 × 行高` 的口算都会系统性偏矮
/// （`MessageCollectionCoordinator+Heights.swift` 的历史估计表就是反面教材）。
public struct TextHeightProducer: HeightProducing {
    public init() {}

    public func plan(for ctx: HeightProducerContext) -> HeightPlan? { nil }
}

// MARK: - 必须实测的行（显式建模，避免"忘了分配 producer"变成静默 nil）

/// 只能由实测提供的行。恒 nil；存在的意义是把"这一类不生产"写成代码而不是留白。
public struct MeasurementOnlyHeightProducer: HeightProducing {
    public init() {}

    public func plan(for ctx: HeightProducerContext) -> HeightPlan? { nil }
}

// MARK: - thinking：engine（与视图常量同源的公式）

/// 思考块高度 = 标题行 40 + 正文（13pt、行距 3、左右各 12、底部 10，上限 300）。
///
/// 数值来源（逐字对应）：
///  · `AssistantBlockView.swift:508-514`：正文 `Text(displayBody)` 的
///    `.font(.system(size: 13))` / `.lineSpacing(3)` / `.padding(.horizontal,12)`；
///  · `AssistantBlockView.swift:483-530`：展开区整体（含 `ScrollView` 与底部 `.padding(.bottom,10)`）；
///  · `AssistantBlockView.swift:519`：`.frame(maxHeight: 300)`（滚动区上限）；
///  · `MessageCollectionCoordinator+Heights.swift:405-425`：同一公式的既有实现
///    （`headerH = 40`、`innerWidth = width - 24`、`min(textH + 10, 300)`）。
///
/// 与旧实现的差别：正文行数**不再按 `~7pt/字符` 猜**，而是用 `NSString.boundingRect` 按
/// 同字号 + 同行距真实排版。等级仍是 `engine`（不是 `measured`），对账会以实测纠正。
/// 折叠态只产标题行高度 ⇒ **必须**把展开态编进指纹（见 `HeightProducerContext.statefulContentKey`）。
public struct ThinkingHeightProducer: HeightProducing {
    public init() {}

    public func plan(for ctx: HeightProducerContext) -> HeightPlan? {
        // 折叠态 / 空正文：一个标题行，与展开态是不同的指纹条目。
        guard ctx.isThinkingExpanded else {
            return HeightPlan(fingerprint: ctx.fingerprint,
                              height: BlockStyle.thinkingHeaderHeight,
                              source: .engine,
                              provisional: false)
        }
        // 宽度未知时**不许猜**：没有内容宽就无法算行数，交给实测。
        guard ctx.width > 0 else { return nil }
        let body = ctx.bodyText ?? ""
        guard !body.isEmpty else {
            return HeightPlan(fingerprint: ctx.fingerprint,
                              height: BlockStyle.thinkingHeaderHeight,
                              source: .engine,
                              provisional: false)
        }

        let bodyHeight = Self.bodyHeight(for: body,
                                         width: max(ctx.width - 2 * BlockStyle.thinkingHPadding, 100))
        return HeightPlan(fingerprint: ctx.fingerprint,
                          height: BlockStyle.thinkingHeaderHeight + bodyHeight,
                          source: .engine,
                          // 流式中正文还在长 ⇒ 临时值，可被同级新值/实测覆盖。
                          provisional: ctx.isStreaming)
    }

    /// 正文区高度（含底部 10，已按 300 封顶）。
    static func bodyHeight(for body: String, width: CGFloat) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = BlockStyle.thinkingLineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: BlockStyle.thinkingFontSize),
            .paragraphStyle: paragraph,
        ]
        let rect = (body as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
        let textHeight = ceil(rect.height) + BlockStyle.thinkingBottomPadding
        return min(textHeight, BlockStyle.thinkingMaxBodyHeight)
    }
}

// MARK: - 注册表

/// 行类型 → 生产者。**新增 `HeightRowKind` 时这里必须同步**（switch 穷举保证漏不了）。
public enum HeightProducerRegistry {

    public static func producer(for kind: HeightRowKind) -> HeightProducing {
        switch kind {
        case .toolBadge, .file, .assistantFooter:
            return AuthoredHeightProducer()
        case .thinking:
            return ThinkingHeightProducer()
        case .text:
            return TextHeightProducer()
        case .userBubble, .assistantHeader, .media, .math, .unknown:
            return MeasurementOnlyHeightProducer()
        }
    }

    /// 便捷入口：一条调用完成「选生产者 + 生产」。
    public static func plan(for ctx: HeightProducerContext) -> HeightPlan? {
        producer(for: ctx.rowKind).plan(for: ctx)
    }
}