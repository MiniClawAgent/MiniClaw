//
//  RenderHealth.swift
//  MiniClaw
//
//  [S157 · 2026-12-23] 渲染诊断数据层：已接入会话页重写后的新渲染链路。
//
//  数据来源（只读旁路，不参与任何高度/布局/滚动判定）：
//    · RowTable.Diagnostics —— HeightAuthority 一次建表/补丁的行数、新测量/复用行数、耗时
//    · TextKitLayout 测量只经 HeightAuthority 的「没复用就新建排版」分支
//    · ChatScrollAuthority.commit —— 滚动提交次数、实际写 offset 次数、意图
//    · ChatSessionRuntime 的 StreamPipeline —— 流式快照代际
//
//  三个消费面（同一份内存数据，诊断页与文件调用同一个 jsonString()）：
//    ① 诊断页：计数器 + 最新一张表的行样本 + JSON 原文 + 重新导出；
//    ② 文件：logs/render-health.json（节流 2s 落盘，随时可拉）；
//    ③ 日志：这里只产生与诊断相关的输出；不额外增加高频 info 日志。
//
//  注意：这是进程内诊断，不落盘恢复、不参与业务。只有「当前进程实际走过」的
//  RowTable/HeightAuthority/ScrollAuthority 路径才有数字；没进会话前为 0 是正常的。
//

import CoreGraphics
import Foundation

@MainActor
final class RenderHealth {
    static let shared = RenderHealth()
    private init() {}

    /// 最新一张表末尾的一行样本（最多保留 50 条，供诊断页看行 id/kind/高度/是否复用）。
    struct RowRecord: Codable {
        let id: String
        let kind: String
        let height: Double
        let reused: Bool
        let chars: Int
        let gen: UInt64
        let t: Double
    }

    /// 最近一次 ChatScrollAuthority.commit 的摘要。
    struct ScrollRecord: Codable {
        let intent: String
        let before: Double
        let target: Double
        let wroteOffset: Bool
        let tableChanged: Bool
        let t: Double
    }

    /// 计数器（render-health.json 的 counters 段）。
    struct Counters: Codable {
        /// 最近一次行表的行数 / 宽度。
        var rows = 0
        var lastTableWidth: Double = 0
        /// 全量建表 / 增量补丁次数（累计）。
        var tableBuilds = 0
        var tablePatches = 0
        /// HeightAuthority 每次组装后的文本行：新构造 TextKitLayout / 复用旧排版（累计）。
        var measurements = 0
        var cacheHit = 0
        /// 最近一次行表：新测量 / 复用了多少行、耗时多少。
        var lastMeasured = 0
        var lastReused = 0
        var lastTableMs: Double = 0
        var maxTableMs: Double = 0
        var lastTableWasPatch = false
        /// 最近最长的一行（行高本身来自同一张 RowTable.heights）。
        var tallestRowHeight: Double = 0
        var tallestRowID = "-"
        var tallestRowKind = "-"
        /// 最近一次由 ChatScrollAuthority.commit 的滚动提交（累计）。
        var scrollCommits = 0
        var scrollTableCommits = 0
        var scrollOffsetWrites = 0
        var scrollPinBottom = 0
        var scrollKeepAnchor = 0
        var scrollNone = 0
        /// 最近一次行表属于哪个会话（UUID 前 8 位）。
        var lastSession = "-"

        var cacheMiss: Int { measurements }
        var cacheHitRate: Double {
            let total = cacheHit + measurements
            return total == 0 ? 0 : Double(cacheHit) / Double(total)
        }
    }

    /// 最近一次流式快照代际（StreamPipeline 产出；0 = 当前尚未流式或未接线）。
    private(set) var currentGeneration: UInt64 = 0

    func noteGeneration(_ g: UInt64) {
        currentGeneration = g
    }

    private(set) var counters = Counters()
    private(set) var recentRows: [RowRecord] = []
    private(set) var lastScroll: ScrollRecord?
    private let startedAt = CFAbsoluteTimeGetCurrent()

    private var writeScheduled = false
    private static let writeInterval: CFAbsoluteTime = 2.0
    private var lastWriteAt: CFAbsoluteTime = 0

