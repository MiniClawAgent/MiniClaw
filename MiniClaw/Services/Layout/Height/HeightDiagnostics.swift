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

    /// 差异归类。`cls=unknown` 是失败判据统计口径（H1 门槛：<10%）。
    static func classify(old: CGFloat, new: CGFloat, isStreaming: Bool) -> String {
        let d = new - old
        if abs(d) <= 1 { return "ok" }
        if isStreaming { return "trim" }              // 流式期未 trim 的偏高值，属预期
        if abs(d) > 8 { return "unknown" }
        return "minor"
    }

    func recordShadow(key: HeightItemKey, fingerprint: HeightFingerprint,
                      old: CGFloat, new: CGFloat, isStreaming: Bool, ms: Double,
                      legacySource: String = "-") {
        let cls = Self.classify(old: old, new: new, isStreaming: isStreaming)
        lock.lock()
        shadowCount += 1
        if cls == "unknown" { unknownClassCount += 1 }
        if samples.count < 200 { samples.append((cls, abs(new - old))) }
        lock.unlock()

        #if DEBUG
        let d = new - old
        AppLogger.shared.info(
            String(format: "[HeightShadow] key=%@/%d fp=%04x stream=%d src=%@ old=%.1f new=%.1f d=%+.1f cls=%@ ms=%.2f",
                   String(key.item.prefix(24)), key.widthKey,
                   UInt16(truncatingIfNeeded: fingerprint.contentHash),
                   isStreaming ? 1 : 0, legacySource, old, new, d, cls, ms),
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
