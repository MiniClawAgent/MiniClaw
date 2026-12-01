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
}
