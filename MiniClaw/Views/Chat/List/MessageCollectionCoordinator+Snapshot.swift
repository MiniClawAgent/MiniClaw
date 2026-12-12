import SwiftUI
import UIKit
import Combine
import Foundation

extension MessageCollectionView.Coordinator {

        /// When a snapshot is deferred (e.g. streaming UI updates suspendedFlag),

        // MARK: - 高度播种的唯一入口（2026-09-13 出入口统一）

        /// 「保证某些 index 有**当期**高度条目」的作用域策略。
        ///
        /// 此前这件事散在**三处**、各写一遍循环，策略不同但语义同一 —— 现在收敛为一个入口
        /// + 一个显式策略参数（与 `MessageListLayout.MemoPolicy` 同一思路）。
        /// 差异成为**参数**，而不是"散落在三个地方、靠注释各自说明"的隐式差别。
        enum SeedScope {
            /// 全部 item。`seedHeight` 内部对 `.measured` 早退 ⇒ 不会覆盖实测值（只刷新估算/预演）。
            case all
            /// 本次**新增**的 item：先只清索引条目（**保留** memo，见下）再播种。
            case inserted([MessageListItem])
            /// 仅这些 index（UIKit 预取回调）：只给尚未实测的行播种，避免全表扫描。
            case indices([Int])
        }

        /// 高度播种的**唯一入口**。
        ///
        /// ⚠️ **调用时机由调用方保证，且不可变**（顺序敏感点 S1/S4）：
        /// `inserted` 与 `missing` 两次播种**必须早于 `dataSource.apply`** —— 否则 apply 触发的
        /// 布局 `prepare()` 会读不到条目、落 `estimatedItemHeight`(200pt) 兜底 ⇒ 虚高帧 ⇒
        /// 手势期收缩被拒 ⇒ **拖动期大片空白**（真机量化 Σ928.6pt/38 格位）。
        /// 本函数只统一**实现**，不改变各调用点的时间位置。
        /// [H1] trigger 由**调用方**按语义显式给出（不在 sampler 内部猜）：
        /// `.all` = 首次/整表播种 → `seed`（不进判据）；其余（索引/新增项重播）算 `font`。
        static func sampleTrigger(for scope: SeedScope) -> String {
            if case .all = scope { return "seed" }
            return "font"
        }

        func seedHeights(_ scope: SeedScope, rows: [MessageListItem],
                         messages: [RenderMessage], width: CGFloat, reason: SeedReason) {
            // [H2.5 诊断] 播种是否真的跑了、写了多少行
            #if DEBUG
            AppLogger.shared.info("[SeedScope] begin scope=\(scope) rows=\(rows.count)", category: "Cache", subsystem: "Height")
            // [H2] 填充解析器：写入点调用，返回该行可测的 (attr, chrome, blockID)
            var bi: [UUID: AssistantBlock] = [:]
            for m in messages { for b in m.blocks { bi[b.id] = b } }
            viewController?.messageListLayout?.fillResolver = { idx in
                guard idx >= 0, idx < rows.count,
                      case .assistantBlock(_, let bid) = rows[idx],
                      let blk = bi[bid], blk.kind == .text,
                      let a = blk.cachedAttributedString, a.length > 0 else { return nil }
                return (a, RowStyle.chrome(for: .assistantText), bid.uuidString)
            }
            #endif
            // [H1 · 2026-11-28 采样] 一批播种**结束后**再采：此时 cachedHeight 已是本批写入值，
            // 才是"新口径 vs 当前值"的真实偏差。测量在后台串行队列，主线程只做拷贝。
            defer {
                if let layout = viewController?.messageListLayout {
                    // [H2 · 填充通道] 全部可测行入队（不抽样、不去重、不静默丢），
                    // 后台测量后写 store；采样通道（HeightSampler）仍按 1/5 只打日志。
                    var blockIndex: [UUID: AssistantBlock] = [:]
                    for m in messages { for b in m.blocks { blockIndex[b.id] = b } }
                    self.blockIndex = blockIndex
                    // 会话 token：换会话/换内容即变化，用于丢弃过期 payload（防止 A 会话写进 B）
                    let token = "\(messages.count):\(messages.first?.id.uuidString ?? "-")"
                    HeightFillQueue.shared.setSessionToken(token)
                    var bCount = 0, bAttr = 0, bNoAttr = 0
                    var payloads: [HeightFillQueue.Payload] = []
                    payloads.reserveCapacity(rows.count)
                    for (i, it) in rows.enumerated() {
                        if case .assistantBlock = it { bCount += 1 }
                        guard case .assistantBlock(let smid, let sbid) = it,
                              let blk = blockIndex[sbid], blk.kind == .text else { continue }
                        guard let attr = blk.cachedAttributedString, attr.length > 0 else { bNoAttr += 1; continue }
                        bAttr += 1
                        // 注：layout 的 contentKey 在 defer 时刻可能尚未填充（实测 blocks=0），
                        // 故仍用计算键；两者格式是否一致是 J0 待查项（engine 4/10 疑由此）。
                        // ⚠️ lastWrittenKeys 在 defer 时刻为空（实测 blocks=0）：
                        // 播种的实际写入口不是 `setEntry`（见下一轮待查），故回退到计算键。
                        guard let ck = Self.contentKey(for: it, messages: messages,
                                                       messageIndex: messageIndex, blockIndex: blockIndex) as String? else { continue }
                        // [H4 · RowLen] 与 [RowY] 同 hkey：补"内容长度"，N/C/B 判据必需
                        #if DEBUG
                        AppLogger.shared.info(
                            "[RowLen] hkey=\(String(ck.prefix(1))):\(MessageListLayout.fnv8(ck + "@\(Int(width))")) len=\(attr.length)",
                            category: "Cache", subsystem: "Height")
                        #endif
                        var params = HeightLayoutParams()
                        params.chrome = RowStyle.chrome(for: .assistantText)
                        let fp = HeightFingerprint(contentHash: HeightFingerprint.hash(ck),
                                                   layoutSignature: params.signature,
                                                   attachmentShape: "\(blk.id)")
                        payloads.append(.init(key: HeightItemKey(item: ck, widthKey: Int(width.rounded())),
                                              attr: attr, width: width, params: params,
                                              legacyH: layout.cachedHeight(at: i) ?? 0,
                                              fingerprint: fp, sessionToken: token, trigger: reason.trigger))
                        // 采样通道（只打日志，不负责填充）
                    }
                    // [H2 · J0b] 非文本行兜底：每行必须有一条记录（engine/prewarm/estimated 皆可），
                    // missing=0 要成为结构保证，而不是靠运气。这里只写常量估计，不做测量。
                    var estimatedRows = 0
                    for it in rows {
                        let k = HeightKeyGen.key(it, width: width)
                        guard RowHeightStore.shared.sourceOf(key: k) == nil else { continue }
                        let est: CGFloat
                        switch it {
                        case .assistantHeader: est = 44
                        case .assistantFooter: est = 36
                        case .wholeMessage:    est = 200
                        default:               est = 200
                        }
                        let mp = HeightLayoutParams()
                        let fpw = HeightKeyGen.fingerprint(item: it, width: width, params: mp, attachment: "-")
                        RowHeightStore.shared.seed(key: k, height: est, source: .estimated,
                                                   cause: .seed, fingerprint: fpw)
                        estimatedRows += 1
                    }
AppLogger.shared.info("[FillGate] rows=\(rows.count) b=\(bCount) attr=\(bAttr) noAttr=\(bNoAttr) estimated=\(estimatedRows) scope=\(scope) reason=\(reason.rawValue)",
                                          category: "Cache", subsystem: "Height")
                }
            }
        }

        func applySnapshot(messages rawMessages: [RenderMessage], caller: String = "?") {
            // [H2.5 诊断] 播种入口是否被执行、被哪个守卫挡掉
            #if DEBUG
            AppLogger.shared.info("[Snapshot] enter caller=\(caller) msgs=\(rawMessages.count) vm=\(vm == nil ? "nil" : "ok") loading=\(vm?.isLoadingSession ?? false)",
                                  category: "Cache", subsystem: "Height")
            #endif
            guard let vm,!vm.isLoadingSession else {
                #if DEBUG
                AppLogger.shared.info("[Snapshot] skipped caller=\(caller) reason=\(vm == nil ? "vm-nil" : "loading")",
                                      category: "Cache", subsystem: "Height")
                #endif
                #if DEBUG
                AppLogger.shared.info("[Snapshot] exit-at=L83", category: "Cache", subsystem: "Height")
                #endif
                return
            }

            // Single UI-collection sink for EVERY
            let messages = rawMessages.contains(where: { $0.isInternalBridge })
                ? rawMessages.filter { !$0.isInternalBridge }
                : rawMessages

            // anchorY may no longer line up, so restart it on the next tap.
            lastJumpedUserId = nil

            if attachmentSizeChangedSub == nil {
                attachmentSizeChangedSub = NotificationCenter.default.publisher(for: .miniClawAttachmentSizeChanged)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let alog = AppLogger(category: "AttachmentSize")
                        guard let self else { return }
                        guard let cv = self.viewController?.collectionView,
                              let layout = cv.collectionViewLayout as? MessageListLayout else {
                            alog.warning("[AttachmentSize] infra missing")
                            #if DEBUG
                            AppLogger.shared.info("[Snapshot] exit-at=L103", category: "Cache", subsystem: "Height")
                            #endif
                            return
                        }
                        // [2026-09-13 「带图片回复上滑跳位」修复·诊断] 本 handler 是**唯一**会对
                        // "全表高度"动手、却**完全没有偏移锚定**的路径；而只有附件（图片）会发这个
                        // 通知 —— 正好解释了"只有带图片的 AI 回复才跳"。
                        //
                        // 图片附件高度是**异步**确定的：`attachmentBounds` 先返回占位 200pt，
                        // 加载完成后返回真实高度并发出本通知（机制见 `MarkdownAttachments` 中
                        // "SwiftUI sizeThatFits → attachmentBounds → placeholder 200pt … 异步加载
                        // 完成，attachmentBounds now returns 280pt" 那段注释）。于是原实现造成两件事：
                        //   ① 全表 `invalidateHeight` 之后**没有重播种** ⇒ 每个 index 都变"无条目"，
                        //      `prepare()` 只能落到「按内容键前缀选类型常量」（`b:` → 36/40），
                        //      离屏长正文被算成几十点 ⇒ **contentSize 整体塌缩**；
                        //   ② 塌缩之后 `contentOffset` 是**数值不变**的 ⇒ 同一数值指向完全不同的内容
                        //      ⇒ 用户看到的就是「突然跳到聊天记录的其他位置」。
                        // 修法与既有纪律一致：失效后立刻重播种（唯一入口）+ 重排前后按身份锚定。
                        let urlStr = (notification.object as? String) ?? "<nil>"
                        // 贴底时**不**锚定 —— 那时应继续贴底，交给既有 pin 机制（contentSize KVO）。
                        let topAnchor: ViewportTopAnchor? =
                            (self.scrollMode == .autoScrolling || self.isNearBottom())
                            ? nil : self.viewportTopAnchor()
                        let visibleIPs = cv.indexPathsForVisibleItems.sorted()
                        var cleared = 0
                        for ip in visibleIPs {
                            if let cell = cv.cellForItem(at: ip) as? SelfSizingCell {
                                cell.clearCachedHeight()
                                layout.invalidateHeight(at: ip.item)
                                cleared += 1
                            }
                        }
                        // ── 只失效「含该附件的那些行」（全表失效是历史遗留，且**有害**）────────
                        // 通知的 object 是**来源串**（src），不是消息 id ⇒ 按内容反查归属。
                        // 为什么不能全表：全表失效 + 全表 reconfigure 会在图片异步加载期间**反复**
                        // 把 cell 打回"重新量一次"的状态，而重量的那一刻 storage 可能还没重建完
                        // ⇒ 量出 `orig=451.7→pref=32.0` 这种荒唐值（真机 22:33:26 实证），
                        // 而收缩又被手势期策略拒绝 ⇒ 帧留在 451.7、内容只有一小截
                        // = 「文字被裁 + 下面一大片空白」。
                        let seedMessages = self.snapshotMessages.isEmpty
                            ? (self.vm?.messages ?? []) : self.snapshotMessages
                        var byId: [UUID: RenderMessage] = [:]
                        for m in seedMessages { byId[m.id] = m }
                        var affected: Set<Int> = []
                        for (i, item) in self.prevSnapshotIds.enumerated() {
                            guard case .assistantBlock(let mid, let bid) = item,
                                  let msg = byId[mid],
                                  let blk = msg.blocks.first(where: { $0.id == bid }),
                                  blk.kind == .text,
                                  blk.content.contains(urlStr) else { continue }
                            affected.insert(i)
                        }
                        // 归属查不到（src 被规范化过 / 该行已不在快照里）⇒ 退化为"只处理可见行"，
                        // **绝不退回全表**：全表正是上面那个荒唐测量的来源。
                        if affected.isEmpty { affected = Set(visibleIPs.map(\.item)) }
                        for idx in affected {
                            layout.invalidateHeight(at: idx)
                            (cv.cellForItem(at: IndexPath(item: idx, section: 0)) as? SelfSizingCell)?
                                .clearCachedHeight()
                        }
                        // 失效后**只对这几行**重播种：唯一入口 `seedHeights(.indices:)`，
                        // 且 rows 与 messages 来自**同一次快照**（都用 `prevSnapshotIds` + 同一份
                        // `seedMessages`）—— 此前用 `rows: prevSnapshotIds` 配"现场取的 vm.messages"，
                        // 两侧 id 集合可能已经错位 ⇒ 成片 `[Seed] 消息 … 无块 … 兜底估高 44pt`。
                        self.seedHeights(.indices(Array(affected)), rows: self.prevSnapshotIds,
                                         messages: seedMessages, width: cv.bounds.width, reason: .initialLoad)
                        if let snapshot = self.dataSource?.snapshot() {
                            // 只重配**受影响的那几行**：原先 `reconfigureItems(全部)` 会把整表 cell
                            // 打回"重新量一次"，那正是 `orig=451.7→pref=32.0` 荒唐测量的来源。
                            var snap = snapshot
                            let items = snapshot.itemIdentifiers
                            let ids = Array(affected).sorted()
                                .compactMap { $0 < items.count ? items[$0] : nil }
                            if !ids.isEmpty { snap.reconfigureItems(ids) }
                            self.dataSource?.apply(snap,animatingDifferences: false)
                        }
                        DispatchQueue.main.async {
                            for ip in cv.indexPathsForVisibleItems {
                                (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                            }
                            layout.invalidateLayout()
                            if self.clampAfterSessionLoad {
                                self.scrollToLastItem()
                            } else {
                                // ── B. 重排后按**身份**把锚点 item 放回同一屏内位置 ──────────
                                // 全表失效时 `aboveΣ` 无法求和（"上方变化"退化成"整表变化"），
                                // 故只能靠"同一个 item 回到同一屏内位置"。
                                self.restoreViewportTopAnchor(topAnchor,reason: "attachmentSize")
                            }
                        }
                        alog.info("[AttachmentSize] url=\(urlStr) cleared=\(cleared)/\(visibleIPs.count) affected=\(affected.count) clamp=\(self.clampAfterSessionLoad)")
                    }
            }

            if thinkingToggleSub == nil {
                thinkingToggleSub = NotificationCenter.default.publisher(for: .thinkingBlockToggled)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let tlog = AppLogger(category: "ChatList.Collapse")
                        guard let self else {
                            tlog.warning("[Collapse] sink fired but self gone")
                            #if DEBUG
                            AppLogger.shared.info("[Snapshot] exit-at=L202", category: "Cache", subsystem: "Height")
                            #endif
                            return
                        }
                        guard let blockId = notification.object as? UUID else {
                            tlog.warning("[Collapse] notif object not UUID: \(String(describing: notification.object))")
                            #if DEBUG
                            AppLogger.shared.info("[Snapshot] exit-at=L206", category: "Cache", subsystem: "Height")
                            #endif
                            return
                        }
                        guard let cv = self.viewController?.collectionView,
                              let layout = cv.collectionViewLayout as? MessageListLayout,
                              let snapshot = self.dataSource?.snapshot() else {
                            tlog.warning("[Collapse] block=\(blockId.uuidString.prefix(8)) infra missing: cv=\(self.viewController?.collectionView != nil) ds=\(self.dataSource != nil)")
                            #if DEBUG
                            AppLogger.shared.info("[Snapshot] exit-at=L212", category: "Cache", subsystem: "Height")
                            #endif
                            return
                        }
                        // The layout-side
                        // a tall empty gapH below the collapsed pill (user
                        var matched = false
                        for (i,item) in snapshot.itemIdentifiers.enumerated() {
                            if case .assistantBlock(_,let bid) = item,bid == blockId {
                                matched = true
                                let beforeLayout = layout.cachedHeight(at: i)
                                let ip = IndexPath(item: i,section: 0)
                                let cellOpt = cv.cellForItem(at: ip) as? SelfSizingCell
                                let frameH = cellOpt?.frame.size.height ?? -1
                                if let cell = cellOpt {
                                    cell.clearCachedHeight()
                                }
                                layout.invalidateHeight(at: i)
                                var snap = snapshot
                                snap.reconfigureItems([item])
                                self.dataSource?.apply(snap,animatingDifferences: false)
                                layout.invalidateLayout()
                                tlog.info("[Collapse] HIT block=\(blockId.uuidString.prefix(8)) idx=\(i) cellFound=\(cellOpt != nil) frameH=\(String(format: "%.1f", frameH)) beforeLayout=\(beforeLayout.map { String(format: "%.1f", $0) } ?? "nil")")
                                DispatchQueue.main.async { [weak cv, weak layout] in
                                    let cv = cv
                                    let layout = layout
                                    let after = cv?.cellForItem(at: ip)?.frame.size.height ?? -1
                                    let afterLayout = layout?.cachedHeight(at: i)
                                    tlog.info("[Collapse] POST block=\(blockId.uuidString.prefix(8)) idx=\(i) frameH=\(String(format: "%.1f", after)) layoutCache=\(afterLayout.map { String(format: "%.1f", $0) } ?? "nil") delta=\(String(format: "%.1f", after - frameH))")
                                }
                                break
                            }
                        }
                        if !matched {
                            tlog.warning("[Collapse] MISS block=\(blockId.uuidString.prefix(8)) not in snapshot (items=\(snapshot.itemIdentifiers.count))")
                        }
                    }
            }

