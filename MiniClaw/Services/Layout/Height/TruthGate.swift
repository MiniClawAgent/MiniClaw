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
    private(set) static var bad = 0

    /// 在 cell 配置并完成一次布局后调用。
    /// renderH = cell 实际高度 + 内部文本视图“还需要但没拿到”的高度。
    static func check(cell: UICollectionViewCell, indexPath: IndexPath) {
        guard let table = HeightTableProbe.lastTable,
              indexPath.item >= 0, indexPath.item < table.count else { return }
        total += 1
        let tableH = table.heights[indexPath.item]
        let key = table.ids[indexPath.item]
        let kind = String(key.prefix(2))

        var renderH = cell.bounds.height
        var needH: CGFloat = -1
        var allocH: CGFloat = -1
        if let tv = firstTextView(in: cell), tv.bounds.width > 1 {
            let need = tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude)).height
            let alloc = tv.bounds.height
            needH = need; allocH = alloc
            renderH += max(0, need - alloc)
        }
        let delta = renderH - tableH
        if abs(delta) > 0.5 {
            bad += 1
            AppLogger.shared.warn(String(format: "[TruthGate] idx=%d key=%@ kind=%@ tableH=%.1f renderH=%.1f Δ=%.1f need=%.1f alloc=%.1f",
                indexPath.item, String(key.prefix(24)), kind, tableH, renderH, delta, needH, allocH),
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
