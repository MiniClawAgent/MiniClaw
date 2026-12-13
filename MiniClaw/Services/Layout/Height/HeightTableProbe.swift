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
    /// 表算不出来的行（tool/附件）由 cell 测一次后回写到这里；下次建表用该值。
    nonisolated(unsafe) static var cellHeights: [String: CGFloat] = [:]
    /// 上一次建表里“用常量兜底”的行 key（这些行允许 cell 回写实测）。
    nonisolated(unsafe) static var constantKeys: Set<String> = []
    /// 收起/折叠行（thinking 胶囊、tool 卡）：闸门只看 cell 高度，不按文本 need 要求高度。
    nonisolated(unsafe) static var foldedKeys: Set<String> = []
    /// 每个 index 最近一次写入 attributes 的高度与来源（[AttrWrite]/[AttrWho] 用）。
    nonisolated(unsafe) static var attrWrite: [Int: (h: CGFloat, src: String, gen: Int)] = [:]
    /// 表代数：每次 publish/apply 自增，用来判定 attributes 是不是旧表遗留。
    nonisolated(unsafe) static var tableGen = 0
    /// 最近一次表代数变化的时间（插入期宽容窗口用）。
    nonisolated(unsafe) static var tableGenAt: CFAbsoluteTime = 0
}