            messageIndex.removeAll(keepingCapacity: true)
            for (i,msg) in messages.enumerated() {
                messageIndex[msg.id] = i
            }

            let currentIds = Set(messages.map(\.id))
            let removedIds = Set(cellBridgeMap.keys).subtracting(currentIds)
            for id in removedIds { bridgeSheetSubs.removeValue(forKey: id) }
            cellBridgeMap = cellBridgeMap.filter { currentIds.contains($0.key) }

            var newRows: [MessageListItem] = []
            for message in messages {
                switch message.role {
                case .user,.compactDivider,.systemInfo:
                    newRows.append(.wholeMessage(message.id))
                case .assistant:
                    newRows.append(.assistantHeader(message.id))
                    // 按 timelineOrder 兜底排序(2026-08-10):渲染层不依赖数据源顺序,
                    // 保证重进会话/流式收敛后「思考→工具→正文」按真实发生顺序显示,
                    // 即使块复用缓存复用了流式中途的 blocks 也不会错序。
                    let sortedBlocks = message.blocks.sorted {
                        if $0.timelineOrder != $1.timelineOrder { return $0.timelineOrder < $1.timelineOrder }
                        return $0.id.uuidString < $1.id.uuidString
                    }
                    for block in sortedBlocks {
                        newRows.append(.assistantBlock(message.id,block.id))
                    }
                    // 2026-09-05 TopFlow要求：**每一条** AI 回复都持久显示状态行（已完成/已停止/
                    // 已中断 + 耗时），不再只显示最后一条。
                    // [Stage 1 · §6.3.1 A19] 原判据是六路析取
                    // `isLastAssistant || role == .assistant || error != nil
                    //  || streamInterruptCount>0 || canResume || showUsage`。本分支已在
                    // `switch message.role { case .assistant: }` 内，而 `RenderMessage.role` 是
                    // 不可变 `let`（RenderModels.swift:285）⇒ 第二项**结构上恒真**，整个析取恒真。
                    // 故简化为无条件追加；连带删掉 `isLastAssistant`——它是一次
                    // `messages.last(where:)` 的 **O(n) 线性扫描**，且因析取短路被**先求值再丢弃**，
                    // 每条 assistant 消息白跑一次。
                    newRows.append(.assistantFooter(message.id))
                }
            }

            // [2026-09-13 出入口统一·删除冗余实现] 原此处先调 `layout.updateCacheForSnapshot`，
            // 随后又有一次 `remapHeights` 对**同一 old→new 映射**跑一遍 —— 两份实现做同一件事，
            // 且 `remapHeights` 是前者的**严格超集**（还搬 contentKeyByIndex / footerHugByIndex /
            // metricsTagByIndex）；早退路径上 old==new 属恒等映射，前者净效果为零。⇒ 语义等价，已删除。

            // ── 段 0：身份迁移（唯一入口 `remapHeights`）· 必须早于任何播种 ──────────
            //
            // [2026-09-13 P3·S4「由注释变结构」] 此前 `remapHeights` 排在 `seedHeights(.all)`
            // **之后**，而两者都写 `contentKeyByIndex` ⇒ 互相拆台：
            //   ① `.all` 播种先按**新索引**重写整表内容键（`seedHeight` 内的 `setContentKey`）；
            //   ② 随后的 `remapHeights` 用 `contentKeyByIndex[oldIndex]` 去写 `newIndex`
            //      —— 读到的是「新索引体系下**旧下标**那个 item 的键」，与被搬移条目自带的键错配。
            // 后果（`currentEntry` 的键一致性判据）：`stored != cur` ⇒ 刚迁移来的 `.measured`
            // 条目被整体判为陈旧 ⇒ **迁移等于白做**；`footerHugByIndex` 同样被搬错。
            // 顺序改成「先迁移、后播种」即根治：迁移读到的是**原封未动的旧键**（正确），
            // 播种随后安装正确的新键，并对内容未变的 `.measured` 条目早退（保留实测值）。
            //
            // 身份集合未变时是恒等映射，跳过（省一次全表重建）。
            let identityUnchanged = (newRows == prevSnapshotIds)
            let oldRows = prevSnapshotIds
            let oldSet = Set(prevSnapshotIds)
            let inserted = newRows.filter { !oldSet.contains($0) }
            // 高度按行身份存储，行号位移不再丢条目 ⇒ 只需要把**当前顺序**告诉布局，
            // 让「行号 → 身份」的翻译可用。不再有 remap（它的 `continue` 就是丢条目的入口）。
            // 即使 identityUnchanged 也同步一次：开销是一次数组赋值，换来顺序永不过期。
            viewController?.messageListLayout?.setOrder(newRows)
            viewController?.messageListLayout?.markdownProvider = self

            // ── 段 1：播种（唯一入口 `seedHeights`）───────────────────────────────
            if viewController?.messageListLayout != nil {
                seedHeights(.all, rows: newRows, messages: messages,
                            width: viewController?.collectionView.bounds.width ?? 390, reason: .initialLoad)
            }
            itemToIndex.removeAll(keepingCapacity: true)
            for (i,item) in newRows.enumerated() {
                itemToIndex[item] = i
            }

            // them. Not just the LAST
            if vm.isProcessing {
                var streamingIds: [UUID] = []
                if let lastMsg = messages.last,lastMsg.role == .assistant {
                    streamingIds.append(lastMsg.id)
                }
                for msg in messages where msg.role == .assistant && msg.id != messages.last?.id {
                    let hasLiveTool = msg.blocks.contains { blk in
                        switch blk.toolStatus {
                        case .running,.streaming: return true
                        default: return false
                        }
                    }
                    if hasLiveTool { streamingIds.append(msg.id) }
                }
                var ranges: [Range<Int>] = []
                for id in streamingIds {
                    guard let start = newRows.firstIndex(of: .assistantHeader(id)) else { continue }
                    var end = start+1
                    while end<newRows.count,Self.item(newRows[end],belongsTo: id) {
                        end += 1
                    }
                    ranges.append(start..<end)
                }
                ranges.sort { $0.lowerBound<$1.lowerBound }
                viewController?.messageListLayout?.streamingCellRanges = ranges
            } else {
                viewController?.messageListLayout?.streamingCellRanges = []
            }
            //
            viewController?.messageListLayout?.isAutoScrollPinning = (scrollMode == .autoScrolling)
            let oldCount = prevSnapshotIds.count
            // created RenderMessage/AssistantBlock objects (new UUIDs) — the
            //
            snapshotMessages = messages

            // [2026-09-11 TopFlow补充] 最终回复（loop 末轮）**后面不接任何指示器**，
            // 借不到「指示器出现」的节律 → 改在「整轮结束」（isProcessing 由 true→
            // false）时对最后一个文本块失效重测，避免最终回复少字/少行。
            // 必须放在早退之前：终态那次 item 身份集合通常不变（footer 还是同一个
            // item），早退会让后续所有失效逻辑都不执行。
            let nowProcessing = vm.isProcessing
            if lastWasProcessing,!nowProcessing {
                reseedTrailingTextBlock(rows: newRows,messages: messages)
            }
            lastWasProcessing = nowProcessing

            // 段 0 已算好 `identityUnchanged` / `oldRows` / `inserted`，此处只做提交。
            if identityUnchanged { return }
            prevSnapshotIds = newRows

            var snapshot = NSDiffableDataSourceSnapshot<MessageCollectionView.Section,MessageListItem>()
            snapshot.appendSections([.main])
            snapshot.appendItems(newRows,toSection: .main)
            let snapshotLayout = viewController?.messageListLayout
            // [2026-09-09 快照缓存重映射] 身份重映射已上移到「段 0」——**必须早于播种**
            // （理由见段 0 注释：先迁移读到的是旧键，后迁移读到的是被播种改写过的键）。
            // 此处只保留 `snapshotLayout` 供下方 apply 前后的 offset 补偿使用。

            // [2026-09-11 TopFlow思路] loop 结构决定「回复之后必接思考/工具指示器」——
            // 指示器出现的那一刻 = 上一段文本块已定型（后面不可能再长字）。
            // 利用这个天然节律：在 dataSource.apply **之前**先把上一段文本块的索引高度
            // 作废并重测，让补齐发生在「新指示器渲染之前」——视觉顺序变成
            // 「上一句收尾 → 指示器出现」，消除原来「新卡先出、旧句后跳」的割裂。
            // 相比「给 HeightEntry 加内容版本」：不改结构、不动优先级、不引入新状态。
            if !inserted.isEmpty {
                let insertedSet = Set(inserted)
                for item in inserted {
                    guard let insIdx = newRows.firstIndex(of: item) else { continue }
                    reseedTextBlock(before: insIdx,rows: newRows,messages: messages,insertedSet: insertedSet)
                }
            }

