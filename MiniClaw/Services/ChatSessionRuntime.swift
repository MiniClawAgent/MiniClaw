import Foundation
import Combine

/// 排队中的用户消息：智能体回复进行中用户继续发送的内容先进此队列，以虚线气泡展示，
/// 待当前回复完成后按 FIFO 逐条转为真实消息并触发新一轮回复。
///
/// 需 `Codable`：整个队列会作为单一真源落盘到 `PendingMessageStore`，
/// 使排队消息在杀后台 / 退出会话 / App 重启后仍能恢复（`id` 亦持久化，保证按 id 删除/提升不串）。
struct PendingUserMessage: Identifiable, Equatable, Codable {
    let id: UUID
    let text: String
    /// 随消息一起入队的附件（本地文件路径数组，指向 attachments/ 目录内的副本）。
    /// 新字段：旧磁盘数据无此 key 时由自定义解码回退为空数组，保证向后兼容。
    var attachments: [String] = []
    /// 若为技能指令（/技能名）入队，记录技能名以在出队时一次性注入 system prompt。
    var skillName: String? = nil
    /// 深链派任务（P1-4 x-callback-url）携带的回跳地址：本消息出队并触发回复后，
    /// 由该轮引擎终态（onComplete/onError/onInterrupted）回调对应 x-success / x-error。
    /// 入队时不立即回跳，而是绑定到真正处理这条消息的那一轮运行（避免前序消息跑完误触发）。
    var dlXSuccess: URL? = nil
    var dlXError: URL? = nil

    /// 仅当携带了 x-callback 地址时返回非 nil，供出队时传给 startAgentResponse。
    var deepLinkCallback: (xSuccess: URL?, xError: URL?)? {
        guard dlXSuccess != nil || dlXError != nil else { return nil }
        return (dlXSuccess, dlXError)
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, attachments, skillName, dlXSuccess, dlXError
    }

    init(text: String, attachments: [String] = [], skillName: String? = nil,
         dlXSuccess: URL? = nil, dlXError: URL? = nil) {
        self.id = UUID()
        self.text = text
        self.attachments = attachments
        self.skillName = skillName
        self.dlXSuccess = dlXSuccess
        self.dlXError = dlXError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        attachments = try c.decodeIfPresent([String].self, forKey: .attachments) ?? []
        skillName = try c.decodeIfPresent(String.self, forKey: .skillName)
        // decodeIfPresent：升级前落盘的队列无此二键，硬 decode 会让整个排队队列静默丢失。
        dlXSuccess = try c.decodeIfPresent(URL.self, forKey: .dlXSuccess)
        dlXError = try c.decodeIfPresent(URL.self, forKey: .dlXError)
    }
}

/// 会话级运行时：持有某个会话正在进行的 `AgentLoopEngine` 与流式缓冲区。
///
/// 它存活于 `AppState.chatRuntimes`（key = session.id），生命周期与「一次 智能体回复」绑定：
/// 开始回复时创建并登记，回复完成 / 出错 / 用户停止时从字典移除。
///
/// 之所以把这些状态从 `ChatView` 的 `@State` 提升到这里，是为了解决：
/// 用户在 智能体回复过程中返回首页再回到该会话 → `ChatView` 实例被销毁重建、`@State` 清空，
/// 导致「响应中」状态丢失、无法停止那个仍在后台运行的引擎。
/// 现在 `ChatView` 重建后可直接从 `AppState` 认领同一个运行时，实现无缝接管。
@MainActor
final class ChatSessionRuntime: ObservableObject, @MainActor Identifiable {
    /// 所属会话 ID（同时用作 `AppState.chatRuntimes` 的 key）
    let sessionID: UUID
    /// 正在执行本轮回复的引擎（`ChatView` 通过它执行 `cancel()`）
    let engine: AgentLoopEngine

