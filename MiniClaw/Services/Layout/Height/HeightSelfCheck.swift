//
//  HeightSelfCheck.swift
//  MiniClaw
//
//  [R3 · 2026-12-01] 设备侧自复算：工厂造 attr → HeightEngine 量高度。
//  `actual` 允许为 nil（F 阶段才接布局缓存），此时仍要算出 built —— 否则验的东西被一起跳过。
//

import UIKit

/// [F19] 异步建表：主线程只做快照，测量在后台串行队列；单飞 + dirty 合并。
@MainActor
enum HeightTableAsync {
    private final class Payload: @unchecked Sendable {
        let ids: [String]
        let attrs: [NSAttributedString?]
        let constants: [CGFloat]
        let width: CGFloat
        let params: HeightLayoutParams
        let hashes: [UInt64]
        let oldHeights: [CGFloat]?
        init(ids: [String], attrs: [NSAttributedString?], constants: [CGFloat],
             width: CGFloat, params: HeightLayoutParams, hashes: [UInt64], oldHeights: [CGFloat]?) {
            self.ids = ids; self.attrs = attrs; self.constants = constants
            self.width = width; self.params = params
            self.hashes = hashes; self.oldHeights = oldHeights
        }
    }

    private static let queue = DispatchQueue(label: "com.neartop.miniclaw.heighttable", qos: .userInitiated)
    private static var isBuilding = false
    /// [F49] 上一次建表用的逐行内容指纹（结构一致时可做尾行 patch）
    private static var lastHashes: [UInt64] = []
    private static var dirty = false
    private static var pending: Payload?

    static func request(ids: [String], attrs: [NSAttributedString?], constants: [CGFloat],
                        width: CGFloat, params: HeightLayoutParams, hashes: [UInt64]) {
        // [F49] 尾行 patch：新旧 ids 完全一致时，只需重测内容有变化的行，其余沿用上一张表
        let old = HeightTableProbe.lastTable
        let oldHeights = (old?.count == ids.count && old?.ids == ids) ? old?.heights : nil
        let p = Payload(ids: ids, attrs: attrs, constants: constants, width: width, params: params,
                        hashes: hashes, oldHeights: oldHeights)
        if isBuilding { dirty = true; pending = p; return }
        start(p)
    }

