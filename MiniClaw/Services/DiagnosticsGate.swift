import Foundation

/// [阶段 5] 诊断探针总闸：**默认关**，只在 DEBUG 且显式打开时启用。
///
/// 背景（基线 §5）：M5/M6/M6b/M7/M7b/M14/M19/M20 等探针此前在 DEBUG 包里**默认常开**，
/// 部分位于赋值/缓存/布局热路径（每个 token、每次 render、每个 layout pass 都会累加），
/// 既是卡顿来源，也让日志噪音淹没真正需要看的不变量。
///
/// 打开方式（任一）：
///   · 环境变量 `MINICLAW_DIAGNOSTICS=1`（真机一次性诊断）
///   · `ScrollMetricsRecorder.shared.isEnabled`（既有滚动哨兵的 DEBUG 开关）
///
/// Release 恒 false —— 探针代码即便残留也不参与运行。
enum DiagnosticsGate {
    static var isEnabled: Bool {
        #if DEBUG
        // [C1 补·2026-11-24] 先让录制器读一次哨兵，再判开关。
        // 不这么做的话，启动早期的探针（`MainThreadStallProbe.startIfNeeded` 在 App 启动时调）
        // 在哨兵还没被读取时拿到的是 `isEnabled == false` ⇒ 冷启动停顿探针**从来不会启动**，
        // 而 `[ColdStart]` 一行都不会出现（性能阶段要用的指标就凭空消失）。
        ScrollMetricsRecorder.shared.ensureEnabledChecked()
        if ProcessInfo.processInfo.environment["MINICLAW_DIAGNOSTICS"] == "1" { return true }
        return ScrollMetricsRecorder.shared.isEnabled
        #else
        return false
        #endif
    }
}
#if DEBUG
import QuartzCore

/// [阶段 3 · V6] 冷启动主线程停顿探针：启动后 3s 内每 8ms 打点，统计最大间隔。
/// 仅 `DiagnosticsGate.isEnabled` 时运行；结果用 `warn`（不受日志白名单限制）。
@MainActor
enum MainThreadStallProbe {
    /// 主线程 timer 每 8ms 打点，记录最大间隔与大停顿时刻；覆盖首帧前后（首帧前采样少，
    /// 首帧后可靠）。仅 `DiagnosticsGate.isEnabled` 时运行。
    private static var timer: Timer?
    private static var last: CFTimeInterval = 0
    private static var maxGap: CFTimeInterval = 0
    private static var samples = 0
    private static var started = false
    private static var origin: CFTimeInterval = 0
    private static var topGaps: [(offset: Double, gap: Double)] = []

    static func mark(_ name: String) {
        guard DiagnosticsGate.isEnabled, origin > 0 else { return }
        let offset = (CACurrentMediaTime() - origin) * 1000
        AppLogger.shared.warn("[ColdStart] mark \(name) @\(String(format: "%.0f", offset))ms", category: "ColdStart")
    }

    static func startIfNeeded(duration: TimeInterval = 3.0) {
        guard DiagnosticsGate.isEnabled, !started else { return }
        started = true
        last = CACurrentMediaTime()
        origin = last
        let deadline = last + duration
        timer = Timer.scheduledTimer(withTimeInterval: 0.008, repeats: true) { t in
            let now = CACurrentMediaTime()
            let gap = (now - last) * 1000
            if gap > maxGap { maxGap = gap }
            if gap > 32 {
                topGaps.append((offset: (now-origin)*1000, gap: gap))
                if topGaps.count > 8 { topGaps.removeFirst() }
            }
            samples += 1
            last = now
            if now >= deadline {
                t.invalidate()
                timer = nil
                let detail = topGaps.map { String(format: "@%.0fms→%.0fms", $0.offset, $0.gap) }.joined(separator: " ")
                AppLogger.shared.warn("[ColdStart] 冷启动主线程最大停顿=\(String(format: "%.1f", maxGap))ms samples=\(samples) 判据(V6<16ms)=\(maxGap < 16 ? "PASS" : "FAIL") 大停顿{\(detail)}",
                                      category: "ColdStart")
            }
        }
    }

    /// 首帧出现时打一个分界点（首帧前 timer 采样不足，仅作定位参考）。
    static func stopAtFirstFrame(_ name: String) {
        guard DiagnosticsGate.isEnabled, origin > 0 else { return }
        let offset = (CACurrentMediaTime() - origin) * 1000
        AppLogger.shared.warn("[ColdStart] 首帧出现 @\(String(format: "%.0f", offset))ms（首帧前 timer 采样=\(samples) maxGap=\(String(format: "%.1f", maxGap))ms）",
                              category: "ColdStart")
    }
}
#endif