    /// 取消指定子代理（转发到引擎，P5：删除卡片时同步停止运行中的子代理）。
    func cancelSubagent(subagentID: UUID) {
        engine.cancelSubagent(subagentID: subagentID)
    }
    /// 当前正在流式输出的助手消息 ID（nil 表示无活跃流）
    @Published var streamingMessageID: UUID?
    /// 统一重试状态（非 nil = 显示重试指示器）：retrying 进行中 / exhausted 最终失败。
    /// 首个成功输出 词元 到达时由 AgentRunService 清空。
    @Published var retryState: RetryState?
    /// 流式文本缓冲区（引用类型，跨 `ChatView` 重建存活）
    @Published var streamingContent: String = ""
    /// 节流缓冲：每个 词元 先追加进 `pendingText`，由 ~100ms 定时器批量提交到
    /// `streamingContent`，把「每 词元 一次主线程重绘」降到约 10fps，消除流式期卡顿。
    @Published var pendingText: String = ""
    /// [P5] 流式收口：单一调度器 + 快照代际（`StreamPipeline`）。
    /// - 一个 tick 只有一个 generation；下游可用 `lastStreamGeneration` 判定过期帧；
    /// - 终态经 `finishStreaming()` 显式置 `isFinal`，不再依赖「数组最后一块」推断。
    /// 刷缓冲顺序保持原语义：先思考（position 在正文提交前），后正文。
    private lazy var streamPipeline = StreamPipeline(window: 0.1) { [weak self] snap in
        guard let self else { return }
        self.lastStreamGeneration = snap.generation
        RenderHealth.shared.noteGeneration(snap.generation)
        self.commitReasoningBuffer()
        self.commitStreamBuffer()
    }
    /// 最近一次产出的流式代际（下游丢弃陈旧帧用）。
    private(set) var lastStreamGeneration: UInt64 = 0
    /// 直接引用架构的执行注册表（挂载顺序即展示顺序）；
    /// ToolExecution 内持 AssistantBlock 引用，UI 经 @ObservedObject block 自驱动刷新。
    @Published var streamingToolExecutions: [ToolExecution] = []
    private var streamingToolOrders: [String: Double] = [:]

    /// 挂载执行上下文（幂等：同 callID 只挂一次）。
    func registerStreamingToolExecution(_ exec: ToolExecution, order: Double) {
        guard streamingToolExecutions.first(where: { $0.callID == exec.callID }) == nil else { return }
        streamingToolExecutions.append(exec)
        streamingToolOrders[exec.callID] = order
    }

    /// [S220] 工具 finish 只改 ToolExecution.result（非 @Published），不会让 runtime 发信号。
    /// 宿主在 onToolFinish 时调用这里，驱动 ChatStreamBinding → rebuildTail 立即重读
    /// streamingToolEvents，失败/成功的工具指示器不再等到下一轮 token 或整轮结束才变色。
    func notifyToolExecutionStateChanged() {
        objectWillChange.send()
    }

    /// 执行的展示顺序（挂载时分配）。
    func order(for callID: String) -> Double {
        streamingToolOrders[callID] ?? 0
    }

    /// 流式执行转持久化事件（position/timelineOrder 取挂载时分配的值）。
    /// 落盘与渲染的唯一转换入口——各处不得自行 map，避免漏改或顺序口径不一致。
    var streamingToolEvents: [ToolCallEvent] {
        streamingToolExecutions.map { exec in
            exec.toEvent(position: exec.position, timelineOrder: Int(order(for: exec.callID)))
        }
    }
    /// 流式过程中的分段思考过程（reasoning）缓冲区（引用类型，跨 `ChatView` 重建存活）。
    /// 按引擎迭代轮次（iterations）切片，每段独立展示、穿插在正文/工具之间。
    /// 仅用于实时展示，不写入磁盘、不回灌上下文。
    @Published var streamingReasoningSegments: [ReasoningSegment] = []
    /// 思考（reasoning）节流缓冲：每个 reasoning 词元 先按迭代轮次追加进这里，
    /// 由与正文共享的 ~100ms 调度窗口批量刷入 `streamingReasoningSegments`，把每 词元 一次的重绘降到约 10fps。
    private var pendingReasoning: [(piece: String, iteration: Int)] = []

