//
//  HeightStore.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P2 · 高度服务 第 2/3 层：生产/存储]
//
//  内存高度存储。键 = **item 标识 + 指纹**，值 = `HeightPlan`。
//
//  与旧 `MessageHeightCache` / `MessageListLayout` 的三处本质差别：
//   ① **按身份 + 指纹存**，不按行号存 ⇒ 插入/删除不会错位，内容变了自然 miss；
//   ② `invalidate(item:)` 是**真删除**（下次查 nil），不是"降级成低优先级条目"
//      —— 降级条目仍会被读到并当真值，于是"内容变了"在高度侧不可见（旧 bug）；
//   ③ 等级闸门是**显式**的：`HeightSource.rank` 低不得覆盖高，唯一例外是新的 measured。
//
//  线程：`@MainActor`。布局/测量/失效都在主线程，跨 actor 传递没有收益，只会引入 hop。
//  零持久化：落盘是上层（`ItemHeightMemory` 那条链）的事，本类只负责内存语义。
//

import CoreGraphics
import Foundation

/// 诊断快照。
///
/// 刻意**不是** `Sendable`：`AnyHashable` 不满足 Sendable（stdlib 未标注），
/// 而这里装的是 item 身份。快照只在 `@MainActor` 上下文的日志/dump 里用，不外传。
public struct HeightStoreSnapshot {
    public struct Entry {
        public let item: AnyHashable
        public let fingerprint: HeightFingerprint
        public let plan: HeightPlan
    }
    public let entries: [Entry]

    public var count: Int { entries.count }
}

@MainActor
public final class HeightStore: HeightStoring {

    /// item → (指纹 → plan)。
    /// 二级字典而不是扁平 `[复合键: plan]`：`invalidate(item:)` 需要 O(1) 删掉一个 item 的**全部**指纹，
    /// 扁平结构只能全表扫描。查询成本两者都是 O(1)。
    private var storage: [AnyHashable: [HeightFingerprint: HeightPlan]] = [:]

    /// 提交被拒绝的次数（诊断用：出现持续增长说明有生产者等级比实测还高，或调用方在乱写）。
    public private(set) var rejectedCommitCount: Int = 0

    public init() {}

    // MARK: - 查

    public func plan(for item: AnyHashable, fingerprint: HeightFingerprint) -> HeightPlan? {
        storage[item]?[fingerprint]
    }

    /// 该 item 是否**有任何**条目（任意指纹）。调试/断言用。
    public func hasPlan(for item: AnyHashable) -> Bool {
        guard let byFingerprint = storage[item] else { return false }
        return !byFingerprint.isEmpty
    }

    // MARK: - 写

    /// 幂等提交。等级闸门：
    /// · 无旧值 ⇒ 接受；
    /// · `plan.source == .measured` ⇒ **总是**接受（实测是唯一能纠正任何旧值的来源）；
    /// · 否则要求 `new.rank >= old.rank`（同级刷新允许；低等级一律拒绝）。
    ///
    /// 拒绝时不会破坏旧值，只把 `rejectedCommitCount` +1。
    public func commit(_ plan: HeightPlan, for item: AnyHashable) {
        let existing = storage[item]?[plan.fingerprint]
        if let existing, !Self.mayOverride(new: plan, old: existing) {
            rejectedCommitCount += 1
            return
        }
        storage[item, default: [:]][plan.fingerprint] = plan
    }

    /// 等级闸门（纯函数，便于单测与文档化）。
    static func mayOverride(new: HeightPlan, old: HeightPlan) -> Bool {
        if new.source == .measured { return true }        // 实测无条件胜出
        if old.source == .measured { return false }       // 非实测不得覆盖实测
        return new.source.rank >= old.source.rank
    }

    /// 实测入口。对账（`HeightReconciler`）判 `shouldCommit` 后调这里。
    public func recordMeasured(item: AnyHashable, fingerprint: HeightFingerprint, height: CGFloat) {
        commit(HeightPlan(fingerprint: fingerprint,
                          height: height,
                          source: .measured,
                          provisional: false),
               for: item)
    }

    // MARK: - 失效

    /// 真删除：该 item 的**所有**指纹一起移除 ⇒ 下次 `plan(for:fingerprint:)` 必为 nil。
    /// 这就是与旧"降级"语义的分界：宁可退化成"没有高度、等测量"，也不留一个不可信的旧值。
    public func invalidate(item: AnyHashable) {
        storage.removeValue(forKey: item)
    }

    public func clearAll() {
        storage.removeAll(keepingCapacity: false)
        rejectedCommitCount = 0
    }

    // MARK: - 诊断

    public func snapshot() -> HeightStoreSnapshot {
        var entries: [HeightStoreSnapshot.Entry] = []
        entries.reserveCapacity(storage.count)
        for (item, byFingerprint) in storage {
            for (fingerprint, plan) in byFingerprint {
                entries.append(.init(item: item, fingerprint: fingerprint, plan: plan))
            }
        }
        return HeightStoreSnapshot(entries: entries)
    }

    /// 该 item 的条目数（诊断：应恒 ≤ 少数几个指纹，持续增长说明指纹里的内容键不稳定）。
    public func planCount(for item: AnyHashable) -> Int {
        storage[item]?.count ?? 0
    }
}