            // [2026-09-13 空白根治] **把新 item 的高度播种提到 `dataSource.apply` 之前**。
            //
            // 病根：此前「inserted 补播」与「缺失条目全扫补播」都排在 apply **之后**，而 apply
            // 会立刻触发一次布局 `prepare()`。那一刻这些 index 还没有条目 ⇒ `prepare()` 落到
            // 兜底 `estimatedItemHeight`(200pt) ⇒ **帧被算成 200**；随后 PLAF 量出真实值
            //（如 36/40/57pt）要求收缩，而 `shouldInvalidateLayout` 的 `deferSelfSizing` 分支
            // 在**手势期间一律拒绝收缩**（`MessageListLayout.swift:356-374`）⇒ cell 继续占据
            // 200pt 虚高帧 ⇒ **大片空白**；settle 时 `applyDeferredHeights()` 才落盘 ⇒ 空白
            // "松手即消失"。
            // 真机量化（`[DeferShrink]` 台账，一次拖动 3 秒内）：Σ|delta| = **928.6pt**、
            // 单条最大 **−164.0pt**（`200.0→36.0`）、`pos` **全部 inside**、src 为
            // estimated×8 / precalc×3。`[BlankProbe2]` 同步显示 `cellH=200/contentH=118`
            //（差 82pt）与 `cellH=40/contentH=0`。
            //
            // ⚠️ 注意 `−164.0 / 200→36` 与 2026-09-12 那次「`liveShrink` 抖动事故」的数字
            // **逐位相同**：那次是用「禁止手势期收缩」修掉的，代价正是今天这个空白。
            // 两者同根 = **帧被算成 200**。故**治本点是别让 `prepare()` 看到 200**，
            // 而不是放宽那个门（放宽＝把 −160pt 的抖动放回来）。
            // 播种提前后：`prepare()` 直接读到正确条目 ⇒ 既不产生虚高帧、也就没有"需要拒绝的
            // 收缩" ⇒ 空白与抖动同时不成立。这也是 `reseedTextBlock(before:)`（本文件）
            // 已经采用的正确时序（"让补齐发生在渲染之前"）。
            // [2026-09-13] 此处原先写死行号 `:247`，已因搬移失效 —— 跨文件/跨段引用一律用符号名。
            if let cv = viewController?.collectionView {
                // 两处播种统一走同一入口（策略成为参数）：新增项 → 缺失项。
                // ⚠️ 时机仍在 `dataSource.apply` **之前**（顺序敏感点 S1）。
                if !inserted.isEmpty {
                    seedHeights(.inserted(Array(inserted)), rows: newRows,
                                messages: messages, width: cv.bounds.width, reason: .initialLoad)
                }
                // [2026-11-15 高度重写] 原先这里还有一次 `.missing` 全表扫描（判据 cachedHeight==nil）。
                // 它恒不生效：前面的 `.all` 已逐条播种，而 `seedHeight` 的每条出口都会写条目。
                // 删掉省下每次快照一次 O(n) 扫描；`cachedHeight` 现在也永不因"内容过期"返回 nil
                // （过期只降级、不丢高度），这个判据本身已失去意义。
            }

            snapshotLayout?.suppressContentOffsetAdjustment = true
            flushingNow = true
            cellConfigCount = 0
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = true
            dataSource.apply(snapshot,animatingDifferences: false)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = false
            viewController?.collectionView.setNeedsLayout()
            // [C1 · §10] 行数进健康画像（`render-health.json` 的 rows）。
            RenderHealth.shared.noteSnapshot(rows: snapshot.itemIdentifiers.count)

            // [2026-11-21] 队列接续时 isProcessing 可能 true→true（旧轮结束与新轮启动发生在同一
            // runloop，Combine 的 removeDuplicates 把这次翻转吞掉）⇒ updateLastCellBridge 不触发
            // ⇒ 上一条消息的「回复中」永久残留。每次快照后异步对账一次 active 标志（异步是为了
            // 不在布局/更新事务里写 @Published）。
            DispatchQueue.main.async { [weak self] in
                self?.updateLastCellBridge()
            }

