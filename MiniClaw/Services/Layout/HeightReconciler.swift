//
//  HeightReconciler.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P2 · 高度服务 第 3/3 层：对账]
//
//  对账 = 「计划高度」与「屏上实测高度」的比对。它是高度服务里**唯一**允许把计划降级的地方：
//  差值超出容差 ⇒ 计划错了 ⇒ 提交实测值（`measured` 等级最高，一定写得进去）。
//
//  对账必须在**同一指纹**下进行：宽度/字号/渲染口径变了，比对没有意义（那是另一份内容）。
//  因此 `HeightReconciliation` 只记录结论，不负责找条目；找条目由调用方按指纹查 `HeightStore`。
//
//  容差默认 1.0pt：低于 1pt 的差异属于测量/取整噪声（cell 自 sizing 会反复 ±0.5 抖），
//  追着它写只会让缓存每帧翻新一次，反而制造布局抖动。
//

import CoreGraphics
import Foundation

/// 一次对账的结论。
///
/// 刻意**不标 `Sendable`**：`item` 是 `AnyHashable`（stdlib 未标注 Sendable），
/// 而它本来就是生产者的身份句柄，只在 `@MainActor` 上流转，不该跨 actor。
public struct HeightReconciliation {
    /// 被对账的 item（与 `HeightStore` 的键同源）。
    public let item: AnyHashable
    /// 计划高度（生产者/缓存给出的值）。
    public let planHeight: CGFloat
    /// 屏上实测高度（cell 自 sizing 的真实值）。
    public let renderedHeight: CGFloat
    /// `renderedHeight - planHeight`（正 = 计划偏矮，会被裁尾；负 = 计划偏高，会留空白）。
    public let delta: CGFloat
    /// 是否应该把实测值写回存储。
    public let shouldCommit: Bool

    public init(item: AnyHashable,
                planHeight: CGFloat,
                renderedHeight: CGFloat,
                delta: CGFloat,
                shouldCommit: Bool) {
        self.item = item
        self.planHeight = planHeight
        self.renderedHeight = renderedHeight
        self.delta = delta
        self.shouldCommit = shouldCommit
    }
}

public enum HeightReconciler {

    /// 默认容差（pt）。见文件头说明。
    public static let defaultTolerance: CGFloat = 1.0

    /// 对账。
    ///
    /// `shouldCommit` 的规则：
    ///  · 差值超出容差 ⇒ true（计划错了，必须写实测纠正）；
    ///  · 计划是 `provisional` ⇒ true（哪怕是同一个数，也把"临时"升级成实测，避免后续被低等级覆盖）；
    ///  · 否则 false（一致，无需写）。
    ///
    /// 注：来源等级**不影响**判定。生产者等级低不是问题，问题是"错了还不改"——
    /// 只要实测和它不一致，就必须写；写的时候闸门会保证低等级覆盖不了高等级。
    public static func reconcile(item: AnyHashable,
                                 plan: HeightPlan,
                                 rendered: CGFloat,
                                 tolerance: CGFloat = defaultTolerance) -> HeightReconciliation {
        let delta = rendered - plan.height
        let beyondTolerance = abs(delta) > tolerance
        return HeightReconciliation(item: item,
                                    planHeight: plan.height,
                                    renderedHeight: rendered,
                                    delta: delta,
                                    shouldCommit: beyondTolerance || plan.provisional)
    }

    /// 无法归因到具体 item 时的三参形式（日志/离线核对用）。
    ///
    /// item 退化为**指纹**：指纹本身是 Hashable 且唯一标识"这份内容+这个口径"，
    /// 足以在诊断里对上号；但如果要写回存储，请用带 item 的重载（指纹 ≠ item）。
    public static func reconcile(plan: HeightPlan,
                                 rendered: CGFloat,
                                 tolerance: CGFloat = defaultTolerance) -> HeightReconciliation {
        reconcile(item: AnyHashable(plan.fingerprint),
                  plan: plan,
                  rendered: rendered,
                  tolerance: tolerance)
    }
}