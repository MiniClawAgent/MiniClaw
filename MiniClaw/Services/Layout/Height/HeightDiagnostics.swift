//
//  HeightDiagnostics.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 影子对账与计数。只在 DEBUG 打日志，Release 只留计数。
//

import Foundation

final class HeightDiagnostics: @unchecked Sendable {
    static let shared = HeightDiagnostics()

    private let lock = NSLock()
    private(set) var shadowCount = 0
    private(set) var rejectedCount = 0
    private(set) var unknownClassCount = 0
    private var samples: [(String, Double)] = []

    func noteRejected(_ why: String) {
        lock.lock(); defer { lock.unlock() }
        rejectedCount += 1
    }

    /// 差异归类（**唯一判定处**，别在别处散落 if/else）。
    ///
    /// 分类维度 = 「基线口径」×「差值大小」：
    /// - `src=ct`（CT 快路径，已知偏矮）：按字符数分 `ct_short`(≤800) / `ct_long`(>800)。
    ///   **这一类不吃 H1 判据**——基线本身偏矮，|d| 大是预期，不是缺陷。
    /// - `src=measured_trimmed`（终态 trim 后实测，与新口径同源）：按 8pt 分 `trim_minor` / `trim_long`。
    ///   **H1 判据只认这一类**：`trim_long` 占比即 `|d|>8pt(measured_trimmed)`。
    /// - `src=estimated`：`est_short` / `est_long`（同样不进判据，基线是估算）。
    /// - 其余/缺省：`unknown`——**只有归不进上面任何一类才算**，正常应为 0。
    static func classify(old: CGFloat, new: CGFloat, isStreaming: Bool,
                         legacySource: String = "-", chars: Int = 0) -> String {
        let d = abs(new - old)
        switch legacySource {
        case "ct":
            return chars > 800 ? "ct_long" : "ct_short"
        case "measured_trimmed":
            return d > 8 ? "trim_long" : "trim_minor"
        case "estimated":
            return chars > 800 ? "est_long" : "est_short"
        default:
            return "unknown"
        }
    }

    func recordShadow(key: HeightItemKey, fingerprint: HeightFingerprint,
                      old: CGFloat, new: CGFloat, isStreaming: Bool, ms: Double,
                      legacySource: String = "-", chars: Int = 0, lines: Int = 0,
                      trigger: String = "plaf") {
        let cls = Self.classify(old: old, new: new, isStreaming: isStreaming,
                                legacySource: legacySource, chars: chars)
        lock.lock()
        shadowCount += 1
        if cls == "unknown" { unknownClassCount += 1 }
        if samples.count < 200 { samples.append((cls, abs(new - old))) }
        lock.unlock()

        #if DEBUG
        let d = new - old
        AppLogger.shared.info(
            String(format: "[HeightShadow] key=%@/%d fp=%04x stream=%d src=%@ trig=%@ chars=%d lines=%d old=%.1f new=%.1f d=%+.1f cls=%@ ms=%.2f",
                   String(key.item.prefix(24)), key.widthKey,
                   UInt16(truncatingIfNeeded: fingerprint.contentHash),
                   isStreaming ? 1 : 0, legacySource, trigger, chars, lines, old, new, d, cls, ms),
            category: "Cache", subsystem: "Height")
        #endif
    }

    var unknownRatio: Double {
        lock.lock(); defer { lock.unlock() }
        guard shadowCount > 0 else { return 0 }
        return Double(unknownClassCount) / Double(shadowCount)
    }

    var summary: String {
        lock.lock(); defer { lock.unlock() }
        let unknown = String(format: "%.1f%%", shadowCount > 0 ? Double(unknownClassCount) / Double(shadowCount) * 100 : 0)
        let median = samples.map(\.1).sorted().dropFirst(samples.count / 2).first.map { String(format: "%.1f", $0) } ?? "-"
        return "shadow=\(shadowCount) unknown=\(unknown) rejected=\(rejectedCount) median|d|=\(median)"
    }
}
