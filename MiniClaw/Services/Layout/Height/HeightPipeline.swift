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
