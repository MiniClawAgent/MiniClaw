import Foundation
import UIKit

enum HeightTableProbe {
    nonisolated(unsafe) static var lastTable: HeightTable?
    /// [F19] 异步建表发布后要失效的列表（prepare 时记录，weak）。
    nonisolated(unsafe) weak static var collectionView: UICollectionView?
}
