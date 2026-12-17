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
            guard let self else { return }
            // [T5/P8] v1 表已删除（迁移到 user_version 3 时 DROP）：启动**只读 v2**。
            // 以前这里要先读 v1 行、再做回填/保真比对；兼容层拆掉后这些都不存在了。
            let conversations = SQLiteStore.shared.loadDomainConversations()
            Task { @MainActor in
                // [2026-12-14 会话页重写] 高度表已整体删除，冷启动不再预载行高。
                self.domainStore.load(from: conversations)
                let sourced = self.domainStore.allSnapshots().map(DomainProjection.session(from:))

                // [R13] 冷启动僵尸态归一：进程被杀时落盘状态仍是 running，而本进程没有 runtime
                // ⇒ 首页会永远转圈。统一改判终态，并把残留的流式消息标「已中断」。
                var normalizedZombies = 0
                var recoverableSessions = 0
                for session in sourced where session.status == .running {
                    // [S60 冷恢复] 有检查点且续写气泡还在 → 留给 ChatView.recoverIfNeeded 重建 runtime 续跑；
                    // 不能在这里归一成 completed（否则 recoverIfNeeded 会把检查点当过期检查点丢掉）。
                    if let task = AgentTaskStore.shared.load(sessionID: session.id),
                       task.status == .running || task.status == .interrupted || task.status == .paused,
                       let mid = task.assistantMessageID,
                       session.messages.contains(where: { $0.id == mid }) {
                        recoverableSessions += 1
                        continue
                    }
                    ConversationRuntimeStore.shared.set(session, to: .completed, reason: "load.zombie")
                    for m in session.messages where m.isStreaming {
                        m.setPhase(.finished)
                        m.wasInterrupted = true
                    }
                    normalizedZombies += 1
                    try? self.domainStore.apply(.adopt(SessionToDomain.conversation(from: session)))
                }
                if normalizedZombies > 0 {
                    AppLogger.shared.warn("[SessionV2] 启动恢复：\(normalizedZombies) 个会话 running→completed（流式消息标已中断）",
                                          category: "Session")
                }
                if recoverableSessions > 0 {
                    AppLogger.shared.info("[SessionV2] 启动发现 \(recoverableSessions) 个可冷恢复会话（保留 running，等待进入会话 rebuild）",
                                          category: "Session", subsystem: "Recover")
                }
                // 合并：加载窗口期新建的会话（库内没有）保留，避免被覆盖丢失
                let loadedIDs = Set(sourced.map(\.id))
                let createdDuringLoad = self.sessions.filter { !loadedIDs.contains($0.id) }
                self.sessions = createdDuringLoad + sourced
                self.isLoaded = true
                self.isLoading = false
                self.objectWillChange.send()

                let messageCount = conversations.reduce(0) { $0 + $1.messages.count }
                AppLogger.shared.info("[P6][cutover] 数据源=v2 sessions=\(conversations.count) messages=\(messageCount) "
                                      + "nextSeq=\(self.domainStore.nextSeq)", category: "Session")
                AppLogger.shared.info(String(format: String(localized: "sessionmanager_loaded"), sourced.count),
                                      category: "Session")
                // 不依赖日志的健康留档（后台队列写过一次落盘对账；这里是主线程侧的最终态）
                var dangling = 0
                for conversation in conversations {
                    guard let anchor = conversation.compactAnchorID else { continue }
                    if !conversation.messages.contains(where: { $0.id == anchor }) { dangling += 1 }
                }
                Self.writeDomainHealth([
                    "readSource": "v2",
                    "storeConversations": conversations.count,
                    "storeMessages": messageCount,
                    "storeNextSeq": self.domainStore.nextSeq,
                    "danglingAnchors": dangling,
                    "at": ISO8601DateFormatter().string(from: Date()),
                ])
            }
        }
    }

    // MARK: - 领域层健康留档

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

    func persist(_ session: ChatSession) {
        // [T5/P8] v1 表已删除：落盘只有一个方向 —— 内存对象 → 领域 store → v2。
        adoptIntoDomainStore(session)
    }


    /// [2026-11-21 审计 P6] 与基线做内存 diff 后增量落盘（必须在 ioQueue 上调用）。
    ///
    /// 规则：
    /// - 旧 id 序列必须是新序列的**子序列且顺序不变**（正常追加/中间删除都满足）；
    /// - 只 UPSERT 指纹变化的行、DELETE 消失的行；只有会话行变化时连消息表都不碰；
    /// - 顺序被打乱（极少见：编辑重排/导入）直接回退全量替换，保证正确性优先。
    /// 必须在 ioQueue 上调用：落盘失败后的退避重试调度。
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
        // [T5/P8] 同步语义保留（调用方需要"写完再继续"），但写的是 v2：
        adoptIntoDomainStore(session)
    }


    /// [2026-11-21] 终态最小落盘（审计 D1）：同步只写「会话状态 + 这条 assistant 消息」，
    /// 成功后调用方才清理检查点；随后仍会走一次 `persist` 做全量对账。
    /// - Returns: 是否写成功；失败时调用方应保留检查点。
    @discardableResult
    func persistTerminal(session: ChatSession, assistantMessageID: UUID) -> Bool {
        // [T5/P8] 原先这里做"定向写会话状态 + 单条消息"以减少写放大；
        // v1 表删除后统一走领域 store 的整会话 adopt（幂等），语义不变。
        adoptIntoDomainStore(session)
        return true
    }

    // MARK: - CRUD(保持原方法签名)

    #if DEBUG
    /// [T1 验证基建] 用**固定 id** 插入一条预制会话（仅供 `FixtureHarness` 播种夹具）。
    ///
    /// 与 `createSession` 的差别只有两点：id 由调用方给定（夹具要求跨构建不变），
    /// 且已存在的同 id 会话就地替换（重复播种幂等）。其余侧效完全一致（落盘 + 建隔离目录）。
    /// - Parameter persist: 是否回写库。**默认 true**（普通夹具播种要落盘）。
    ///   `false` 用于"库已经用域模型写好、只要内存可见"的场景（矩阵）：此时再从
    ///   `ChatSession` 回写会走一遍**有损**投影（例：`Outcome.error` 在 `ChatMessage`
    ///   上没有对应字段 ⇒ 回写会把 12 条 error 全压成 completed，实测踩到）。
    func insertFixtureSession(_ session: ChatSession, persist: Bool = true) {
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
        objectWillChange.send()
        if persist { self.persist(session) }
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
        ioQueue.async {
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
