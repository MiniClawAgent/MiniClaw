//
//  HeightSelfCheck.swift
//  MiniClaw
//
//  [R3 · 2026-12-01] 设备侧自复算：工厂造 attr → HeightEngine 量高度。
//  `actual` 允许为 nil（F 阶段才接布局缓存），此时仍要算出 built —— 否则验的东西被一起跳过。
//

#if DEBUG
import UIKit

#if DEBUG
/// [F19] 异步建表：主线程只做快照，测量在后台串行队列；单飞 + dirty 合并。
@MainActor
enum HeightTableAsync {
    private final class Payload: @unchecked Sendable {
        let ids: [String]
        let attrs: [NSAttributedString?]
        let constants: [CGFloat]
        let width: CGFloat
        let params: HeightLayoutParams
        init(ids: [String], attrs: [NSAttributedString?], constants: [CGFloat],
             width: CGFloat, params: HeightLayoutParams) {
            self.ids = ids; self.attrs = attrs; self.constants = constants
            self.width = width; self.params = params
        }
    }

    private static let queue = DispatchQueue(label: "com.neartop.miniclaw.heighttable", qos: .userInitiated)
    private static var isBuilding = false
    private static var dirty = false
    private static var pending: Payload?

    static func request(ids: [String], attrs: [NSAttributedString?], constants: [CGFloat],
                        width: CGFloat, params: HeightLayoutParams) {
        let p = Payload(ids: ids, attrs: attrs, constants: constants, width: width, params: params)
        if isBuilding { dirty = true; pending = p; return }
        start(p)
    }

