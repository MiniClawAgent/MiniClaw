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

    // ── 持久化（H2.5）───────────────────────────────────────────────
    // 复用既有 `item_heights(item_key,width,height)` 表：键写成 `"<item>|<widthKey>"`。
    // v3 §7 原计划新建 `row_heights`（带 source/fingerprint/cause），这里先复用旧表，
    // 偏差见 D-007；H4 迁移表结构时一并带上。
    private var pendingFlush: [HeightItemKey: CGFloat] = [:]
    private var flushScheduled = false
    private let flushQueue = DispatchQueue(label: "miniclaw-rowheight-flush", qos: .utility)

    /// 冷启动预载：把上次学到的 committed 值灌进内存，避免 `prepare()` 先于播种落兜底。
    func preload() {
        let rows = SQLiteStore.shared.loadItemHeights()
        guard !rows.isEmpty else { return }
        lock.lock()
        var purged = 0
        for r in rows {
            // 新键格式 = "b:<uuid>:<uuid>" / "h:<uuid>" / "f:<uuid>" / "w:<uuid>"（3 段以内）
            // 旧格式（contentKey）带 ":<字符数>:f13.0"，段数 >= 5 ⇒ 一律不认
            if r.key.split(separator: ":").count > 3 { purged += 1; continue }
            // 兼容两种历史写法：`<item>|<w>` 与纯 `<item>`（width 在独立列）。
            let item: String
            if let sep = r.key.lastIndex(of: "|"),
               Int(r.key[r.key.index(after: sep)...]) != nil {
                item = String(r.key[r.key.startIndex..<sep])
            } else {
                item = r.key
            }
            let key = HeightItemKey(item: item, widthKey: r.width)
            if entries[key] == nil {
                entries[key] = RowHeight(committed: r.height, candidate: nil, source: .prewarm,
                                         cause: .seed, fingerprint: HeightFingerprint(contentHash: 0,
                                                                                     layoutSignature: 0,
                                                                                     attachmentShape: "0"),
                                         at: 0)
            }
        }
        lock.unlock()
        if purged > 0 {
            AppLogger.shared.info("[HeightStore] purgeLegacyKeys=\(purged)", category: "Cache", subsystem: "Height")
        }
        let sample = rows.prefix(3).map { "\($0.key)|w\($0.width)|h\(Int($0.height))" }.joined(separator: " ; ")
        AppLogger.shared.info("[HeightStore] preload rows=\(rows.count) entries=\(count) sample=\(sample)", category: "Cache", subsystem: "Height")
    }

    /// ⚠️ 调用方**必须已持有 `lock`**：`NSLock` 不可重入，持锁再锁会直接死锁
    /// （真机实测：首帧首次写入即卡死，App 无崩溃但不再出日志）。
    private func scheduleFlushLocked() {
        guard !flushScheduled else { return }
        flushScheduled = true
        flushQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let batch = self.pendingFlush
            self.pendingFlush.removeAll(keepingCapacity: true)
            self.flushScheduled = false
            self.lock.unlock()
            guard !batch.isEmpty else { return }
            SQLiteStore.shared.saveItemHeights(batch.map { (key: $0.key.item,
                                                           width: $0.key.widthKey,
                                                           height: $0.value) })
            // [F22-A] 落盘后立刻查库，确认写路径真的写进去了
            let rowsInDB = SQLiteStore.shared.loadItemHeights().count
            AppLogger.shared.warn("[TableStore] wrote=\(batch.count) rowsInDB=\(rowsInDB)", category: "Height")
        }
    }

    /// 兜底计数：`prepare()` 拿不到值而用常量时必须 +1（可见兜底，不许静默）。
    private(set) var fallbackCount: Int = 0
    /// [H2] 同键不同指纹的写入次数（>0 才说明"键里缺 chrome/宽度"是真风险）
    private(set) var keyConflicts: Int = 0
    /// [H2] 同键、同内容，仅排版签名（含宽度）不同而被覆盖的次数 ⇒ 旋转/改宽的抖动强度
    private(set) var widthThrash: Int = 0

    /// 读：**必须校验宽度**。宽度不符 ⇒ 返回 nil（视作 miss），由调用方回落 legacy 并重新入队测量。
    /// 宁可这次不用 store，也不能拿别的宽度下测的高度排本帧。
    func height(for key: HeightItemKey, expectedWidth: Int) -> RowHeight? {
        lock.lock(); defer { lock.unlock() }
        guard let r = entries[key], r.widthKey == expectedWidth else { return nil }
        return r
    }

    func height(for key: HeightItemKey) -> RowHeight? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    /// [H2 · J0] 存在性检查（不复制值）：用于在 **读开关关闭** 时也能统计 store 覆盖率，
    /// 否则 J0 只能在开关打开后判定，而"J0 不过不许进 S3"就永远无法满足。
    func has(key: HeightItemKey) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries[key] != nil
    }

    /// [H2 · J0] 该 key 的值的**来源**（nil = 无值）。J0 只认 `.engine`（新测量链产出），
    /// mirror/ct/estimated 都不能算——否则 J0 证明的是"镜像没抄错"，不是"新链能独立供给"。
    /// [H4] 与 MessageListLayout.fnv8 同算法，便于日志对齐
    static func fnv8(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(format: "%08x", UInt32(truncatingIfNeeded: h))
    }

    func sourceOf(key: HeightItemKey) -> RowHeightSource? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]?.source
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
        // [H2] 冲突只算 **engine vs engine**：prewarm→engine 是设计内升级、engine→prewarm 被 rank 挡住，
        // 两者都不计。原口径会把每次覆盖都算冲突 ⇒ 永远不可能归零 ⇒ 判据不可满足（度量错误，非放宽）。
        if let old = entries[key], old.source == .engine, source == .engine,
           old.fingerprint != fingerprint {
            if old.fingerprint.contentHash == fingerprint.contentHash,
               old.fingerprint.attachmentShape == fingerprint.attachmentShape {
                widthThrash += 1
            } else {
                keyConflicts += 1
            }
        }
        // [D1] rank 简化：引擎值永远覆盖；非引擎值只能在"无条目"或"已有非引擎值"时写
        // [F24] 占位**永不得覆盖引擎值**（与注释里的 rank 口径一致）。此前只在指纹相同才挡，
        // 而镜像用的指纹与引擎不同 ⇒ 占位照样写回库，冷启动读到的就是 legacy 值（实测差 138pt）。
        if let old = entries[key], source != .engine, old.source == .engine {
            return
        }
        if let old = entries[key], old.fingerprint == fingerprint {
            let newIsEngine = (source == .engine)
            let oldIsEngine = (old.source == .engine)
            if !newIsEngine && oldIsEngine { return }   // 占位不得覆盖引擎
        }
        // [H4 · 覆盖瞬间] 镜像/prewarm 被 engine 覆盖时打一行：这是"行变矮"最直接的解释
        if let old = entries[key], source == .engine, old.source != .engine,
           abs(old.committed - height) > 0.5 {
            AppLogger.shared.info(
                String(format: "[Mirror→Engine] hkey=%@ legacy=%.1f engine=%.1f d=%+.1f from=%@",
                       Self.fnv8(String(describing: key)),
                       old.committed, height, height - old.committed, "\(old.source)"),
                category: "Height", subsystem: "Height")
        }
        entries[key] = RowHeight(committed: height, candidate: nil, source: source,
                                 cause: cause, fingerprint: fingerprint,
                                 at: Date().timeIntervalSince1970, widthKey: key.widthKey)
        pendingFlush[key] = height
        scheduleFlushLocked()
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
        let isGesture = false   // [D] 旧管线已删除；手势态由 F 阶段的新实现承担
        if isGesture { e.candidate = h; e.source = max(e.source, source); e.cause = cause; entries[key] = e }
        else { e.committed = h; e.candidate = nil; e.source = max(e.source, source); e.cause = cause; entries[key] = e
               pendingFlush[key] = h; scheduleFlushLocked() }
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
