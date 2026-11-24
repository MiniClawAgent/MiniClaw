//
//  RenderHealth.swift
//  MiniClaw
//
//  [C1 · 2026-11-24] §10 长期诊断的**数据层**：默认开启、无需开关、不依赖 #if DEBUG。
//
//  为什么要有它：旧诊断全靠 DEBUG 探针 + 哨兵文件（`.height-diag-on` / `.p0-on`），
//  出问题时第一件事是"先把它打开、复现一次"——而用户遇到的卡顿/裁切往往转瞬即逝。
//  §10 的要求是：**指标一直在记，只在异常时打日志**，事后能直接从设备上导出。
//
//  三个消费面（同一份数据，不许各算一套）：
//    ① 日志：`[Row] …`（|plan−rendered|>1pt 才打）、`[Scroll] …`（每秒最多一行）；
//    ② 文件：`logs/render-health.json`（节流 2s 落盘，随时可拉）；
//    ③ App 内「渲染诊断」页（Debug 入口）：计数器 + 最近 50 条 [Row] + JSON 原文。
//
//  边界：只累加计数与最近样本，**不参与任何布局/绘制判定**；全部 @MainActor（布局与提交
//  本就在主线程），不做锁。
//

import CoreGraphics
import Foundation

@MainActor
final class RenderHealth {
    static let shared = RenderHealth()
    private init() {}

    private static let logger = AppLogger(category: "RenderHealth")

    /// 一条 `[Row]` 诊断样本。
    struct RowRecord: Codable {
        let id: String
        let kind: String
        let plan: Double
        let rendered: Double
        let delta: Double
        let prov: String
        let gen: UInt64
        let cache: String
        /// 该样本发生时刻（相对进程启动的秒数，跨采集可对齐日志时间轴）。
        let t: Double
    }

    /// 计数器（`render-health.json` 的 `counters` 段）。
    struct Counters: Codable {
        var rows = 0
        var measurements = 0
        var cacheHit = 0
        var cacheMiss = 0
        var maxDelta: Double = 0
        var maxDeltaRow = "-"
        /// 代际落后：出现过的最大"应用帧代际 - 当前代际"差值（>0 即有陈旧帧被应用过）。
        var generationLag = 0
        var scrollMeasures = 0
        var scrollDrops = 0
        /// 被 `setEntry` 闸门拒绝的写入次数（优先级/非法值）。>0 说明有高度没写进去。
        var writeRejected = 0
        /// 流式行的收缩被拒次数（"只长不缩"闸门命中次数，正常应 >0 且不增长过快）。
        var streamShrinkRejected = 0
        /// 帧采集窗口数 / 总帧数 / 总掉帧 / 最长帧间隔（`FramePacer` 喂入）。
        var frameWindows = 0
        var frameSamples = 0
        var frameDrops = 0
        var frameMaxGapMs = 0.0

        var cacheHitRate: Double {
            let total = cacheHit + cacheMiss
            return total == 0 ? 0 : Double(cacheHit) / Double(total)
        }
    }

    /// 最近一次流式快照代际（`StreamPipeline` 产出；0 = 当前无流式/未接线）。
    /// 行级样本带上它，事后能把"这次偏差"对上"第几帧"。
    private(set) var currentGeneration: UInt64 = 0

    func noteGeneration(_ g: UInt64) {
        currentGeneration = g
    }

    private(set) var counters = Counters()
    /// 最近 50 条 `[Row]`（诊断页展示顺序：新→旧）。
    private(set) var recentRows: [RowRecord] = []
    private let startedAt = CFAbsoluteTimeGetCurrent()

    private var writeScheduled = false
    private static let writeInterval: CFAbsoluteTime = 2.0
    private var lastWriteAt: CFAbsoluteTime = 0

    // MARK: - 采集

    func noteSnapshot(rows: Int) {
        counters.rows = rows
        scheduleWrite()
    }

    func noteMeasure() {
        counters.measurements &+= 1
    }

    func noteCache(hit: Bool) {
        if hit { counters.cacheHit &+= 1 } else { counters.cacheMiss &+= 1 }
    }

    func noteWriteRejected(streamingShrink: Bool) {
        counters.writeRejected &+= 1
        if streamingShrink { counters.streamShrinkRejected &+= 1 }
    }