            if let cv = viewController?.collectionView {
                // [2026-09-13 空白根治] 原在此处的两段补播——「本次新增（inserted）补播」与
                // 「按缺失条目全扫补播」——**已上移到 `dataSource.apply` 之前**（见上方同名
                // 根治注释）。它们排在这里（apply 之后）时，apply 触发的那次布局 `prepare()`
                // 看不到新 index 的条目 ⇒ 落到 200pt 兜底 ⇒ 虚高帧 ⇒ 拖动期空白。
                // 提前后此处无需补播，那次为"补播后必须重排"而设的 `!deferSelfSizing` 门控
                // 也随之取消（不再存在"补播晚于布局"的窗口）。
                cv.layoutIfNeeded()
                snapshotLayout?.suppressContentOffsetAdjustment = false
                flushingNow = false
                let rawMaxOff = cv.contentSize.height-cv.bounds.height+cv.adjustedContentInset.bottom
                let maxOff = max(0,rawMaxOff)
                // [2026-11-15 空白] offset 越界兜底：下面的收缩分支只覆盖「行数减少」，
                // 而 footer 状态变化/工具块/思考块收缩时**行数不变**，此前没有任何 clamp
                // ⇒ offset 停在内容底部之外，底部留白。这里补一条与行数无关的通用收敛。
                if cv.contentOffset.y > maxOff + 0.5, !cv.isDragging, !cv.isDecelerating {
                    cv.setContentOffset(CGPoint(x: 0, y: maxOff), animated: false)
                    applySubViewportCompensation(caller: "snapshot-overrun", forceRelax: true)
                } else if newRows.count<oldCount && cv.contentOffset.y>maxOff {
                    cv.setContentOffset(CGPoint(x: 0,y: maxOff),animated: false)
                    // overflowH region — re-evaluate compensation so any
                    // and would leave a permanent blank gapH at the bottom.
                    applySubViewportCompensation(caller: "snapshot-shrink", forceRelax: true)
                } else if scrollMode == .autoScrolling && maxOff>0 && !HeightTableProbe.inGrowthWindow {
                    cv.contentOffset.y = maxOff
                    // flushingNow suppresses it. The coalesced scroll (80ms) catches the
                } else if scrollMode == .autoScrolling && maxOff>0 {
                    // [F48] 增长窗口：贴底跟随交给 layout 的 contentOffsetAdjustment，这里让位
                    AppLogger.shared.warn("[ManualOffset] src=snapshot.pin skip=1 maxOff=\(maxOff)", category: "Height")
                    scheduleCoalescedScroll()
                } else {
                    applySubViewportCompensation(caller: "snapshot-subVP")
                }
                // under flushingNow=true, which suppresses the contentSize KVO
                // (sub-viewport overflowH) without anyone updating vm.isNearBottom,
                if let vm = self.vm {
                    let nbFlag = isNearBottom()
                    if vm.isNearBottom != nbFlag {
                        #if DEBUG
                        // [Stage 2 · A1 收口·第三轮] 本处是 `applySnapshot` 内的**独立**写点
                        //（不走 `syncScrollFlags`），且 `applySnapshot` 可经
                        // `updateUIViewController` → `rebindViewModelIfNeeded` 落在更新事务内。
                        SwiftUIUpdatePhase.reportIfInUpdate("applySnapshot.isNearBottom")
                        #endif
                        vm.isNearBottom = nbFlag
                    }
                }
                syncScrollFlags()
                #if DEBUG
                // [T1 验证基建] 夹具：进入会话后按哨兵把视口**精确**停在 top/mid/bottom 并落盘截图。
                // 无 `logs/.fixture` 哨兵时是空操作（见 `FixtureHarness.noteSnapshotApplied`）。
                FixtureHarness.noteSnapshotApplied(cv: cv, vm: vm)
                #endif
                // [T-perf 2026-09-08 渲染架构专项] 首帧稳定后后台预测量：把全部
                // 文本块的精确高度预先写入统一缓存——滑动到任何位置（含消息边界）
                // 时 PLAF 直接命中缓存，消除「首次进入视口 hosting 实测 60-144ms/
                // 块」的边界卡顿。仅会话进入类快照触发（流式增量快照不需要）。
                // [2026-09-08 交汇处卡顿修复] 触发名单加入**流式结束**（stream-end /
                // bind4b-blockCount）：本轮流式产生的新块从未被 prewarm 覆盖 →
                // 回滑到新旧消息交汇处时首入视口全量实测 → 定点卡一下。流式结束
                // 为低频事件，强制预排版（绕过 30s 去重）。
                let isStreamEnd = caller.contains("stream-end") || caller.contains("bind4b")
                if caller.contains("loadSession") || caller.contains("suspend-resume")
                    || caller.contains("bind1-messages") || isStreamEnd {
                    Self.scheduleHeightPrewarm(messages: messages, cvWidth: cv.bounds.width,
                                               force: isStreamEnd)
                }
                // [2026-09-17 **撤销自动触发**] 此处原有对 `runStage0HarnessOnce()` 的调用，
                // 它会在每次会话进入时**主动程序化滚动 6 步 ×3 遍**。后果是**用户一进会话就被自动
                // 滚到别处**（用户实测反馈），属不可接受的干扰，故**删除该调用**。
                //
                // 结论：LayoutHarness 改为**纯 opt-in**——没有任何自动触发点；即便从调试器手动调用，
                // 它也要求 `ScrollMetricsRecorder.shared.isEnabled` 为真（见 `+Scrolling.swift`）。
                // 而且它本来就**替代不了人工拖动**（程序化滚动不产生 `isTracking`/`isDragging`，
                // 拿不到 M10/M11/M12/[DeferShrink]/[SettleAnchor] 的数据），
                // 用户已明确由自己完成全部拖动 ⇒ 自动触发没有存在价值，只有副作用。
                //
                // ⚠️ 数据有效性影响：此前几轮里 `[Stage0][harness]` 的指标、以及 M13/M14/M15 的样本，
                // 有一部分是在**这个自动滚动之后**的状态取的 ⇒ 需要用"关闭 harness 的纯人工拖动"重取一遍。
            } else {
                snapshotLayout?.suppressContentOffsetAdjustment = false
                flushingNow = false
            }
        }

        /// 播种单个 item 的估高（原种子循环主体，抽成方法以便 apply 后对被
        /// 清理的 insert 索引重播）。applySnapshot 里旧 cell 脏写被清掉后必须
        /// [T-perf 2026-09-08 渲染架构专项] 后台高度预测量：进入会话首帧稳定后，
        /// 对全部文本块用**独立 TextKit1 栈**（线程隔离，不与主线程共享任何
        /// layout 对象）排版出精确高度，连同渲染结果一并写入进程级统一缓存
        ///（MarkdownRenderCache）——滑动到任何位置（含消息边界）时 PLAF 的
        /// hosting 实测直接命中缓存，消除「首次进入视口 60-144ms/块」的边界卡顿。
        /// 每次会话进入类快照都会重跑（缓存命中时写入为幂等 no-op，成本仅后台排版）。
        /// [2026-09-08 风暴修复] 前版缺陷：① caller "bind1-messages" 匹配**所有**快照
        ///（含流式期每 400ms 一次）→ 每次全量重测 428 块 + 1284 次零散 MainActor
        /// 写回轰炸主线程（snap.diffable applied 8552ms）。修复：30s 去重窗口 +
        /// 主线程收集时增量过滤（已有高度的块跳过）+ 测量完一次性批量写回。
        private static var lastPrewarmAt: CFTimeInterval = 0

        /// [2026-09-08] `force` = 流式刚结束（stream-end/bind4b）：本轮流式产生的
        /// 新块此前从未被 prewarm 覆盖（触发名单只有会话进入类 caller + 30s 去重），
        /// 用户回滑到「新旧消息交汇处」时这些块首入视口 → 含表格块走
        /// `mtv.attributedText` 全量重排（755-811ms）→ **定点卡一下**。
        /// 流式结束是低频事件，此处强制预排版（绕过 30s 去重）。
        private static func scheduleHeightPrewarm(messages: [RenderMessage], cvWidth: CGFloat, force: Bool = false) {
            let now = CACurrentMediaTime()
            guard force || now - lastPrewarmAt > 30 else { return }
            lastPrewarmAt = now

            let fontSize = FontSettings.shared.scaledMessage(16.5)
            // 两个探测宽度：PLAF 以 402（边界宽）/370（内容宽）交替询问，都预填。
            let widths = [Int(cvWidth), Int(cvWidth - 32)].filter { $0 > 50 }
            guard !widths.isEmpty else { return }
            // 主线程收集 + 增量过滤：统一缓存已有全部宽度高度的块跳过
            //（流式期重复快照时 entries 几乎为空 → 后台任务直接返回，零成本）。
            // [2026-09-08] **含附件块不再被排除**：height-only entry（store(height:)
            // 已与 attributed 解耦）使附件块也能只缓存高度；后台独立 TextKit 栈排版
            // 会调用 attachmentBounds——已核对其全部为纯计算（UIFont 系统字体 +
            // 尺寸算术），无主线程状态依赖，后台测量安全。仅 **不写 attributed**
            //（附件实例与 renderer 身份耦合，维持既有口径）。
            var entries: [(key: String, attr: NSAttributedString, rich: Bool)] = []
            for m in messages where m.role == .assistant {
                for blk in m.blocks where blk.kind == .text && !blk.content.isEmpty {
                    guard let attr = blk.cachedAttributedString, attr.length > 0 else { continue }
                    // [B2] 预热的 key 必须与绘制侧同一个串（renderText），否则预热写进去的高度
                    // 在屏上永远命中不了 —— "后台算了一遍、前台再算一遍"的隐性浪费。
                    let c = blk.renderText
                    // [2026-09-13 缓存串味修复] 补结构判据：源文启发式 `hasRichSyntax` 只查
                    // `$$`，漏判行内 `$...$`（会产出 MathAttachment）⇒ 会放行带附件的产物
                    // 进共享缓存。故对渲染产物本身再判一次，与 MarkdownView 写入口径统一。
                    // [2026-09-13 判据统一] 该"源文 OR 产物"组合已收口为唯一入口
                    // `hasRichSyntaxOrAttachment`，此处改为调用它（不再各自拼一遍）。
                    let rich = AssistantBlock.hasRichSyntaxOrAttachment(c,rendered: attr)
                    let key = MarkdownRenderCache.key(for: c, fontSize: fontSize)
                    if widths.allSatisfy({ MarkdownRenderCache.shared.cachedHeight(for: key, width: $0) != nil }) {
                        continue // 已有全部宽度高度——增量跳过
                    }
                    entries.append((key, attr, rich))
                }
            }
            guard !entries.isEmpty else { return }
            // 跨 Task 边界传递的非 Sendable 负载（NSAttributedString 等）装入
            // @unchecked Sendable 盒：这些值由后台任务独占构造、只读传递，
            // 不跨线程共享可变状态，语义与迁入前一致。
            let entryBox = MeasuredEntryBox(entries: entries)
            Task.detached(priority: .utility) {
                // 独立 TextKit1 栈：NSLayoutManager 非线程安全，但本栈为
                // 后台任务私有实例、不与主线程共享，排版只读不可变 attrStr。
                var results: [(key: String, attr: NSAttributedString, heights: [Int: CGFloat], rich: Bool)] = []
                for entry in entryBox.entries {
                    let storage = NSTextStorage(attributedString: entry.attr)
                    let lm = NSLayoutManager()
                    let tc = NSTextContainer(size: CGSize(width: CGFloat(widths[0]), height: .greatestFiniteMagnitude))
                    tc.lineFragmentPadding = 0
                    lm.addTextContainer(tc)
                    storage.addLayoutManager(lm)
                    var heights: [Int: CGFloat] = [:]
                    for w in widths {
                        // [D1 · C2] 口径收敛：不再自算 usedRect，交给 HeightEngine（trimmed + inset/chrome）
                        var wp = HeightLayoutParams()
                        wp.insetTop = 4; wp.insetBottom = 4
                        heights[w] = HeightEngine.height(for: entry.attr,
                                                         width: CGFloat(w),
                                                         params: wp)
                    }
                    results.append((entry.key, entry.attr, heights, entry.rich))
                }
                // 测量完一次性批量写回（避免逐块 MainActor 调度轰炸主线程）。
                // 含附件块只写 heights（height-only entry）——不写 attributed
                //（附件实例与 renderer 身份耦合，维持既有口径）。
                let resultBox = MeasuredResultBox(results: results)
                await MainActor.run {
                    for r in resultBox.results {
                        if !r.rich {
                            MarkdownRenderCache.shared.store(attributed: r.attr, key: r.key)
                        }
                        for (w, h) in r.heights {
                            // [Stage 3 · S3.1] **只补不覆盖**的语义不再靠特例方法，
                            // 而由「`.prewarm` 是最低等级」构造性保证（见 `HeightGrade`）。
                            // 本栈与渲染引擎不同源（实测同内容同宽度矮 12.3pt），覆盖会毒化
                            // 屏上测量 → 裁尾。
                            MarkdownRenderCache.shared.store(height: h, key: r.key, width: w, grade: .prewarm)
                        }
                    }
                }
            }
        }

        /// 重新播种，否则该 item 落到 `estimatedItemHeight`(200pt) 并首次自测
        /// 大修正 → 重进会话上滑抖动（2026-09-06）。
        /// 从行尾往前找第一个「已完结文本块」，把它作废并重测（供指示器插入时调用）。
        ///
        /// [2026-09-11 掉帧修复] reseed 处在插入的关键路径上，**禁止同步 TextKit
        /// 全量精测**——含表格块一次 50-80ms 主线程，loop 中每个工具结果/思考块
        /// 插入都触发 → 整页掉到 30fps（真机 09-11 实录）。只走两条便宜路径：
        /// ① 统一缓存命中（内容定型后多半已有精确高度）→ 精确 precalc；
        /// ② miss → 便宜估算；真实值由 cell 自 sizing 修正（本来就要跑）+
        /// 流式结束的 scheduleHeightPrewarm 后台补齐统一缓存。
        private func reseedTextBlock(before index: Int,
                                     rows: [MessageListItem],
                                     messages: [RenderMessage],
                                     insertedSet: Set<MessageListItem>) {
            guard let layout = viewController?.messageListLayout,
                  let cv = viewController?.collectionView else { return }
            guard case .assistantBlock(let mid,_) = rows[index] else { return }
            var j = index-1
            while j >= 0 {
                if !Self.item(rows[j],belongsTo: mid) { return }
                if case .assistantBlock(let m2,let b2) = rows[j],m2 == mid,
                   !insertedSet.contains(rows[j]),
                   let msg = messages.first(where: { $0.id == mid }),
                   let blk = msg.blocks.first(where: { $0.id == b2 }),
                   blk.kind == .text,!blk.content.isEmpty {
                    let textWidth = max(cv.bounds.width-32,100)
                    let uKey = MarkdownRenderCache.key(
                        for: blk.renderText, fontSize: FontSettings.shared.scaledMessage(16.5))
                    if let uH = MarkdownRenderCache.shared.cachedHeight(for: uKey, width: Int(textWidth)) {
                        // [2026-09-11 修正] 仅在统一缓存有**真实精高**时才 purge+播种——
                        // 此前缓存 MISS 时无条件 purge 后落粗估：把 cell 自 sizing 正在
                        // 维护的实测高替换成偏矮估算，恰在指示器插入瞬间裁尾（真机
                        // IMG_4663 实锤）。MISS 时不动条目：流式中活 cell 的高度由
                        // 自 sizing 管线维护，比任何粗估都准。
                        // [B1-4d · 2026-11-24] 终态**必须重测**，不再直接采纳缓存值：
                        // 缓存高度可能来自旧内容/旧宽度/旧字体（实测出现过 h=1408 vs 实测 1455，差 47pt≈两行）。
                        // 有可测串就重测并写回；没有才退回缓存值。
                        let remeasured: CGFloat? = blk.cachedAttributedString.flatMap {
                            blk.hasFreshRenderedContent
                                ? Self.measureAttributedStringHeight($0, width: textWidth) : nil
                        }
                        layout.invalidateHeight(at: j, memo: .indexOnly)
                        layout.applyIfAllowed(
                            (remeasured ?? uH) + 4,
                            source: .precalc,
                            provenance: remeasured == nil ? "precalc.unifiedCache" : "precalc.tailHitRemeasure",
                            at: j)
                        AppLogger.shared.info(
                            "[Reseed] HIT blk=\(b2.uuidString.prefix(8)) h=\(Int(uH)) idx=\(j)",
                            category: "ChatList.Heights")
                    } else {
                        AppLogger.shared.info(
                            "[Reseed] MISS-KEEP blk=\(b2.uuidString.prefix(8)) idx=\(j)（保留实测高）",
                            category: "ChatList.Heights")
                    }
                    return
                }
                j -= 1
            }
        }

        /// 整轮结束时的兜底：重测**最后一个文本块**（= 最终回复，后面没有指示器）。
        /// 便宜路径原则同上（禁止同步精测，见 reseedTextBlock 注释）。
        private func reseedTrailingTextBlock(rows: [MessageListItem],messages: [RenderMessage]) {
            guard let layout = viewController?.messageListLayout,
                  let cv = viewController?.collectionView else { return }
            var j = rows.count-1
            while j >= 0 {
                if case .assistantBlock(let mid,let bid) = rows[j],
                   let msg = messages.first(where: { $0.id == mid }),
                   let blk = msg.blocks.first(where: { $0.id == bid }),
                   blk.kind == .text,!blk.content.isEmpty {
                    let textWidth = max(cv.bounds.width-32,100)
                    let uKey = MarkdownRenderCache.key(
                        for: blk.renderText, fontSize: FontSettings.shared.scaledMessage(16.5))
                    if let uH = MarkdownRenderCache.shared.cachedHeight(for: uKey, width: Int(textWidth)) {
                        // [2026-11-25 文末空白] **终态必须实测**：缓存值可能是流式中间态（含末尾空段落/
                        // 半行），直接采纳就会在"正文 ↔ 状态行"之间留一行空白（真机实测 16pt，
                        // 退出重进才消失）。能测就必须测，只有拿不到可用串时才退回缓存。
                        let remeasured: CGFloat? = blk.hasFreshRenderedContent
                            ? blk.cachedAttributedString.flatMap { attr -> CGFloat? in
                                attr.length > 0
                                    ? Self.measureAttributedStringHeight(attr, width: textWidth, forceTextKit: true)
                                    : nil
                              }
                            : nil
                        // [2026-11-25 终态跳一行] 终态校正会让最后一行矮掉约一行高；如果列表贴底，
                        // contentOffset 会被 UIKit 夹到新的 maxOff ⇒ 肉眼就是"完成时跳一下"。
                        // 这里把这次校正包进 0.18s 动画：内容平滑收拢，而不是硬跳。
                        let oldH = layout.cachedHeight(at: j) ?? (uH + 4)
                        let shrinking = ((remeasured ?? uH) + 4) < oldH - 0.5
                        layout.invalidateHeight(at: j, memo: .indexOnly)
                        let finalH = (remeasured ?? uH) + 4
                        // [P3] 终态重测 = 精确测量 ⇒ 按 `.measured` 写，并带 `terminal.` 前缀：
                        // 写入口据此把它当**权威值**，同内容的旧实测不得再把它改矮。
                        // [H3 搬家 · W3] 终态写入收敛到 applyFinalIfAllowed（纯漏斗，无 rank 守卫；
                        // 真保护仍是 ① terminalAuthority）
                        layout.applyFinalIfAllowed(finalH,
                                                   provenance: remeasured == nil ? "terminal.unifiedCache" : "terminal.tailRemeasure",
                                                   at: j)
                        // [H1 · 2026-11-28 采样·终态] 流式结束后的实测写入，是 measured_trimmed 档的唯一来源。
                        if let attr = blk.cachedAttributedString, attr.length > 0 {
                        }
                        // [H1 · 2026-11-28 影子] 新口径旁路：只打日志，不改布局。
                        // 旧值 = 刚写入的 finalH（legacy 口径），新值 = RowMeasurer（usedRect+inset）。
                        if let attr = blk.cachedAttributedString {
                            let key = HeightItemKey(item: "b:\(mid.uuidString):\(bid.uuidString)",
                                                    widthKey: Int(textWidth.rounded()))
                            let fp = HeightFingerprint(contentHash: HeightFingerprint.hash(blk.content),
                                                       layoutSignature: HeightLayoutParams().signature,
                                                       attachmentShape: "\(msg.attachments.count)")
                            let reqs = [HeightMeasureRequest(key: key, content: attr, width: textWidth,
                                                             params: HeightLayoutParams())]
                            RowMeasurer.measureBatch(reqs) { results in
                                guard let r = results.first else { return }
                                HeightDiagnostics.shared.recordShadow(
                                    key: key, fingerprint: fp,
                                    old: finalH, new: r.height, isStreaming: false, ms: r.ms)
                            }
                        }
                        AppLogger.shared.info(
                            "[Reseed] TAIL-HIT blk=\(bid.uuidString.prefix(8)) cached=\(Int(uH)) measured=\(remeasured.map { String(Int($0)) } ?? "nil") final=\(Int(finalH)) old=\(Int(oldH)) idx=\(j)",
                            category: "ChatList.Heights")
                        if shrinking, let cv = viewController?.collectionView, isNearBottom() {
                            // 平滑收拢：只影响这一帧的呈现，不改任何高度数值。
                            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                                cv.layoutIfNeeded()
                            }
                        }
                        if RowMeasure.isEnabled, let realH = remeasured {
                            RowMeasure.shadow("tailHit", old: uH + 4, new: realH + 4,
                                              detail: "blk=\(bid.uuidString.prefix(8)) idx=\(j)")
                        }
                    } else if let attrStr = blk.cachedAttributedString, blk.hasFreshRenderedContent {
                        // [2026-11-22 空白修复] 统一缓存 MISS 时，旧逻辑「保留流式实测高」，
                        // 而流式期的实测高可能比终态内容高一行（真机：正文结束到状态行 ~52pt 空白）。
                        // 终态只发生一次，这里用与初始播种同源的精确测量补算，避免把流式中间态高度留成终态。
                        let measured = Self.measureAttributedStringHeight(attrStr, width: textWidth)
                        layout.invalidateHeight(at: j, memo: .indexOnly)
                        // [H3 搬家 · W4] 终态（尾块重测）同样走 applyFinalIfAllowed（纯漏斗，真保护是 ①）
                        layout.applyFinalIfAllowed(measured + 4, provenance: "terminal.tailRemeasure", at: j)
                        AppLogger.shared.info(
                            "[Reseed] TAIL-MISS-REMEASURE blk=\(bid.uuidString.prefix(8)) idx=\(j) h=\(Int(measured))",
                            category: "ChatList.Heights")
                    } else {
                        AppLogger.shared.info(
                            "[Reseed] TAIL-MISS-KEEP blk=\(bid.uuidString.prefix(8)) idx=\(j)（保留实测高）",
                            category: "ChatList.Heights")
                    }
                    // 终态这次不会走 layoutIfNeeded（身份集合未变时早退）→ 主动失效布局，
                    // 推到下一 runloop 与项目既有惯例一致（避免 view update 事务内改布局）。
                    DispatchQueue.main.async { [weak self] in
                        self?.viewController?.messageListLayout?.invalidateLayout()
                    }
                    return
                }
                j -= 1
            }
        }

        private func seedHeight(at i: Int,item: MessageListItem,
                                messages: [RenderMessage],width: CGFloat,
                                isReseed: Bool = false,
                                blockIndex: [UUID: AssistantBlock]? = nil) {
            guard let layout = viewController?.messageListLayout,let vm else { return }
            let cvWidth = width
            // Register the stable
            // estimate is a coarse char-count heuristic (±13–52pt offY),
            let contentKey = Self.contentKey(for: item,messages: messages,messageIndex: messageIndex,
                                             blockIndex: blockIndex)
            layout.setContentKey(contentKey,at: i)
            // Content-aware spacing policy — must run
            // 2026-07-21). Mirrors BridgedAssistantFooter's sections.
            var footerProminent = false
            // 估高与 hug 解耦：hug 只看 prominent（视觉策略不变），
            // 估高按 footer 将渲染的形态取值——终态状态行/回复中指示器
            // 实际 ~18pt，errored/resume 横幅 ~44-56pt，空 footer ~0-4pt。
            // 固定 4pt 种子 vs 18pt 状态行 = 每条历史 AI 回复 +13~14pt
            // 系统性低估，是重进会话上滑抖动的主误差源（2026-09-06 方案 A）。
            var footerEstimate: CGFloat = 4
            if case .assistantFooter(let footerMID) = item {
                let footerMsg = messageIndex[footerMID].flatMap {
                    $0<messages.count ? messages[$0] : nil
                }
                let isTailMsg = messages.last?.id == footerMID
                let errored = footerMsg?.error != nil
                let canResumeFlag = isTailMsg && !errored
                    && vm.canResume && !vm.isProcessing
                let isActive = isTailMsg && vm.isProcessing
                footerProminent = errored || canResumeFlag || isActive
                layout.setFooterHug(!footerProminent,at: i)
                // [2026-11-16] 状态行统一高度：所有形态同一高度，播种不再随状态漂移。
                // 错误条是唯一例外（多行内容，保持自适应）。
                footerEstimate = errored ? 48 : ChatFooterMetrics.height

            }

            // [2026-11-21 空白治本] 无可见文本的块渲染时什么都不画，任何来源的高度都是空白。
            // 必须在所有播种分支之前拦截（item.memo / measured memo / 估高都会给它高度）。
            if case .assistantBlock(let mid, let bid) = item {
                let block = blockIndex?[bid]
                    ?? messages.first(where: { $0.id == mid })?.blocks.first(where: { $0.id == bid })
                if let block, block.kind == .text, !block.hasVisibleText {
                    layout.applyIfAllowed(0, source: .estimated, provenance: "est.invisible", at: i)
                    return
                }
            }

            // 守卫语义 = 旧三字典的「仅实测高度跳过」。合并字典后
            // cachedHeight 对 estimated/precalc 也返回值，若用它挡守卫，
            // 流式文本块的首帧估高会永久冻结（重播种被跳过），正文
            // 停在首帧高度与下方内容重叠（2026-09-05 回归）。
            guard !layout.hasMeasuredHeight(at: i) else { return }

            // [2026-11-21 修复裁尾] 计划高度模式下，正文块**不采信**屏上自测的 measured memo：
            // 真机日志实测同一块 `1286/measured` vs `1302/precalc`（少 16pt），
            // 再进会话时种子优先用 memo ⇒ 尾行被裁；杀进程清空 memo 后反而不裁。
            let plannedTextBlock = MessageListLayout.plannedHeightsOnlyEnabled
                && contentKey.hasPrefix("b:")
            if !plannedTextBlock,
               let memo = layout.measuredHeight(forKey: contentKey,width: cvWidth) {
                // [H3 搬家 · W5] 判定 + 写入统一走 applyPrecalcIfAllowed（唯一入口）。
                layout.applyPrecalcIfAllowed(memo, provenance: "precalc.memo", at: i)
                return
            }
            // [2026-11-21 阶段 3] item 级学习高度：用户气泡/头/尾等无独立测量器的条目，
            // 用上次实测落盘值直接播种（重进会话不再估算→修正）。
            // [2026-11-21] item 学习只服务用户气泡/头/尾；正文块高度必须由测量服务决定，
            // 否则旧学到的值（含「无可见文本块」的 40pt）会抢先播种，直接变成屏上空白。
            // [P3b] 终态正文块也纳入「实测优先」的播种：item 记忆里只存 PLAF 实测值（record 唯一入口），
            // 且写入前已过首屏对账 ⇒ 读取安全；随后 P3a 的对账仍会纠偏。
            if let learned = ItemHeightMemory.shared.height(forKey: contentKey, width: cvWidth) {
                // [H3 搬家 · W6] 判定 + 写入统一走 applyPrecalcIfAllowed（唯一入口）。
                layout.applyPrecalcIfAllowed(learned, provenance: "item.memo", at: i)
                return
            }

            switch item {
            case .assistantHeader:
                // [治本·每行唯一生产者 2026-09-17] 此处原为裸字面量 `28`（`est.literal28`），
                // 而**滚动路径的 `estimateItemHeight` 也写这一行**（现在推导出 25.5）——
                // 两个生产者写同一行 ⇒ 条目与帧各取一个。真机 M24 实证：
                //   `h(header) 帧28.0 / 条目25.5 / PLAF成型25.7`
                // ⇒ **帧停在 28**、条目已是 25.5，而**后写的那个不会刷新帧** ⇒ 屏上留 2.3pt 空白。
                // 收口：header 只由 `estimateItemHeight` 这一个生产者产出（其 25.5 由视图度量推导）。
                layout.applyIfAllowed(
                    Self.estimateItemHeight(item,messages: messages,width: cvWidth),
                    source: .estimated, provenance: "est.estimateItemHeight", at: i)

            case .assistantFooter:
                // Prominent banners (error/resume) measure
                // ~44-56pt; quiet status row / replying indicator
                // ~18pt; empty footer ~0-4pt.
                layout.applyIfAllowed(footerEstimate, source: .estimated, provenance: "est.footer",at: i)

            case .assistantBlock(let msgId,let blockId):
                // [2026-09-13 P3·失败必须显式] 原先这两处是**静默 `return`**：查不到消息、或消息里
                // 找不到该块时，这个 index 就**不写任何高度条目** ⇒ `prepare()` 的 `currentEntry`
                // 取不到值，只能退到「按内容键前缀选类型常量」（`b:` → 36/40）——该常量是**块间**
                // 通用的，对一段长正文远小于真实高度 ⇒ 帧偏矮、且随后要**增长**（手势期放行，
                // 不产生空白，但会造成一次实测跳变与滚动位置抖动）。而且静默降级会把
                // "这条消息高度为什么不对"变成无从下手。（`setContentKey` 在守卫**之前**已写入，
                // 故这里丢的是**条目**、不是键；原先注释写成"落 200pt 兜底"不准确，已更正。）
                // 现改为**显式兜底 + 告警**。
                // 兜底用 `estimateItemHeight`：它不读 `messageIndex`（自己查 `messages`），
                // 故仍可能给出该块类型的真实量级；彻底查不到时退 44pts 保守值。最坏也比"无条目 ⇒ 类型常量"好。
                guard let msgIdx = messageIndex[msgId],msgIdx<messages.count else {
                    let est = Self.estimateItemHeight(item,messages: messages,width: cvWidth)
                    layout.applyIfAllowed(est, source: .estimated, provenance: "est.estimateItemHeight",at: i)
                    AppLogger.shared.info("[Seed] messageIndex 无 \(msgId.uuidString.prefix(8)) → 兜底估高 \(Int(est))pt idx=\(i) reseed=\(isReseed ? 1 : 0)（原为静默留空 ⇒ 该格位无高度条目，prepare 退到块间通用常量）", category: "ChatList.Heights")
                    return
                }
                let msg = messages[msgIdx]
                guard let block = msg.blocks.first(where: { $0.id == blockId }) else {
                    let est = Self.estimateItemHeight(item,messages: messages,width: cvWidth)
                    layout.applyIfAllowed(est, source: .estimated, provenance: "est.estimateItemHeight",at: i)
                    AppLogger.shared.info("[Seed] 消息 \(msgId.uuidString.prefix(8)) 无块 \(blockId.uuidString.prefix(8)) → 兜底估高 \(Int(est))pt idx=\(i) reseed=\(isReseed ? 1 : 0)", category: "ChatList.Heights")
                    return
                }

                // [2026-11-20 重进会话上滑空白] 工具已折叠成思考行后的圆点，
                // 这些行在渲染上是空视图；但播种仍按块类型给了 36pt ⇒ 每颗球下面
                // 垫一条空白，松手重测归零才收起（真机日志 16:31:25 rows 3/4 h=36/estimated）。
                if block.toolStatus != nil {
                    layout.applyIfAllowed(0, source: .estimated, provenance: "est.inlineBadge", at: i)
                    return
                }

                switch block.kind {
                case .text:
                    // [2026-11-21 空白修复] 无可见文本的块（只含协议标记/空行）渲染时什么都不画，
                    // 但旧逻辑仍给 36~40pt 估算高度 ⇒ 每块留一条 20–40pt 空白，多个叠起来就是
                    // 真机看到的「大片空白」。这类块高度必须归零。
                    if !block.hasVisibleText {
                        layout.applyIfAllowed(0, source: .estimated, provenance: "est.invisible", at: i)
                        return
                    }
                    // [2026-11-21 阶段 2] 优先用测量服务的落盘高度：与屏上渲染同源、
                    // 冷启动零重测。没有命中才走下面的旧管线（CT/统一缓存等）。
                    // [2026-09-11 尾部行裁切修复] 陈旧渲染结果**不得**用于精确 precalc：
                    // 它按旧（短）内容算高 → 矮值播种 → 尾部行被裁，且会以「当前内容」
                    // 为 key 回写统一高度缓存形成跨会话污染（重进会话继续命中）。
                    // 判据与渲染侧 prebuilt 采用点同源（hasFreshRenderedContent）。
                    if let attrStr = block.cachedAttributedString, block.hasFreshRenderedContent {
                        let textWidth = max(cvWidth-32,100)
                        let height: CGFloat
                        // [T-perf 2026-09-08] ① 先查进程级统一缓存 heights（与
                        // MarkdownView 渲染分支/后台预填充同 key 体系：content+字号，
                        // 宽度=textWidth 整数化）——重进会话/预填充后全部命中，零排版。
                        let uKey = MarkdownRenderCache.key(
                            for: block.renderText, fontSize: FontSettings.shared.scaledMessage(16.5))
                        if let uH = MarkdownRenderCache.shared.cachedHeight(for: uKey, width: Int(textWidth)) {
                            height = uH  // 统一缓存高度（含 8pt inset）
                        } else {
                            // [2026-09-09] 种子循环改走 CTFramesetter 快路径：
                            // `measureAttributedStringHeight` 是 TextKit1 全量排版，
                            // 冷启动进入长会话时每个文本块都 miss 统一缓存 → 上百次
                            // 全量排版（实测 428 项 ≈ 5s，即「进入长会话 50+ 消息卡」
                            // 的主因）。CTFramesetter 同高度 ±1pt、快 70–700×，
                            // +8 补齐 textContainerInset 以对齐
                            // measureAttributedStringHeight 的语义（其返回值已含 8pt）。
                            // ⚠️ 前提 = **attachment-free**（同 estimateItemHeight 的
                            // CT 用法）：CTFramesetter 不调用 attachmentBounds，
                            // 代码块/表格等附件高度会失真 —— 含富语法块必须退回
                            // TextKit 精测（违反此前提曾致 cell 高度错误撑出大空白）。
                            // [2026-09-13 判据统一] 原为纯源文启发式（`hasRichSyntax`），会漏判
                            // parser 新增的附件类型（如行内 `$...$`）⇒ 含附件的块被送进 CT 快路径
                            // ⇒ 高度失真（矮）且矮值会回写统一缓存。改用唯一入口并带上产物判据
                            //（`attrStr` 就是紧接着要测的那份串，`hasAnyAttachment` 对它是权威的）。
                            if AssistantBlock.hasRichSyntaxOrAttachment(block.content,rendered: attrStr) {
                                height = Self.measureAttributedStringHeight(attrStr,width: textWidth)
                                // [2026-09-12 裁尾修复·含附件块不回写缓存] 本分支测的是
                                // `block.cachedAttributedString`，而**渲染路径对含附件的块会
                                // 重新渲染**（附件实例与 renderer 身份耦合，不能跨上下文共享）
                                // ⇒ 两者**输入不同**，实测差一行（真机实证：播种 1361 vs 渲染
                                // 1379，同一块同一宽度）。矮值一旦进统一缓存，屏上
                                // `sizeThatFits` 就命中它 → representable 高度被钉死 → 末行
                                // 永久被裁（`branch=measure src=unified-cache h=1361` 反复出现，
                                // 而屏上 TextKit 需要 1379）。故本分支**不回写**：权威值由渲染
                                // 路径按新渲染串实测后写回（`sizeThatFits` 的 mtv/尾部路径），
                                // 口径与渲染同源。下方非附件分支的输入与渲染一致，仍照常回写。
                            } else if let authored = block.kind.authoredHeight {
                                // [治本 2026-09-17] **声明了固定高度的类型，禁止走文本测量**。
                                // 真机证据：`precalc.ct 种子2764 → 真值20.3` —— CT 量的是块里的
                                // **文字**，而该类型渲染的是固定 36pt 的胶囊 ⇒ 帧被写成 2764pt，
                                // 屏上就是那片空白。类型自己声明高度后，这条链对它**整条不适用**。
                                height = authored - SelfSizingCell.assistantBlockVerticalChrome
                            } else {
                                height = MarkdownView.ctFramesetterHeight(for: attrStr,width: textWidth) + 8
                                // 回写统一缓存（下次进入/预填充命中，不再重复计算）。
                                // 非附件块：本路径输入（cachedAttributedString）与渲染路径
                                // 完全相同（`pending = pre`），故回写安全、口径同源。
                                MarkdownRenderCache.shared.store(
                                    height: height, key: uKey, width: Int(textWidth), grade: .ct)  // S3.1：ctFramesetterHeight + 8
                            }
                        }
                        // [H3 搬家 · W2] 判定 + 写入统一走 applyPrecalcIfAllowed（唯一入口，漏不了 guard）。
                        layout.applyPrecalcIfAllowed(height+SelfSizingCell.assistantBlockVerticalChrome, provenance: "precalc.ct", at: i)
                        // [H4 · RowLen] 用与 [RowY] 相同的 hkey 关联，补上"内容长度"（N/C/B 判据的必需项）
                        #if DEBUG
                        if let a = block.cachedAttributedString, let ck = layout.contentKey(at: i) {
                            AppLogger.shared.info(
                                "[RowLen] hkey=\(String(ck.prefix(1))):\(MessageListLayout.fnv8(ck + "@\(Int(textWidth))")) len=\(a.length) key=\(ck.prefix(24))",
                                category: "Cache", subsystem: "Height")
                        }
                        #endif
                        // [H1 · 2026-11-28 影子·播种面] 与终态打点同一套口径，扩大样本面：
                        // 进入会话即可拿到一批 (legacy precalc vs 新口径) 对比，不用等用户逐条发消息。
                        if let attr = block.cachedAttributedString, attr.length > 0 {
                            let legacyH = height + SelfSizingCell.assistantBlockVerticalChrome
                            let skey = HeightItemKey(item: contentKey,
                                                     widthKey: Int(textWidth.rounded()))
                            let sfp = HeightFingerprint(contentHash: HeightFingerprint.hash(block.content),
                                                        layoutSignature: HeightLayoutParams().signature,
                                                        attachmentShape: "\(msg.attachments.count)")
                            RowMeasurer.measureBatch([HeightMeasureRequest(key: skey, content: attr,
                                                                           width: textWidth,
                                                                           params: HeightLayoutParams())]) { results in
                                guard let r = results.first else { return }
                                HeightDiagnostics.shared.recordShadow(key: skey, fingerprint: sfp,
                                                                      old: legacyH, new: r.height,
                                                                      isStreaming: false, ms: r.ms)
                            }
                        }
                        #if DEBUG
                        if !isReseed,ScrollMetricsRecorder.shared.isEnabled {
                            let c = block.content
                            let feats = "code=\(c.contains("```") ? 1 : 0)|tbl=\(c.contains("|") ? 1 : 0)|list=\(c.range(of: #"(?m)^\s*[-*+] "#, options: .regularExpression) != nil ? 1 : 0)|head=\(c.range(of: #"(?m)^#{1,6} "#, options: .regularExpression) != nil ? 1 : 0)|icode=\(c.contains("`") ? 1 : 0)|bold=\(c.contains("**") ? 1 : 0)|nl=\(c.filter { $0 == "\n" }.count)|n=\(c.count)"
                            ScrollMetricsRecorder.shared.record(
                                kind: "seed", idx: i, a: height+4,
                                key: contentKey, src: "tv", note: feats,
                                tag: Self.stableCellTag(for: item,messages: messages,messageIndex: messageIndex))
                        }
                        #endif
                    } else if block.content.isEmpty {
                        layout.applyIfAllowed(0, source: .estimated, provenance: "est.literal0",at: i)
                    } else {
                        let est = Self.estimateItemHeight(item,messages: messages,width: cvWidth)
                        layout.applyIfAllowed(est, source: .estimated, provenance: "est.estimateItemHeight",at: i)
                    }
                case .thinking:
                    let est = Self.estimateItemHeight(item,messages: messages,width: cvWidth)
                    layout.applyIfAllowed(est, source: .estimated, provenance: "est.estimateItemHeight",at: i)
                // [Stage 1 · R7] 工具类兜底表已收口到 `AssistantBlockKind.seedFallbackHeight`
                //（唯一定义见 RenderModels.swift）—— 与 `estimateItemHeight` 共用同一张表，
                // 此前两处各自维护同一组常量。等价性：四个返回值与原值逐字相同
                //（.readImageTool→36 / .file→40 / .info→20+行数*16 / default→36）。
                // 不改用 `estimateItemHeight` 是刻意的：那会为每个 item 增加一次
                // `messages.first(where:)` + `blocks.first(where:)` 的 **O(n) 查找**，
                // 而这里 `block` 就在手上 —— 收口不应引入新的扫描成本。
                default:
                    layout.applyIfAllowed(
                        block.kind.seedFallbackHeight(content: block.content),
                        source: .estimated,
                        provenance: block.kind.authoredHeight != nil
                            ? "authored#\(String(describing: block.kind).prefix(14))"
                            : "est.seedFallbackHeight#\(String(describing: block.kind).prefix(14))",
                        at: i)
                }

            case .wholeMessage(let msgId):
                if let msg = messages.first(where: { $0.id == msgId }),
                   msg.role == .user {
                    let effWidth = maxContentWidth>0 ? min(cvWidth,maxContentWidth) : cvWidth
                    // `allowRender: false`：种子循环覆盖全部 item，不能每条都跑
                    // cmark 渲染（50+ 消息 = 上百次串行解析 → 进入会话卡顿）。
                    // 未命中统一缓存时用便宜估算，精度由 cell 首次自 sizing 修正。
                    let h = Self.measureUserBubbleHeight(for: msg,cvWidth: effWidth,
                                                         allowRender: false)
                    if let h {
                        layout.applyIfAllowed(h, source: .precalc, provenance: "precalc.userBubble",at: i)
                        #if DEBUG
                        if !isReseed,ScrollMetricsRecorder.shared.isEnabled {
                            let c = msg.content
                            let cjk = c.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
                            let feats = "cjk=\(cjk ? 1 : 0)|nl=\(c.filter { $0 == "\n" }.count)|n=\(c.count)|att=\(msg.attachments.count)|inAtt=\(msg.inputAttachments.count)|tag=\(c.contains("<user-attached-files>") ? 1 : 0)"
                            ScrollMetricsRecorder.shared.record(
                                kind: "seed", idx: i, a: h,
                                key: contentKey, src: "bubble", note: feats,
                                tag: Self.stableCellTag(for: item,messages: messages,messageIndex: messageIndex))
                        }
                        #endif
                    } else {
                        layout.applyIfAllowed(
                            Self.estimateItemHeight(item,messages: messages,width: cvWidth),
                            source: .estimated, provenance: "est.estimateItemHeight", at: i)
                    }
                } else {
                    let est = Self.estimateItemHeight(item,messages: messages,width: cvWidth)
                    layout.applyIfAllowed(est, source: .estimated, provenance: "est.estimateItemHeight",at: i)
                }
            }
        }

        /// [P0-5] 字体度量变更：清高度缓存**并重播种**。
        ///
        /// `clearHeightCache()` 会连 `contentKeyByItem` 一起清；若不重播种，`prepare()` 对每个
        /// 无条目/无键的行落到 `estimatedItemHeight`（200pt）⇒ 内容总高虚高数倍、同一 offset
        /// 指向别处（跳位），随滚动逐行收缩。宽度变更路径有 `onIndexHeightsPurged` 补播种，
        /// 字体路径此前没有。
        func reconfigureAllCells() {
            guard let layout = viewController?.messageListLayout else { return }
            layout.clearHeightCache()
            seedHeights(.all, rows: prevSnapshotIds, messages: snapshotMessages,
                        width: viewController?.collectionView.bounds.width ?? 390, reason: .fontChange)
            reconfigureVisibleCells()
            layout.invalidateLayout()
        }

        func reconfigureVisibleCells() {
            var snapshot = dataSource.snapshot()
            let all = snapshot.itemIdentifiers
            guard !all.isEmpty else { return }
            // [2026-11-21] 本方法名为"可见"却重配全表：每次拖动 settle 都让 100+ 个 cell
            // 丢掉高度缓存重新测量，表现为松手卡顿 + 高度收敛跳动（审计 P5）。
            // 只重配真正可见的 item；需要全表失效时走 reconfigureAllCells()。
            let visible = (viewController?.collectionView.indexPathsForVisibleItems ?? [])
                .sorted()
                .compactMap { $0.item < all.count ? all[$0.item] : nil }
            guard !visible.isEmpty else { return }
            snapshot.reconfigureItems(visible)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = true
            dataSource.apply(snapshot,animatingDifferences: false)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = false
        }

}

