//
//  HeightTableProbe.swift
//  MiniClaw
//
//  ⚠️ [生产管线，不是测试探针] 名字里的 Probe 是历史遗留：
//  它是高度表的**生产通道**——异步建表完成后在这里发布 lastTable，
//  并把 contentOffsetAdjustment 交给 MessageListLayout 的 invalidation context。
//  不要把这里当调试代码删除或 gate 掉；Release 也必须在。
//

import Foundation
import UIKit

enum HeightTableProbe {
    nonisolated(unsafe) static var lastTable: HeightTable?
    /// [F19] 异步建表发布后要失效的列表（prepare 时记录，weak）。
    nonisolated(unsafe) weak static var collectionView: UICollectionView?
    /// [F35] 下一次失效时交给 UIKit 的偏移补偿（contentOffsetAdjustment），只给一次。
    nonisolated(unsafe) static var pendingAdjustment: CGFloat = 0
    /// [F37] 最近一次真正交给 UIKit 的 adjustment（诊断用）。
    nonisolated(unsafe) static var lastAdjustment: CGFloat = 0
    /// [F48] 增长窗口：夹具增长期间，非 layout 的手动 offset 写入一律让位并打 [ManualOffset]。
    nonisolated(unsafe) static var inGrowthWindow = false
}
