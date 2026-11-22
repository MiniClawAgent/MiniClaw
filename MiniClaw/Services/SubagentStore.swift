import Foundation

/// 跨隔离域传递「已在后台构建好的不可变快照」的安全盒：
/// 内容只在 detach 闭包尾部装箱、主线程开箱读取，装箱后不再被写入，因此 @unchecked 成立。
private final class UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
import Observation

/// 会话级子代理仓库：按 `sessionID` 维护两类数据，二者都跨「主 智能体的一轮回复」存活，
/// 因此子代理头像与对话在整段会话里持续可查（满足「头像常驻、用户随时回看子代理做了什么」）。
///
/// 关键设计：把**流式对话内容**（`SubagentConversation`）与**轻量头像卡片**（`SubagentCard`）
/// 分离。主聊天页只观察 `cards`（仅在启动/结束/出错时变化），详情页只观察对应
/// `SubagentConversation`（随 词元 流式变化），从而让「子代理每收到一个 令牌」的刷新
/// 被隔离在详情页内部，主聊天页不会随之重绘——避免界面卡顿。
///
/// 详情页渲染直接复用主会话页的 `MessageBubbleView`：任务（主 智能体指派）以 `.user` 角色呈现
/// （绿色气泡，与普通会话里用户消息完全一致）；子代理回复以 `.assistant` 角色呈现
/// （无聊天背景、头像 + 名称 + 正文 + 工具指示器 + 思考块），与主线渲染形式一模一样。
///
/// 持久化：会话级数据存入 SQLite(`session_blobs` 表,kind=subagent_store),
/// 随会话删除时由 SQLiteStore 级联清除;App 启动时由 `SubagentStore.load()` 从库恢复。
///
/// 注意：本存储以值类型字典/数组承载，所有写入都通过「取出副本 → 修改 → 写回」的方式，
/// 确保 `@Observable` 能正确发出变更通知（直接对下标结果做 in-place 修改不会回写）。
/// `@MainActor`：全部写方法由 ChatView 的 onSubagentEvent 在主线程调用，快照构造与编码
/// 也在主线程完成（与写操作同线程，消除数据竞争），ioQueue 仅收值类型 Data 做原子落盘。
@MainActor
final class SubagentStore: ObservableObject {
    /// @MainActor 类的单例：初始化与访问均在主线程（调用方全部是 MainActor 上下文）。
    static let shared = SubagentStore()

    /// sessionID -> 该会话下方的悬浮头像卡片（id/name/status）。
    private var cards: [UUID: [SubagentCard]] = [:]
    /// sessionID -> 该会话下各子代理的完整对话（按子代理 id 索引）。
    private var conversations: [UUID: [UUID: SubagentConversation]] = [:]

    // MARK: - 持久化（去抖写盘 + 启动恢复）

    private let ioQueue = DispatchQueue(label: "subagent-store-io")
    private var saveTask: Task<Void, Never>?
    /// 自上次落盘后有变更、等待去抖写入的会话集合（写方法负责登记）。
    private var dirtySessions: Set<UUID> = []

    /// 落盘快照：JSON key 用字符串（UUID 的 uuidString）。
    private struct Snapshot: Codable {
        var cards: [String: [SubagentCard]] = [:]
        var conversations: [String: [String: SubagentConversation]] = [:]
    }