    /// 已为「本轮首次出现的思考」占好的时间线序号（iteration → order）。
    ///
    /// [2026-09-15 治本·顺序错乱] 序号必须在**词元到达时**就占，不能等 ~100ms 防抖 flush 时才分配：
    /// 否则同一轮的工具挂载（同步分配）会先拿到更小的序号 ⇒ 该轮思考段被排到工具之后，界面
    /// 表现为「工具卡后面跟一段正文」「两段思考连着」（真机 18:29 日志实证：`AnchorProbe iter=7`
    /// 与 `ToolPosProbe` 落在**同一毫秒**、序号因此颠倒）。词元到达天然早于同轮工具（工具是模型
    /// 输出完本轮内容之后才产生的）⇒ 此刻占号就得到正确的发生顺序。
    private var pendingReasoningOrders: [Int: Int] = [:]
    /// 全局时间线序号计数器：每次创建新的思考段或工具调用时递增，
    /// 用于渲染时按真实发生顺序交错排列（而非按 position 堆叠）。
    @Published var nextTimelineOrder: Int = 1

    // MARK: - 轮次安全锚点（2026-09-09 重试保内容）
    //
    /// 「最近安全点」快照：每个工具开始挂载时记录。重试 / 最终失败时回滚到该锚点
    /// —— **已完成轮次的内容（历史正文/思考/工具）全部保留**，只丢弃当前轮的
    /// 半截输出。此前重试清空整个 runtime 状态：HTTP 402/网络错误重试 5 次全挂
    /// → 中断前所有 loop 内容从 UI 和落盘里一起消失（真机实证 onError 落盘
    /// content=23字，只剩错误提示文案）。
    struct RoundAnchor {
        let contentCount: Int     // streamingContent 保留前缀长度
        let order: Int            // nextTimelineOrder 回滚值（锚点后号段可复用）
        let segmentCount: Int     // 保留前 N 个思考段
        let toolCount: Int        // 保留前 N 个工具执行
    }
    private var roundAnchor: RoundAnchor?

    // MARK: - 轮边界（三类块位置的唯一事实源）

    /// 本轮边界 = **上一轮正文的确定终点**。在「本轮第一个流式事件到达」这一刻冻结一次。
    ///
    /// 为什么必须是这一刻（2026-09-15 真机实测）：若在"上一轮刚结束"时取值，会把上一轮
    /// **仍在流式投递途中的尾 N 个字符**漏掉 —— 实测切分点精确少 2、偶见 4，正是该轮最后
    /// 一个 content delta 的字符数；`buildBlocks` 按此切正文 ⇒ 该轮句尾 N 字被切到工具卡
    /// 之后（真机表现：一句话被劈成两半、「思考完毕，现在」+工具卡+「开始」）。
    /// 而这一刻取值可靠：下一轮请求已发出，上一轮尾 token 必已到齐。
    ///
    /// **同源同时机**：思考段锚点（`commitReasoningBuffer`）与工具段 position（本函数）取的是
    /// **同一个值**；文本块没有独立位置，其两端都由这些 position 切出 ⇒ 三类块同源。
    private var frozenRoundBoundary: Int?

    /// 已定稿的工具执行个数（`streamingToolExecutions` 的**前缀**）。索引 ≥ 本值的属于
    /// 「上一轮新增」⇒ 待定稿；< 本值的已写死，**不得再改**（否则后一轮的冻结会把上一轮
    /// 已定稿的位置覆盖成新边界值）。`rollbackToRoundSafePoint()` 截断工具后须同步回退。
    private var settledToolCount = 0