    private static func start(_ p: Payload) {
        isBuilding = true
        let t0 = CFAbsoluteTimeGetCurrent()
        queue.async {
            var heights: [CGFloat] = []
            heights.reserveCapacity(p.attrs.count)
            for (i, a) in p.attrs.enumerated() {
                if let a, a.length > 0 {
                    heights.append(HeightEngine.height(for: a, width: p.width, params: p.params))
                } else {
                    heights.append(p.constants[i])
                }
            }
            let buildMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let table = HeightTable(ids: p.ids, heights: heights, spacing: 6)
            Task { @MainActor in
                let p0 = CFAbsoluteTimeGetCurrent()
                // [F27] 锚点补偿：锚点只许用「语义行」b:/w:，且必须新旧两表都存在；
                // 找不到就往下找一个共有 key，再找不到就不动（不许乱补）。
                let cv = HeightTableProbe.collectionView
                let oldTable = HeightTableProbe.lastTable
                let offsetBefore = cv?.contentOffset.y ?? 0
                var anchorKey: String?
                var oldIdx = -1
                if let cv, let oldTable {
                    let cells = cv.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
                    for cell in cells {
                        guard let ip = cv.indexPath(for: cell), ip.item < oldTable.ids.count else { continue }
                        let k = oldTable.ids[ip.item]
                        guard k.hasPrefix("b:") || k.hasPrefix("w:") else { continue }
                        if table.ids.contains(k) {
                            anchorKey = k; oldIdx = ip.item
                            break
                        }
                    }
                    if anchorKey == nil {
                        // 往下找第一个两边都存在的 key（任何类型都可以，至少保证同源）
                        for cell in cells {
                            guard let ip = cv.indexPath(for: cell), ip.item < oldTable.ids.count else { continue }
                            let k = oldTable.ids[ip.item]
                            if table.ids.contains(k) {
                                anchorKey = k; oldIdx = ip.item
                                break
                            }
                        }
                    }
                }
                // [F31] key 唯一性检查：重复键会让「按 key 查行」命中错行
                var seenKeys = Set<String>()
                var dupKeys: [String] = []
                for k in table.ids where !seenKeys.insert(k).inserted { dupKeys.append(k) }
                AppLogger.shared.warn("[KeyDup] rows=\(table.count) uniqueKeys=\(seenKeys.count) dupCount=\(dupKeys.count) sample=\(dupKeys.prefix(3).map { String($0.prefix(12)) })", category: "Height")
                // [F32] 尺寸原子性：cvH（collectionViewContentSize）与 tableTotal 是否同步，
                // 以及 layoutIfNeeded 前后的 maxOffset / offset —— UIKit 钳位就是在这发生的。
                let preOff = cv?.contentOffset.y ?? -1
                let preCvH = cv?.contentSize.height ?? -1
                let frameH = cv?.bounds.height ?? 0
                let preFirstVisible = cv?.indexPathsForVisibleItems.map { $0.item }.min() ?? -1
                let oldTotalForLog = HeightTableProbe.lastTable?.total ?? -1
                let cycle = HeightSelfCheck.beginPublishCycle()
                AppLogger.shared.warn(String(format: "[SizeAtomic] pre: cvH=%.1f total=%.1f gap=%.1f %@ maxOff=%.1f off=%.1f",
                    preCvH, table.total, preCvH - table.total,
                    abs(preCvH - table.total) < 0.5 ? "OK" : "BAD",
                    preCvH - frameH, preOff), category: "Height")
                // [F38] above 必须在**失效之前**算好，否则 adjustment 会晚一帧生效
                // （实测 n=3 那一拍 adj=0、n=4 才拿到 24 ⇒ 第一拍永远没人补）。
                if let oldTable2 = oldTable, oldTable2.count == table.count {
                    var above: CGFloat = 0
                    for i in 0..<table.count where oldTable2.offsets[i] + oldTable2.heights[i] <= offsetBefore {
                        above += table.heights[i] - oldTable2.heights[i]
                    }
                    if abs(above) > 0.5 { HeightTableProbe.pendingAdjustment = above }
                }
                // [F39] 行序/身份检查：新旧两表的 ids 是否逐位相同（不同就说明 key→index 映射错位）
                if let oldT = oldTable {
                    var diffIdx = -1
                    let n = min(oldT.count, table.count)
                    for i in 0..<n where oldT.ids[i] != table.ids[i] { diffIdx = i; break }
                    if diffIdx == -1 && oldT.count != table.count { diffIdx = n }
                    if cycle <= 3 || diffIdx >= 0 {
                        let of3 = oldT.ids.prefix(3).map { String($0.prefix(10)) }
                        let nf3 = table.ids.prefix(3).map { String($0.prefix(10)) }
                        let ol3 = oldT.ids.suffix(3).map { String($0.prefix(10)) }
                        let nl3 = table.ids.suffix(3).map { String($0.prefix(10)) }
                        AppLogger.shared.warn("[Order] n=\(table.count) oldN=\(oldT.count) diffIdx=\(diffIdx) sameLength=\(oldT.count == table.count) oldFirst3=\(of3) newFirst3=\(nf3) oldLast3=\(ol3) newLast3=\(nl3)", category: "Height")
                    }
                }
                HeightTableProbe.lastTable = table
                // [F36] 用带上下文的失效把补偿交给 UIKit（invalidateLayout() 不会走
                // invalidationContext(forBoundsChange:)，实测 [Adj] 0 行）。
                if let cv, let layout = cv.collectionViewLayout as? MessageListLayout {
                    let ctx = UICollectionViewLayoutInvalidationContext()
                    if abs(HeightTableProbe.pendingAdjustment) > 0.5 {
                        ctx.contentOffsetAdjustment = CGPoint(x: 0, y: HeightTableProbe.pendingAdjustment)
                        HeightTableProbe.lastAdjustment = HeightTableProbe.pendingAdjustment
                        AppLogger.shared.warn(String(format: "[Adj] adjustment=%.1f appliedBy=UIKit src=ctx",
                            HeightTableProbe.pendingAdjustment), category: "Height")
                        HeightTableProbe.pendingAdjustment = 0
                    }
                    layout.invalidateLayout(with: ctx)
                } else {
                    cv?.collectionViewLayout.invalidateLayout()
                }
                cv?.layoutIfNeeded()
                let postCvH = cv?.contentSize.height ?? -1
                let postFirstVisible = cv?.indexPathsForVisibleItems.map { $0.item }.min() ?? -1
                let dOffNow = (cv?.contentOffset.y ?? 0) - preOff
                if cycle <= 3 || abs(dOffNow) > 200 {
                    AppLogger.shared.warn(String(format: "[FirstTick] n=%d adj=%.1f oldTotal=%.1f newTotal=%.1f cvHBefore=%.1f cvHAfter=%.1f offBefore=%.1f offAfter=%.1f visFirstBefore=%d visFirstAfter=%d",
                        cycle, HeightTableProbe.lastAdjustment, oldTotalForLog, table.total,
                        preCvH, cv?.contentSize.height ?? -1, preOff, cv?.contentOffset.y ?? -1,
                        preFirstVisible, postFirstVisible), category: "Height")
                }
                AppLogger.shared.warn(String(format: "[SizeAtomic] post: cvH=%.1f total=%.1f gap=%.1f %@ maxOff=%.1f off=%.1f dOff=%.1f",
                    postCvH, table.total, postCvH - table.total,
                    abs(postCvH - table.total) < 0.5 ? "OK" : "BAD",
                    postCvH - frameH, cv?.contentOffset.y ?? -1,
                    (cv?.contentOffset.y ?? 0) - preOff), category: "Height")
                // [F44] contentSize 必须与表 total 同口径（gap=0）。不同就再失效一次让 prepare 把
                // totalHeight 重算到表上；**不直接写 contentSize**（写死会和下一拍打架）。
                if let cv, abs(cv.contentSize.height - table.total) > 0.5 {
                    AppLogger.shared.warn(String(format: "[SizeGap] gap=%.1f cvH=%.1f total=%.1f cycle=%d retry=1",
                        cv.contentSize.height - table.total, cv.contentSize.height, table.total, cycle), category: "Height")
                    cv.collectionViewLayout.invalidateLayout()
                    cv.layoutIfNeeded()
                    let gap2 = cv.contentSize.height - table.total
                    if abs(gap2) > 0.5 {
                        AppLogger.shared.warn(String(format: "[SizeGap] gap=%.1f cvH=%.1f total=%.1f cycle=%d retry=0",
                            gap2, cv.contentSize.height, table.total, cycle), category: "Height")
                    }
                }
                // [F30] 纯表算法 + 锚点必须真正可见（0 <= oldScreenY < 视口高），取最上面那一行。
                var dY: CGFloat = 0
                var anchorKey2: String?
                var oldSY: CGFloat = 0
                var newSY: CGFloat = 0
                let newOffsetAfterLayout = cv?.contentOffset.y ?? offsetBefore
                if let oldTable, oldTable.count == table.count, let cv {
                    let viewH = cv.bounds.height
                    var best: (i: Int, j: Int, sy: CGFloat, nsy: CGFloat)?
                    for i in 0..<oldTable.count {
                        let sy = oldTable.offsets[i] - offsetBefore
                        guard sy >= -0.5, sy < viewH else { continue }
                        guard let j = table.ids.firstIndex(of: oldTable.ids[i]) else { continue }
                        let nsy = table.offsets[j] - newOffsetAfterLayout
                        if best == nil || sy < best!.sy { best = (i, j, sy, nsy) }
                    }
                    if let b = best {
                        anchorKey2 = oldTable.ids[b.i]
                        oldSY = b.sy; newSY = b.nsy; dY = b.nsy - b.sy
                    }
                }
                let canMove = (cv?.isDragging == false) && (cv?.isDecelerating == false)
                // [F35/F44] 发布帧不写 contentOffset（手动补是二次力，方向可能相反）；
                // 真补放在下一个 runloop 的 [Fix2] 里，且每拍至多一次。
                if let k = anchorKey2 {
                    if abs(dY) > 200 {
                        AppLogger.shared.warn(String(format: "[AnchorAbort] delta=%.1f key=%@", dY, String(k.prefix(24))), category: "Height")
                    }
                    AppLogger.shared.warn(String(format: "[Anchor] key=%@ oldScreenY=%.1f newScreenY=%.1f delta=%.1f dRowY=%.1f applied=%.1f offB=%.1f offA=%.1f drag=%d src=table",
                        String(k.prefix(16)), oldSY, newSY, dY, newSY - oldSY, 0.0,
                        offsetBefore, cv?.contentOffset.y ?? newOffsetAfterLayout, canMove ? 0 : 1), category: "Height")
                } else {
                    AppLogger.shared.warn("[AnchorSkip] reason=no-visible-key rows=\(table.count)", category: "Height")
                }
                // [F44] 发布帧到此为止：本帧没写过 contentOffset。真补留给下一个 runloop 的 [Fix2]，
                // 每拍至多补一次；期望位置 = 旧表里该锚点行的屏幕位置（发布前它就在那儿）。
                if let k = anchorKey, let oldT = oldTable, oldIdx >= 0, oldIdx < oldT.count,
                   let newIdx = table.ids.firstIndex(of: k) {
                    HeightSelfCheck.scheduleFix2(cv: cv,
                                                 key: k,
                                                 index: newIdx,
                                                 expectedScreenY: oldT.offsets[oldIdx] - offsetBefore,
                                                 offsetAtPublish: cv?.contentOffset.y ?? offsetBefore,
                                                 cycle: cycle)
                }
                let publishMS = (CFAbsoluteTimeGetCurrent() - p0) * 1000
                AppLogger.shared.warn(String(format: "[TableAsync] build=%.1f publish=%.1f rows=%d total=%d dirty=%d",
                    buildMS, publishMS, table.count, Int(table.total), dirty ? 1 : 0), category: "Height")
                var fh: UInt64 = 1469598103934665603
                for v in table.heights {
                    for b in String(format: "%.2f", v).utf8 { fh = (fh ^ UInt64(b)) &* 1099511628211 }
                }
                AppLogger.shared.warn("[TableHash] rows=\(table.count) total=\(Int(table.total)) h=\(String(fh, radix: 16))", category: "Height")
                let firstTotal = HeightSelfCheck.firstFrameTotal >= 0 ? HeightSelfCheck.firstFrameTotal : Int(table.total)
                AppLogger.shared.warn(String(format: "[Table] first=%d final=%d rows=%d",
                    firstTotal, Int(table.total), table.count), category: "Height")
                // [F21] 回写行高（后台 1s 合并落盘）：下次冷启动直接读表
                let widthKey = Int(p.width)
                let fp = HeightFingerprint(contentHash: 0,
                                           layoutSignature: p.params.signature,
                                           attachmentShape: "0")
                for (i, k) in p.ids.enumerated() where i < table.heights.count {
                    RowHeightStore.shared.seed(key: HeightItemKey(item: k, widthKey: widthKey),
                                               height: table.heights[i], source: .engine,
                                               cause: .seed, fingerprint: fp)
                }
                AppLogger.shared.warn(String(format: "[TableStore] saved rows=%d", table.count), category: "Height")
                isBuilding = false
                if dirty, let n = pending {
                    dirty = false; pending = nil
                    start(n)
                }
            }
        }
    }
}
#endif