    func noteDeferredDropped() {
        counters.scrollDrops &+= 1
    }

    func noteGenerationLag(_ lag: Int) {
        if lag > counters.generationLag { counters.generationLag = lag }
    }

    /// 最近 5 个帧采集窗口（新→旧），供诊断页与基线表对照。
    private(set) var frameWindows: [FramePacer.Window] = []

    func noteFrameWindow(_ w: FramePacer.Window) {
        counters.frameWindows &+= 1
        counters.frameSamples &+= w.frames
        counters.frameDrops &+= w.drops
        if w.maxGapMs > counters.frameMaxGapMs { counters.frameMaxGapMs = w.maxGapMs }
        frameWindows.insert(w, at: 0)
        if frameWindows.count > 5 { frameWindows.removeLast(frameWindows.count - 5) }
        scheduleWrite()
    }

    /// 记录一条行级对账样本（`plan` = 布局给的高度，`rendered` = 屏上实测）。
    /// 只把**异常**（|delta|>1pt）打成 warn —— §10「默认 warn 级，仅异常时打」。
    func noteRow(id: String,
                 kind: String,
                 plan: CGFloat,
                 rendered: CGFloat,
                 prov: String,
                 gen: UInt64,
                 cache: String) {
        let delta = Double(rendered - plan)
        if abs(delta) > counters.maxDelta {
            counters.maxDelta = abs(delta)
            counters.maxDeltaRow = "\(id) plan=\(fmt(plan)) rendered=\(fmt(rendered)) prov=\(prov)"
        }
        let record = RowRecord(id: id, kind: kind,
                               plan: Double(plan), rendered: Double(rendered), delta: delta,
                               prov: prov, gen: gen, cache: cache,
                               t: CFAbsoluteTimeGetCurrent() - startedAt)
        if recentRows.count >= 50 { recentRows.removeFirst(recentRows.count - 49) }
        recentRows.append(record)
        if abs(delta) > 1 {
            Self.logger.warn("[Row] id=\(id) kind=\(kind) plan=\(fmt(plan)) rendered=\(fmt(rendered)) d=\(delta > 0 ? "+" : "")\(fmt(CGFloat(delta))) prov=\(prov) gen=\(gen) cache=\(cache)")
        }
        scheduleWrite()
    }

    /// 一次滚动结束时的汇总（§10：每秒最多一行 —— 这里按"每次滚动结束"一行，天然更稀）。
    func noteScroll(measure: Int, drops: Int) {
        counters.scrollMeasures &+= measure
        let rate = counters.cacheHitRate * 100
        Self.logger.warn("[Scroll] measure=\(measure) cacheHit=\(String(format: "%.1f", rate))% drops=\(drops)")
        scheduleWrite()
    }

    // MARK: - 导出

    private func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    /// `render-health.json` 的完整内容（诊断页与文件用的是**同一个函数**，避免两套口径）。
    func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "uptimeSec": Int(CFAbsoluteTimeGetCurrent() - startedAt),
            "counters": jsonObject(from: counters),
            "recentRows": jsonObject(from: recentRows),
            "frameWindows": jsonObject(from: frameWindows),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"encode failed\"}"
        }
        return text
    }

    private func jsonObject<T: Encodable>(from value: T) -> Any {
        guard let data = try? JSONEncoder().encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        return obj
    }

    var healthFileURL: URL {
        AppLogger.shared.logsDirectory.appendingPathComponent("render-health.json")
    }

    /// 节流落盘（2s 合并一次；调用点在主线程）。
    private func scheduleWrite() {
        guard !writeScheduled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let wait = max(0, Self.writeInterval - (now - lastWriteAt))
        writeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.writeScheduled = false
            self.writeNow()
        }
    }

    /// 立即落盘（诊断页「重新导出」按钮、以及 App 退后台时调用）。
    func writeNow() {
        lastWriteAt = CFAbsoluteTimeGetCurrent()
        let text = jsonString()
        do {
            try text.write(to: healthFileURL, atomically: true, encoding: .utf8)
        } catch {
            Self.logger.warn("[RenderHealth] 写 render-health.json 失败: \(error.localizedDescription)")
        }
    }
}