/// 后台高度测量跨 Task 边界传递的非 Sendable 负载（NSAttributedString / 索引表）。
/// 由后台任务独占构造并只读传递，不跨线程共享可变状态——标注 `@unchecked Sendable`
/// 仅为通过 Swift 6 发送检查，运行时语义与迁入前一致。
private struct MeasuredEntryBox: @unchecked Sendable {
    let entries: [(key: String, attr: NSAttributedString, rich: Bool)]
}
private struct MeasuredResultBox: @unchecked Sendable {
    let results: [(key: String, attr: NSAttributedString, heights: [Int: CGFloat], rich: Bool)]
}


// MARK: - [D] step7：原 MessageCollectionCoordinator+Heights.swift 内容整体搬入（文件已删）
extension MessageCollectionView.Coordinator {

        /// Measure with the REAL render
        /// engine: an offscreen MarkdownTextView (MiniClawLayoutManager +
        ///
        /// - Parameter forceTextKit: 强制走与屏上同源的 TextKit 栈（默认 false 时纯文本走 CT 快路径）。
        ///   **终态写回必须 true**：CT 比 TextKit 矮（B1-4c 实测 −10pt/长块，短块也能差 1~2 行），
        ///   拿它当终态高度会直接裁尾。真机事故（2026-11-25）：`TruncL ⚠BAD … tvContentH=246 cellH=214`
        ///   ——差 32pt，内容在 cell 里居中 ⇒ 上下各裁一截。
        static func measureAttributedStringHeight(_ attrStr: NSAttributedString,
                                                  width: CGFloat,
                                                  forceTextKit: Bool = false) -> CGFloat {
            RowMeasure.noteMeasure() // [B1-5] 滚动期测量记账（目标 0）
            // [T-perf 2026-09-08] ≤8000 分支从 measureTextView.sizeThatFits 换成
            // **CTFramesetter**（纯 CoreText，无 TextKit1 的 NSLayoutManager 全量
            // 排版——428 块种子循环 4.5s 的主体）。CT 对内联代码/粗体有 +2..36pt
            // over-measure——**调用方（seedHeight）把结果写 precalc/估算，首帧占位
            // 语义**，hosting 实测/settle 修正会覆盖，偏差可接受（换 70 倍速度）。
            // 语义：含 8pt inset（与 tv 路径一致）。
            //
            // [2026-09-08 修复] CT **不能**用于含附件的字符串：CTFramesetter 不调用
            // 自定义 NSTextAttachment 的 attachmentBounds（表格/代码块/图片/公式/音
            // 视频/文件/分隔线），高度会塌成占位 → precalc 严重偏矮 → 首帧矮一大截、
            // 实测后修正 = 「流式结束跳高 + 上滑抖动」。故含附件块一律走 TextKit。
            // （MarkdownView 的 sizeThatFits 早有同款 hasAnyAttachment 门，此处漏了。）
            if !forceTextKit, attrStr.length <= 8000, !attrStr.hasAnyAttachment {
                // [2026-09-13 去重] 复用全库唯一 CT 测量入口，不再内联重写一遍。
                // 等价性：共享实现用 `CFRange(length: 0)`（Apple 语义=整串），内联版原用
                // `length: attrStr.length`，二者同义；`+8`（= textContainerInset 4+4）由本
                // 调用点承担，与 `+Heights:151`、`Snapshot:637` 的调用口径一致。
                return MarkdownView.ctFramesetterHeight(for: attrStr, width: width) + 8
            }
            // [2026-09-12 裁尾修复·测量引擎同源] 本函数原设计（见上方注释）就是用**离屏
            // MarkdownTextView**（与屏上渲染同一个类、同一 MiniClawLayoutManager、
            // 同一 textContainerInset）作真实引擎；实测代码却退化成「裸 NSLayoutManager +
            // NSTextContainer」自建栈。两者在同一字符串、同一宽度下**差 12.3pt**
            // （真机实证：本栈 usedRect+8 = 1699，屏上 MarkdownTextView.sizeThatFits = 1711.3，
            // 仅差一个 line fragment 的舍入累积）→ 播种把这个矮值写进统一缓存
            // （`[SEED] idx=173 src=textkit uiH=1699`）→ 屏上 `sizeThatFits` 命中同一缓存
            // → cell 少 12.3pt（1703 而非 1715.3）→ 尾部半行永久被裁。
            // 恢复同源：直接用与渲染完全相同的类测量（`measureTextView` 与
            // MarkdownView.sizeThatFits 的 mtv 路径是同一个实例、同一口径）。
            let mtv = Self.measureTextView
            mtv.textContainer.size = CGSize(width: width,height: .greatestFiniteMagnitude)
            mtv.textStorage.setAttributedString(attrStr)
            // 返回值语义不变：MarkdownTextView.sizeThatFits 已含 textContainerInset(8pt)。
            return ceil(mtv.sizeThatFits(CGSize(width: width,height: .greatestFiniteMagnitude)).height)
        }