    /// 冻结本轮边界，并用它写死**上一轮新增**工具块的位置。
    /// - 每个轮边界只冻结一次（本轮内重复调用直接返回 false）。
    /// - `markRoundSafePoint()`（本轮结束）会清空冻结值，使下一轮重新冻结。
    /// - 返回 true = 确有工具块位置被修正 ⇒ 调用方须重新同步落盘对象
    ///   （`assistantMessage.toolCalls = runtime.streamingToolEvents`），否则落盘/中断
    ///   留下的仍是临时位置。
    @discardableResult
    func freezeRoundBoundary() -> Bool {
        if frozenRoundBoundary == nil {
            frozenRoundBoundary = streamingContent.count + pendingText.count
        }
        guard let boundary = frozenRoundBoundary else { return false }
        var changed = false
        while settledToolCount < streamingToolExecutions.count {
            let exec = streamingToolExecutions[settledToolCount]
            if exec.position != boundary { exec.position = boundary; changed = true }
            settledToolCount += 1
        }
        if changed {
            AppLogger.shared.info(
                "[BoundaryProbe] 轮边界定稿 boundary=\(boundary) sc=\(streamingContent.count) pt=\(pendingText.count) 已定稿工具=\(settledToolCount)",
                category: "Timeline", subsystem: "Bridge")
        }
        return changed
    }

    /// 会话恢复（重进会话 / 断点续跑）时调用：此刻 `streamingToolExecutions` 里的位置来自
    /// **落盘事件、已是权威值**，不得再被 `freezeRoundBoundary()` 改写 ⇒ 直接视为已定稿。
    func markRestoredToolsSettled() {
        settledToolCount = streamingToolExecutions.count
    }

    /// 在每个工具开始挂载前调用：此刻之前的所有流式内容（历史轮 + 本轮已流出
    /// 正文/思考）都已安全 —— 本轮重试只丢弃锚点之后的半截输出。
    func markRoundSafePoint() {
        commitStreamBuffer()
        commitReasoningBuffer()
        // [2026-09-13 轮次分隔符] 轮次边界：下一段正文前插一个空行（见 `needsRoundSeparator`）。
        // 每次工具挂载前都会调本函数 ⇒ 同一轮内多次调用是幂等的（只置位一次）。
        needsRoundSeparator = true
        // [2026-09-15 治本] 本轮到此结束 ⇒ 解除边界冻结，下一轮的第一个流式事件重新冻结
        // （届时才能拿到本轮正文的确定终点 —— 见 `frozenRoundBoundary` 的说明）。
        frozenRoundBoundary = nil
        roundAnchor = RoundAnchor(
            contentCount: streamingContent.count,
            order: nextTimelineOrder,
            segmentCount: streamingReasoningSegments.count,
            toolCount: streamingToolExecutions.count)
    }

