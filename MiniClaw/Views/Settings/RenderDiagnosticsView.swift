//
//  RenderDiagnosticsView.swift
//  MiniClaw
//
//  [S157 · 2026-12-23] 开发者选项里的「渲染诊断」。
//  数据全部来自会话页重写后的新渲染链路：HeightAuthority / RowTable / TextKitLayout
//  的一次真实组装与 ChatScrollAuthority.commit。诊断只读旁路，不参与布局判定。
//  诊断页与 render-health.json 共用 RenderHealth.jsonString()，两边显示同一个源。
//

import SwiftUI

struct RenderDiagnosticsView: View {
    @State private var tick = 0
    @State private var showJSON = false
    @State private var copied = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var health: RenderHealth { RenderHealth.shared }

    var body: some View {
        List {
            Section {
                row("行数（最近一次行表）", "\(health.counters.rows)")
                row("行表宽", String(format: "%.0f pt", health.counters.lastTableWidth))
                row("建表 / 增量补丁（累计）",
                    "\(health.counters.tableBuilds) / \(health.counters.tablePatches)")
                row("最近一次", "\(health.counters.lastTableWasPatch ? "增量补丁" : "全量建表") · \(String(format: "%.2f", health.counters.lastTableMs)) ms")
                row("最大行表耗时", String(format: "%.2f ms", health.counters.maxTableMs))
                row("最高行", "\(String(format: "%.1f", health.counters.tallestRowHeight)) pt · \(health.counters.tallestRowKind)")
                row("最高行 ID", health.counters.tallestRowID)
                row("最近会话", health.counters.lastSession)
            } header: {
                Text(verbatim: "行表（HeightAuthority）")
            } footer: {
                Text(verbatim: "新链路每次全量建表或流式补丁后真实上报：行数、表宽、耗时都来自刚产出的 RowTable。")
            }

            Section {
                row("新测量文本排版（累计）", "\(health.counters.measurements)")
                row("复用排版（累计）", "\(health.counters.cacheHit)")
                row("缓存命中率", String(format: "%.1f%%", health.counters.cacheHitRate * 100))
                row("最近一次行表", "新量 \(health.counters.lastMeasured) 行 · 复用 \(health.counters.lastReused) 行")
            } header: {
                Text(verbatim: "TextKitLayout 测量与缓存")
            } footer: {
                Text(verbatim: "HeightAuthority 没复用旧排版时才新建 TextKitLayout；复用命中或新测量都由同一个 assemble 循环实际计数。")
            }

            Section {
                row("流式快照代际", "\(health.currentGeneration)")
                row("滚动 commit（累计）", "\(health.counters.scrollCommits)")
                row("其中 table 变更提交", "\(health.counters.scrollTableCommits)")
                row("commit 实际写 offset", "\(health.counters.scrollOffsetWrites)")
                row("commit 意图",
                    "pinBottom \(health.counters.scrollPinBottom) / keepAnchor \(health.counters.scrollKeepAnchor) / none \(health.counters.scrollNone)")
                if let scroll = health.lastScroll {
                    row("最近 commit", "\(scroll.intent) · before \(String(format: "%.1f", scroll.before)) → target \(String(format: "%.1f", scroll.target)) · \(scroll.wroteOffset ? "写入" : "未写")\(scroll.tableChanged ? " · 表变" : "")")
                } else {
                    Text(verbatim: "还没有 commit 记录（进入会话后产生）")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: "滚动（ChatScrollAuthority）")
            } footer: {
                Text(verbatim: "统计对象是 commit 本身（含键盘/inset 变化）；只改 inset/offset 但没有真正写 offset 时不会计入「实际写 offset」。")
            }

            Section {
                if health.recentRows.isEmpty {
                    Text(verbatim: "还没有行样本（进入会话、生成 RowTable 后产生）")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(health.recentRows.reversed().enumerated()), id: \.offset) { _, r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(verbatim: r.kind).font(.system(size: 11, weight: .semibold, design: .monospaced))
                                Text(verbatim: r.id).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(verbatim: "\(String(format: "%.1f", r.height)) pt")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                            }
                            HStack(spacing: 8) {
                                Text(verbatim: "\(r.chars) 字")
                                Text(verbatim: r.reused ? "复用" : "新量")
                                    .foregroundStyle(r.reused ? .green : .orange)
                                Text(verbatim: "gen=\(r.gen)")
                                Text(verbatim: String(format: "+%.1fs", r.t))
                            }
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(verbatim: "当前行表末尾 \(health.recentRows.count) 行（新→旧，最多 50 行）")
            } footer: {
                Text(verbatim: "行高直接取 RowTable.heights；复用/新量来自本次帮助该行选排版的 Diagnostics。")
            }

            Section {
                Button("重新导出 render-health.json") {
                    health.writeNow()
                    copied = false
                }
                Button("复制 JSON 到剪贴板") {
                    UIPasteboard.general.string = health.jsonString()
                    copied = true
                }
                if copied {
                    Text(verbatim: "已复制").font(.footnote).foregroundStyle(.green)
                }
                Text(verbatim: health.healthFileURL.lastPathComponent + " → \(health.healthFileURL.path)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                DisclosureGroup("查看 JSON 原文", isExpanded: $showJSON) {
                    Text(verbatim: health.jsonString())
                        .font(.system(size: 9, design: .monospaced))
                        .textSelection(.enabled)
                }
            } header: {
                Text(verbatim: "导出")
            } footer: {
                Text(verbatim: "schema 2：新渲染链路计数（rows / tableBuilds / tablePatches / measurements / cacheHit / lastScroll 等）。")
            }
        }
        .navigationTitle(String(localized: "render_diagnostics"))
        .onReceive(timer) { _ in tick &+= 1 }   // 1s 刷新（观察计数器增长）
        .onAppear { health.writeNow() }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(verbatim: title).font(.system(size: 13))
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