        static let measureTextView = MarkdownTextView()

        /// Accurate height for a USER
        ///
        /// Layout constants mirror ChatView.userRow:
        /// - font: .system(size: scaledMessage(16.5))
        /// - bubble: .padding(.horizontal,14) .padding(.vertical,10) → +20 height, -28 width
        /// - row: HStack { Spacer(minLength: 60); VStack(spacing:6){ attachments?; bubble } }
        /// - cell: .padding(.horizontal, 16) on the whole row
        /// 进程级持久缓存（2026-09-08）：此前调用方每次传入新建的 throwaway 字典，
        /// 缓存形同虚设 → 种子循环对每条 user 消息反复 UILabel/boundingRect 测量
        ///（386-item 会话种子循环 1411ms 的主要构成）。
        /// [2026-09-11 审计收敛] 与实例侧 userBubbleHeightCache 双轨合一（同 key 同值
        /// 两份拷贝、失效路径分叉）；并发策略对齐 _sharedMeasuredHeights（os_unfair_lock）。
        private nonisolated(unsafe) static var _userBubbleLock = os_unfair_lock_s()
        private nonisolated(unsafe) static var _userBubbleMemo: [String: CGFloat] = [:]
        static func userBubbleMemoValue(forKey key: String) -> CGFloat? {
            os_unfair_lock_lock(&_userBubbleLock)
            defer { os_unfair_lock_unlock(&_userBubbleLock) }
            return _userBubbleMemo[key]
        }
        static func setUserBubbleMemoValue(_ h: CGFloat,forKey key: String) {
            os_unfair_lock_lock(&_userBubbleLock)
            defer { os_unfair_lock_unlock(&_userBubbleLock) }
            _userBubbleMemo[key] = h
        }
        /// 进程级 memo 的清理入口（会话切换/清高度缓存时调用）。
        static func clearUserBubbleMemo() {
            os_unfair_lock_lock(&_userBubbleLock)
            defer { os_unfair_lock_unlock(&_userBubbleLock) }
            _userBubbleMemo.removeAll(keepingCapacity: false)
        }
        /// 附件瓦片区的**渲染真高**（与 `UserAttachmentList` 同源 · 2026-09-13 估高同源）。
        ///
        /// 渲染侧的**实际构成**（`MiniClawHostStubs` 的 `UserAttachmentList`）：
        /// ```
        /// VStack(alignment: .trailing, spacing: 6) {
        ///     媒体(image/video/audio) → LazyVGrid(GridItem(.fixed(64), spacing: 6)
        ///         × max(1, min(media.count, 4)))   // 固定 4 列，tile 边长 64
        ///     文档(非媒体)            → ForEach 每条一行，frame(height: 40)
        /// }
        /// ```
        /// ⇒ 媒体段高 = `rows*64 + (rows-1)*6`（`rows = ceil(media.count / min(media.count,4))`）
        /// ⇒ 文档段高 = `n*40 + (n-1)*6`（**每条一行**，不参与网格）
        /// ⇒ 两段之间再计一次 VStack 的 6pt。
        ///
        /// 原实现把两类附件**一并**按「每行 70pt 的网格」估（`rows*70+6`），失真是结构性的：
        ///   · 纯图片 1 张：估 76pt，实渲染 **64pt** ⇒ **+12pt**
        ///   · 纯文档 1 个：估 76pt，实渲染 **40pt** ⇒ **+36pt**
        ///   · 纯文档 2 个：估 76pt，实渲染 86pt ⇒ −10pt（这侧是低估，安全）
        /// 因手势期 `deferSelfSizing` 的策略是「**只拒绝收缩**、增长放行」，上面那些**高估**
        /// 全部会变成拖动期的**可见空白**，松手 settle 才消失。
        static func attachmentStripHeight(_ attachments: [AttachmentMeta]) -> CGFloat {
            let spacing: CGFloat = 6
            let tile: CGFloat = 64
            let fileRow: CGFloat = 40
            let mediaCount = attachments.filter { $0.isImage || $0.isVideo || $0.isAudio }.count
            let fileCount = attachments.count-mediaCount
            var blocks: [CGFloat] = []
            if mediaCount>0 {
                let perRow = max(1,min(mediaCount,4))
                let rows = Int(ceil(CGFloat(mediaCount)/CGFloat(perRow)))
                blocks.append(CGFloat(rows)*tile+CGFloat(rows-1)*spacing)
            }
            if fileCount>0 {
                blocks.append(CGFloat(fileCount)*fileRow+CGFloat(fileCount-1)*spacing)
            }
            guard !blocks.isEmpty else { return 0 }
            return blocks.reduce(0,+)+CGFloat(blocks.count-1)*spacing
        }

