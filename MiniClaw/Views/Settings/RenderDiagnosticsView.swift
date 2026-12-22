//
//  RenderDiagnosticsView.swift
//  MiniClaw
//
//  [C1 · 2026-11-24] §10 的 App 内「渲染诊断」页（开发者选项进入）。
//
//  它和 `render-health.json` **用同一个数据源与同一个序列化函数**（`RenderHealth.jsonString()`），
//  所以"页面看到的"和"你拉下来的文件"必然一致——这正是验收要求的那条。
//
//  页面四块：
//    ① 计数器（行数/测量次数/缓存命中率/最大偏差/代际/拒绝写入）
//    ② 最近 50 条 `[Row]`（异常时才有 warn 日志，这里全量列出便于定位）
//    ③ `render-health.json` 原文（可直接复制；也可点「重新导出」立刻落盘）
//    ④ 矩阵夹具状态（有没有矩阵会话、多少条消息）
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
                row("行数（最近一次快照）", "\(health.counters.rows)")
                row("测量次数（累计）", "\(health.counters.measurements)")
                row("缓存命中率", String(format: "%.1f%%（hit=%d miss=%d）",
                                       health.counters.cacheHitRate * 100,
                                       health.counters.cacheHit, health.counters.cacheMiss))
                row("最大偏差", String(format: "%.1f pt", health.counters.maxDelta))
                row("最大偏差行", health.counters.maxDeltaRow)
                row("滚动期测量", "\(health.counters.scrollMeasures)")
                row("延迟高度丢弃", "\(health.counters.scrollDrops)")
                row("被拒写入", "\(health.counters.writeRejected)（其中流式收缩 \(health.counters.streamShrinkRejected)）")
                row("流式代际", "\(health.currentGeneration)")
                row("帧采集", "\(health.counters.frameWindows) 窗口 / \(health.counters.frameSamples) 帧")
                row("掉帧", "\(health.counters.frameDrops)（最长帧间隔 \(String(format: "%.1f", health.counters.frameMaxGapMs))ms）")
                row("采集状态", FramePacer.shared.runningReason.map { "进行中：\($0)" } ?? "空闲")
            } header: {
                Text("计数器")
            } footer: {
                Text("代际落后数：尚未接线（D6 的另一半，需要假流式驱动验证后再启用），此页不显示伪值。")
            }

            Section {
                if health.recentRows.isEmpty {
                    Text("还没有行级样本（滚动或进入会话后产生）")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(health.recentRows.reversed().enumerated()), id: \.offset) { _, r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("\(r.kind)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                                Text(r.id).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(String(format: "%+.1f", r.delta))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(abs(r.delta) > 1 ? .orange : .secondary)
                            }
                            Text("plan=\(String(format: "%.1f", r.plan)) rendered=\(String(format: "%.1f", r.rendered)) prov=\(r.prov) cache=\(r.cache) gen=\(r.gen)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("最近 \(health.recentRows.count) 条 [Row]（新→旧）")
            }

            if !health.frameWindows.isEmpty {
                Section {
                    ForEach(Array(health.frameWindows.enumerated()), id: \.offset) { _, w in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(w.reason)").font(.system(size: 12, weight: .semibold))
                            Text(String(format: "%.2fs / %d 帧 / %.1f fps / 掉帧 %d / 最长 %.1fms / 直方图 %@",
                                        w.seconds, w.frames, w.fps, w.drops, w.maxGapMs,
                                        w.histogram.map(String.init).joined(separator: "/")))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("最近帧采集窗口（新→旧）")
                }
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
                    Text("已复制").font(.footnote).foregroundStyle(.green)
                }
                Text(health.healthFileURL.lastPathComponent + " → \(health.healthFileURL.path)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                DisclosureGroup("查看 JSON 原文", isExpanded: $showJSON) {
                    Text(health.jsonString())
                        .font(.system(size: 9, design: .monospaced))
                        .textSelection(.enabled)
                }
            } header: {
                Text("导出")
            }

            Section {
                matrixStatusRows
            } header: {
                Text("矩阵夹具")
            } footer: {
                Text("逐块类型/状态的完整统计用 tools/matrix_coverage.sh 读测试库；这里只看会话在不在、有多少条。")
            }
        }
        .navigationTitle(String(localized: "render_diagnostics"))
        .onReceive(timer) { _ in tick &+= 1 }   // 1s 刷新（观察计数器增长）
        .onAppear { health.writeNow() }
    }

    @ViewBuilder
    private var matrixStatusRows: some View {
        #if DEBUG
        if let id = FixtureHarness.matrixSessionID as UUID?,
           let session = SessionManager.shared.session(id: id) {
            row("矩阵会话", session.title)
            row("消息数", "\(session.messages.count)")
            row("夹具开关", FixtureHarness.isActive ? "已生效（哨兵存在）" : "未生效（无哨兵）")
        } else {
            row("矩阵会话", "不存在")
            Text("用 matrix:true 跑一次夹具即可造出（`tools/capture_fixture.sh … '{\"matrix\":true,…}'`）")
                .font(.footnote).foregroundStyle(.secondary)
        }
        #else
        row("矩阵会话", "Release 构建不含夹具")
        #endif
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}