    /// 回滚到最近安全点：截断当前轮半截输出（正文截断回锚点长度、移除锚点后的
    /// 思考段/工具执行），保留全部已完成轮次内容。无锚点时不做任何事。
    func rollbackToRoundSafePoint() {
        commitStreamBuffer()
        commitReasoningBuffer()
        // [2026-09-13 轮次分隔符] 回滚后重试的那一段仍然处于"轮次边界"⇒ 重新置位，
        // 否则重试成功的正文会直接接在被截断的内容后面（同一处粘连问题的另一种形态）。
        // 无锚点分支把 `streamingContent` 清空 ⇒ 消费时 `isEmpty` 成立、自然不插。
        needsRoundSeparator = true
        guard let a = roundAnchor else {
            // [2026-09-11 审计修复] 首个工具挂载前 = 没有任何「已安全」内容：
            // 首轮流式半截失败必须整段丢弃，否则重试成功后新 token 接在半截之后
            // 重复落盘（引擎侧 streamedText 已清、runtime 侧未清的口径分裂）。
            streamingContent = ""
            streamingReasoningSegments.removeAll()
            streamingToolExecutions.removeAll()
            streamingToolOrders.removeAll()
            nextTimelineOrder = 1
            pendingText = ""
            pendingReasoning.removeAll()
            // [2026-09-15 治本] 内容被整段丢弃 ⇒ 边界冻结失效，重试成功后重新冻结。
            frozenRoundBoundary = nil
            settledToolCount = 0
            pendingReasoningOrders.removeAll()
            return
        }
        if streamingContent.count > a.contentCount {
            streamingContent = String(streamingContent.prefix(a.contentCount))
        }
        if streamingReasoningSegments.count > a.segmentCount {
            streamingReasoningSegments.removeLast(streamingReasoningSegments.count - a.segmentCount)
        }
        if streamingToolExecutions.count > a.toolCount {
            streamingToolExecutions.removeLast(streamingToolExecutions.count - a.toolCount)
        }
        nextTimelineOrder = a.order
        pendingText = ""
        pendingReasoning.removeAll()
        // [2026-09-15 治本] 正文被截断回锚点 ⇒ 已冻结的边界（可能落在被截掉的内容里）失效。
        // 已定稿工具数随工具数组截断回退（保留前缀仍视为已定稿，其位置不回改）。
        frozenRoundBoundary = nil
        settledToolCount = min(settledToolCount, streamingToolExecutions.count)
        // 回滚会把段截断 ⇒ 占号表作废（重试后重新占号，避免用到已失效的序号）。
        pendingReasoningOrders.removeAll()
    }
    // MARK: - 运行期状态：**单一真源**（2026-11-24 四开关合并）

    /// 会话运行期的唯一状态档位。
    ///
    /// 以前这里是 `isResponding` / `isPaused` 两个**独立可写**布尔，加上 `session.status`
    /// 与 UI 侧的 `canResume`，一共四个"开关"，彼此可以矛盾（典型现场：界面显示"回复中"，
    /// 引擎其实已经停了）。现在只保留 `session.status` 一个可写真源，`phase` 是它的
    /// **只读镜像**（由状态漏斗重算），两个布尔再降级为 `phase` 的派生值。
    /// 外部**不能再直接写** `isResponding` / `isPaused`：写不进去（`private(set)`），
    /// 想改状态只能经 `ConversationRuntimeStore.set(_:to:reason:)`。
    enum RunPhase: String, Sendable {
        case idle
        case responding
        case paused
    }

    /// 由 `session.status` 推出的运行档位（唯一真源的只读投影）。
    @Published private(set) var phase: RunPhase = .idle

    var isResponding: Bool { phase == .responding }
    var isPaused: Bool { phase == .paused }

    /// 真源 → 档位 的**纯映射**（可单测；唯一规则，别处不许再写 if status == ...）。
    nonisolated static func phase(for status: SessionStatus) -> RunPhase {
        switch status {
        case .running, .retrying: return .responding
        case .paused: return .paused
        case .idle, .completed, .error: return .idle
        }
    }

    /// 状态漏斗专用：把真源变化投影到本 runtime（不对外暴露写入口）。
    func projectPhase(from status: SessionStatus) {
        let next = Self.phase(for: status)
        if phase != next { phase = next }
    }

    // MARK: - 任务总耗时计时（2026-08-08 用户定）

    /// 已结算秒数（暂停/重试期间累积在此，段累计模型）。
    @Published var taskAccumulated: Double = 0
    /// 当前计时段起点（非 nil = 正在计时；Date 差值计算，App 进后台计时照常走）。
    @Published var taskSegmentStartAt: Date?
    /// 断点恢复（App 被杀冷启动续跑）的任务：起点不可靠，终态不结算、不显示耗时。
    @Published var taskTimingInvalid = false

    /// 开始/继续计时（幂等：已在计时则不动）。
    func taskStartOrResume() {
        if taskSegmentStartAt == nil { taskSegmentStartAt = Date() }
    }

    /// 暂停计时（停止/重试/软暂停时调用；暂停期间不计）。
    func taskPause() {
        guard let s = taskSegmentStartAt else { return }
        taskAccumulated += Date().timeIntervalSince(s)
        taskSegmentStartAt = nil
    }