enum HeightSelfCheck {

    // MARK: - [F18] 对照实验：A 同一块连测 10 次 / B 整表连建两遍

    nonisolated(unsafe) private static var benchMarkdowns: [String] = []
    nonisolated(unsafe) private static var benchWidth: CGFloat = 0
    nonisolated(unsafe) private static var benchDone = false
    /// [F20] 最近一次建表的内容指纹（ids + markdown + width）。
    nonisolated(unsafe) private static var lastSignature: UInt64 = 0
    /// [F23] 冷启动时落盘表给出的首帧 total（-1 = 没装上）。
    nonisolated(unsafe) static var firstFrameTotal: Int = -1
    /// [F37] 诊断用：publish 序号与本次交给 UIKit 的 adjustment。
    nonisolated(unsafe) static var publishCount = 0
    /// [F44] 本拍是否已经「延后一帧」补过一次（每拍只补一次）。
    nonisolated(unsafe) private static var correctedThisCycle = false

    /// [F44] 进入新的一拍：序号 +1，并把「只补一次」的额度重置。
    /// 由发布路径在**动任何东西之前**调用，保证 [Fix2] 的 cycle 与表严格同拍。
    static func beginPublishCycle() -> Int {
        publishCount += 1
        correctedThisCycle = false
        return publishCount
    }