    // MARK: - 新渲染链路采集（全部在主线程调用）

    /// 一张 RowTable 刚由 HeightAuthority.buildTable/patch 产出。
    func noteTable(_ table: RowTable, isPatch: Bool, sessionID: UUID) {
        let diag = table.diagnostics
        counters.rows = table.rows.count
        counters.lastTableWidth = Double(table.textWidth)
        counters.lastTableWasPatch = isPatch
        if isPatch { counters.tablePatches &+= 1 } else { counters.tableBuilds &+= 1 }
        counters.measurements &+= diag.measuredTextRows
        counters.cacheHit &+= diag.reusedTextRows
        counters.lastMeasured = diag.measuredTextRows
        counters.lastReused = diag.reusedTextRows
        counters.lastTableMs = diag.durationMs
        if diag.durationMs > counters.maxTableMs { counters.maxTableMs = diag.durationMs }
        counters.lastSession = String(sessionID.uuidString.prefix(8))

        if let maxIndex = table.heights.indices.max(by: { table.heights[$0] < table.heights[$1] }) {
            counters.tallestRowHeight = Double(table.heights[maxIndex])
            counters.tallestRowID = table.rows[maxIndex].id
            counters.tallestRowKind = kindLabel(table.rows[maxIndex].kind)
        } else {
            counters.tallestRowHeight = 0
            counters.tallestRowID = "-"
            counters.tallestRowKind = "-"
        }

        // 只广播最新一张表的末尾 50 行；不复制整张表到诊断内存里。
        let start = max(0, table.rows.count - 50)
        let uptime = CFAbsoluteTimeGetCurrent() - startedAt
        recentRows = (start..<table.rows.count).map { i in
            let row = table.rows[i]
            let reused = diag.reusedFlags.indices.contains(i) ? diag.reusedFlags[i] : false
            return RowRecord(id: row.id, kind: kindLabel(row.kind),
                             height: Double(table.heights[i]), reused: reused,
                             chars: row.markdown.count, gen: currentGeneration, t: uptime)
        }
        scheduleWrite()
    }

    /// ChatScrollAuthority 提交一次 table/inset/意图后的真实计数。
    func noteScrollCommit(intent: String, before: CGFloat, target: CGFloat,
                          wroteOffset: Bool, tableChanged: Bool) {
        counters.scrollCommits &+= 1
        if tableChanged { counters.scrollTableCommits &+= 1 }
        if wroteOffset { counters.scrollOffsetWrites &+= 1 }
        switch intent {
        case "pinBottom": counters.scrollPinBottom &+= 1
        case "keepAnchor": counters.scrollKeepAnchor &+= 1
        default: counters.scrollNone &+= 1
        }
        lastScroll = ScrollRecord(intent: intent, before: Double(before), target: Double(target),
                                  wroteOffset: wroteOffset, tableChanged: tableChanged,
                                  t: CFAbsoluteTimeGetCurrent() - startedAt)
        scheduleWrite()
    }

    private func kindLabel(_ kind: RowKind) -> String {
        switch kind {
        case .userText: return "userText"
        case .assistantText: return "assistantText"
        case .attachments: return "attachments"
        case .audioMessage: return "audioMessage"
        case .header: return "header"
        case .remoteHeader: return "remoteHeader"
        case .indicators: return "indicators"
        case .status: return "status"
        case .compactedContext: return "compactedContext"
        case .preCompactingContext: return "preCompactingContext"
        }
    }

    // MARK: - 导出

    private func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    /// `render-health.json` 的完整内容（诊断页与文件用的是**同一个函数**，避免两套口径）。
    func jsonString() -> String {
        var payload: [String: Any] = [
            "schema": 2,
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "uptimeSec": Int(CFAbsoluteTimeGetCurrent() - startedAt),
            "counters": jsonObject(from: counters),
            "recentRows": jsonObject(from: recentRows),
        ]
        if let lastScroll { payload["lastScroll"] = jsonObject(from: lastScroll) }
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
            AppLogger.shared.warn("[RenderHealth] 写 render-health.json 失败: \(error.localizedDescription)",
                                 category: "RenderHealth")
        }
    }
}
