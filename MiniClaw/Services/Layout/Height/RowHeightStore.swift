//
//  RowHeightStore.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 唯一高度存储。内存镜像 + committed/candidate 双槽。
//  持久化（SQLite row_heights）在 H3 接入；H1 只做内存。
//

import UIKit

final class RowHeightStore: @unchecked Sendable {
    static let shared = RowHeightStore()

    private var entries: [HeightItemKey: RowHeight] = [:]
    private let lock = NSLock()

    /// 兜底计数：`prepare()` 拿不到值而用常量时必须 +1（可见兜底，不许静默）。
    private(set) var fallbackCount: Int = 0

    func height(for key: HeightItemKey) -> RowHeight? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    func noteFallback() {
        lock.lock(); defer { lock.unlock() }
        fallbackCount += 1
    }

    func resetFallbackCount() {
        lock.lock(); defer { lock.unlock() }
        fallbackCount = 0
    }

    /// 播种：无条件写入（estimated 起步），保证"已播种的 item 必有记录"。
    func seed(key: HeightItemKey, height: CGFloat, source: RowHeightSource, cause: HeightCause,
              fingerprint: HeightFingerprint) {
        lock.lock(); defer { lock.unlock() }
        if let old = entries[key], old.fingerprint == fingerprint, old.source > source { return }
        entries[key] = RowHeight(committed: height, candidate: nil, source: source,
                                 cause: cause, fingerprint: fingerprint, at: Date().timeIntervalSince1970)
    }

    /// 候选值：手势期只写它，不动 committed（`prepare()` 读不到变化）。
    func setCandidate(_ h: CGFloat, source: RowHeightSource, cause: HeightCause,
                      fingerprint: HeightFingerprint, for key: HeightItemKey) {
        lock.lock(); defer { lock.unlock() }
        guard var e = entries[key] else { return }
        if e.fingerprint != fingerprint {
            // 指纹变了：旧值直接作废，按新内容替换
            e = RowHeight(committed: h, candidate: nil, source: source, cause: cause,
                          fingerprint: fingerprint, at: Date().timeIntervalSince1970)
            entries[key] = e
            return
        }
        let isGesture = HeightPipeline.shared.isGestureActive
        if isGesture { e.candidate = h; e.source = max(e.source, source); e.cause = cause; entries[key] = e }
        else { e.committed = h; e.candidate = nil; e.source = max(e.source, source); e.cause = cause; entries[key] = e }
    }

    /// settle 时把 candidate 提升为 committed，返回真正发生的变化。
    @discardableResult
    func promoteCandidates() -> [HeightDelta] {
        lock.lock(); defer { lock.unlock() }
        var out: [HeightDelta] = []
        for (k, e) in entries {
            guard let c = e.candidate, abs(c - e.committed) > 0.01 else { continue }
            out.append(HeightDelta(key: k, old: e.committed, new: c))
            entries[k]?.committed = c
            entries[k]?.candidate = nil
        }
        return out
    }

    func invalidate(for key: HeightItemKey, reason: HeightCause) {
        lock.lock(); defer { lock.unlock() }
        guard var e = entries[key] else { return }
        e.source = .estimated
        e.cause = reason
        entries[key] = e
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll(keepingCapacity: true)
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }
}