    /// App 启动时调用：从 SQLite 恢复全部会话的头像与对话。
    /// 须在 UI 使用该存储前于主线程执行一次。
    func load() {
        // 冷启动全量读库 + 解码移后台（线程治理 P0）；主线程只做对象构建与一次性赋值。
        Task.detached(priority: .userInitiated) { [weak self] in
            // [阶段 4 · 迁移] 只对「有 subagent_store blob、但行级没有任何子代理」的旧会话做一次性导入，
            // 迁完即可删 blob；行级成为唯一真源。
            let legacyBlobs = SQLiteStore.shared.loadBlobs(kind: .subagentStore)
            let encoder = JSONEncoder()
            let now = Date().timeIntervalSince1970
            var migrated = 0
            for (sid, payloadOpt) in legacyBlobs {
                if !SQLiteStore.shared.loadSubagentSnapshots(parentID: sid).isEmpty { continue }
                guard let data = payloadOpt,
                      let snap = try? JSONDecoder().decode(Snapshot.self, from: data),
                      let sub = snap.conversations[sid.uuidString], !sub.isEmpty else { continue }
                let mirrors: [SQLiteStore.DomainSubagentMirror] = sub.values.map { conv in
                    let msgs = conv.messages.map { msg in
                        let json = (try? encoder.encode(msg)).flatMap { String(data: $0, encoding: .utf8) }
                        return SQLiteStore.DomainSubagentMirror.Message(
                            id: msg.id, role: msg.role.rawValue, text: msg.text,
                            createdAt: now, messageJSON: json
                        )
                    }
                    return SQLiteStore.DomainSubagentMirror(
                        id: conv.id, name: conv.name, statusRaw: conv.status.rawValue,
                        createdAt: now, updatedAt: now, messages: msgs
                    )
                }
                SQLiteStore.shared.mirrorSubagentConversations(parentID: sid, conversations: mirrors)
                migrated += 1
            }
            if migrated > 0 {
                AppLogger.shared.warn("[SubagentV2] 旧 blob 迁移完成 sessions=\(migrated)", category: "Session")
            }

            // [阶段 4] 行级快照是唯一读取来源（值类型 Sendable，可跨隔离域）。
            var rowSnaps: [UUID: [SQLiteStore.DomainSubagentSnapshot]] = [:]
            for sid in SQLiteStore.shared.subagentMirrorParentIDs() {
                let rows = SQLiteStore.shared.loadSubagentSnapshots(parentID: sid)
                if !rows.isEmpty { rowSnaps[sid] = rows }
            }
            // 迁移＋读取都完成后才清 blob：此后任何会话都不会再读 blob。
            if !legacyBlobs.isEmpty {
                SQLiteStore.shared.clearSubagentStoreBlobs()
            }

            let snapsBox = UncheckedSendableBox(rowSnaps)
            await MainActor.run {
                guard let self else { return }
                var newCards: [UUID: [SubagentCard]] = [:]
                var newConvs: [UUID: [UUID: SubagentConversation]] = [:]
                for (sid, rows) in snapsBox.value {
                    var cards: [SubagentCard] = []
                    var convs: [UUID: SubagentConversation] = [:]
                    for row in rows {
                        let status = SubagentStatus(rawValue: row.statusRaw) ?? .cancelled
                        cards.append(SubagentCard(id: row.id, name: row.name, status: status))
                        let conversation = SubagentConversation(id: row.id, name: row.name, status: status)
                        var msgs: [SubagentMsg] = []
                        for msgRow in row.messages {
                            if let json = msgRow.messageJSON, let d = json.data(using: .utf8),
                               let decoded = try? JSONDecoder().decode(SubagentMsg.self, from: d) {
                                msgs.append(decoded)
                            } else {
                                let role: SubagentMsgRole = msgRow.role == "user" ? .task : .response
                                msgs.append(SubagentMsg(role: role, text: msgRow.text, isStreaming: false))
                            }
                        }
                        conversation.messages = msgs
                        convs[row.id] = conversation
                    }
                    newCards[sid] = cards
                    newConvs[sid] = convs
                    #if DEBUG
                    // DEBUG-only：行级读取核对日志，不进 Release。
                    AppLogger.shared.warn("[SubagentV2] 行级读取 session=\(sid.uuidString.prefix(8)) convs=\(convs.count) msgs=\(convs.values.reduce(0) { $0 + $1.messages.count })",
                                          category: "Session")
                    #endif
                }
                // 启动恢复：运行中被杀的子代理没有终态 → 统一「已取消」，避免永久转圈。
                for sid in newCards.keys {
                    for i in newCards[sid]!.indices where newCards[sid]![i].status == .running {
                        newCards[sid]![i].status = .cancelled
                    }
                }
                for convs in newConvs.values {
                    for c in convs.values where c.status == .running { c.status = .cancelled }
                }
                self.cards = newCards
                self.conversations = newConvs
                self.objectWillChange.send()
                #if DEBUG
                MainThreadStallProbe.mark("subagentStoreLoaded")
                #endif
            }
        }
    }