    /// [F44] 延后一帧校验 + 至多补一次。
    ///
    /// 发布帧只做两件事：把新表挂上（layout 里重排 itemAttributes/totalHeight），
    /// 把「视口上方行高增量」作为 contentOffsetAdjustment 交给 UIKit —— **不写 contentOffset**。
    /// 下一个 runloop 再量：锚点 key 的期望屏幕位置 vs 实际屏幕位置，
    /// 差 > 0.5 才补一次；|差| > 200 直接 Abort（只打日志）。
    @MainActor
    static func scheduleFix2(cv: UICollectionView?,
                             key: String?,
                             index: Int,
                             expectedScreenY: CGFloat,
                             offsetAtPublish: CGFloat,
                             cycle: Int) {
        guard let cv, let key, index >= 0 else { return }
        DispatchQueue.main.async {
            // 期间又发布了新表 ⇒ 本拍作废，交给新拍的校验（否则会把新表的位置再挪一次）
            guard cycle == publishCount else {
                AppLogger.shared.warn("[Fix2Skip] key=\(String(key.prefix(16))) cycle=\(cycle) reason=staleCycle", category: "Height")
                return
            }
            guard let table = HeightTableProbe.lastTable,
                  index < table.ids.count, table.ids[index] == key else { return }
            // 发布后 offset 又被别人动过（用户滑动 / 别处写入）⇒ 这不是「晚一帧的钳位」，不许拉回来
            guard abs(cv.contentOffset.y - offsetAtPublish) <= 0.5 else {
                AppLogger.shared.warn(String(format: "[Fix2Skip] key=%@ cycle=%d reason=offsetMoved offPublish=%.1f offNow=%.1f",
                    String(key.prefix(16)), cycle, offsetAtPublish, cv.contentOffset.y), category: "Height")
                return
            }
            // 行的真实位置以布局属性为权威（cell.frame 在复用/异步更新时可能滞后一帧）
            cv.layoutIfNeeded()
            guard let attrs = cv.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return }
            let actual = attrs.frame.minY - cv.contentOffset.y
            let delta = actual - expectedScreenY
            let canMove = !cv.isDragging && !cv.isDecelerating && !cv.isTracking
            var applied: CGFloat = 0
            var reason = "none"
            if abs(delta) > 200 {
                // 差太大说明不是「晚一帧的钳位」，补了会制造二次力 ⇒ 只记录
                reason = "tooBig"
            } else if abs(delta) > 0.5 {
                if canMove && !correctedThisCycle {
                    correctedThisCycle = true
                    cv.contentOffset.y += delta
                    applied = delta
                    reason = "applied"
                } else {
                    reason = correctedThisCycle ? "alreadyCorrected" : "userScrolling"
                }
            }
            AppLogger.shared.warn(String(format: "[Fix2] key=%@ expected=%.1f actual=%.1f delta=%.1f applied=%.1f cycle=%d reason=%@",
                String(key.prefix(16)), expectedScreenY, actual, delta, applied, cycle, reason), category: "Height")
        }
    }

    /// 由 `run()` 记录最近一次的输入，供夹具在**静置后**调用 `runBench()`。
    static func prepareBench(items: [MessageListItem], width: CGFloat,
                             markdown: (MessageListItem) -> String?) {
        benchWidth = width
        benchMarkdowns = items.compactMap { markdown($0) }
    }

    @MainActor
    static func runBench() {
        guard !benchDone, !benchMarkdowns.isEmpty else { return }
        benchDone = true
        var params = HeightLayoutParams()
        params.chrome = RowStyle.chrome(for: .assistantText)

        // A：挑 attr 最长的文本块，同一份 attr 连测 10 次（每次 HeightEngine 内部新建栈）
        var target: (md: String, attr: NSAttributedString)?
        for m in benchMarkdowns {
            let a = AttributedStringFactory.build(markdown: m)
            guard a.length > 300 else { continue }
            if target == nil || a.length > target!.attr.length { target = (m, a) }
        }
        if let t = target {
            AppLogger.shared.warn("[Rep] start len=\(t.attr.length) width=\(Int(benchWidth))", category: "Height")
            for n in 1...10 {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = HeightEngine.height(for: t.attr, width: benchWidth, params: params)
                AppLogger.shared.warn(String(format: "[Rep] n=%d ms=%.1f", n, (CFAbsoluteTimeGetCurrent() - t0) * 1000), category: "Height")
            }
        } else {
            AppLogger.shared.warn("[Rep] 没有 >300 字的块，跳过", category: "Height")
        }

        // B：整表连建两遍（每遍都重建 attr，与真实建表一致）
        for pass in 1...2 {
            let t0 = CFAbsoluteTimeGetCurrent()
            for m in benchMarkdowns where !m.isEmpty {
                _ = HeightEngine.height(for: AttributedStringFactory.build(markdown: m),
                                        width: benchWidth, params: params)
            }
            AppLogger.shared.warn(String(format: "[Pass] pass=%d total=%.1f", pass, (CFAbsoluteTimeGetCurrent() - t0) * 1000), category: "Height")
        }
    }

    /// [F21] 稳定行键（与 RowHeightStore.preload 的键格式一致：≤3 段）。
    static func rowKey(_ item: MessageListItem) -> String {
        switch item {
        case .assistantBlock(let m, let b): return "b:\(m.uuidString):\(b.uuidString)"
        case .wholeMessage(let m):          return "w:\(m.uuidString)"
        case .assistantHeader(let m):       return "h:\(m.uuidString)"
        case .assistantFooter(let m):       return "f:\(m.uuidString)"
        }
    }

    /// [F10] 明细用的短标签：块短 id + 原文前 40 字（去换行），与渲染侧 `[TruncL] … md=` 对齐。
    static func debugLabel(_ item: MessageListItem, _ md: String) -> (blk: String, md: String) {
        let blk: String
        switch item {
        case .assistantBlock(_, let bid): blk = String(bid.uuidString.prefix(8))
        case .wholeMessage(let mid):      blk = "w" + String(mid.uuidString.prefix(7))
        default:                          blk = "-"
        }
        let oneLine = md.replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                        .replacingOccurrences(of: "\t", with: " ")
        return (blk, String(oneLine.prefix(40)))
    }

    @MainActor
    static func run(items: [MessageListItem],
                    width: CGFloat,
                    markdown: (MessageListItem) -> String?,
                    actual: (MessageListItem) -> CGFloat?,
                    maxSamples: Int = 200) {
        guard width > 1 else {
            AppLogger.shared.warn("[SelfCheck] skip reason=width-invalid width=\(width)", category: "Height")
            return
        }
        AppLogger.shared.warn("[MS] selfcheck enter items=\(items.count) width=\(Int(width))", category: "Height")

        var measured = 0
        var withActual = 0
        var noMarkdown = 0
        var maxDelta: CGFloat = 0
        var params = HeightLayoutParams()
        params.chrome = RowStyle.chrome(for: .assistantText)

        // [F19] 异步建表模式下默认关闭逐块自检（它同样在主线程全量测量，会占掉帧预算）。
        let perItemProbe = false
        for item in items where perItemProbe {
            if measured >= maxSamples { break }
            guard let md = markdown(item) else { noMarkdown += 1; continue }
            let attr = AttributedStringFactory.build(markdown: md)
            guard attr.length > 0 else { noMarkdown += 1; continue }
            let built = HeightEngine.height(for: attr, width: width, params: params,
                                            debug: debugLabel(item, md))
            measured += 1
            if let real = actual(item) {
                withActual += 1
                let d = abs(built - real)
                maxDelta = max(maxDelta, d)
                AppLogger.shared.warn(String(format: "[SelfCheck] built=%.1f actual=%.1f Δ=%.1f len=%d",
                                              built, real, d, attr.length), category: "Height")
            } else if measured <= 3 {
                AppLogger.shared.warn(String(format: "[SelfCheck] built=%.1f (no actual) len=%d",
                                              built, attr.length), category: "Height")
            }
        }

        // [F1] 整表：b/w 走 工厂+引擎，h/f 用常量，其余 0
        // statusRow 基线：caption1 行高 + 上下各 4pt（HStack 无多余 padding）
        prepareBench(items: items, width: width, markdown: markdown)
        let statusRowH = ceil(UIFont.preferredFont(forTextStyle: .caption1).lineHeight) + 8
        AppLogger.shared.warn(String(format: "[StatusRow] h=%.1f", statusRowH), category: "Height")
        // [F20] 内容指纹：ids + markdown + width 不变就**不重建表**（否则 publish→invalidate→prepare→request 会自激）
        var sig: UInt64 = 1469598103934665603
        for (i, item) in items.enumerated() {
            for b in "\(i)".utf8 { sig = (sig ^ UInt64(b)) &* 1099511628211 }
            if let md = markdown(item) {
                for b in md.utf8 { sig = (sig ^ UInt64(b)) &* 1099511628211 }
            } else {
                sig = (sig ^ 0x9E3779B97F4A7C15) &* 1099511628211
            }
        }
        sig = (sig ^ UInt64(max(width, 0) * 100)) &* 1099511628211
        if sig == lastSignature, HeightTableProbe.lastTable?.count == items.count {
            return
        }
        lastSignature = sig

        // [F19] 主线程只做快照：attr + 常量；测量交给后台单飞队列（不再阻塞本帧）
        let tSnap = CFAbsoluteTimeGetCurrent()
        var ids: [String] = []
        var attrs: [NSAttributedString?] = []
        var constants: [CGFloat] = []
        ids.reserveCapacity(items.count); attrs.reserveCapacity(items.count); constants.reserveCapacity(items.count)
        for item in items {
            ids.append(rowKey(item))
            switch item {
            case .assistantBlock:
                if let md = markdown(item) { attrs.append(AttributedStringFactory.build(markdown: md)); constants.append(0) }
                else { attrs.append(nil); constants.append(36) }
            case .wholeMessage:
                if let md = markdown(item), !md.isEmpty { attrs.append(AttributedStringFactory.build(markdown: md)); constants.append(0) }
                else { attrs.append(nil); constants.append(48) }
            case .assistantHeader: attrs.append(nil); constants.append(28)
            case .assistantFooter: attrs.append(nil); constants.append(23)
            default: attrs.append(nil); constants.append(0)
            }
        }
        let snapMS = (CFAbsoluteTimeGetCurrent() - tSnap) * 1000
        AppLogger.shared.warn(String(format: "[TableSnap] ms=%.1f rows=%d", snapMS, ids.count), category: "Height")

        // [F21] 冷启动：先用上次落盘的行高拼一张表顶上第一帧（不等后台测量）
        if HeightTableProbe.lastTable == nil {
            var hs: [CGFloat] = []
            hs.reserveCapacity(ids.count)
            var complete = true
            let widthKey = Int(width)
            // [F21] 直接查库并按宽度过滤：内存镜像按 item 去重，会留下**别的宽度**的旧值
            // （实测 w375 的旧行首帧 total=24000，比真值多 10560pt）。
            let allRows = SQLiteStore.shared.loadItemHeights()
            var stored: [String: CGFloat] = [:]
            for r in allRows where r.width == widthKey {
                stored[r.key] = max(stored[r.key] ?? 0, r.height)
            }
            var hitN = 0, missN = 0
            var missKinds: [String: Int] = [:]
            for (i, k) in ids.enumerated() {
                if let h = stored[k] {
                    hs.append(h); hitN += 1
                } else if constants[i] > 0 {
                    hs.append(constants[i])
                } else {
                    missN += 1
                    missKinds[String(k.prefix(2)), default: 0] += 1
                    // [F23] 占位只允许**偏低**（≤ 引擎值），后面后台建完只会往上长
                    hs.append(44)
                }
            }
            let expected = hitN + missN
            let ratio = expected > 0 ? Double(hitN) / Double(expected) : 0
            let widths = Set(allRows.map { $0.width })
            AppLogger.shared.warn(String(format: "[TableStore] read=%d rowsInDB=%d widths=%@ hit=%d miss=%d hitRatio=%.2f missKinds=%@",
                stored.count, allRows.count, "\(widths.sorted())", hitN, missN, ratio,
                "\(missKinds.sorted { $0.key < $1.key })"), category: "Height")
            complete = (ratio >= 0.9)
            if complete, hs.count == ids.count {
                let t = HeightTable(ids: ids, heights: hs, spacing: 6)
                HeightTableProbe.lastTable = t
                HeightTableProbe.collectionView?.collectionViewLayout.invalidateLayout()
                firstFrameTotal = Int(t.total)
                AppLogger.shared.warn(String(format: "[TableStore] hit=1 rows=%d total=%d", t.count, Int(t.total)), category: "Height")
            } else {
                AppLogger.shared.warn("[TableStore] hit=0（有行缺值，等后台建表）", category: "Height")
            }
        }
        HeightTableAsync.request(ids: ids, attrs: attrs, constants: constants, width: width, params: params)

        AppLogger.shared.warn("[SelfCheck] done measured=\(measured) noMarkdown=\(noMarkdown) withActual=\(withActual) maxΔ=\(String(format: "%.1f", maxDelta))",
                              category: "Height")
    }
}
#endif
