import Foundation
import UIKit

/// 会话持久化管理器。iOS16 适配(2026-08-12):持久层经 SQLite 单库存储
/// (`Documents/MiniClaw/sessions/miniclaw.db`,sessions/messages 两表,见 SQLiteStore)。
/// 内存持有全量会话(@Published),所有读写经主线程;磁盘写由 SQLiteStore 串行队列落库。
@MainActor
final class SessionManager: ObservableObject {
    /// 主线程单例。
    nonisolated(unsafe) static var _shared: SessionManager?
    static var shared: SessionManager {
        if let existing = _shared { return existing }
        let instance = SessionManager()
        _shared = instance
        return instance
    }

    /// 内存全量会话(启动 load() 后可用;变更点先改数组再手动 objectWillChange.send(),
    /// 保证订阅者 reload 时读到的是已变更后的新数组——消灭 @Published willSet 旧快照竞态,
    /// 2026-08-12 治本)。
    private(set) var sessions: [ChatSession] = []

    private let ioQueue = DispatchQueue(label: "MiniClaw.SessionManager.io")

    /// [阶段 4] 存储抽象注入点：默认即既有单库，行为零变更；后续子代理迁移与测试可替换。
    private let store: any SessionStoreProtocol = SQLiteStore.shared

    /// [T3/P6] 领域内存真源（新模型）。当前只做「与落盘同步的读模型」，
    /// 还没有任何 UI 读它；切读时把读方换到这里即可。
    ///
    /// 持久化走 `DeferredConversationPersistence`：`commit()` 在 MainActor 上同步调用，
    /// 若直接写库会阻塞主线程（流式期每 chunk 一次），故排进 ioQueue 与 v1 写同队列 FIFO。
    private lazy var domainStore: ConversationStore = {
        let persist: DeferredConversationPersistence = DeferredConversationPersistence(
            enqueue: { [weak self] conversation in
                guard let self else { return }
                self.ioQueue.async {
                    _ = SQLiteStore.shared.saveDomainConversation(conversation)
                }
            },
            enqueueRemove: { [weak self] id in
                guard let self else { return }
                self.ioQueue.async {
                    SQLiteStore.shared.removeDomainConversation(id)
                }
            })
        return ConversationStore(persistence: persist)
    }()

    // MARK: - 启动加载

    /// 启动加载完成信号（2026-09-05 主线程治理）：load() 异步化后，
    /// 快捷指令/深链等同步依赖方在读取会话前 await 本等待（超时兜底 3s）。
    public private(set) var isLoaded = false
    private var isLoading = false