    /// 去抖保存：多次连续变更（如流式 令牌）会合并为一次写盘。
    /// 只写「有变更的会话」自己的小文件（会话隔离）。
    /// 线程模型：快照构造与 JSON 编码在主线程（@MainActor，与所有写操作同线程）完成——
    /// 字典与 SubagentConversation/SubagentMsg 均为引用类型，后台队列并发读取与主线程写入
    /// 构成数据竞争（Dictionary 并发扩容可 EXC_BAD_ACCESS）。ioQueue 只负责把编码后的
    /// Data（值类型）原子落盘。
    /// 挂起中的去抖保存任务标记（避免流式期间每 令牌 取消+重建 Task 的主线程开销）。
    private var pendingSave = false

    private func scheduleSave(sessionID: UUID) {
        dirtySessions.insert(sessionID)
        // 降频(2026-08-07 卡顿修复):原实现每 token cancel+重建 Task、500ms 主线程全量编码——
        // 子代理流式期间主线程被持续占满 → 会话页卡。改为固定 2s 去抖窗口 + 单次挂起任务,
        // 终态(完成/出错/取消)经 flushNow 立即落盘,不再有丢尾窗口。
        guard !pendingSave else { return }
        pendingSave = true
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingSave = false
            await self?.encodeAndWrite()
        }
    }

    /// 终态立即落盘(不等去抖窗口):完成/出错/取消时调用,防「窗口内 App 被杀丢最后一批」。
    /// 先提交节流缓冲(不丢尾包),再落盘(落盘内容与界面完全一致)。
    func flushNow() {
        saveTask?.cancel()
        pendingSave = false
        streamCoalescer.flushNow()
        Task { await encodeAndWrite() }
    }

    /// ~100ms 单窗口调度（与主会话共用 `StreamCoalescer`）：窗口内多次增量只提交一次。
    private func scheduleFlush() {
        streamCoalescer.request()
    }

    /// 批量提交缓冲到对话(先思考后正文,顺序与主会话一致);触发一次 @Observable 变更与一次落盘调度。
    private func commitPending() {
        // 1) 思考缓冲
        let reasonings = pendingSubagentReasoning
        pendingSubagentReasoning = [:]
        for (sid, bySub) in reasonings {
            for (subID, pieces) in bySub {
                guard let conv = conversations[sid]?[subID], !pieces.isEmpty else { continue }
                // 终态守卫（2026-09-05）：已完成的子代理丢弃迟到增量——否则尾巴会把
                // isStreaming 重新置 true，思考药丸恢复转圈、底部重现「正在思考」。
                guard conv.status == .running else { continue }
                let m = currentOrNewResponse(conv)
                for (piece, index, order) in pieces {
                    if let idx = m.reasoningSegments.firstIndex(where: { $0.index == index }) {
                        m.reasoningSegments[idx].text += piece
                    } else {
                        // 锚点 = 已提交正文 + 未提交缓冲（真实流式位置）。只算已提交正文
                        // 会在轮次边界把思考块插进上一轮回复中间（主链路 2026-09-09 同族修复）。
                        let pendingLen = pendingSubagentText[sid]?[subID]?.count ?? 0
                        m.reasoningSegments.append(ReasoningSegment(index: index, text: piece, position: m.text.count + pendingLen, timelineOrder: order))
                    }
                }
            }
        }
        // 2) 正文缓冲
        let texts = pendingSubagentText
        pendingSubagentText = [:]
        for (sid, bySub) in texts {
            var touched = false
            var probeLen = 0, probeSegs = 0, probeCalls = 0
            for (subID, piece) in bySub where !piece.isEmpty {
                guard let conv = conversations[sid]?[subID] else { continue }
                // 终态守卫：同上，迟到正文增量不落、不翻流式态。
                guard conv.status == .running else { continue }
                let m = currentOrNewResponse(conv)
                m.text += piece
                m.isStreaming = true
                touched = true
                probeLen = m.text.count
                probeSegs = m.reasoningSegments.count
                probeCalls = m.toolCalls.count
            }
            if touched {
                // [2026-09-11 观测] 正文提交计数探针：与 [SubagentData] toolCall+ 联用，
                // 判定「子代理会话页内容重复」是数据层（此处 counts 翻倍/重复追加）
                // 还是渲染层（数据 counts 正常、界面重复）。
                AppLogger.shared.info(
                    "[SubagentData] text+ sub=\(sid.uuidString.prefix(8)) textLen=\(probeLen) segments=\(probeSegs) toolCalls=\(probeCalls)",
                    category: "SubagentData")
                scheduleSave(sessionID: sid)
            }
        }
    }

    /// 主线程构造各脏会话快照并编码，把值类型 (sessionID, Data) 交给后台队列落库。
    private func encodeAndWrite() async {
        let dirty = dirtySessions
        dirtySessions.removeAll()
        guard !dirty.isEmpty else { return }
        // [阶段 4 · 第四步] blob 双写已停：子代理真源只剩 v2 行级表（conversations/conversation_messages）。
        // 历史 blob 仅用于「从未写过行级」的旧数据兜底（见 load 的 fallback），不再产生新写入。
        for sid in dirty {
            guard let mirrors = mirrorPayload(for: sid) else { continue }
            SQLiteStore.shared.mirrorSubagentConversations(parentID: sid, conversations: mirrors)
            #if DEBUG
            // 写入后自查：行级读回的会话数/消息数应与内存快照一致；不一致说明镜像写漏/写迟。
            let expectedMsgs = mirrors.reduce(0) { $0 + $1.messages.count }
            let rows = SQLiteStore.shared.loadSubagentSnapshots(parentID: sid)
            let actualMsgs = rows.reduce(0) { $0 + $1.messages.count }
            if rows.count != mirrors.count || actualMsgs != expectedMsgs {
                AppLogger.shared.error("[SubagentV2] 写入自查不一致 session=\(sid.uuidString.prefix(8)) convs=\(mirrors.count)/\(rows.count) msgs=\(expectedMsgs)/\(actualMsgs)",
                                       category: "Session")
            } else {
                // DEBUG-only 且每次落盘一行：用于验证「blob 停写后行级写入完整」，量小不构成噪音。
                AppLogger.shared.warn("[SubagentV2] 写入自查通过 session=\(sid.uuidString.prefix(8)) convs=\(rows.count) msgs=\(actualMsgs)",
                                      category: "Session")
            }
            #endif
        }
    }

    /// [阶段 4] 把某会话下的子代理对话转成存储层镜像输入（主线程读取引用类型后即刻转值类型）。
    private func mirrorPayload(for sessionID: UUID) -> [SQLiteStore.DomainSubagentMirror]? {
        guard let sub = conversations[sessionID], !sub.isEmpty else { return [] }
        let now = Date().timeIntervalSince1970
        return sub.values.map { conv in
            let encoder = JSONEncoder()
            let messages = conv.messages.map { msg in
                // [阶段 4] 完整消息 JSON：思考段/工具调用/中断标志都随行落库，读取侧可无损还原。
                let json = (try? encoder.encode(msg)).flatMap { String(data: $0, encoding: .utf8) }
                return SQLiteStore.DomainSubagentMirror.Message(
                    id: msg.id,
                    role: msg.role.rawValue,
                    text: msg.text,
                    createdAt: now,
                    messageJSON: json
                )
            }
            return SQLiteStore.DomainSubagentMirror(
                id: conv.id,
                name: conv.name,
                statusRaw: conv.status.rawValue,
                createdAt: now,
                updatedAt: now,
                messages: messages
            )
        }
    }


    // MARK: - 头像（仅供主聊天页悬浮条读取）

    func avatars(for sessionID: UUID) -> [SubagentCard] {
        cards[sessionID] ?? []
    }

    // MARK: - 对话（仅供详情页读取）

    func conversation(for sessionID: UUID, subagentID: UUID) -> SubagentConversation? {
        conversations[sessionID]?[subagentID]
    }

    /// [2026-09-11 跨启动复用水合] Registry 的 SQLite 快照不跨安装包存活，而本 Store
    /// 的卡片/对话持久且 UI 常驻显示。模型从会话历史引用旧短码时，引擎据此把
    /// Store 里的「身份 + 对话正文」水合回 Registry——复用真正续接而非每次新建。
    /// 短码对「卡片 ∪ 对话键」做唯一前缀匹配；无对话（只有卡片）返回 nil（无可续上下文）。
    func rehydrationSnapshot(sessionID: UUID, subagentIDToken: String) -> (id: UUID, name: String, task: String, turns: [(role: String, text: String)])? {
        let token = subagentIDToken.lowercased()
        var ids = Set((cards[sessionID] ?? []).map(\.id))
        if let convKeys = conversations[sessionID] { ids.formUnion(convKeys.keys) }
        let hits = ids.filter { $0.uuidString.lowercased().hasPrefix(token) }
        guard hits.count == 1, let id = hits.first,
              let conv = conversations[sessionID]?[id], !conv.messages.isEmpty else { return nil }
        let name = cards[sessionID]?.first(where: { $0.id == id })?.name ?? conv.name
        var task = ""
        var turns: [(role: String, text: String)] = []
        for m in conv.messages where !m.text.isEmpty {
            switch m.role {
            case .task:
                if task.isEmpty { task = m.text }
                turns.append((role: "user", text: m.text))
            case .response:
                turns.append((role: "assistant", text: m.text))
            }
        }
        guard !turns.isEmpty else { return nil }
        return (id, name, task, turns)
    }

    // MARK: - 写入（由 ChatView 的 onSubagentEvent 在主线程调用）

    /// 子代理首次启动：新建头像卡片 + 新建对话（首条任务消息）。
    /// 若该 id 已存在（重启后复用断链 / 旧对话仍在），**追加任务并重置状态而非覆盖**，
    /// 避免历史对话被静默丢弃（P4）且错误态被续用（P7）。
    func startSubagent(sessionID: UUID, info: SubagentInfo) {
        var convMap = conversations[sessionID] ?? [:]
        if let existing = convMap[info.id] {
            existing.status = .running
            existing.messages.append(SubagentMsg(role: .task, text: info.task, isStreaming: false))
        } else {
            let conv = SubagentConversation(id: info.id, name: info.name, status: .running)
            conv.messages.append(SubagentMsg(role: .task, text: info.task, isStreaming: false))
            convMap[info.id] = conv
        }
        conversations[sessionID] = convMap

        var list = cards[sessionID] ?? []
        if let idx = list.firstIndex(where: { $0.id == info.id }) {
            list[idx].status = .running
        } else {
            list.append(SubagentCard(id: info.id, name: info.name, status: .running))
        }
        cards[sessionID] = list
        objectWillChange.send()
        scheduleSave(sessionID: sessionID)
    }

    /// 同一子代理被追加新任务（复用场景）：在已有对话里追加一条 task 消息，
    /// 并把状态重置为运行中（出错/完成后复用的子代理不再保留旧态，P7）。
    func addTask(sessionID: UUID, info: SubagentInfo, task: String) {
        guard let conv = conversations[sessionID]?[info.id] else { return }
        conv.status = .running
        conv.messages.append(SubagentMsg(role: .task, text: task, isStreaming: false))
        if var list = cards[sessionID], let idx = list.firstIndex(where: { $0.id == info.id }) {
            list[idx].status = .running
            cards[sessionID] = list
            objectWillChange.send()
        }
        scheduleSave(sessionID: sessionID)
    }

    /// 流式 词元：累加到「当前正在流式」的回复消息（无则新建流式回复消息）。
    /// 「当前回复」= 对话里最后一条消息若为 `.response` 即它，否则新建一条（保证复用新任务时
    /// 不会把内容错 append 到上一条已完成回复）。
    /// 正文 词元 节流缓冲（2026-08-07，与主会话 ChatSessionRuntime 同构）：
    /// 每 词元 先入缓冲，~100ms 单窗口批量提交——详情页重绘 + Markdown 全量解析
    /// 从「每 词元 一次」降到约 10fps，与主会话流式规格完全一致。
    private var pendingSubagentText: [UUID: [UUID: String]] = [:]
    /// 思考 词元 节流缓冲（与正文共享同一提交窗口，先刷思考后刷正文，顺序同主会话）。
    private var pendingSubagentReasoning: [UUID: [UUID: [(piece: String, index: Int, order: Int)]]] = [:]
    /// 节流调度标志：一个窗口只起一次 sleep 任务（避免每 token 建 Task）。
    /// [阶段 4] 流式合批：与主会话共用 `StreamCoalescer`（窗口 100ms，终态 flushNow 立即提交）。
    private lazy var streamCoalescer = StreamCoalescer(window: 0.1) { [weak self] in
        self?.commitPending()
    }

    func appendToken(sessionID: UUID, info: SubagentInfo, piece: String) {
        pendingSubagentText[sessionID, default: [:]][info.id, default: ""] += piece
        scheduleFlush()
    }

    /// 子代理工具调用：挂到「当前回复」上（与主线 streamingToolExecutions 同语义）。
    /// position 修正：与主会话一致 = 事件发生时「已输出正文长度」（主会话用
    /// streamingContent.count）。原实现硬编码 0 导致 MessageBubbleView 的
    /// 文本片段插入逻辑失效（entryPos > textCursor 恒 false）→ 思考/工具卡全部
    /// 堆在正文前、正文整体甩到末尾，与主会话「穿插」观感不一致。
    func appendToolCall(sessionID: UUID, info: SubagentInfo, event: ToolCallEvent) {
        guard let conv = conversations[sessionID]?[info.id] else { return }
        let m = currentOrNewResponse(conv)
        var ev = event
        // 锚点含未提交缓冲（真实流式位置），与思考段锚点同口径——否则轮次边界
        // 尾包还在缓冲时工具卡会插进上一轮正文中间。
        ev.position = m.text.count + (pendingSubagentText[sessionID]?[info.id]?.count ?? 0)
        m.toolCalls.append(ev)
        // [2026-09-11 观测] 「子代理会话页内容整段重复」定位探针：数据层每次
        // 追加都可见——若日志 toolCalls 计数与界面卡片数一致，则重复在渲染层。
        AppLogger.shared.info(
            "[SubagentData] toolCall+ sub=\(info.id.uuidString.prefix(8)) callID=\(event.callID ?? "nil") pos=\(ev.position) toolCalls=\(m.toolCalls.count) textLen=\(m.text.count) msgs=\(conv.messages.count)",
            category: "SubagentData")
        scheduleSave(sessionID: sessionID)
    }

    /// 子代理工具结果：按模型调用 id 精确配对回填（并发同名工具防串台，与主链路一致）。
    func appendToolResult(sessionID: UUID, info: SubagentInfo, callID: String, name: String, resultText: String, success: Bool, duration: TimeInterval) {
        guard let conv = conversations[sessionID]?[info.id] else { return }
        let m = currentOrNewResponse(conv)
        if let idx = m.toolCalls.firstIndex(where: { $0.callID == callID }) {
            m.toolCalls[idx].resultText = resultText
            m.toolCalls[idx].success = success
            m.toolCalls[idx].duration = duration
        }
        scheduleSave(sessionID: sessionID)
    }

    /// 子代理分段思考：按迭代序号把思考切成独立段（命中已存在段则追加文本，否则新建段）。
    /// 新建段的 position 与主会话同语义 = 当前已输出正文长度（m.text.count）。
    func appendReasoning(sessionID: UUID, info: SubagentInfo, text: String, index: Int, timelineOrder: Int) {
        pendingSubagentReasoning[sessionID, default: [:]][info.id, default: []].append((text, index, timelineOrder))
        scheduleFlush()
    }

    /// 更新子代理头部模型信息（运行结束时写入：实际模型 + 思考强度，供详情页头部展示）。
    func updateModelInfo(sessionID: UUID, info: SubagentInfo, modelDisplay: String, thinkingDisplay: String) {
        guard let conv = conversations[sessionID]?[info.id] else { return }
        conv.modelDisplay = modelDisplay
        conv.thinkingDisplay = thinkingDisplay
        scheduleSave(sessionID: sessionID)
    }

    /// 子代理出错：状态置红 + 把错误文本并入「当前回复」并标记为已中断（与主线被中断回复一致）。
    func markError(sessionID: UUID, info: SubagentInfo, desc: String) {
        // 先落缓冲再置终态（2026-09-05 修复）：若先置终态再 flush，缓冲里的尾部
        // 增量会在 commitPending 中把 isStreaming 重新置 true——思考药丸恢复转圈、
        // 底部重现「正在思考」且永不复位（真机实测：子代理完成后指示器恒转圈）。
        commitPending()
        if let conv = conversations[sessionID]?[info.id] {
            conv.status = .error
            let m = currentOrNewResponse(conv)
            m.wasInterrupted = true
            m.isStreaming = false
            if m.text.isEmpty {
                m.text = String(format: String(localized: "warning_symbol_format"), desc)
            } else {
                m.text += String(format: String(localized: "warning_format_prefix"), desc)
            }
        }
        if var list = cards[sessionID], let idx = list.firstIndex(where: { $0.id == info.id }) {
            list[idx].status = .error
            cards[sessionID] = list
            objectWillChange.send()
        }
        scheduleSave(sessionID: sessionID)
            flushNow()
}

    /// 子代理结束：标记在途回复结束并置「已完成」。**保留头像与对话**（不移除），供用户随时回看。
    /// 仅运行中状态升级为已完成——已取消/已出错是终态，不覆盖（B2）。
    func finishSubagent(sessionID: UUID, info: SubagentInfo) {
        // 先落缓冲再置终态：缓冲里的尾部 token 必须以流式形态落进回复，
        // 随后再统一收口 isStreaming——顺序反了会被 commitPending 翻回流式态。
        commitPending()
        if let conv = conversations[sessionID]?[info.id] {
            if conv.status == .running {
                conv.status = .completed
            }
            if let last = conv.messages.last, last.role == .response {
                last.isStreaming = false
            }
        }
        if var list = cards[sessionID], let idx = list.firstIndex(where: { $0.id == info.id }) {
            if list[idx].status == .running {
                list[idx].status = .completed
            }
            cards[sessionID] = list
            objectWillChange.send()
        }
        scheduleSave(sessionID: sessionID)
            flushNow()
}

    /// 子代理被取消/中断：置「已取消」（终态，运行期事件与启动恢复共用）。
    func markCancelled(sessionID: UUID, subagentID: UUID) {
        // 先落缓冲再置终态（与 finishSubagent/markError 同因，2026-09-05 修复）。
        commitPending()
        if let conv = conversations[sessionID]?[subagentID] {
            conv.status = .cancelled
            if let last = conv.messages.last, last.role == .response {
                last.isStreaming = false
                last.wasInterrupted = true
            }
        }
        if var list = cards[sessionID], let idx = list.firstIndex(where: { $0.id == subagentID }) {
            list[idx].status = .cancelled
            cards[sessionID] = list
            objectWillChange.send()
        }
        scheduleSave(sessionID: sessionID)
            flushNow()
}

    /// 用户长按头像手动移除某个子代理（清理悬浮条）。
    func removeSubagent(sessionID: UUID, subagentID: UUID) {
        var convMap = conversations[sessionID] ?? [:]
        convMap[subagentID] = nil
        conversations[sessionID] = convMap

        if var list = cards[sessionID] {
            list.removeAll { $0.id == subagentID }
            cards[sessionID] = list
            objectWillChange.send()
        }
        scheduleSave(sessionID: sessionID)
    }

    /// 会话被删除时整体清理：清内存 + 删除该会话的 SQLite blob(会话级联清除)。
    func clearSession(_ sessionID: UUID) {
        conversations[sessionID] = nil
        cards[sessionID] = nil
        objectWillChange.send()
        dirtySessions.remove(sessionID)
        saveTask?.cancel()
        ioQueue.async {
            SQLiteStore.shared.deleteBlob(sessionID: sessionID, kind: .subagentStore)
        }
    }

    // MARK: - 内部辅助

    /// 取得「当前正在流式」的回复消息：若对话最后一条是 `.response` 则取其引用，
    /// 否则新建一条空白流式回复并追加。返回引用（SubagentMsg 为 class），调用方直接改其属性即可触发观察。
    private func currentOrNewResponse(_ conv: SubagentConversation) -> SubagentMsg {
        if let last = conv.messages.last, last.role == .response {
            return last
        }
        let m = SubagentMsg(role: .response, text: "", isStreaming: true)
        conv.messages.append(m)
        return m
    }
}
