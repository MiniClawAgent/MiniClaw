import UIKit

/// 会话页纵向位置的**唯一写点**：`contentInset` 与 `contentOffset` 的调整只在这里发生。
///
/// 键盘、贴底、流式跟随、贴表都不许自己 `setContentOffset`，只提交一个 `Intent`；
/// 最终统一经 `UICollectionViewLayoutInvalidationContext.contentOffsetAdjustment` 一次生效。
@MainActor
final class ChatScrollAuthority {
    /// 意图：不写坐标，只表达「想保持什么」。
    enum Intent {
        case none
        case pinBottom
        case keepAnchor(rowID: String)
    }

    struct Insets: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    private weak var collectionView: UICollectionView?
    private weak var layout: ChatListLayout?
    private var table: RowTable?
    private var insets = Insets(top: 0, bottom: 0)

    init(collectionView: UICollectionView, layout: ChatListLayout) {
        self.collectionView = collectionView
        self.layout = layout
    }

    /// 提交一次变更：表 / inset / 意图可任意组合，只发一个 invalidation context。
    func commit(table newTable: RowTable? = nil, insets newInsets: Insets? = nil,
                intent: Intent = .none) {
        guard let cv = collectionView, let layout else { return }
        let oldTable = table
        let oldInsets = insets
        let resolvedTable = newTable ?? oldTable
        let requestedInsets = newInsets ?? oldInsets
        // 短会话把剩余空间补进 top inset：内容底边贴住输入栏，而不是贴着导航栏留一大块空白。
        // 长会话此项为负，max 后仍取安全区 top，行为不变。
        let total = resolvedTable?.total ?? 0
        let filledTop = max(requestedInsets.top,
                            cv.bounds.height - requestedInsets.bottom - total)
        let resolvedInsets = Insets(top: filledTop, bottom: requestedInsets.bottom)

        // ① 唯一 inset 写入
        if resolvedInsets != oldInsets {
            cv.contentInset = UIEdgeInsets(top: resolvedInsets.top, left: 0,
                                           bottom: resolvedInsets.bottom, right: 0)
        }
        if let resolvedTable { layout.install(resolvedTable) }
        table = resolvedTable
        insets = resolvedInsets

        // ② 唯一 offset 建议：由表与意图算出增量，交给 invalidation context 一次应用
        let delta = adjustment(intent: intent, oldTable: oldTable, newTable: resolvedTable,
                               oldInsets: oldInsets, newInsets: resolvedInsets, cv: cv)
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: delta)
        layout.invalidateLayout(with: context)
    }

    /// 只读判定：当前是否贴在底部（贴底时流式跟随，否则保持锚点）。
    var isPinnedToBottom: Bool {
        guard let cv = collectionView, let table else { return true }
        let maxOffset = max(-insets.top, table.total + insets.bottom - cv.bounds.height)
        return maxOffset - cv.contentOffset.y <= 4
    }

    /// 只读判定：视口顶部那行的稳定 id，用作锚点意图的输入。
    func anchorRowID(in table: RowTable) -> String? {
        guard let cv = collectionView, !table.offsets.isEmpty else { return nil }
        let index = table.index(atY: cv.contentOffset.y + insets.top)
        return table.rows[index].id
    }

    private func adjustment(intent: Intent, oldTable: RowTable?, newTable: RowTable?,
                            oldInsets: Insets, newInsets: Insets, cv: UICollectionView) -> CGFloat {
        let current = cv.contentOffset.y
        let minOffset = -newInsets.top
        let total = newTable?.total ?? 0
        let maxOffset = max(minOffset, total + newInsets.bottom - cv.bounds.height)

        var target = current
        switch intent {
        case .none:
            break
        case .pinBottom:
            target = maxOffset
        case .keepAnchor(let rowID):
            if let old = oldTable, let new = newTable,
               let oldIndex = old.rows.firstIndex(where: { $0.id == rowID }),
               let newIndex = new.rows.firstIndex(where: { $0.id == rowID }) {
                target = current + new.offsets[newIndex] - old.offsets[oldIndex]
            } else {
                target = current + (total - (oldTable?.total ?? 0))
                    + (newInsets.bottom - oldInsets.bottom)
            }
        }
        return min(max(target, minOffset), maxOffset) - current
    }
}