    private static func start(_ p: Payload) {
        isBuilding = true
        let t0 = CFAbsoluteTimeGetCurrent()
        queue.async {
            var heights = [CGFloat](repeating: 0, count: p.attrs.count)
            var reused = 0, measuredN = 0
            let canPatch = (p.oldHeights != nil && p.hashes.count == p.attrs.count
                            && lastHashes.count == p.attrs.count && p.oldHeights!.count == p.attrs.count)
            for (i, a) in p.attrs.enumerated() {
                // [F49] 内容指纹没变的行直接沿用旧表高度（growth/流式只有尾行会变）
                if canPatch, p.hashes[i] == lastHashes[i] {
                    heights[i] = p.oldHeights![i]; reused += 1; continue
                }
                measuredN += 1
                if let a, a.length > 0 {
                    heights[i] = HeightEngine.height(for: a, width: p.width, params: p.params)
                } else {
                    heights[i] = p.constants[i]
                }
            }
            lastHashes = p.hashes
            let buildMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            // [F49] 校验：patch 出的表必须与整表重建逐行一致
            if HeightSelfCheck.verifyFullTable, canPatch {
                var full = [CGFloat](repeating: 0, count: p.attrs.count)
                for (i, a) in p.attrs.enumerated() {
                    if let a, a.length > 0 {
                        full[i] = HeightEngine.height(for: a, width: p.width, params: p.params)
                    } else { full[i] = p.constants[i] }
                }
                let same = full == heights
                AppLogger.shared.warn("[TableHashFull] same=\(same ? 1 : 0) reused=\(reused) measured=\(measuredN)", category: "Height")
            }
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
                // [F46] 发布只做两件事：更新 layout 的 itemAttributes + heightDeltaSincePrepare，
                // 补偿只由 layout 的 invalidation context 给出（不再在布局外写 offset / 不再 Fix2）。
                let preOff = cv?.contentOffset.y ?? -1
                let preCvH = cv?.contentSize.height ?? -1
                let layout = cv?.collectionViewLayout as? MessageListLayout
                let preTotal = layout?.totalHeightForProbe ?? -1
                let cycle = HeightSelfCheck.beginPublishCycle()
                // [F45-4] 占位行（无 attr 且高 = stub 44）不许发布：先等测完再发，最多等 5 拍。
                let placeholders = (0..<table.count).filter { p.attrs[$0] == nil && table.heights[$0] == 44 }.count
                if placeholders > 0, HeightSelfCheck.placeholderSkips < 5 {
                    HeightSelfCheck.placeholderSkips += 1
                    AppLogger.shared.warn("[SkipPlaceholder] n=\(placeholders) rows=\(table.count) total=\(Int(table.total)) cycle=\(cycle) try=\(HeightSelfCheck.placeholderSkips)", category: "Height")
                    isBuilding = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        HeightTableProbe.collectionView?.collectionViewLayout.invalidateLayout()
                    }
                    if dirty, let n = pending { dirty = false; pending = nil; start(n) }
                    return
                }
                HeightSelfCheck.placeholderSkips = 0
                // [F39] 行序/身份检查
                if let oldT = oldTable {
                    var diffIdx = -1
                    let n = min(oldT.count, table.count)
                    for i in 0..<n where oldT.ids[i] != table.ids[i] { diffIdx = i; break }
                    if diffIdx == -1 && oldT.count != table.count { diffIdx = n }
                    if cycle <= 3 || diffIdx >= 0 {
                        let of3 = oldT.ids.prefix(3).map { String($0.prefix(10)) }
                        let nf3 = table.ids.prefix(3).map { String($0.prefix(10)) }
                        AppLogger.shared.warn("[Order] n=\(table.count) oldN=\(oldT.count) diffIdx=\(diffIdx)", category: "Height")
                    }
                }
                HeightTableProbe.lastTable = table
                if HeightSelfCheck.dumpCorpus, !HeightSelfCheck.corpusDumped, table.count == p.ids.count {
                    HeightSelfCheck.corpusDumped = true
                    HeightSelfCheck.writeCorpus(table: table, ids: p.ids, width: p.width)
                }
                if let layout {
                    layout.applyPublishedTable(table, old: oldTable)
                } else {
                    cv?.collectionViewLayout.invalidateLayout()
                }
                let publishMS = (CFAbsoluteTimeGetCurrent() - p0) * 1000
                AppLogger.shared.warn(String(format: "[TableAsync] build=%.1f publish=%.1f rows=%d total=%d dirty=%d patch=%d/%d",
                    buildMS, publishMS, table.count, Int(table.total), dirty ? 1 : 0, reused, measuredN), category: "Height")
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
    /// [F45-4] 连续跳过占位表的次数（上限 5，避免 attr 永远不来时死等）。
    nonisolated(unsafe) static var placeholderSkips = 0
    /// [F49] 置 1 时，patch 建表会同时做一遍整表重建并比对（验收用，默认关）
    nonisolated(unsafe) static var verifyFullTable = false
    /// [F51] 验收：publish 时把当前表导出成 corpus.json（{id,markdown,height,kind} + params 快照）
    nonisolated(unsafe) static var dumpCorpus = false
    nonisolated(unsafe) static var lastMarkdown: [String: String] = [:]
    nonisolated(unsafe) static var corpusDumped = false
    /// [F57] 设备内纯函数复算：读 height-corpus.json，逐行 markdown→engine 再比一次
    nonisolated(unsafe) static var recomputeDone = false

    /// [F44] 进入新的一拍：序号 +1，并把「只补一次」的额度重置。
    /// 由发布路径在**动任何东西之前**调用，保证 [Fix2] 的 cycle 与表严格同拍。
    static func beginPublishCycle() -> Int {
        publishCount += 1
        return publishCount
    }

    /// [F51] 把当前表导出成离线复算用的 corpus（markdown 用渲染侧同源字符串）
    @MainActor
    static func writeCorpus(table: HeightTable, ids: [String], width: CGFloat) {
        var params = HeightLayoutParams()
        params.chrome = RowStyle.chrome(for: .assistantText)
        let rows: [[String: Any]] = ids.enumerated().map { (i, id) in
            ["id": id, "kind": String(id.prefix(2)),
             "markdown": lastMarkdown[id] ?? "",
             "height": Double(table.heights[i])]
        }
        let snap: [String: Any] = ["width": Double(width), "insetTop": Double(params.insetTop),
            "insetBottom": Double(params.insetBottom), "lineFragmentPadding": Double(params.lineFragmentPadding),
            "lineSpacing": Double(params.lineSpacing), "paragraphSpacing": Double(params.paragraphSpacing),
            "maxLines": params.maxLines, "exclusionCount": params.exclusionCount,
            "chrome": Double(params.chrome), "fontSignature": RowStyle.fontSignature]
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs/fixture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // [F56] 拆解两行：一行短文本、一行含表格（若存在）
        var breaks: [[String: Any]] = []
        let candidates = ids.enumerated().filter { !(lastMarkdown[$0.element] ?? "").isEmpty }
        let pick = Array(candidates.prefix(1)) + Array(candidates.filter { (lastMarkdown[$0.element] ?? "").contains("|") }.prefix(1))
        for (i, id) in pick {
            guard let md = lastMarkdown[id] else { continue }
            let attr = AttributedStringFactory.build(markdown: md)
            let b = HeightEngine.breakdown(for: attr, width: width, params: params)
            breaks.append(["id": id,
                           "usedRaw": Double(b.usedRaw), "usedCeil": Double(b.usedCeil), "usedFloor": Double(b.usedFloor),
                           "nLines": b.nLines, "lineHeights": b.lineHeights.map(Double.init),
                           "fontLineHeight": Double(b.fontLineHeight), "ascender": Double(b.ascender),
                           "descender": Double(b.descender), "leading": Double(b.leading),
                           "final": Double(b.final), "md": String(md.prefix(40))])
        }
        let payload: [String: Any] = ["params": snap, "rows": rows, "breaks": breaks]
        if let d = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? d.write(to: dir.appendingPathComponent("height-corpus.json"), options: .atomic)
            AppLogger.shared.warn("[CorpusDump] rows=\(rows.count) width=\(Int(width))", category: "Height")
        }
    }