    /// 当前累计耗时（秒）。
    func taskElapsedNow() -> Double {
        taskAccumulated + (taskSegmentStartAt.map { Date().timeIntervalSince($0) } ?? 0)
    }

    /// 结算终态耗时并清零计时状态（幂等：重复调用返回已清零后的 0，调用方用 if nil 保护）。
    func taskSettle() -> Double {
        let e = taskElapsedNow()
        taskAccumulated = 0
        taskSegmentStartAt = nil
        return e
    }
    /// 冷启动恢复暂停态时的 MCP 动态工具准备任务。
    /// 用户过快点击「继续」时，恢复流程会先等待此任务，避免 `resume()` 早于工具注册。
    var mcpPreparationTask: Task<Void, Never>?
    // /compact 手动压缩标志已挪至 AppState.pendingManualCompact（2026-09-08：
    // runtime 仅在回复期间存在，空闲会话取不到 → 预约丢失；会话级字典跨 runtime 存活）。

    var id: UUID { sessionID }

    init(sessionID: UUID, engine: AgentLoopEngine) {
        self.sessionID = sessionID
        self.engine = engine
    }

    // MARK: - 流式节流（词元 合并）

    /// 缓冲一个文本 词元（纯追加），由共享的 ~100ms 调度窗口批量刷入 `streamingContent`。
    /// 用「一个调度窗口只起一个 sleep 任务」实现 ~100ms 防抖，把每 词元 一次的重绘降到约 10fps。
    func bufferToken(_ piece: String) {
        pendingText += piece
        scheduleFlush()
    }

    /// 缓冲一个思考（reasoning）词元：按迭代轮次记录，由共享的 ~100ms 调度窗口批量刷入
    /// `streamingReasoningSegments`，消除「每 词元 一次整段重绘 + 每 词元 全量重解析 Markdown」卡顿。
    /// 与正文共用同一调度窗口，避免各起一套定时器。
    func bufferReasoningToken(_ piece: String, iteration: Int) {
        // [2026-09-15 治本] 本轮思考首次到达 ⇒ **立刻占时间线序号**（不能等 flush，见
        // `pendingReasoningOrders`）。与工具挂载同一时序口径 ⇒ 顺序与真实发生顺序一致。
        if pendingReasoningOrders[iteration] == nil,
           !streamingReasoningSegments.contains(where: { $0.index == iteration }) {
            pendingReasoningOrders[iteration] = nextTimelineOrder
            nextTimelineOrder += 1
        }
        pendingReasoning.append((piece, iteration))
        scheduleFlush()
    }

    /// 轮次边界是否需要「下一段正文前插一个空行」。由 `markRoundSafePoint()` /
    /// `rollbackToRoundSafePoint()` 置位、由 `commitStreamBuffer()` 消费（见那里的说明）。
    private var needsRoundSeparator = false

    /// 一个调度窗口内只起一个 sleep 任务；触发时同时刷正文与思考缓冲（约 10fps）。
    private func scheduleFlush() {
        streamPipeline.request()
    }

    /// 终态：立即提交最后一帧并标记 `isFinal`（替代 `blocks.last` 推断）。
    func finishStreaming() {
        streamPipeline.finish()
    }

    /// 把缓冲文本提交到流式内容（节流任务触发，或收尾/暂停前手动调用保证不丢尾包）。
    func commitStreamBuffer() {
        guard !pendingText.isEmpty else { return }
        // [2026-09-13 轮次分隔符] 跨轮次的首段正文前插一个空行。
        // 多轮 iteration 的 token 是**裸 `+=`** 进同一个 `streamingContent`，全链路没有任何分隔符
        // ⇒ 真机上「上一轮的收尾」与「下一轮的开头」会粘成一句话（实测样本：
        // `…要哪个说一声就行～照片已经下好了，就是这两张 👇`），工具轮之间的旁白同样被粘成一长串。
        // 只插一次、且仅在已有内容时插（首轮不插，避免正文以空行开头）。
        if needsRoundSeparator {
            needsRoundSeparator = false
            if !streamingContent.isEmpty { streamingContent += "\n\n" }
        }
        streamingContent += pendingText
        pendingText = ""
        // [S239] 正文增量事件：ChatView 按句/按长度切块做流式自动朗读；只发已有正文变化。
        NotificationCenter.default.post(name: .chatStreamingTextDidChange, object: sessionID)
    }

