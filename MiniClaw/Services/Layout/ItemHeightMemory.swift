//
//  ItemHeightMemory.swift
//  MiniClaw
//
//  [2026-11-21 阶段 3] item 级「实测高度」持久记忆。
//
//  背景：计划高度已覆盖终态正文块（测量服务），但用户气泡（w:）、头（h:）、尾（f:）
//  的高度由 SwiftUI/Kit 布局决定，没有独立测量器可复刻。因此改为「学习」：
//  把每次屏上实测到的 item 高度按 `contentKey + 宽度` 落盘，冷启动直接当种子，
//  使重进会话不再走估算→修正。
//
//  约束：
//   · 只在主线程使用（布局/种子都在主线程）；
//   · 写盘合并 1s 一次，失败不影响布局；
//   · 自身带版本号（`currentVersion`）：测量口径变化时递增，预载阶段清空旧值。
//

import Foundation
import UIKit

@MainActor
final class ItemHeightMemory {
    static let shared = ItemHeightMemory()

    private var cache: [String: CGFloat] = [:]
    private var pending: [String: CGFloat] = [:]
    private var flushScheduled = false
    private static let flushQueue = DispatchQueue(label: "miniclaw.itemheight.flush", qos: .utility)

    /// 口径版本：item 高度依赖渲染口径，变化时必须清空重学。
    private static let versionKey = "itemHeight.version"
    nonisolated static let currentVersion = 3   // [2026-11-25] 终态高度改为同源实测 ⇒ 旧学习值作废一次

    private init() {}

    private func storageKey(_ contentKey: String, width: CGFloat) -> String {
        "\(contentKey)|\(Int(width.rounded()))"
    }

    /// 冷启动预载（在首次布局前调用）。
    func preload() {
        let stored = UserDefaults.standard.integer(forKey: Self.versionKey)
        if stored != Self.currentVersion {
            SQLiteStore.shared.clearItemHeights()
            UserDefaults.standard.set(Self.currentVersion, forKey: Self.versionKey)
            AppLogger.shared.info("[ItemHeight] 口径版本 \(stored)→\(Self.currentVersion)，已清空旧值",
                                  category: "ChatList.Heights")
        }
        #if DEBUG
        let t0 = CFAbsoluteTimeGetCurrent()
        #endif
        let entries = SQLiteStore.shared.loadItemHeights()
        #if DEBUG
        let dt = (CFAbsoluteTimeGetCurrent()-t0)*1000
        if DiagnosticsGate.isEnabled {
            AppLogger.shared.warn("[ColdStart] item_heights 读库 \(Int(dt))ms rows=\(entries.count)", category: "ColdStart")
        }
        #endif
        guard !entries.isEmpty else { return }
        for e in entries {
            cache["\(e.key)|\(e.width)"] = e.height
        }
        AppLogger.shared.info("[ItemHeight] PRELOAD n=\(entries.count)", category: "ChatList.Heights")
    }

    /// 只读查询：命中返回 item 高度。
    func height(forKey contentKey: String, width: CGFloat) -> CGFloat? {
        cache[storageKey(contentKey, width: width)]
    }

    /// 记录一次实测（来自布局条目的最终高度）。
    func record(contentKey: String, width: CGFloat, height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        let key = storageKey(contentKey, width: width)
        if let old = cache[key], abs(old - height) < 0.5 { return }
        cache[key] = height
        pending[key] = height
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Self.flushQueue.asyncAfter(deadline: .now() + 1.0) {
            Task { @MainActor in
                let batch = ItemHeightMemory.shared.drain()
                guard !batch.isEmpty else { return }
                let entries = batch.compactMap { item -> (key: String, width: Int, height: CGFloat)? in
                    let parts = item.key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2, let width = Int(parts[1]) else { return nil }
                    return (key: String(parts[0]), width: width, height: item.value)
                }
                SQLiteStore.shared.saveItemHeights(entries)
                AppLogger.shared.info("[ItemHeight] FLUSH n=\(entries.count)", category: "ChatList.Heights")
            }
        }
    }

    private func drain() -> [(key: String, value: CGFloat)] {
        let batch = pending.map { (key: $0.key, value: $0.value) }
        pending.removeAll(keepingCapacity: true)
        flushScheduled = false
        return batch
    }

}