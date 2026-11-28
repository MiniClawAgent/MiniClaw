//
//  MessageListLayout+H3.swift
//  MiniClaw
//
//  [H3 · 2026-11-28] precalc 写入的**唯一入口**。
//
//  为什么放在 Height/ 目录：这里是新高度系统的一部分，`height_gate.sh` 第 1 条
//  允许 Height/ 内部使用旧写入口（`applyHeight`），因为它就是"写入"本身；
//  把它留在 MessageListLayout.swift 会让"旧 API 只减不增"的棘轮 +1。
//
//  为什么要有它：guard 散在 Coordinator 的私有播种路径里时，只能靠"调用点记得写"，
//  靠记性的约束迟早会漏。收进这个方法后，调用点只调它，漏不了；同时它在纯布局层，
//  单测可以直接构造 —— 接线测试于是变成函数测试。
//

import UIKit

extension MessageListLayout {
    /// **通用写入口**（2026-11-28 泛化）：`.measured` 直接放行（终态是真值），
    /// 其余来源统一过 rank 判定。所有非终态写入都应走这里，避免再长出第二个入口。
    @discardableResult
    func applyIfAllowed(_ height: CGFloat, source: HeightSource, provenance: String, at index: Int) -> Bool {
        guard source == .measured || writeAllowed(source, at: index) else { return false }
        applyHeight(height, source: source, provenance: provenance, at: index)
        return true
    }

    /// 兼容旧调用点：等价于 `applyIfAllowed(..., source: .precalc, ...)`
    @discardableResult
    func applyPrecalcIfAllowed(_ height: CGFloat, provenance: String, at index: Int) -> Bool {
        applyIfAllowed(height, source: .precalc, provenance: provenance, at: index)
    }

    /// 判定权入口（通用）：`newRank` 必须是**本次写入的真实 source 等级**。
    /// 2026-11-28 修：此前硬编码 `rankOf(.precalc)`，导致 `.estimated` 被当 2 级放行
    /// （被 testWiring_EstimatedRejectedByHigherSource 抓到）。
    func writeAllowed(_ source: HeightSource, at index: Int) -> Bool {
        let existingRank = currentEntry(at: index).map { Self.rankOf($0.source) }
        return HeightPipeline.precalcDecision(existingRank: existingRank,
                                              newRank: Self.rankOf(source),
                                              isStale: isStaleEntry(at: index))
    }

    /// 兼容旧调用点：等价于 `writeAllowed(.precalc, at:)`
    func precalcWriteAllowed(at index: Int) -> Bool {
        writeAllowed(.precalc, at: index)
    }

    /// [H3] 终态（`.final`）写入入口：**纯漏斗，不含 rank 守卫**。
    ///
    /// 为什么没有 guard：`.measured` 是 rank 最高的来源（3），对任何低 source 本就放行；
    /// 真正的保护是 ① `terminalAuthority`（同内容不许被非终态改矮），本步不动它。
    /// 因此这里**不产生新的保护**，只把"终态写入"收敛到一个入口，便于后续把 ① 迁进 pipeline。
    func applyFinalIfAllowed(_ height: CGFloat, provenance: String, at index: Int) {
        applyIfAllowed(height, source: .measured, provenance: provenance, at: index)
    }

    /// 与 `setEntry` 内部 `rank` 闭包同构（measured 3 / precalc 2 / estimated 1）
    static func rankOf(_ s: HeightSource) -> Int {
        s == .measured ? 3 : s == .precalc ? 2 : 1
    }
}