    /// [F57] 设备内纯函数复算（同平台、同代码、同参数；不读表、不碰布局）
    @MainActor
    static func runRecompute() {
        guard !recomputeDone else { return }
        recomputeDone = true
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs/fixture", isDirectory: true)
        let url = dir.appendingPathComponent("height-corpus.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["rows"] as? [[String: Any]] else {
            AppLogger.shared.warn("[Recompute] corpus 缺失或解析失败", category: "Height")
            return
        }
        let ps = root["params"] as? [String: Any] ?? [:]
        var params = HeightLayoutParams()
        func num(_ k: String, _ d: CGFloat) -> CGFloat {
            if let n = ps[k] as? NSNumber { return CGFloat(n.doubleValue) }
            return d
        }
        params.insetTop = num("insetTop", params.insetTop)
        params.insetBottom = num("insetBottom", params.insetBottom)
        params.lineFragmentPadding = num("lineFragmentPadding", params.lineFragmentPadding)
        params.lineSpacing = num("lineSpacing", params.lineSpacing)
        params.paragraphSpacing = num("paragraphSpacing", params.paragraphSpacing)
        params.chrome = num("chrome", params.chrome)
        params.maxLines = Int(num("maxLines", 0))
        let width = num("width", 343)
        var measured = 0, bad = 0, skipped = 0
        var deltas: [Double] = []
        var details: [[String: Any]] = []
        var samples: [[String: Any]] = []
        for r in rows {
            guard let id = r["id"] as? String, let md = r["markdown"] as? String,
                  let expect = (r["height"] as? NSNumber)?.doubleValue else { continue }
            if md.isEmpty { skipped += 1; continue }
            let attr = AttributedStringFactory.build(markdown: md)
            let h = HeightEngine.height(for: attr, width: width, params: params)
            let d = Double(h) - expect
            measured += 1; deltas.append(d)
            if samples.count < 3 {
                samples.append(["id": id, "corpus": expect, "recompute": Double(h), "delta": d])
            }
            if abs(d) > 0.5 {
                bad += 1
                details.append(["id": id, "markdown": String(md.prefix(40)),
                                "corpus": expect, "recompute": Double(h), "delta": d])
            }
        }
        deltas.sort()
        let med = deltas.isEmpty ? 0 : deltas[deltas.count / 2]
        let mn = deltas.first ?? 0, mx = deltas.last ?? 0
        AppLogger.shared.warn(String(format: "[Recompute] rows=%d measured=%d skippedConstant=%d bad=%d minΔ=%.2f medianΔ=%.2f maxΔ=%.2f",
            rows.count, measured, skipped, bad, mn, med, mx), category: "Height")
        for s in samples {
            AppLogger.shared.warn(String(format: "[Recompute] id=%@ corpus=%.1f recompute=%.1f Δ=%.2f",
                s["id"] as? String ?? "-", (s["corpus"] as? Double) ?? 0,
                (s["recompute"] as? Double) ?? 0, (s["delta"] as? Double) ?? 0), category: "Height")
        }
        for d in details.prefix(5) {
            AppLogger.shared.warn("[Recompute] FAIL id=\(d["id"]!) md=\(d["markdown"]!) corpus=\(d["corpus"]!) recompute=\(d["recompute"]!)", category: "Height")
        }
        let out: [String: Any] = ["rows": rows.count, "measured": measured, "skippedConstant": skipped,
                                  "bad": bad, "min": mn, "median": med, "max": mx,
                                  "fails": details, "params": ps]
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) {
            try? d.write(to: dir.appendingPathComponent("recompute-result.json"), options: .atomic)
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
        HeightKeyGen.text(for: item)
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

    nonisolated(unsafe) static var forceRebuild = false
    nonisolated(unsafe) static var missTick = 0
    nonisolated(unsafe) static var missPending = false

    @MainActor
    static func run(items: [MessageListItem],
                    width: CGFloat,
                    markdown: (MessageListItem) -> String?,
                    state: @escaping (MessageListItem) -> (kind: String, expanded: Bool)? = { _ in nil },
                    keys: [String]? = nil,
                    rebuild: @escaping () -> Void = {},
                    actual: (MessageListItem) -> CGFloat?,
                    maxSamples: Int = 200) {
        guard width > 1 else {
            AppLogger.shared.warn("[SelfCheck] skip reason=width-invalid width=\(width)", category: "Height")
            return
        }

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
        if sig == lastSignature, HeightTableProbe.lastTable?.count == items.count, !forceRebuild {
            return
        }
        forceRebuild = false

        // [F19] 主线程只做快照：attr + 常量；测量交给后台单飞队列（不再阻塞本帧）
        let tSnap = CFAbsoluteTimeGetCurrent()
        var ids: [String] = []
        var attrs: [NSAttributedString?] = []
        var constants: [CGFloat] = []
        var misses: [(Int, String, String)] = []   // [TableMiss] (idx, id, kind)
        var constKeys: Set<String> = []
        var folded: Set<String> = []
        ids.reserveCapacity(items.count); attrs.reserveCapacity(items.count); constants.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            ids.append(keys?.indices.contains(i) == true ? keys![i] : rowKey(item))
            switch item {
            case .assistantBlock:
                let st = state(item)
                if st?.kind == "thinking" {
                    // [2026-12-13] 思考行 = 固定高度指示器（屏上 44pt），内容不进高度。
                    attrs.append(nil); constants.append(44); folded.insert(ids[ids.count-1])
                } else if st?.kind == "other" {
                    // 工具块在列表里渲染 EmptyView（折叠成思考后面的圆点）⇒ 行高必须是 0，
                    // 否则就是“指示器下方一条 36pt 空白”。
                    let k = ids[ids.count-1]
                    attrs.append(nil)
                    constants.append(0)
                    constKeys.insert(k); folded.insert(k)
                } else if let md = markdown(item) {
                    lastMarkdown[ids[ids.count-1]] = md
                    attrs.append(AttributedStringFactory.build(markdown: md)); constants.append(0)
                } else {
                    // 拿不到 markdown 也没有状态：工具/占位块，列表里是 EmptyView ⇒ 0 高。
                    // （文本块有 markdown，会走上面的测量分支；真缺 markdown 的那一帧由
                    //  签名变化触发下一轮重建，不会长期停在 0。）
                    attrs.append(nil); constants.append(0); constKeys.insert(ids[ids.count-1])
                }
            case .wholeMessage:
                if let md = markdown(item), !md.isEmpty { lastMarkdown[ids[ids.count-1]] = md; attrs.append(AttributedStringFactory.build(markdown: md)); constants.append(0) }
                else { attrs.append(nil); constants.append(48); misses.append((ids.count-1, ids[ids.count-1], "w:")) }
            case .assistantHeader: attrs.append(nil); constants.append(26); constKeys.insert(ids[ids.count-1])
            case .assistantFooter: attrs.append(nil); constants.append(24); constKeys.insert(ids[ids.count-1])
            default: attrs.append(nil); constants.append(0)
            }
        }
        // [TableMiss] 有内容行拿不到 markdown：不许用 36/48 当最终高度发布，整表暂不发布。
        if !misses.isEmpty {
            for m in misses.prefix(3) {
                AppLogger.shared.warn("[TableMiss] idx=\(m.0) kind=\(m.2) id=\(m.1.prefix(24)) reason=markdown-nil", category: "Height")
            }
            HeightTableProbe.lastTable = nil
            AppLogger.shared.warn("[NoTable] miss=\(misses.count) → 清空旧表并安排重建", category: "Height")
            missPending = true
            if missTick >= 5 {
                AppLogger.shared.warn("[TableMissStuck] total=\(misses.count) ticks=\(missTick) → 停止重试", category: "Height")
                missTick = 0; missPending = false
                return
            }
            missTick += 1
            let delay = 0.05 * pow(2.0, Double(missTick - 1))
            AppLogger.shared.warn("[TableRetry] n=\(missTick) why=\(missTick <= 2 ? "attr-ready" : "timeout") delay=\(String(format: "%.2f", delay))", category: "Height")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { rebuild() }
            return
        }
        HeightTableProbe.constantKeys = constKeys
        HeightTableProbe.foldedKeys = folded
        if missPending {
            AppLogger.shared.warn("[TableMissResolved] misses=0 afterTicks=\(missTick)", category: "Height")
            missTick = 0; missPending = false
        }
        lastSignature = sig

        // [F49] 逐行内容指纹：markdown/常量 + 宽度 + attr 长度（只用来判断"这行要不要重测"）
        var hashes: [UInt64] = []
        hashes.reserveCapacity(ids.count)
        for (i, item) in items.enumerated() {
            var h: UInt64 = 1469598103934665603
            for b in ids[i].utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            if let md = markdown(item) { for b in md.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 } }
            h = (h ^ UInt64(attrs[i]?.length ?? 0)) &* 1099511628211
            h = (h ^ UInt64(max(width, 0) * 100)) &* 1099511628211
            hashes.append(h)
        }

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
        HeightTableAsync.request(ids: ids, attrs: attrs, constants: constants, width: width,
                                 params: params, hashes: hashes)

        AppLogger.shared.warn("[SelfCheck] done measured=\(measured) noMarkdown=\(noMarkdown) withActual=\(withActual) maxΔ=\(String(format: "%.1f", maxDelta))",
                              category: "Height")
    }
}