    /// 等待启动加载完成（异步 load 的同步依赖方用；超时兜底防永久挂起）。
    func waitForLoaded(timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !isLoaded && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 启动时全量加载(自 SQLite 单库)。
    /// **异步化（2026-09-05 主线程治理）**：SQLite 读 + 全部消息 JSON 解码曾在主线程
    /// 同步执行，11 个会话时启动主线程冻结 4s+（系统看门狗击杀码 400 的直接前奏）。
    /// 改为后台加载，完成后经 @Published 刷新；幂等（重复调用不重复加载）。
    /// 加载窗口期新建的会话合并保留，不被异步加载覆盖。
    func load() {
        guard !isLoaded, !isLoading else { return }
        isLoading = true
        ioQueue.async { [weak self] in
            // [2026-11-21 审计 D12] 后台只读取**值类型快照**（Sendable），
            // ChatSession / ChatMessage 一律在主线程构造，跨隔离域传送由类型系统保证。
            guard let self else { return }
            let rows = self.store.loadSessionRows()
            // [T3/P6 影子调查] 把 v1 行映射进 Domain 并统计"切读会丢什么"。纯读、只写一行日志。
            // 开关是代码常量 `RewritePhase.shadowDomainSurvey`，不涉及任何 UserDefaults。
            if RewritePhase.shadowDomainSurvey {
                let fidelity = V1DomainMapper.check(rows)
                let line = V1DomainMapper.fidelityLine(fidelity)
                if fidelity.agree {
                    AppLogger.shared.info(line, category: "Session")
                } else {
                    AppLogger.shared.error(line, category: "Session")
                }
            }
            // [2026-11-21 阶段 1] 首次启动把旧表数据回填进 Domain v2 镜像（幂等，只跑一次）
            // [T3] 双写期改由新模型投影，两套 blocks_json 编码不能混；旧回填随之让位。
            //
            // ⚠️ [T3 停写 v1 · 2026-11-23] 这里**必须只在 v2 为空时**回填。
            // 停写 v1 之后 v1 是冻结的旧快照，而 v2 还在长新会话；若每次启动都
            // 「用 v1 重建 v2 + 剪孤儿」，就会把 v2 里新增的会话当孤儿删掉 —— 静默丢数据。
            if RewritePhase.domainDualWrite {
                if SQLiteStore.shared.loadDomainConversations().isEmpty {
                    AppLogger.shared.warn("[P6][cutover] v2 为空 ⇒ 用 v1 行做一次性回填", category: "Session")
                    Self.reconcileDomainRows(rows)
                }
            } else {
                self.store.mirrorDomainIfNeeded(rows)
            }
            // [阶段 5] 影子一致性校验属诊断，默认关闭（4 次 COUNT 虽轻，但没必要每次启动刷日志）。
            if DiagnosticsGate.isEnabled {
                self.store.verifyDomainMirror()
            }
            Task { @MainActor in
                ItemHeightMemory.shared.preload()
                #if DEBUG
                let tMake = CFAbsoluteTimeGetCurrent()
                #endif
                let loaded = rows.map { Self.makeSession(from: $0) }
                /// [T3 切读] 由 Domain 投影出的 UI 对象；为空表示降级回 v1。
                var projected: [ChatSession] = []
                // [T3] 领域内存真源同步装载（切读后 UI 就读它；现在先保持与 v1 同内容）。
                if RewritePhase.domainDualWrite {
                    // [T3 切读·数据源] **v2 优先**：v2 非空就以它为真源（这才是"切读"）；
                    // 只有 v2 为空（首次升级）时，才用 v1 行做一次性回填。
                    // 回填是单向的：之后 v1 只写不读，最终随 P8 一起删除。
                    let fromV2 = SQLiteStore.shared.loadDomainConversations()
                    let readSource: String
                    if fromV2.isEmpty {
                        let mapped = rows.map(V1DomainMapper.conversation(from:))
                        self.domainStore.load(from: mapped)
                        readSource = "v1-backfill"
                    } else {
                        self.domainStore.load(from: fromV2)
                        readSource = "v2"
                    }
                    AppLogger.shared.info("[P6][cutover] 数据源=\(readSource) store=\(self.domainStore.allSnapshots().count)",
                                          category: "Session")
                    let snapshots = self.domainStore.allSnapshots()
                    let messageCount = snapshots.reduce(0) { $0 + $1.messages.count }
                    AppLogger.shared.info("[P6][store] conversations=\(snapshots.count) messages=\(messageCount) "
                                          + "nextSeq=\(self.domainStore.nextSeq)", category: "Session")
                    // [T3 读侧] store 能否原样还原首页列表（切读前置条件）。
                    // 关键差异：store 的 `allSnapshots()` 按首条消息 seq 排，而首页要
                    // 「置顶在前 + updatedAt 降序」——直接切会让列表顺序莫名其妙地变。
                    let listSnapshots = ConversationSnapshot.sortForList(
                        self.domainStore.allSnapshots().map(ConversationSnapshot.init))
                    let legacyOrdered = loaded.sorted { lhs, rhs in
                        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                        return lhs.id.uuidString < rhs.id.uuidString
                    }
                    // [T3 切读自检] Domain → ChatSession 投影能否替代 v1 加载结果。
                    // 这是"能不能甩掉 v1"的直接判据：投影一致 ⇒ 视图换了数据源也不会变样。
                    projected = self.domainStore.allSnapshots().map(DomainProjection.session(from:))
                    let projectionCheck = DomainProjection.check(projected: projected, legacy: loaded)
                    let projectionLine = DomainProjection.line(projectionCheck)
                    if projectionCheck.agree {
                        AppLogger.shared.info(projectionLine, category: "Session")
                    } else {
                        AppLogger.shared.error(projectionLine, category: "Session")
                    }
                    let listCheck = ListReadCheck.compare(legacy: legacyOrdered, snapshot: listSnapshots)
                    let listLine = ListReadCheck.line(listCheck)
                    if listCheck.agree {
                        AppLogger.shared.info(listLine, category: "Session")
                    } else {
                        AppLogger.shared.error(listLine, category: "Session")
                    }
                    Self.writeDomainHealth([
                        "readSource": readSource,
                        "storeConversations": snapshots.count,
                        "storeMessages": messageCount,
                        "storeNextSeq": self.domainStore.nextSeq,
                        "listRead": listCheck.agree ? "AGREE" : "MISMATCH",
                        "projection": projectionCheck.agree ? "AGREE" : "MISMATCH",
                        "projectionDetail": [
                            "sessions": projectionCheck.sessions,
                            "messages": projectionCheck.messages,
                            "mismatches": projectionCheck.mismatches,
                        ],
                        "listReadDetail": [
                            "orderMismatch": listCheck.orderMismatch,
                            "missing": listCheck.missingInStore,
                            "extra": listCheck.extraInStore,
                            "fields": listCheck.fieldMismatch,
                        ],
                        "at": ISO8601DateFormatter().string(from: Date()),
                    ])
                }
                #if DEBUG
                if DiagnosticsGate.isEnabled {
                    let dt = (CFAbsoluteTimeGetCurrent()-tMake)*1000
                    AppLogger.shared.warn("[ColdStart] makeSession 主线程 \(Int(dt))ms sessions=\(loaded.count) msgs=\(loaded.reduce(0){$0+$1.messages.count})", category: "ColdStart")
                }
                #endif
                // [T3 切读] 读来源：Domain 投影（新真源）或 v1 行（回滚路径）。
                let sourced: [ChatSession]
                if RewritePhase.domainIsTruth, !projected.isEmpty {
                    sourced = projected
                    AppLogger.shared.info("[P6][cutover] 读来源=Domain projection sessions=\(sourced.count)",
                                          category: "Session")
                } else {
                    sourced = loaded
                }
                // [2026-11-22 阶段 4 · R13] 冷启动僵尸态归一：
                // 进程被系统/用户杀掉时，落盘状态仍是 `running`，而本进程没有任何 runtime
                // ⇒ 首页会永远转圈、消息停在流式。启动加载时统一改判终态，
                // 并把残留的流式消息标「已中断」（与 SubagentStore.load / Registry.rebuild 同语义）。
                var normalizedZombies = 0
                for session in sourced where session.status == .running {
                    ConversationRuntimeStore.shared.set(session, to: .completed, reason: "load.zombie")
                    for m in session.messages where m.isStreaming {
                        m.isStreaming = false
                        m.wasInterrupted = true
                    }
                    normalizedZombies += 1
                    Self.persistZombieNormalized(session)
                }
                if normalizedZombies > 0 {
                    AppLogger.shared.warn("[SessionV2] 启动恢复：\(normalizedZombies) 个会话 running→completed（流式消息标已中断）",
                                          category: "Session")
                }
                // 合并：加载窗口期新建的会话（库内没有）保留，避免被覆盖丢失
                let loadedIDs = Set(sourced.map(\.id))
                let createdDuringLoad = self.sessions.filter { !loadedIDs.contains($0.id) }
                self.sessions = createdDuringLoad + sourced
                self.isLoaded = true
                self.isLoading = false
                #if DEBUG
                MainThreadStallProbe.mark("sessionsLoaded")
                #endif
                self.objectWillChange.send()
                AppLogger.shared.info(String(format: String(localized: "sessionmanager_loaded"), sourced.count), category: "Session")
            }
        }
    }

    // MARK: - 落盘失败重试（2026-11-21 审计 D4）

    /// 落盘失败（DB 未打开 / 磁盘满 / 被占用）时的待重投队列，按 sessionID 去重保留最新快照。
    /// 只在 `ioQueue` 上读写，无需加锁。此前 `saveSessionRows` 的 Bool 被直接丢弃：
    /// "存储暂不可用"窗口里发的每条消息都会静默蒸发。
    private var pendingRetry: [UUID: SQLiteStore.SessionPersistRows] = [:]
    private var retryScheduled = false
    private var retryBackoff: TimeInterval = 3
    private static let retryBackoffMax: TimeInterval = 60

    /// [R13] 僵尸态归一后的最小落盘（只写状态，消息级中断标志随整行写回）。
    @MainActor
    private static func persistZombieNormalized(_ session: ChatSession) {
        // [T3 停写 v1] 僵尸归一同样要尊重开关：v1 冻结后它只写 v2。
        if RewritePhase.domainDualWrite,
           let domain = SessionManager._shared?.domainStore {
            try? domain.apply(.adopt(SessionToDomain.conversation(from: session)))
            return
        }
        let rows = SQLiteStore.SessionPersistRows.extract(from: session)
        // 静态上下文无注入实例，直接用默认单库（与注入默认值一致）。
        _ = SQLiteStore.shared.saveSessionRows(rows)
    }

    // MARK: - [T3] v2 对账与往返校验

    /// 启动时把 v1 行全量投影进 v2，再用「写→读回→逐字段比对」验证存储层。
    ///
    /// 为什么要在启动时全量写一次：旧镜像只是"首次回填 + 逐次落盘"，历史断层
    /// （真机曾出现 v1 51/136 vs v2 36/106）不会自愈。全量投影幂等，44 会话百毫秒级。
    /// 注意 `nonisolated`：本函数在 **ioQueue** 上执行（`load()` 的后台块里），
    /// 而 `SessionManager` 是 @MainActor —— 静态方法默认继承该隔离，后台调用会触发
    /// Swift 6 运行时断言（`dispatch_assert_queue_not` → SIGTRAP）。
    /// 2026-11-23 实测崩溃栈：`reconcileDomainRows ← SessionManager.load(ioQueue)`。
    nonisolated private static func reconcileDomainRows(_ rows: [SQLiteStore.SessionPersistRows]) {
        let store = SQLiteStore.shared
        let mapped = rows.map(V1DomainMapper.conversation(from:))
        let pruned = store.pruneDomainConversations(keeping: Set(mapped.map(\.id)))
        var failed = 0
        for conversation in mapped where !store.saveDomainConversation(conversation) {
            failed += 1
        }
        let loaded = store.loadDomainConversations()
        let result = DomainRoundTrip.verify(source: mapped, loaded: loaded)
        let line = DomainRoundTrip.reportLine(result)
            + " pruned=\(pruned) writeFailed=\(failed)"
        if result.agree && failed == 0 {
            AppLogger.shared.info(line, category: "Session")
        } else {
            AppLogger.shared.error(line, category: "Session")
        }
        // [T3] 落一份不经过日志的健康留档：2026-11-23 真机日志通道卡死过 12 分钟，
        // 那一刻"只在日志里"的结论等于没有。这个文件由 DB 校验直接产出，宿主机可随时拉。
        // 悬空游标审计：anchor 指向的消息必须仍在会话里
        var dangling = 0
        for conversation in mapped {
            guard let anchor = conversation.compactAnchorID else { continue }
            if !conversation.messages.contains(where: { $0.id == anchor }) { dangling += 1 }
        }
        writeDomainHealth([
            "danglingAnchors": dangling,
            "roundtrip": result.agree && failed == 0 ? "AGREE" : "MISMATCH",
            "sourceConversations": result.sourceCount,
            "loadedConversations": result.loadedCount,
            "pruned": pruned,
            "writeFailed": failed,
            "mismatched": result.mismatched.prefix(10).map { $0 },
            "elapsedMS": result.elapsedMS,
            "at": ISO8601DateFormatter().string(from: Date()),
        ])
    }

    /// 把领域层健康状态**合并**进 `logs/domain-health.json`（随每次启动更新）。
    ///
    /// 合并而不是覆盖：对账结果与 store 计数在不同时机产出（前者在 ioQueue、后者在 MainActor），
    /// 两次覆盖写会让先写的那半消失——第一版就踩到过（只剩 store 三个字段）。
    nonisolated private static func writeDomainHealth(_ payload: [String: Any]) {
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("domain-health.json")
        var merged: [String: Any] = [:]
        if let existing = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
            merged = obj
        }
        for (k, v) in payload { merged[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: merged,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 值类型快照 → 对象（仅主线程）

    @MainActor
    private static func makeSession(from rows: SQLiteStore.SessionPersistRows) -> ChatSession {
        let session = ChatSession(
            id: rows.id,
            title: rows.title,
            modelName: rows.modelName,
            agentName: rows.agentName,
            source: rows.source,
            status: SessionStatus(rawValue: rows.statusRaw) ?? .idle,
            isPinned: rows.isPinned
        )
        session.titleIsPlaceholder = rows.titleIsPlaceholder
        session.createdAt = rows.createdAt
        session.updatedAt = rows.updatedAt
        session.reviewedMessageCount = rows.reviewedMessageCount
        session.icon = rows.icon
        session.iconColor = rows.iconColor
        session.iconBackgroundColor = rows.iconBackgroundColor
        session.thinkingLevel = rows.thinkingLevel
        session.summary = rows.summary
        session.compactAnchorID = rows.compactAnchorID
        session.compactSummary = rows.compactSummary
        session.disabledMCPServerIDs = rows.disabledMCPServerIDs
        session.attachMessages(rows.messages.map { makeMessage(from: $0) })
        return session
    }

    @MainActor
    private static func makeMessage(from r: SQLiteStore.SessionPersistRows.MessageRow) -> ChatMessage {
        let msg = ChatMessage(role: MessageRole(rawValue: r.roleRaw) ?? .user, content: r.content)
        msg.id = r.id
        msg.createdAt = r.createdAt
        msg.isStreaming = r.isStreaming
        msg.isPaused = r.isPaused
        msg.wasStopped = r.wasStopped
        msg.wasInterrupted = r.wasInterrupted
        msg.taskElapsedSeconds = r.taskElapsedSeconds
        msg.outputSpeedTPS = r.outputSpeedTPS
        msg.toolCallName = r.toolCallName
        msg.toolCallResult = r.toolCallResult
        msg.toolCallsData = r.toolCallsData
        msg.attachmentsData = r.attachmentsData
        msg.reasoning = r.reasoning
        msg.previewText = r.previewText
        msg.reasoningSegmentsData = r.reasoningSegmentsData
        msg.apiContextSuffix = r.apiContextSuffix
        return msg
    }

    /// 写盘(SQLite 串行落库)。失败时进重投队列并退避重试。
    func persist(_ session: ChatSession) {
        // [T3 停写 v1] 落盘来源改为**内存对象**（`SessionToDomain`），不再经 v1 行往返。
        // v1 行只剩"停写前的历史备份 + 首次升级的一次性回填"，随 P8 一起删除。
        if RewritePhase.domainDualWrite { adoptIntoDomainStore(session) }
        guard RewritePhase.v1WriteEnabled else { return }
        // 主线程提取值类型行快照(避免非 Sendable 对象进异步闭包),后台队列落库。
        let rows = SQLiteStore.SessionPersistRows.extract(from: session)
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.persistRowsLocked(rows) {
                self.pendingRetry.removeValue(forKey: rows.id)
            } else {
                self.pendingRetry[rows.id] = rows
                self.scheduleRetryIfNeededLocked()
            }
        }
    }

    /// [2026-11-21 审计 P6] 与基线做内存 diff 后增量落盘（必须在 ioQueue 上调用）。
    ///
    /// 规则：
    /// - 旧 id 序列必须是新序列的**子序列且顺序不变**（正常追加/中间删除都满足）；
    /// - 只 UPSERT 指纹变化的行、DELETE 消失的行；只有会话行变化时连消息表都不碰；
    /// - 顺序被打乱（极少见：编辑重排/导入）直接回退全量替换，保证正确性优先。
    /// 必须在 ioQueue 上调用：落盘失败后的退避重试调度。
    private func scheduleRetryIfNeededLocked() {
        guard !retryScheduled, !pendingRetry.isEmpty else { return }
        retryScheduled = true
        let delay = retryBackoff
        ioQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            var failed = false
            // 遍历副本：循环里会 removeValue，直接迭代字典属于未定义行为。
            for (id, rows) in Array(self.pendingRetry) {
                if self.persistRowsLocked(rows) {
                    self.pendingRetry.removeValue(forKey: id)
                } else {
                    failed = true
                }
            }
            if failed {
                self.retryBackoff = min(self.retryBackoff * 2, Self.retryBackoffMax)
                AppLogger.shared.error(
                    "SessionManager 落盘重试失败，\(self.pendingRetry.count) 个会话仍在队列（下次 \(Int(self.retryBackoff))s 后重试）",
                    category: "Session", subsystem: "Persist")
                self.scheduleRetryIfNeededLocked()
            } else {
                self.retryBackoff = 3
                AppLogger.shared.info("SessionManager 落盘重试成功，积压已清空", category: "Session", subsystem: "Persist")
            }
        }
    }

    /// [2026-11-21 审计 P6·重做] 全量快照交给 SQLite 做幂等 UPSERT：
    /// 内容未变的行由 SQL 守卫跳过写入，不在落盘线程做任何 diff/哈希。
    /// （上一版内存指纹 diff 在真机触发过 dispatch_assert_queue_not 崩溃，已废弃。）
    private func persistRowsLocked(_ rows: SQLiteStore.SessionPersistRows) -> Bool {
        // v2 的写入不在这里：由 `domainStore` 的持久化端口排在同一个 ioQueue 上（见属性定义）。
        store.saveSessionRows(rows)
    }

    /// [T3] 把内存会话投影进领域 store（也是唯一的落盘来源）。必须在主线程调用。
    @MainActor
    private func adoptIntoDomainStore(_ session: ChatSession) {
        let conversation = SessionToDomain.conversation(from: session)
        do {
            try domainStore.apply(.adopt(conversation))
        } catch {
            AppLogger.shared.error("[P6][store] adopt 失败 sid=\(session.id.uuidString.prefix(8)) \(error.localizedDescription)",
                                   category: "Session")
        }
    }

    /// 同步写盘(2026-08-12 治本):暂停/终态等"写完才安全"的时机使用。
    /// 异步写会被"暂停后立刻退出 App"丢掉(ioQueue 未执行),导致重启后
    /// 只剩用户消息——暂停/终态是数据完整性关键点,必须等落库完成再返回。
    func persistSynchronously(_ session: ChatSession) {
        if RewritePhase.domainDualWrite { adoptIntoDomainStore(session) }
        guard RewritePhase.v1WriteEnabled else { return }
        let rows = SQLiteStore.SessionPersistRows.extract(from: session)
        ioQueue.sync {
            if !persistRowsLocked(rows) {
                // 同步路径失败同样进重投队列：调用方（暂停/终态）拿不到错误时也有一条后路。
                pendingRetry[rows.id] = rows
                scheduleRetryIfNeededLocked()
            }
        }
    }

    /// [2026-11-21] 终态最小落盘（审计 D1）：同步只写「会话状态 + 这条 assistant 消息」，
    /// 成功后调用方才清理检查点；随后仍会走一次 `persist` 做全量对账。
    /// - Returns: 是否写成功；失败时调用方应保留检查点。
    @discardableResult
    func persistTerminal(session: ChatSession, assistantMessageID: UUID) -> Bool {
        // [T3 停写 v1] 终态走的是**定向写**（`saveTerminalState` 只写会话状态 + 这一条消息），
        // 它绕过了 `persist` 的开关——2026-11-23 验收时正是这里漏写导致
        // 「v1 多了 2 条消息、v2 只多 1 条」的分叉。现在统一先 adopt，再按开关决定是否写 v1。
        if RewritePhase.domainDualWrite { adoptIntoDomainStore(session) }
        guard RewritePhase.v1WriteEnabled else { return true }
        let rows = SQLiteStore.SessionPersistRows.extract(from: session)
        guard let idx = session.messages.firstIndex(where: { $0.id == assistantMessageID }),
              idx < rows.messages.count else {
            // 兜底：找不到气泡（理论上不应发生）——退回同步全量写。
            persistSynchronously(session)
            return true
        }
        let ok = ioQueue.sync {
            store.saveTerminalState(
                sessionID: rows.id,
                statusRaw: rows.statusRaw,
                updatedAt: rows.updatedAt,
                message: rows.messages[idx],
                sortOrder: idx
            )
        }
        if !ok {
            // 终态失败：整份快照进重投队列（调用方会保留检查点，双保险）。
            ioQueue.async { [weak self] in
                guard let self else { return }
                self.pendingRetry[rows.id] = rows
                self.scheduleRetryIfNeededLocked()
            }
        }
        return ok
    }

    // MARK: - CRUD(保持原方法签名)

    #if DEBUG
    /// [T1 验证基建] 用**固定 id** 插入一条预制会话（仅供 `FixtureHarness` 播种夹具）。
    ///
    /// 与 `createSession` 的差别只有两点：id 由调用方给定（夹具要求跨构建不变），
    /// 且已存在的同 id 会话就地替换（重复播种幂等）。其余侧效完全一致（落盘 + 建隔离目录）。
    func insertFixtureSession(_ session: ChatSession) {
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
        objectWillChange.send()
        persist(session)
        SessionFileRouter.shared.ensureHostDirs(for: session.id)
    }
    #endif

    func createSession(title: String = String(localized: "new_chat_title"), model: String = String(localized: "not_configured"), agentName: String = "MiniClaw", source: String = "app") -> ChatSession? {
        let session = ChatSession(
            title: title,
            modelName: model,
            agentName: agentName,
            source: source
        )
        sessions.insert(session, at: 0)
        objectWillChange.send()
        persist(session)

        // 建立会话专属隔离目录（事务的一部分）：
        // Documents/MiniClaw-Sessions/<uuid>/{workspace,attachments,browser,offloads}
        SessionFileRouter.shared.ensureHostDirs(for: session.id)

        return session
    }

    /// 会话销毁统一入口：终止运行中引擎 + 移除运行时 + 清检查点 + 清排队/草稿。
    func teardownSession(id: UUID) {
        if let runtime = AppState.shared.chatRuntimes[id] {
            runtime.engine.cancel()
        }
        AppState.shared.chatRuntimes[id] = nil
        AgentTaskStore.shared.clear(sessionID: id)
        PendingMessageStore.shared.save([], for: id)
        PendingMessageStore.shared.clearDraft(for: id)
    }

    // MARK: - 会话文件隔离目录

    func ensureSessionHostDirs(for id: UUID) {
        SessionFileRouter.shared.ensureHostDirs(for: id)
    }

    func sessionHostDirectory(id: UUID) -> URL {
        SessionFileRouter.shared.sessionHostDirectory(for: id)
    }

    @discardableResult
    func addMessage(to session: ChatSession, role: MessageRole, content: String,
                    attachments: [String] = [], toolCallName: String? = nil,
                    toolCallResult: String? = nil) -> ChatMessage {
        let message = ChatMessage(
            role: role,
            content: content,
            attachments: attachments,
            toolCallName: toolCallName,
            toolCallResult: toolCallResult
        )
        message.session = session
        session.messages.append(message)
        session.updatedAt = Date()
        persist(session)
        return message
    }

    func deleteSession(_ session: ChatSession) {
        deleteSessionCascade(id: session.id)
    }

    /// [T3] 删除会话的唯一实现：数据删除 + **注册式清理清单**。
    ///
    /// 原先是这里一长串顺序调用，加子系统就忘清理、中途失败留半套状态。
    /// 现在副作用统一由 `ConversationLifecycle` 的登记表执行，并在
    /// `logs/lifecycle-report.json` 留下"这次跑了哪几步"。
    private func deleteSessionCascade(id sid: UUID) {
        guard session(id: sid) != nil else { return }
        // 1) 先清外部资源（引擎、运行时、子代理、浏览器、记账、目录）
        ConversationLifecycle.shared.delete(conversationID: sid)
        // 2) 再删数据：内存 → v1 → v2（同一 ioQueue FIFO，v1 先、v2 后）
        sessions.removeAll { $0.id == sid }
        objectWillChange.send()
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.store.deleteSessionRows(id: sid)
            SQLiteStore.shared.removeDomainConversation(sid)
        }
        Task { @MainActor in
            // store 侧同步删除（连内存真源一起清；持久化端口会再排一次 v2 删除，幂等）
            try? self.domainStore.apply(.deleteConversation(conversationID: sid))
        }
    }

