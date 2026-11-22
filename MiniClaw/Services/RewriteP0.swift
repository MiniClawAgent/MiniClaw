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
    static let isEnabled: Bool = ProcessInfo.processInfo.environment["MINICLAW_REWRITE_P0"] == "1"
    private static let logger = AppLogger(category: "RewriteP0")

    static func event(_ name: String, _ fields: [(String, String)]) {
        guard isEnabled else { return }
        let body = fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
        logger.warn("[P0] \(name) \(body)")
    }

    static func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }
}
#endif