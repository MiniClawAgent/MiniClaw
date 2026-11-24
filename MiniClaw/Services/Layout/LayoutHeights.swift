//
//  LayoutHeights.swift
//  MiniClaw
//
//  [B1-4e · 2026-11-24] 行高写入的**唯一上层入口**（L3 测量层之门）。
//
//  为什么要有这个文件
//  ----------------
//  B1 的目标是把「4 个高度写入口 / 12 条供给链」收成 **1 个测量入口 + 1 个缓存**。
//  改造前的事实：21 个写入点（播种 17 / 终态重播种 3 / 滚动路径 1）直接调
//  `MessageListLayout` 的两个公开方法，散落在 `MessageCollectionCoordinator+Snapshot.swift`
//  与 `MessageCollectionView.swift` 里。于是同一个问题——「这一行的高度是谁定的」——
//  只能靠 `provenance` 字符串在日志里事后猜，代码里没有一处能把它们列全。
//
//  改造后：视图/协调器**只认这一个入口**，底层 `writeHeightEntry` 只有这里调用。
//  由 `tools/render_gate.sh` 第 2 条按名字守住：新增写入点若绕过本文件，门禁直接红。
//
//  本步（提交 A）**只换入口、不变语义**：每个调用点传入的 `source` / `provenance` /
//  数值与改造前逐字相同，因此像素基线必须仍是 diff=0。真正的算法收敛（把"给多少钱"
//  的决定搬进测量层）是提交 B 的事，不在本文件里做。
//
//  等级闸门（`measured > precalc > estimated`）仍由 `MessageListLayout.setEntry` 统一执行，
//  本文件不参与判定，只做**登记与转交**。
//

import CoreGraphics

extension MessageListLayout {

    /// 写入一行的种子高度（唯一上层入口）。
    ///
    /// - Parameters:
    ///   - height: 高度（pt）。允许 0（`est.invisible` / `est.inlineBadge` 等"这一行什么都不画"）。
    ///   - source: 等级。`precalc` = 有测量依据的预演值；`estimated` = 便宜估算。
    ///     **必须显式给**：漏写会让 precalc 被当成 estimated，从而被旧条目压住 —— 那正是
    ///     B1 之前"某种高度写不进去、日志里看不出来"的一类事故。
    ///   - provenance: 生产者身份（`est.*` / `precalc.*` / `item.memo` …），只用于诊断归因。
    ///   - index: 行号。存储层内部会翻译成 `MessageListItem` 身份，插删行不会错位。
    func applyHeight(_ height: CGFloat,
                     source: HeightSource,
                     provenance: String,
                     at index: Int) {
        writeHeightEntry(height, source: source, provenance: provenance, at: index)
    }
}