    /// 把缓冲的思考 词元 提交到分段思考：命中已存在段则追加文本，否则以「当前正文长度」为锚点新建段。
    /// 在 ~100ms 窗口内合并多个 词元，仅触发一次 `streamingReasoningSegments` 赋值与一次 Markdown 重解析。
    func commitReasoningBuffer() {
        guard !pendingReasoning.isEmpty else { return }
        var segments = streamingReasoningSegments
        for (piece, iteration) in pendingReasoning {
            if let idx = segments.firstIndex(where: { $0.index == iteration }) {
                segments[idx].text += piece
                segments[idx].endedAt = Date()
            } else {
                // [2026-09-15 治本] 锚点取**冻结的轮边界** —— 与工具块 position 是同一个值
                //（`freezeRoundBoundary()` 已在本轮第一个流式事件时冻结）⇒ 三类块同源同时机。
                // 兜底：极端路径下若尚未冻结（本轮无任何前置流式事件），退回当前累计值。
                let pos = frozenRoundBoundary ?? (streamingContent.count + pendingText.count)
                // [2026-09-15 治本] 序号取**词元到达时占好的号**（`pendingReasoningOrders`）：
                // 在此刻才分配会晚于同轮工具挂载 ⇒ 该轮思考被排到工具之后。
                let order: Int
                if let reserved = pendingReasoningOrders[iteration] {
                    order = reserved
                } else {
                    order = nextTimelineOrder
                    nextTimelineOrder += 1
                }
                AppLogger.shared.info(
                    "[AnchorProbe] iter=\(iteration) order=\(order) pos=\(pos) frozen=\(frozenRoundBoundary != nil ? 1 : 0) sc=\(streamingContent.count) pt=\(pendingText.count)",
                    category: "Timeline", subsystem: "Bridge")
                let now = Date()
                segments.append(ReasoningSegment(index: iteration, text: piece, position: pos,
                                                timelineOrder: order, startedAt: now, endedAt: now))
            }
        }
        streamingReasoningSegments = segments
        pendingReasoning.removeAll()
        // 已建段的 iteration 不再需要占号（后续词元走上面的追加分支）。
        if !pendingReasoningOrders.isEmpty {
            let built = Set(segments.map(\.index))
            pendingReasoningOrders = pendingReasoningOrders.filter { !built.contains($0.key) }
        }
    }
}

// MARK: - 子代理轻量卡片（仅驱动会话页上方悬浮头像，避免每次 token 都驱动主视图重绘）

/// 子代理悬浮头像的轻量信息：圆形图标 + 名称 + 状态。
/// 注意：仅含 id/name/status，**不含**流式对话内容——流式内容放在独立的
/// `SubagentConversation`（`@Observable` 类）里，只被详情页观察，
/// 从而把「子代理每收到一个 令牌」的刷新隔离在详情页，主聊天页不再随之重绘（防卡顿）。
struct SubagentCard: Identifiable, Codable {
    let id: UUID
    let name: String
    var status: SubagentStatus
}

enum SubagentStatus: String, Codable { case running, error, completed, cancelled }

// MARK: - 子代理对话模型（详情页）

