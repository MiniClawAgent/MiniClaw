import UIKit

/// 只消费 `RowTable` 的布局：不算高、不写 offset、不接受 cell 自报高度。
final class ChatListLayout: UICollectionViewLayout {
    /// 唯一数据源；换表由 `ChatScrollAuthority` 统一提交（带 invalidation context）。
    private(set) var table: RowTable?

    private var attributes: [UICollectionViewLayoutAttributes] = []

    func install(_ table: RowTable) {
        self.table = table
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: table?.total ?? 0)
    }

    override func prepare() {
        guard let table else {
            attributes = []
            return
        }
        // 只查表：宽度、高度、y 都来自 RowTable，没有任何测量或估算。
        attributes = table.rows.indices.map { index in
            let item = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            item.frame = CGRect(x: ChatLayoutMetrics.horizontalInset,
                                y: table.offsets[index],
                                width: table.textWidth,
                                height: table.heights[index])
            return item
        }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let table, !attributes.isEmpty else { return nil }
        let start = table.index(atY: rect.minY)
        var result: [UICollectionViewLayoutAttributes] = []
        for index in start..<attributes.count {
            let item = attributes[index]
            if item.frame.minY > rect.maxY { break }
            if item.frame.maxY >= rect.minY { result.append(item) }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.item < attributes.count else { return nil }
        return attributes[indexPath.item]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}
