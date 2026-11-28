//
//  HeightPipeline.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 唯一写入通道。两条闸门，顺序固定（见 README）。
//  H1 只提供实现与单测入口；接进真实写入点是 H3。
//

import UIKit

final class HeightPipeline: @unchecked Sendable {
    static let shared = HeightPipeline()
    private let store = RowHeightStore.shared

    /// 手势期（拖动/惯性）⇒ 收缩只写 candidate，settle 再提升。
    private(set) var isGestureActive = false
    func setGestureActive(_ active: Bool) { isGestureActive = active }

    enum Decision { case accept(replace: Bool), reject(String) }

    /// 闸门判定（纯函数，便于单测）。
    /// 顺序：① 状态闸门 ② 身份闸门。
    func decide(existing: RowHeight?, new: CGFloat, source: RowHeightSource,
                fingerprint: HeightFingerprint, isStreaming: Bool) -> Decision {
        guard new.isFinite, new > 0 else { return .reject("nonfinite") }

        if isStreaming {
            // 流式期首写（还没有条目）：放行，否则整行没有高度。
            guard let e = existing else { return .accept(replace: true) }
            // 流式期：只允许引擎实测，且不得变矮（估算/预演一律拒）。
            guard source == .engine else { return .reject("streaming-not-engine") }
            if new < e.committed - 0.5 { return .reject("streaming-shrink") }
            return .accept(replace: false)
        }

        guard let e = existing else { return .accept(replace: true) }

        if e.fingerprint == fingerprint {
            if source < e.source { return .reject("rank-lower") }
            // 同档收缩：只拦「终态权威值被打矮」（v3 §4.6 的原意），
            // 不拦"流式结束后合法变矮"——后者由旧契约测试守着。
            if source == e.source, new < e.committed - 0.01 {
                return e.cause == .final ? .reject("terminal-shrink") : .accept(replace: false)
            }
            return .accept(replace: false)
        }
        // 指纹不同：内容变了，旧值不成立
        return .accept(replace: true)
    }

    /// 统一提交。返回是否真正写入。
    @discardableResult
    func commit(key: HeightItemKey, height: CGFloat, source: RowHeightSource, cause: HeightCause,
                fingerprint: HeightFingerprint, isStreaming: Bool) -> Bool {
        let existing = store.height(for: key)
        let d = decide(existing: existing, new: height, source: source,
                       fingerprint: fingerprint, isStreaming: isStreaming)
        switch d {
        case .reject(let why):
            HeightDiagnostics.shared.noteRejected(why)
            return false
        case .accept:
            store.setCandidate(height, source: source, cause: cause, fingerprint: fingerprint, for: key)
            return true
        }
    }

    /// settle：提升候选值；调用方按返回的 delta 做位移补偿（§4.8）。
    @discardableResult
    func settle() -> [HeightDelta] {
        store.promoteCandidates()
    }
}

// MARK: - 闸门②：rank 守卫（2026-11-28 收敛为唯一实现）

/// 闸门② 的**唯一实现**。此前它在两处各写了一遍：
/// `MessageListLayout.setEntry`（按 HeightSource 比 rank）与
/// `MessageHeightCache.set`（按 Cache.Source 比 rank）——删一处等于没删，行为随调用路径漂移。
/// 现在两处都调这里，语义只有一份。
enum RankGate {
    /// - Parameters:
    ///   - existingRank: 现有条目的等级（无条目传 nil）
    ///   - newRank: 本次写入的等级
    ///   - isStale: 现有条目是否已过期（内容变了 ⇒ 等级不设防）
    static func allowsWrite(existingRank: Int?, newRank: Int, isStale: Bool) -> Bool {
        guard let old = existingRank, !isStale else { return true }   // 无条目 / 已过期 ⇒ 放行
        return newRank >= old                                          // 同等级或更高才可写
    }
}


// MARK: - H3 搬家期：precalc 路径的判定入口

extension HeightPipeline {
    /// **搬家期**：判定权在这里，实现暂时委托 `RankGate`（行为零变化）。
    /// 下一步把真逻辑填进来时，只改这里，不动调用点。
    ///
    /// 本路径 2026-11-28 从 `MessageListLayout:743/1058` 搬来，行为等价；
    /// 若首帧占位异常，先看这里。
    static func precalcDecision(existingRank: Int?, newRank: Int, isStale: Bool) -> Bool {
        RankGate.allowsWrite(existingRank: existingRank, newRank: newRank, isStale: isStale)
    }
}
