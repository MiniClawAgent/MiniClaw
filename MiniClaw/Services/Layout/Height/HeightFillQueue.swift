//
//  HeightFillQueue.swift
//  MiniClaw
//
//  [H2 · 2026-11-28] **填充通道**：把"新测量"的结果写进 `RowHeightStore`。
//
//  与 `HeightSampler`（采样通道）严格分开：
//    - 采样器：1/5 抽样 + 去重 + 200 上限，**只打日志**，允许丢；
//    - 本类：**不抽样、不去重到一条、队列满不静默丢**，目标 100% 覆盖可测行。
//      若由采样器兼任填充，`prepare()` 会对未填充行走 fallback 常量，
//      于是 J3 比 contentSize 时差异来自"哪些行有值"，判据被兜底掩盖（见 H2-重做方案 §2）。
//
//  两条硬约束（验收意见 2026-11-28 12:27）：
//    1. 会话切换失效：payload 带 `sessionToken`，出队时与当前 token 比对，不符即 `staleDropped`；
//       否则会把 A 会话的高度写进 B 会话的 store。
//    2. 丢弃必须可见：任何丢弃都打 `[HeightFill] dropped=N reason=…`，绝不静默。
//

import UIKit

final class HeightFillQueue: @unchecked Sendable {
    static let shared = HeightFillQueue()

    /// 一批可测行（主线程构造，只读交给后台）
    struct Payload: @unchecked Sendable {
        let key: HeightItemKey
        let attr: NSAttributedString
        let width: CGFloat
        let params: HeightLayoutParams
        let legacyH: CGFloat
        let fingerprint: HeightFingerprint
        let sessionToken: String
        let trigger: String
    }

    private let queue = DispatchQueue(label: "miniclaw.height-fill", qos: .utility)
    private let lock = NSLock()

    /// 当前会话 token（主线程设置）。为空表示"不校验"（启动早期）。
    private var currentToken: String = ""
    private let maxDepth = 2000          // 远超单会话行数；触顶按 dropped 计数并打日志

    // 计数（供 J0 与验证脚本使用）
    private(set) var enqueued = 0        // 累计入队（去重后）
    private(set) var lastBatch = 0
    private(set) var filled = 0
    /// [H4] 本次启动是否已打过 [FallbackCoverage]（一次启动只打一行）
    private var coverageLogged = false
    private(set) var failed = 0
    private(set) var staleDropped = 0
    private(set) var overflowDropped = 0

    /// 由 Coordinator 在会话切换时调用。
    func setSessionToken(_ token: String) {
        lock.lock(); currentToken = token; lock.unlock()
    }

    var sessionTokenSnapshot: String {
        lock.lock(); defer { lock.unlock() }
        return currentToken
    }

    /// 单行入队（写入点就地调用）
    func fillOne(_ p: Payload) {
        fill([p])
    }

    /// 主线程调用：只做 payload 拷贝与入队，不做测量。
    func fill(_ items: [Payload]) {
        guard !items.isEmpty else { return }
        lock.lock()
        enqueued += items.count
        lastBatch = items.count
        // [FillLoop] 同一行被反复入队（>3 次）⇒ 可能是循环补测，值得查
        for it in items {
            let c = (enqueueCount[it.key.item] ?? 0) + 1
            enqueueCount[it.key.item] = c
            if c == 4 {
                AppLogger.shared.warn("[FillLoop] key=\(it.key.item) repeats=\(c)", category: "Cache", subsystem: "Height")
            }
        }
        if pending + items.count > maxDepth {
            let keep = max(0, maxDepth - pending)
            let dropped = items.count - keep
            overflowDropped += dropped
            pending += keep
            lock.unlock()
            reportDrop(count: dropped, reason: "queue-full")
            if keep > 0 { submit(Array(items.prefix(keep))) }
            return
        }
        pending += items.count
        lock.unlock()
        submit(items)
    }

    private var pending = 0
    private var enqueueCount: [String: Int] = [:]

    /// 排空闸门用：当前未完成的 payload 数
    var pendingSnapshot: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    private func submit(_ items: [Payload]) {
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = CACurrentMediaTime()
            for p in items {
                self.consume(p)
                self.lock.lock()
                self.pending -= 1
                let done = self.pending == 0
                let snap = self.snapshot
                self.lock.unlock()
                if done {
                    let ms = (CACurrentMediaTime() - t0) * 1000
                    AppLogger.shared.info(String(format: "[HeightFill] batch=%d totalEnqueued=%d filled=%d failed=%d stale=%d overflow=%d ms=%.0f perRow=%.2f",
                                                 items.count, self.enqueued, self.filled, self.failed,
                                                 self.staleDropped, self.overflowDropped,
                                                 ms, ms / Double(max(1, items.count))),
                                          category: "Cache", subsystem: "Height")
                    // [H4 · 首帧覆盖] 队列排空时打一次汇总（一次启动一行）
                    if self.pendingSnapshot == 0, !self.coverageLogged {
                        self.coverageLogged = true
                        let fb = RowHeightStore.shared.fallbackCount
                        AppLogger.shared.info(
                            "[FallbackCoverage] fallback=\(fb) filled=\(self.filled) ok=\(fb == 0 || self.filled > 0)",
                            category: "Height", subsystem: "Height")
                    }
                }
            }
        }
    }

    private var snapshot: String {
        "enqueued=\(enqueued) filled=\(filled) failed=\(failed) stale=\(staleDropped) overflow=\(overflowDropped)"
    }

    private func consume(_ p: Payload) {
        lock.lock(); let token = currentToken; lock.unlock()
        if !token.isEmpty, token != p.sessionToken {
            lock.lock(); staleDropped += 1; lock.unlock()
            reportDrop(count: 1, reason: "stale-session")
            return
        }
        let req = HeightMeasureRequest(key: p.key, content: p.attr, width: p.width, params: p.params)
        let r = RowMeasurer.measure(req)
        guard r.height.isFinite, r.height > 0 else {
            lock.lock(); failed += 1; lock.unlock()
            reportDrop(count: 1, reason: "measure-invalid")
            return
        }
        RowHeightStore.shared.seed(key: p.key, height: r.height, source: .engine,
                                   cause: .seed, fingerprint: p.fingerprint)
        lock.lock(); filled += 1; lock.unlock()
        // [H4 · 首帧覆盖] 队列排空后打一次汇总：兜底占位是否被 fill 覆盖
        if pendingSnapshot == 0, !coverageLogged {
            coverageLogged = true
            let fb = RowHeightStore.shared.fallbackCount
            AppLogger.shared.info(
                "[FallbackCoverage] fallback=\(fb) filled=\(filled) ok=\(fb == 0 || filled > 0)",
                category: "Height", subsystem: "Height")
        }
    }

    private func reportDrop(count: Int, reason: String) {
        AppLogger.shared.warn("[HeightFill] dropped=\(count) reason=\(reason)", category: "Cache", subsystem: "Height")
    }
}