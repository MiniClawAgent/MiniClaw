//
//  TruthGate.swift
//  MiniClaw
//
//  [TruthGate] 不变式 1 闸门：表格高度 == 屏上真实渲染高度。只报警，不纠正。DEBUG only。
//

#if DEBUG
import UIKit

@MainActor
enum TruthGate {
    private(set) static var total = 0
    nonisolated(unsafe) private static var driftTransientLogged = 0
    private(set) static var bad = 0

    /// 在 cell 配置并完成一次布局后调用。
    /// renderH = cell 实际高度 + 内部文本视图“还需要但没拿到”的高度。
    static func check(cell: UICollectionViewCell, indexPath: IndexPath) {
        // 以「布局实际使用的 attributes」为表侧真值：cell 是按它摆放的。
        // 发布表 lastTable 只作 pubH 参考（今天发现它与 itemAttributes 可能不同源）。
        guard let cv = cell.enclosingCollectionView() ?? HeightTableProbe.collectionView,
              let attrs = cv.layoutAttributesForItem(at: indexPath) else {
            return
        }
        let keyStr = HeightTableProbe.lastTable.flatMap { indexPath.item < $0.count ? $0.ids[indexPath.item] : nil }
        let published = HeightTableProbe.lastTable.flatMap { indexPath.item < $0.count ? $0.heights[indexPath.item] : nil } ?? -1
        let validPrefix = ["b:", "w:", "h:", "f:"].contains { (keyStr ?? "").hasPrefix($0) }
        guard validPrefix, published >= 0 else {
            if HeightTableProbe.lastTable != nil, total < 5 {
                AppLogger.shared.warn("[TruthGate] skip=unknownKey idx=\(indexPath.item) key=\(keyStr ?? "-") pubH=\(published)", category: "Height")
            }
            return
        }
        total += 1
        let tableH = attrs.frame.height
        let key = (HeightTableProbe.lastTable.flatMap { indexPath.item < $0.count ? $0.ids[indexPath.item] : nil }) ?? String(describing: indexPath.item)
        let pubH = HeightTableProbe.lastTable.flatMap { indexPath.item < $0.count ? $0.heights[indexPath.item] : nil } ?? -1
        let kind = String(key.prefix(2))

        var renderH = cell.bounds.height
        let folded = keyStr.map { HeightTableProbe.foldedKeys.contains($0) } ?? false
        // [TableDrift] 表本身错：attributes 与表值不一致（willDisplay 时二者本应相等）。
        if let t = HeightTableProbe.lastTable, indexPath.item < t.count,
           abs(attrs.frame.height - t.heights[indexPath.item]) > 0.5 {
            let w = HeightTableProbe.attrWrite[indexPath.item]
            if let w, w.gen < HeightTableProbe.tableGen {
                // 属性是上一代表的副本（UICollectionView 缓存），不是第三只手；请求下一次布局刷新。
                cv.setNeedsLayout()
            } else if CFAbsoluteTimeGetCurrent() - HeightTableProbe.tableGenAt < 0.30 {
                if driftTransientLogged < 3 {
                    driftTransientLogged += 1
                    AppLogger.shared.warn(String(format: "[DriftTransient] idx=%d attrH=%.1f tableH=%.1f gen=%d — 插入期宽容(300ms)", indexPath.item, attrs.frame.height, t.heights[indexPath.item], HeightTableProbe.tableGen), category: "Height")
                }
            } else {
                AppLogger.shared.warn(String(format: "[TableDrift] idx=%d attrH=%.1f tableH=%.1f gen=%d key=%@ [AttrWho] src=%@ h=%.1f",
                    indexPath.item, attrs.frame.height, t.heights[indexPath.item], HeightTableProbe.tableGen,
                    String((keyStr ?? "-").prefix(24)), w?.src ?? "unknown", w?.h ?? -1), category: "Height")
            }
        }
        let attrH = attrs.frame.height
        var needH: CGFloat = -1
        var allocH: CGFloat = -1
        var tvW: CGFloat = -1
        if !folded, let tv = firstTextView(in: cell), tv.bounds.width > 1 {
            tvW = tv.bounds.width
            let need = tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude)).height
            let alloc = tv.bounds.height
            needH = need; allocH = alloc
            renderH += max(0, need - alloc)
        }
        let delta = renderH - tableH
        if abs(delta) > 0.5 {
            bad += 1
            let mdLen = HeightSelfCheck.lastMarkdown[keyStr ?? ""]?.count ?? -1
            AppLogger.shared.warn(String(format: "[TruthGate] idx=%d key=%@ kind=%@ tableH=%.1f renderH=%.1f Δ=%.1f frameH=%.1f attrH=%.1f pubH=%.1f need=%.1f alloc=%.1f mdLen=%d folded=%d tvW=%.1f",
                indexPath.item, String(key.prefix(24)), kind, tableH, renderH, delta, cell.bounds.height, attrH, pubH, needH, allocH, mdLen, folded ? 1 : 0, tvW),
                category: "Height")
        }
        if total % 20 == 0 || abs(delta) > 0.5 {
            AppLogger.shared.warn("[TruthGate] total=\(total) bad=\(bad)", category: "Height")
        }
    }

    private static func firstTextView(in view: UIView) -> MarkdownTextView? {
        if let tv = view as? MarkdownTextView { return tv }
        for sub in view.subviews {
            if let hit = firstTextView(in: sub) { return hit }
        }
        return nil
    }
}
#endif
#if DEBUG
private extension UIView {
    func enclosingCollectionView() -> UICollectionView? {
        var v: UIView? = superview
        while let cur = v {
            if let cv = cur as? UICollectionView { return cv }
            v = cur.superview
        }
        return nil
    }
}
#endif
