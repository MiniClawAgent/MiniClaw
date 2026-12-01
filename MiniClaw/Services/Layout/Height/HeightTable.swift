//
//  HeightTable.swift
//  MiniClaw
//
//  [R1 · 2026-12-01] 预计算布局的唯一数据结构：一行的 id、高度、前缀和偏移，
//  以及"由 y 找行"的二分查找。**纯值类型、无状态、可离线单测。**
//
//  为什么要有它：D 阶段之后布局不再"边排边算"，而是拿一张算好的表查。
//  查表成本 O(log n)，且在任何线程都能读（值语义，无锁）。
//

import CoreGraphics

struct HeightTable: Equatable {
    /// 行身份（与 HeightItemKey 的 item 部分对应，便于排查）。
    let ids: [String]
    /// 每行高度（含 chrome）。
    let heights: [CGFloat]
    /// 每行顶边的 y（offsets[i] = 前 i 行高度之和；末尾多一个元素 = total）。
    let offsets: [CGFloat]

    /// 总高度 = 最后一行底边。
    var total: CGFloat { offsets.last ?? 0 }

    var count: Int { heights.count }

    /// - Parameter spacing: 行间距（与 `MessageListLayout` 的 `itemSpacing` 一致）。
    ///   [F34] 方案 A：**total 含间距**，与 `collectionViewContentSize` 同口径，
    ///   否则每帧恒定差 6×(rows−1)（实测 354pt），任何贴底/边界判断都会带偏。
    let spacing: CGFloat

    init(ids: [String], heights: [CGFloat], spacing: CGFloat = 0) {
        precondition(ids.count == heights.count, "ids 与 heights 必须等长")
        self.ids = ids
        self.heights = heights
        self.spacing = spacing
        var acc: [CGFloat] = [0]
        acc.reserveCapacity(heights.count + 1)
        var y: CGFloat = 0
        for (i, h) in heights.enumerated() {
            if i > 0 { y += spacing }
            y += h
            acc.append(y)
        }
        self.offsets = acc
    }

    static let empty = HeightTable(ids: [], heights: [])

    /// 第 index 行的顶边 y。
    func y(at index: Int) -> CGFloat {
        guard index > 0 else { return offsets.first ?? 0 }
        guard index < offsets.count else { return total }
        return offsets[index]
    }

    /// 第 index 行的高度。
    func height(at index: Int) -> CGFloat {
        guard index >= 0, index < heights.count else { return 0 }
        return heights[index]
    }

    /// 由 y 找行：返回该 y 落在的行号（y 超出 total 时返回最后一行；空表返回 0）。
    /// 用二分：offsets 单调不减，`offsets[i] <= y < offsets[i+1]` 即第 i 行。
    func index(atY y: CGFloat) -> Int {
        guard !heights.isEmpty else { return 0 }
        if y <= 0 { return 0 }
        if y >= total { return heights.count - 1 }
        var lo = 0
        var hi = heights.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