    func updateSessionTitle(_ session: ChatSession, title: String) {
        session.title = title
        session.titleIsPlaceholder = false
        session.updatedAt = Date()
        persist(session)
    }

    func searchMessages(keyword: String, in sessions: [ChatSession]) -> [ChatMessage] {
        sessions.flatMap { $0.messages }.filter {
            $0.content.localizedCaseInsensitiveContains(keyword)
        }
    }

    func getRecentSessions(limit: Int = 20) -> [ChatSession] {
        Array(sessions.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit))
    }

    // MARK: - 供 MiniClaw-sessions-cli 使用的 CRUD

    func allSessions() -> [ChatSession] {
        sessions.sorted { $0.updatedAt > $1.updatedAt }
    }

    func session(id: UUID) -> ChatSession? {
        sessions.first { $0.id == id }
    }

    @discardableResult
    func deleteSession(id: UUID) -> Bool {
        guard session(id: id) != nil else { return false }
        deleteSessionCascade(id: id)
        return true
    }

    func updateSession(id: UUID,
                       title: String? = nil,
                       model: String? = nil,
                       agentName: String? = nil,
                       status: String? = nil,
                       icon: String? = nil,
                       iconColor: String? = nil,
                       isPinned: Bool? = nil) -> Bool {
        guard let s = session(id: id) else { return false }
        if let title { s.title = title }
        if let model { s.modelName = model }
        if let agentName { s.agentName = agentName }
        if let status, let st = SessionStatus(rawValue: status) { s.status = st }
        if let icon { s.icon = icon.isEmpty ? nil : icon }
        if let iconColor { s.iconColor = iconColor.isEmpty ? nil : iconColor }
        if let isPinned { s.isPinned = isPinned }
        // 2026-08-13 修复:仅当本次不是「只改置顶」时才刷新 updatedAt——Pin 是置顶操作,
        // 不应改变"最后回复完成时间"(首页时间显示)。此前无条件 updatedAt=Date() 导致
        // 一置顶时间就重算成"现在"。
        let isPinOnly = (isPinned != nil) && title == nil && model == nil
            && agentName == nil && status == nil && icon == nil && iconColor == nil
        if !isPinOnly {
            s.updatedAt = Date()
        }
        persist(s)
        // 通知首页列表重载(2026-08-12 修复):updateSession 是标题/图标等成员变更的统一出口,
        // 成员对象改值不触发数组 willSet,需手动广播。
        objectWillChange.send()
        // 标题/图标/配色任一变更即回传：刷新该会话 Live Activity（统一变更出口）。
        if title != nil || icon != nil || iconColor != nil {
            BackgroundTaskController.shared.agentDidUpdateSession(sessionID: id.uuidString)
        }
        return true
    }

    @discardableResult
    func appendMessage(sessionId: UUID, role: String = "user", content: String) -> Bool {
        guard let s = session(id: sessionId) else { return false }
        let r = MessageRole(rawValue: role) ?? .user
        let msg = ChatMessage(role: r, content: content)
        msg.session = s
        s.messages.append(msg)
        s.updatedAt = Date()
        persist(s)
        return true
    }

    func searchAllMessages(keyword: String) -> [(sessionTitle: String, message: ChatMessage)] {
        allSessions().flatMap { s in
            s.messages
                .filter { $0.content.localizedCaseInsensitiveContains(keyword) }
                .map { (sessionTitle: s.title, message: $0) }
        }
    }

    /// 删除会话内的消息(替代原 ChatView 的 modelContext.delete)。
    func removeMessage(_ msg: ChatMessage, from session: ChatSession) {
        session.messages.removeAll { $0.id == msg.id }
        session.updatedAt = Date()
        persist(session)
    }

    /// 移除会话内全部消息(替代原 ChatView 的批量 delete)。
    func removeAllMessages(from session: ChatSession) {
        session.messages.removeAll()
        // [T3] 截断必须让压缩游标失效：`compactAnchorID` 指向的是**消息 id**，
        // 消息没了它就是悬空引用。buildHistory 会拿它去切历史——悬空时行为取决于
        // 具体分支（"找不到锚点"与"锚点为 nil"不是同一件事），属于典型的隐性状态。
        // 摘要本身描述的是已删除内容，一并清掉；否则下一轮会把旧摘要塞进新上下文。
        session.compactAnchorID = nil
        session.compactSummary = nil
        session.updatedAt = Date()
        persist(session)
    }


}