/// 子代理对话中的单条消息（用于「智能体 ↔ 子代理」详情页展示）。
/// 数据结构与主会话页的 `ChatMessage` 对齐：`.task` 映射为 `.user`（绿色气泡），
/// `.response` 映射为 `.assistant`（无背景、含工具调用与分段思考），由详情页复用 `MessageBubbleView` 渲染。
/// 声明为 `@Observable` 类：流式追加 词元 / 工具调用时只刷新对应这一行，而非整段列表。
final class SubagentMsg: ObservableObject, Identifiable, Codable {
    let id: UUID
    /// 角色：`.task` = 主 智能体分配给子代理的任务；`.response` = 子代理的回复。
    let role: SubagentMsgRole
    @Published var text: String
    /// 是否仍在流式输出（用于底部状态行显示「回复中」）。
    @Published var isStreaming: Bool
    /// 子代理回复中穿插的工具调用事件（与主线 `MessageBubbleView` 的 `ToolCallCardView` 完全一致）。
    @Published var toolCalls: [ToolCallEvent] = []
    /// 分段思考过程（按 agent loop 迭代切片，穿插在正文/工具调用之间）。
    @Published var reasoningSegments: [ReasoningSegment] = []
    /// 该回复是否因异常/中断而提前结束（渲染为「已中断」红色状态，与主线一致）。
    @Published var wasInterrupted: Bool = false

    init(role: SubagentMsgRole, text: String, isStreaming: Bool) {
        self.id = UUID()
        self.role = role
        self.text = text
        self.isStreaming = isStreaming
    }

    enum CodingKeys: String, CodingKey {
        case id, role, text, isStreaming, toolCalls, reasoningSegments, wasInterrupted
    }

    required init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(SubagentMsgRole.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        isStreaming = try c.decode(Bool.self, forKey: .isStreaming)
        toolCalls = try c.decode([ToolCallEvent].self, forKey: .toolCalls)
        reasoningSegments = try c.decode([ReasoningSegment].self, forKey: .reasoningSegments)
        wasInterrupted = try c.decode(Bool.self, forKey: .wasInterrupted)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(text, forKey: .text)
        try c.encode(isStreaming, forKey: .isStreaming)
        try c.encode(toolCalls, forKey: .toolCalls)
        try c.encode(reasoningSegments, forKey: .reasoningSegments)
        try c.encode(wasInterrupted, forKey: .wasInterrupted)
    }
}

enum SubagentMsgRole: String, Codable { case task, response }

/// 单个子代理的完整对话（任务 + 回复），跨主回复轮次持续存在（头像常驻）。
/// `@Observable` 类：详情页只观察它，主聊天页不观察，隔离流式刷新。
final class SubagentConversation: ObservableObject, Identifiable, Codable {
    let id: UUID
    let name: String
    @Published var status: SubagentStatus
    /// 智能体 ↔ 子代理的对话（任务 + 回复），按发生顺序追加。
    @Published var messages: [SubagentMsg] = []
    /// 子代理实际使用的模型显示（分组·模型，如「DeepSeek·deepseek-v4-pro」；未运行完为空）。
    @Published var modelDisplay: String = ""
    /// 子代理思考强度显示（无思考/低/高/默认；未运行完为空）。
    @Published var thinkingDisplay: String = ""

    init(id: UUID, name: String, status: SubagentStatus) {
        self.id = id
        self.name = name
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status, messages, modelDisplay, thinkingDisplay
    }

    required init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(SubagentStatus.self, forKey: .status)
        messages = try c.decode([SubagentMsg].self, forKey: .messages)
        // 兼容旧数据：新字段缺键时保持空串（头部未显示模型信息）。
        modelDisplay = try c.decodeIfPresent(String.self, forKey: .modelDisplay) ?? ""
        thinkingDisplay = try c.decodeIfPresent(String.self, forKey: .thinkingDisplay) ?? ""
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(status, forKey: .status)
        try c.encode(messages, forKey: .messages)
        try c.encode(modelDisplay, forKey: .modelDisplay)
        try c.encode(thinkingDisplay, forKey: .thinkingDisplay)
    }
}
