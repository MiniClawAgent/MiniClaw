//
//  RowMeasure.swift
//  MiniClaw
//
//  [B1-2 · 2026-11-24] 高度影子对账：**只观测、不接管**。
//
//  为什么先做影子：B1 要把 4 个写入口收敛成 1 个，但"新算法准不准"必须先有数据。
//  这一步对同一行同时算「现网值」与「候选值」，差异超过 1pt 就打一条 `[Measure]`，
//  布局仍用现网值 —— 所以它不会改变任何视觉，像素基线必须仍是 diff=0。
//

import UIKit

enum RowMeasure {
    /// 影子日志是否开启：夹具模式恒开（便于验收取证）；平时跟随 P0 探针开关，避免噪音。
    @MainActor static var isEnabled: Bool {
        #if DEBUG
        return FixtureHarness.isActive || RewriteP0.isEnabled
        #else
        return false
        #endif
    }

    /// 记录一条影子差异。`old` = 现网使用值，`new` = 候选值。
    @MainActor static func shadow(_ kind: String, old: CGFloat, new: CGFloat, detail: String = "") {
        guard isEnabled else { return }
        let d = new - old
        guard abs(d) > 1 else { return }
        AppLogger.shared.warn(
            "[Measure] \(kind) old=\(fmt(old)) new=\(fmt(new)) d=\(d > 0 ? "+" : "")\(fmt(d)) \(detail)",
            category: "RenderMeasure")
    }

    private static func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    /// 思考块总高（可换行高参数，用于新老对比）。
    static func thinkingTotal(header: CGFloat,
                              lines: [Substring],
                              innerWidth: CGFloat,
                              lineHeight: CGFloat,
                              bottomPadding: CGFloat,
                              cap: CGFloat) -> CGFloat {
        let cpl = max(1, innerWidth / 7)
        var textH: CGFloat = 0
        for line in lines {
            let wrapped = max(1, ceil(CGFloat(line.count) / cpl))
            textH += wrapped * lineHeight
        }
        return header + min(textH + bottomPadding, cap)
    }

    // MARK: - [B1-5] 滚动期测量断言

    /// 是否处于"用户正在滚"的状态（由列表的滚动代理维护）。
    @MainActor static var isScrolling = false
    /// 滚动期发生的测量次数（B1 目标：0）。
    @MainActor private(set) static var measureCountWhileScrolling = 0

    /// 每次测量都调一次：若此刻正在滚动，记一条告警并累加。
    @MainActor static func noteMeasure() {
        // [C1] 全局测量计数进健康画像（不依赖滚动状态；滚动期的那份另有计数）。
        RenderHealth.shared.noteMeasure()
        guard isScrolling else { return }
        measureCountWhileScrolling += 1
        if measureCountWhileScrolling <= 10 || measureCountWhileScrolling % 50 == 0 {
            AppLogger.shared.warn("[ScrollMeasure] 滚动期发生测量 #\(measureCountWhileScrolling)",
                                  category: "RenderMeasure")
        }
    }

    /// 一次滚动结束时汇报统计（0 才算达标）。
    @MainActor static func noteScrollEnded() {
        if isScrolling { isScrolling = false }
        AppLogger.shared.warn("[ScrollMeasure] 本次滚动期测量次数=\(measureCountWhileScrolling)",
                              category: "RenderMeasure")
        // [C1] §10 的 `[Scroll]` 行（same data as render-health.json）
        RenderHealth.shared.noteScroll(measure: measureCountWhileScrolling,
                                       drops: RenderHealth.shared.counters.scrollDrops)
        measureCountWhileScrolling = 0
    }
}