        static func measureUserBubbleHeight(for message: RenderMessage,cvWidth: CGFloat,
                                            allowRender: Bool = true) -> CGFloat? {
            var text = message.content
            if let start = text.range(of: "<user-attached-files>") {
                let end = text.range(of: "</user-attached-files>")
                let endBound = end?.upperBound ?? text.endIndex
                text = String(text[text.startIndex..<start.lowerBound]+text[endBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let attachCount = message.attachments.isEmpty
                ? message.inputAttachments.count : message.attachments.count

            // Attachment tiles (70pt rows) sit above the bubble with 6pt spacing.
            // Reuses the same formula as estimateItemHeight(.user).
            let fontSize = FontSettings.shared.scaledMessage(16.5)
            let usableTextWidth = max(cvWidth-32 /*cell*/ - 60 /*Spacer*/ - 28 /*bubble pad*/,80)

            var attachH: CGFloat = 0
            if attachCount>0 {
                // [2026-09-13 估高同源] 改用与 `UserAttachmentList` **同一套渲染构成**的真高，
                // 不再按「每行 70pt 网格」粗估（媒体每行多算 6pt、文档完全失真）——
                // 细节与量化见 `attachmentStripHeight(_:)` 的注释。
                // 附件数组取 `attachments`：`inputAttachments` 全库无写入点（P6 分册 §2.2），
                // 上面那个三元回退实际恒取 `attachments`。
                attachH = Self.attachmentStripHeight(message.attachments)
            }

            guard !text.isEmpty else {
                return attachCount>0 ? attachH : nil
            }

            // [2026-09-13] 键里加 `Int(attachH)`：附件区高度从「只依赖**数量**」改成了
            // 「依赖**媒体/文档构成**」（见 `attachmentStripHeight(_:)`），故仅凭 `attachCount`
            // 已不足以标识该 memo 的输入 —— 同为 1 个附件，"1 张图"(64pt) 与 "1 个文档"(40pt)
            // 会算出不同高度却撞同一个键 ⇒ 命中旧值算错高。用算好的 `attachH` 直接进键最省事
            //（它已是那两个数组的函数），且不必再引入第二套口径。
            let key = "\(text.count)|\(Int(usableTextWidth))|\(Int(fontSize))|\(attachCount)|\(Int(attachH))|\(text.hashValue)"
            if let cached = userBubbleMemoValue(forKey: key) { return cached }

            // [2026-09-09 同源修复] 用户气泡正文改由 MarkdownSurface（cmark +
            // UITextView）渲染后，高度必须**同源**：此前用 UILabel 量纯文本，与
            // cmark 的段落间距 / 列表缩进 / 行距完全不符（多行差 10–30pt），
            // precalc 与真实布局不一致 → 每个用户气泡入视口都触发自 sizing
            // 迭代修正，表现为「AI↔用户消息连接处定点卡一下」。
            // 改为走 cmark 管线的同一测量口径（CTFramesetter，与 assistant
            // 文本块一致），并复用统一高度缓存（按宽度分存，旋转自动覆盖）。
            let renderKey = MarkdownRenderCache.key(for: text, fontSize: fontSize)
            if let h = MarkdownRenderCache.shared.cachedHeight(for: renderKey, width: Int(usableTextWidth)) {
                // [2026-09-13 估高同源·补外层间距] `ChatMessageRow` 里「附件列表」与「气泡」是同一个
                // `VStack(alignment:.trailing, spacing: 6)` 的**两个 child** ⇒ 两者同时存在时真实行高
                // = `attachStripH + 6 + 气泡高`。原先三条返回路径都只加了 `attachH`，漏了这 6pt
                // ⇒ 系统性**低估约 5pt**（6 − 1pt 余量）。方向是低估（首次实测增长、手势期放行、
                // 不产生空白），但会造成一次可见跳变。故附件存在时补上这 6pt。
                let total = h+20+(attachH > 0 ? attachH+6 : 0)+1
                setUserBubbleMemoValue(total,forKey: key)
                return total
            }
            // [2026-09-09] 种子循环（applySnapshot 对**全部** item 调 seedHeight）
            // 走 `allowRender = false`：50+ 消息会话有上百个 item，若每条都在主线程
            // 跑一次 cmark 解析 + 富文本构造，进入会话就是串行几百毫秒的卡顿。
            // 这里退回便宜的纯文本 boundingRect 估算——精度由 cell 首次自 sizing
            // 修正（一次性），并且**不写 memo**（避免把不准的值当精确值缓存住）。
            if !allowRender {
                let font = UIFont.systemFont(ofSize: fontSize)
                let cheap = NSAttributedString(string: text,attributes: [.font: font])
                let bounds = cheap.boundingRect(
                    with: CGSize(width: usableTextWidth,height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin,.usesFontLeading],
                    context: nil
                )
                return ceil(bounds.height)+20+(attachH > 0 ? attachH+6 : 0)+1
            }
            // 精确路径（真正要显示时）：走 cmark 管线，与渲染同源。
            let parsed = MarkdownContent(prepareMarkdownForRender(text))
            let attr = renderMarkdownBlocks(parsed.blocks)
            // +8 = MarkdownTextView 的 textContainerInset（top 4 + bottom 4）。
            // 含富语法（代码块/表格等附件）时 CT 快路径高度失真（CTFramesetter
            // 不调用 attachmentBounds），退回 TextKit 精测——其返回值已含 8pt。
            //
            // [2026-09-13 判据统一] 原先是内联的**残缺**清单（只查 ``` 与 `|`，漏
            // `![` / `$$` / `---` / `[audio|video|file]`）⇒ 含这些语法的用户消息会走 CT 快路径
            // ⇒ 高度失真。改为调用全库唯一判据 `hasRichSyntaxOrAttachment`，并把**上一行刚构造
            // 好的 `attr`** 作为产物判据传入（与 `+Snapshot` 的缓存串味判据同一口径）。
            // 失真方向是偏矮 ⇒ 需增长 ⇒ 手势期放行 ⇒ 不产生空白，但会造成一次实测跳变。
            let measured: CGFloat
            if AssistantBlock.hasRichSyntaxOrAttachment(text,rendered: attr) {
                measured = ceil(Self.measureAttributedStringHeight(attr,width: usableTextWidth))
                // [Stage 3 · S3.1] TextKit 精测 ⇒ 与屏上渲染同源一族，记 `.engine`
                MarkdownRenderCache.shared.store(height: measured, key: renderKey, width: Int(usableTextWidth), grade: .engine)
            } else {
                measured = ceil(MarkdownView.ctFramesetterHeight(for: attr, width: usableTextWidth)) + 8
                // [Stage 3 · S3.1] CT 快路径 ⇒ 记 `.ct`（低一等级，不得覆盖同源实测）
                MarkdownRenderCache.shared.store(height: measured, key: renderKey, width: Int(usableTextWidth), grade: .ct)
            }
            // bubble 垂直 padding (10*2) + 附件块 + 1pt 安全余量。
            // 原 CJK +7 补偿已删：那是补偿 UILabel 与 SwiftUI Text 的行盒差异，
            // 现在测量与渲染同走 TextKit，不再需要。
            let total = measured+20+(attachH > 0 ? attachH+6 : 0)+1
            setUserBubbleMemoValue(total,forKey: key)
            return total
        }

        /// The owning message id for a list
        static func messageId(of item: MessageListItem) -> UUID? {
            switch item {
            case .wholeMessage(let id): return id
            case .assistantHeader(let id): return id
            case .assistantFooter(let id): return id
            case .assistantBlock(let mid,_): return mid
            }
        }

        /// Stable per-content key for the
        #if DEBUG
        /// Stable content-hash identity for a cell.
        static func stableCellTag(for item: MessageListItem,messages: [RenderMessage],messageIndex: [UUID: Int]) -> String {
            func digest(_ s: String) -> String {
                var h: UInt32 = 5381
                for b in s.prefix(96).utf8 { h = (h &* 33) &+ UInt32(b) }
                return String(h,radix: 36)
            }
            func msg(_ id: UUID) -> RenderMessage? {
                guard let i = messageIndex[id],i<messages.count else { return nil }
                return messages[i]
            }
            switch item {
            case .wholeMessage(let id):
                let c = msg(id)?.content ?? ""
                return "w#\(digest(c))#\(c.count)"
            case .assistantHeader(let id):
                let c = msg(id)?.blocks.first?.content ?? ""
                return "h#\(digest(c))"
            case .assistantFooter(let id):
                let c = msg(id)?.blocks.first?.content ?? ""
                return "f#\(digest(c))"
            case .assistantBlock(let mid,let bid):
                guard let b = msg(mid)?.blocks.first(where: { $0.id == bid }) else { return "b#?" }
                let c = b.content
                return "b#\(digest(c))#\(c.count)#\(b.kind)"
            }
        }
        #endif

        /// [Stage 1 · R6] **内容键的唯一语义入口**。
        ///
        /// 收口动机：前缀语义此前散落 3 处——构造在 `contentKey(for:)`，解析在
        /// `MessageListLayout.prepare()` 的 `switch key?.prefix(2)` 与 `recordMeasuredHeight`
        /// 的 `hasPrefix("f:")`。改键格式必须三处同改，漏一处就变成**静默兜底**。
        ///
        /// ⚠️ **不要与上面 `stableCellTag` 混淆**：那是 `#if DEBUG` 的诊断标签，用 `#` 分隔
        /// （`w#`/`h#`/`f#`/`b#`），本枚举只认 `contentKey` 的 `:` 分隔（`w:`/`h:`/`f:`/`b:`）。
        /// 二者前缀形态高度相似而**分隔符不同**——一旦把 tag 当键传进解析端，会静默落到
        /// `estimatedItemHeight`(200) 兜底（2026-09-16 核对时我本人就先误读了这一处）。
        enum ContentKeyKind: String {
            case wholeMessage = "w:"
            case assistantHeader = "h:"
            case assistantFooter = "f:"
            case assistantBlock = "b:"

            /// `nil` = 键缺失**或**前缀未知。
            ///
            /// ⚠️ 二者目前**行为相同**：`prepare()` 对 `nil` 的兜底是 `estimatedItemHeight`(200)，
            /// 也就是说未来新增一种前缀会被这条兜底**静默吞掉**并给 200pt。属已知潜在耦合
            /// （计划 §6.2.1 R6），本次收口**不改变**该行为。
            static func of(_ key: String?) -> ContentKeyKind? {
                guard let key,key.count >= 2 else { return nil }
                return ContentKeyKind(rawValue: String(key.prefix(2)))
            }
        }

        /// - Parameter blockIndex: 可选的「块 id → 块」索引。播种路径一次构建、整批复用，
        ///   避免每行都 `blocks.first(where:)` 线性扫描（审计 P9）。为 nil 时退回线性查找。
        static func contentKey(for item: MessageListItem,messages: [RenderMessage],messageIndex: [UUID: Int],
                               blockIndex: [UUID: AssistantBlock]? = nil) -> String {
            func msg(_ id: UUID) -> RenderMessage? {
                guard let i = messageIndex[id],i<messages.count else { return nil }
                return messages[i]
            }
            switch item {
            case .wholeMessage(let id):
                let n = msg(id)?.content.count ?? 0
                let a = msg(id)?.attachments.count ?? 0
                return "w:\(id.uuidString):\(n):\(a):\(RowStyle.fontSignature)"
            case .assistantHeader(let id):
                return "h:\(id.uuidString):\(RowStyle.fontSignature)"
            case .assistantFooter(let id):
                return "f:\(id.uuidString):\(RowStyle.fontSignature)"
            case .assistantBlock(let mid,let bid):
                let block = blockIndex?[bid] ?? msg(mid)?.blocks.first(where: { $0.id == bid })
                let n = block?.content.count ?? 0
                // [2026-09-09 高度裁切修复] thinking 块的 key 掺入展开态：
                // 收起态量得的高度（如 40pt）会经进程级 memo 在展开后回灌播种，
                // 把 340pt 的展开内容裁成一行（20:21 日志 idx=29 340→40 实证，
                // 无任何 Collapse 日志 = 状态没变、是播种回灌）。展开/收起各占
                // 一个 memo 槽位，互不污染；text 等其他块无此状态，key 不变。
                if case .thinking = block?.kind {
                    let e = (block?.isThinkingExpanded ?? false) ? 1 : 0
                    return "b:\(mid.uuidString):\(bid.uuidString):\(n):e\(e):\(RowStyle.fontSignature)"
                }
                return "b:\(mid.uuidString):\(bid.uuidString):\(n):\(RowStyle.fontSignature)"
            }
        }

        /// - Parameter allowRenderBubble: 是否允许为**用户气泡**跑真正的 cmark 渲染来精测高度。
        ///   默认 `true`（播种路径要精度）。**滚动路径必须传 `false`** —— 理由见 `.user` 分支注释。
        static func estimateItemHeight(_ item: MessageListItem,messages: [RenderMessage],width: CGFloat,
                                       allowRenderBubble: Bool = true) -> CGFloat {
            let scale = FontSettings.shared.scaledMessage(16)
            let lineHeight = scale*1.4

            switch item {
            case .wholeMessage(let msgId):
                guard let msg = messages.first(where: { $0.id == msgId }) else { return 44 }
                switch msg.role {
                case .compactDivider: return 44
                case .systemInfo: return 36
                case .user:
                    // [2026-09-13 滚动卡顿修复] 这里原先用**默认参数** ⇒ `allowRender = true`
                    // ⇒ 会跑真正的 cmark 渲染（`prepareMarkdownForRender` + `MarkdownContent` 解析
                    // + `renderMarkdownBlocks`；含富语法时再叠一次 TextKit 全量排版）。
                    // 而本函数的**调用点之一就在 `configureCell` 里** —— 那是 `cellForItemAt` 的
                    // 路径，也就是**滚动路径**。于是：一旦该 index 的条目缺失（典型来源 =
                    // 宽度失效整表清空后尚未重播种），滑到用户气泡就会在**主线程上做一次渲染**
                    // ⇒ 「滑到用户消息处卡顿一下」；assistant 块有 `cachedAttributedString` /
                    // 统一缓存短路，所以只有用户消息会卡 —— 与现象完全吻合。
                    // 滚动路径必须廉价：粗估够用，精度交给 cell 首次自 sizing 修正。
                    if let h = Self.measureUserBubbleHeight(for: msg,cvWidth: width,
                                                            allowRender: allowRenderBubble) {
                        return h
                    }
                    // [Stage 1 · §6.3.1 A20] 此处原有「每行 70pt 网格」的附件估高公式
                    // （`hPad`/`tw`/`tilesPerRow`/`rows`/`imgH` + `return imgH+44`）。
                    // 它**恒不可达**：能走到这里 ⟺ `measureUserBubbleHeight` 返回 nil，
                    // 而该函数唯一的 nil 出口是 `guard !text.isEmpty else { return attachCount>0 ? attachH : nil }`
                    // ⇒ nil ⟺ `text` 空 ∧ 附件数 == 0 ⇒ `if attachCount>0` 恒假 ⇒ 恒 `return 44`。
                    // 证明见计划 §6.3.1（含一处细节：该函数的 `attachCount` 是
                    // `attachments.isEmpty ? inputAttachments.count : attachments.count` 的三元，
                    // 与本处裸 `attachments.count` 定义不同，但 nil 强制两者都为 0，蕴含仍成立）。
                    return 44
                case .assistant: return 200
                }
            case .assistantHeader:
                // [治本 2026-09-17] **由视图自身的度量推出，不再用字面量 28。**
                // 视图定义（`BridgedAssistantHeader`，`MessageCollectionView.swift:8-25`）：
                //   `HStack(spacing:6) { Text("✨").font(.system(size:18))
                //                        Text(name).font(.body.weight(.semibold)) }`
                //   `.padding(.top,4).padding(.bottom,0)`（其余 frame 只设宽度/对齐，不贡献高度）
                // ⇒ 高 = `max(✨行高, body行高) + 4`。
                // 真机 M24 实测成型 **25.7**，而字面量给的是 **28**（偏高 2.3pt ⇒ 空白）。
                // 推导值 25.5 略低于实测 ⇒ 落在**安全侧**（不变式 `播种 ≤ 真值` 仍成立）；
                // 即使将来字体/内边距改动，推导式会**跟着变**，而字面量不会。
                // [B1-1] 常量与推导收进 `RowStyle.headerHeightSeed`（数值不变，像素基线验证）
                return RowStyle.headerHeightSeed
            case .assistantBlock(let msgId,let blockId):
                guard let msg = messages.first(where: { $0.id == msgId }),
                      let block = msg.blocks.first(where: { $0.id == blockId }) else { return 44 }
                // [2026-11-20] 工具已折叠进思考行的圆点 ⇒ 这些行不再占高度。
                if block.toolStatus != nil { return 0 }
                switch block.kind {
                case .text:
                    // [2026-09-11 尾部行裁切修复] 仅**新鲜**渲染结果可用于精确高度：
                    // 陈旧 attr 按旧内容算高 → 矮值 → 尾部行被裁。判据与 precalc 路径、
                    // 渲染侧 prebuilt 采用点共用同一事实源（hasFreshRenderedContent）。
                    if let attrStr = block.cachedAttributedString, block.hasFreshRenderedContent {
                        let textWidth = max(width-32,100)
                        // [2026-09-12 裁尾修复·估算必须同源] 此前无条件走 CTFramesetter（`+12`）。
                        // CT 与渲染引擎（MarkdownTextView）在同一内容/宽度下矮 12.3pt
                        // （真机实证：CT 1891→ 估算 1703，而屏上真实需要 1715.3）→ 滑动中新
                        // 创建的 cell 以该估算为初始高度 → `FIRST-MEASURE CORRECTION`
                        // cellH=1703 vs newH=1711.3。优先读**统一高度缓存**（由与渲染同源的
                        // 测量写入，含 8pt textContainerInset），命中即与渲染一致；
                        // miss 才退回 CT 粗估（首帧占位语义不变）。
                        let uKeyEst = MarkdownRenderCache.key(
                            for: block.renderText, fontSize: FontSettings.shared.scaledMessage(16.5))
                        if let uH = MarkdownRenderCache.shared.cachedHeight(for: uKeyEst, width: Int(textWidth)) {
                            return uH+SelfSizingCell.assistantBlockVerticalChrome   // uH 已含 8pt inset，+4 = 块上下 padding
                        }
                        let textH = MarkdownView.ctFramesetterHeight(for: attrStr,width: textWidth)
                        return textH+12
                    }
                    return Self.estimateTextBlockHeight(block.renderText,width: width,scale: scale,lineHeight: lineHeight)
                case .thinking:
                    // capsules,).
                    let headerH: CGFloat = 40
                    guard block.isThinkingExpanded,!block.content.isEmpty else {
                        return headerH
                    }
                    let innerWidth = max(width-24,100) // 12pt horizontal pad each side
                    let innerLineHeight: CGFloat = RowStyle.thinkingRealLineHeight // [B1-4a] 21.2 → 真实行高 18.5（待确认）
                    let lines = block.content.split(separator: "\n", omittingEmptySubsequences: false)
                    var textH: CGFloat = 0
                    let cpl = max(1,innerWidth/7) // ~7pt per CJK/wide glyph at 13pt
                    for line in lines {
                        let wrapped = max(1,ceil(CGFloat(line.count)/cpl))
                        textH += wrapped*innerLineHeight
                    }
                    let contentH = min(textH+10,300) // ScrollView capped at 300pt
                    let total = headerH+contentH
                    // [B1-2] 影子对账：用"真实行高"再算一遍，只打日志不改返回值
                    let shadowTotal = RowMeasure.thinkingTotal(header: headerH, lines: lines,
                                                               innerWidth: innerWidth,
                                                               lineHeight: RowStyle.thinkingRealLineHeight,
                                                               bottomPadding: 10, cap: 300)
                    RowMeasure.shadow("thinking", old: total, new: shadowTotal,
                                      detail: "lines=\(lines.count) w=\(Int(width))")
                    return total
                // [Stage 1 · R7] 工具类兜底表已收口到 `AssistantBlockKind.seedFallbackHeight`
                //（唯一定义见 RenderModels.swift）—— 此前它与 Snapshot 播种 switch 各自维护
                // 同一张表，值相同但各自演化。等价性：`seedFallbackHeight` 的四个返回值与本处
                // 原值逐字相同（.readImageTool→36 / .file→40 / .info→20+行数*16 / default→36）。
                case .question:
                    // [2026-11-16 23:19] 提问已改为**授权弹窗**，会话里只占一条工具胶囊。
                    // 这里此前仍按"内嵌大卡片"估高（每题 30 + 选项 52×N + 自定义 44），
                    // 于是每行都留出一大片空白（真机 23:18 截图）。
                    // 与其它工具一致：单行胶囊高度。
                    return 36
                default: return block.kind.seedFallbackHeight(content: block.content)
                }
            case .assistantFooter:
                // 统一高度（错误条另算，由 cell 自 sizing 修正）。
                return ChatFooterMetrics.height
            }
        }

        static func estimateTextBlockHeight(_ content: String,width: CGFloat,scale: CGFloat,lineHeight: CGFloat) -> CGFloat {
            // [T-ios-empty-textblock-gapH] An empty text block renders nothing.
            // 2026-11-14：判据从「空串」扩到「纯空白」——只含换行的块渲染出来是空段落，
            // 会留下 20–42pt 凭空空白（真机空白带实测）。必须与渲染侧 `hasVisibleText` 同源。
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
            // [2026-09-13 估高同源·高估方向修复] 原先这里是 `80` ⇒ `tw = width-80`，
            // 而**同一种块**（assistant 文本）的精确路径一律用 `max(cvWidth-32,100)`
            //（见上方 `.assistantBlock` 的 `.text` 分支与 `seedHeight` 的同一分支）。
            // 渲染侧的真实内容宽 = cell 宽 − 2×`blockHPadding`(=16) = **cell 宽 − 32**，
            // 故 80 比真实**窄了 48pt**。
            //
            // 后果不是单纯的"不准"，而是**单向有害**：窄 ⇒ 每行字数少算约 15%
            //（390pt 宽屏：310 vs 358）⇒ 行数偏多 ⇒ 高度**系统性偏高**。而手势期
            // `deferSelfSizing` 的策略是「**只拒绝收缩**、增长放行」⇒ 高出的那一截**变成可见空白**，
            // 且只有松手 settle 才消失 —— 与"手不离开屏幕就出现空白"的症状同构。
            // 反向（低估）的高度会在首次实测时增长（手势期放行、不产生空白），
            // 故本函数的取向应是「**宁短勿长**」；改成与渲染同源的 −32 同时满足
            // "更准"与"更安全"两个方向。
            let hPad: CGFloat = 32
            let tw = max(width-hPad,100)
            let cpl = tw/(scale*0.5)
            var total: CGFloat = 4

            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            var i = 0
            while i<lines.count {
                let line = lines[i]
                let trimmed = line.trimmingCharacters(in: .whitespaces)

                if trimmed.hasPrefix("```") {
                    var codeLines = 0
                    i += 1
                    while i<lines.count {
                        let cl = lines[i].trimmingCharacters(in: .whitespaces)
                        if cl.hasPrefix("```") { i += 1; break }
                        codeLines += 1
                        i += 1
                    }
                    total += 32+CGFloat(max(codeLines,1))*18+24
                    continue
                }

                if trimmed.hasPrefix("|") && trimmed.contains("|") {
                    var tableRows = 0
                    while i<lines.count {
                        let tl = lines[i].trimmingCharacters(in: .whitespaces)
                        if tl.hasPrefix("|") && tl.contains("|") {
                            if !tl.contains("---") { tableRows += 1 }
                            i += 1
                        } else {
                            break
                        }
                    }
                    total += CGFloat(max(tableRows,1))*36+16
                    continue
                }

                if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                    total += 16
                    i += 1
                    continue
                }

                if trimmed.hasPrefix("![") && trimmed.contains("](") {
                    total += Self.estimateMarkdownImageHeight(line: trimmed,containerWidth: tw)
                    i += 1
                    continue
                }

                if trimmed == "$$" {
                    i += 1
                    while i<lines.count && lines[i].trimmingCharacters(in: .whitespaces) != "$$" {
                        i += 1
                    }
                    i += 1
                    total += 80
                    continue
                }

                if trimmed.isEmpty {
                    total += lineHeight*0.5
                } else {
                    let charCount = CGFloat(trimmed.count)
                    let wrappedLines = max(1,ceil(charCount/cpl))
                    total += wrappedLines*lineHeight
                }
                i += 1
            }

            // +4 to match the measured-path baseline
            return max(total,lineHeight+4)+4
        }

        static func estimateMarkdownImageHeight(line: String,containerWidth: CGFloat) -> CGFloat {
            let maxImageWidth: CGFloat = 400
            guard let openParen = line.range(of: "]("),
                  let closeParen = line.range(of: ")", range: openParen.upperBound..<line.endIndex) else {
                return 200
            }
            let src = String(line[openParen.upperBound..<closeParen.lowerBound])
            if let cached = NativeMediaImageCache.shared.image(for: src) {
                let imgWidth = min(min(containerWidth,cached.size.width),maxImageWidth)
                let aspect = cached.size.height/max(cached.size.width,1)
                // [2026-09-13 内联媒体限高] 与渲染侧**共用同一个常量**。只改渲染不改这里，
            // 估算就会高于真实 ⇒ 而手势期只拒绝收缩 ⇒ **拖动期空白**。
            let maxH = InlineMediaMetrics.maxHeight
                return min(imgWidth*aspect,maxH)+6
            }
            return 200
        }

}


// MARK: - [R4] markdown 原文提供者（供 HeightSelfCheck / 将来的 HeightBuilder 使用）

@MainActor
extension MessageCollectionView.Coordinator: MarkdownSource {
    func markdown(messageID: UUID, blockID: UUID) -> String? {
        guard let blk = blockIndex[blockID], blk.kind == .text else { return nil }
        let trimmed = blk.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : blk.content
    }
}
