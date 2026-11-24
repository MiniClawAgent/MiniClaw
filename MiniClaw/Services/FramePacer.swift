//
//  FramePacer.swift
//  MiniClaw
//
//  [P1 · 2026-11-24] 帧间隔探针：回答"滚起来掉不掉帧"这个此前**没有任何指标**的问题。
//
//  为什么需要：`ScrollMetricsRecorder` 记的是 contentOffset 采样，不是**帧时长**；冷启动有
//  `MainThreadStallProbe`，滚动却没有对应物。性能阶段要"改前/改后对比"，必须先有帧数据。
//
//  设计边界：
//   · **只测不改**：不调整任何布局/滚动行为，只在 CADisplayLink 回调里累加；
//   · 按**窗口**采集（`start(reason:)` / `stop()`），不常开 —— 每帧一次回调本身也是开销，
//     只在"冷启动首帧后 3s"与"滚动测量窗口"里开；
//   · 结果同时进 `RenderHealth`（`render-health.json` + 诊断页），不另建文件/体系；
//   · 掉帧口径：以**期望帧间隔**为基准，`floor(实际间隔 / 期望) - 1` 计入掉帧数；
//     期望间隔取 `maximumFramesPerSecond`（60Hz 设备 = 16.67ms）。
//

import QuartzCore
import UIKit

@MainActor
final class FramePacer {
    static let shared = FramePacer()
    private init() {}

    /// 一次采集窗口的结果。
    struct Window: Codable {
        let reason: String
        let seconds: Double
        let frames: Int
        let drops: Int
        let maxGapMs: Double
        /// 帧间隔直方图（桶：≤1.5×期望、≤2×、≤3×、≤6×、>6×）。
        let histogram: [Int]
        var fps: Double { seconds > 0 ? Double(frames) / seconds : 0 }
    }

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var begunAt: CFTimeInterval = 0
    private var frames = 0
    private var drops = 0
    private var maxGapMs: Double = 0
    private var histogram = [0, 0, 0, 0, 0]
    private var reason = ""
    private(set) var isRunning = false

    private var expectedInterval: Double {
        let maxFPS = Double(UIScreen.main.maximumFramesPerSecond)
        return maxFPS > 0 ? 1.0 / maxFPS : 1.0 / 60.0
    }

    /// 开始一个采集窗口（重复调用只更新 reason，不重启）。
    func start(reason: String) {
        guard !isRunning else { return }
        self.reason = reason
        isRunning = true
        frames = 0
        drops = 0
        maxGapMs = 0
        histogram = [0, 0, 0, 0, 0]
        lastTimestamp = 0
        begunAt = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        defer { lastTimestamp = now }
        guard lastTimestamp > 0 else { return }
        let gap = now - lastTimestamp
        guard gap > 0 else { return }
        frames += 1
        let ms = gap * 1000
        if ms > maxGapMs { maxGapMs = ms }
        let ratio = gap / expectedInterval
        if ratio > 1.5 { drops += Int(ratio.rounded()) - 1 }
        switch ratio {
        case ..<1.5: histogram[0] += 1
        case ..<2: histogram[1] += 1
        case ..<3: histogram[2] += 1
        case ..<6: histogram[3] += 1
        default: histogram[4] += 1
        }
    }

    /// 结束窗口并落一条 `[Frame]` 日志、把结果喂给 `RenderHealth`。没有采样则返回 nil。
    @discardableResult
    func stop() -> Window? {
        guard isRunning else { return nil }
        link?.invalidate()
        link = nil
        isRunning = false
        let seconds = CACurrentMediaTime() - begunAt
        // 采样不足也要留痕：否则"探针没启动"和"跑了但没帧"在日志里长得一样。
        guard frames > 2, seconds > 0.05 else {
            AppLogger.shared.warn(String(format: "[Frame] reason=%@ 采样不足 frames=%d sec=%.2f（多为窗口期 app 不在前台 / display link 被暂停）",
                                         reason, frames, seconds),
                                  category: "RenderHealth")
            return nil
        }
        let w = Window(reason: reason, seconds: seconds, frames: frames, drops: drops,
                       maxGapMs: maxGapMs, histogram: histogram)
        AppLogger.shared.warn(String(format: "[Frame] reason=%@ sec=%.2f frames=%d fps=%.1f drops=%d maxGap=%.1fms hist=%@",
                                     w.reason, w.seconds, w.frames, w.fps, w.drops, w.maxGapMs,
                                     histogram.map(String.init).joined(separator: "/")),
                              category: "RenderHealth")
        RenderHealth.shared.noteFrameWindow(w)
        return w
    }

    /// 当前是否在采集（诊断页显示用）。
    var runningReason: String? { isRunning ? reason : nil }
}