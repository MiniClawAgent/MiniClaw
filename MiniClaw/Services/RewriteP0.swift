#if DEBUG
import Foundation
import UIKit

/// [P0 · 观测闸门] 会话引擎重写观测层。
///
/// 约束（方案 §5 P0）：只观测，不改返回值/几何/状态；DEBUG + 环境变量 `MINICLAW_REWRITE_P0=1`
/// 才输出，Release 恒关；回滚 = 去掉调用点或本文件。
///
/// 输出：
/// - `[P0] inv`    帧和 vs totalHeight（I1）
/// - `[P0] bottom` 最后一行底边相对可视底/遮挡区（I4 算术近似）
/// - `[P0] row`    逐行 plan 高度采样（I2 前置数据）
enum RewriteP0 {
    /// 两种开启方式（2026-11-24 追加文件开关，便于在真机上点图标启动时也能观察）：
    /// 1. 启动环境变量 `MINICLAW_REWRITE_P0=1`（自动化脚本用）；
    /// 2. 标记文件 `Documents/MiniClaw/logs/.p0-on`（放上即开、删掉即关，重启 App 生效）。
    /// Release 恒关：整个文件都在 `#if DEBUG` 里。
    static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["MINICLAW_REWRITE_P0"] == "1" { return true }
        let flag = AppLogger.shared.logsDirectory.appendingPathComponent(".p0-on").path
        return FileManager.default.fileExists(atPath: flag)
    }()
    private static let logger = AppLogger(category: "RewriteP0")

    static func event(_ name: String, _ fields: [(String, String)]) {
        guard isEnabled else { return }
        let body = fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
        logger.warn("[P0] \(name) \(body)")
    }

    static func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    // MARK: - I2 对账统计（P3c）
    // 注：仅主线程（布局/提交）调用；`nonisolated(unsafe)` 是对 Swift 6 全局可变状态的显式声明。
    nonisolated(unsafe) private static var reconCount = 0
    nonisolated(unsafe) private static var reconAbsSum: CGFloat = 0
    nonisolated(unsafe) private static var reconMax: CGFloat = 0
    nonisolated(unsafe) private static var reconOver1 = 0
    nonisolated(unsafe) private static var reconOver20 = 0

    /// 记录一次「计划高度 vs 屏上实测」的偏差（只在 P3a 的首次对账时调用）。
    static func reconcile(key: String, delta: CGFloat) {
        guard isEnabled else { return }
        reconCount += 1
        let a = abs(delta)
        reconAbsSum += a
        reconMax = max(reconMax, a)
        if a > 1 { reconOver1 += 1 }
        if a > 20 { reconOver20 += 1 }
        if reconCount % 10 == 0 {
            let mean = reconAbsSum / CGFloat(reconCount)
            event("reconΣ", [
                ("n", "\(reconCount)"),
                ("meanAbs", f(mean)),
                ("maxAbs", f(reconMax)),
                (">1pt", "\(reconOver1)"),
                (">20pt", "\(reconOver20)"),
            ])
        }
        event("recon", [("key", key), ("d", f(delta))])
    }
}
#endif