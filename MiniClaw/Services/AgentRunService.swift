import Foundation
import SwiftUI

extension Notification.Name {
    /// [S236] 主会话正常完成一条 AI 回复。object = session id；userInfo["messageID"] = assistant message id。
    static let chatReplyCompleted = Notification.Name("MiniClawChatReplyCompleted")
    /// [S239] 流式正文有新增文本（object = session id）；供 ChatView 分段自动朗读。
    static let chatStreamingTextDidChange = Notification.Name("MiniClawChatStreamingTextDidChange")
}

/// Agent 运行服务层（2026-08-07 批次2：引擎管线服务化）。
///
/// 目标：让「消费深链/快捷指令任务 → 启动引擎」不依赖 ChatView（UI）也能执行——
/// 对齐参考实现的服务层派发，实现快捷指令 headless 后台运行。
///
/// 迁移节奏（每步构建验证）：
/// - Step A：工具路由 / 历史构建 / 附件过滤 / MCP 注册（本文件起步内容）
/// - Step B：system prompt 构建（buildSystemPrompt + 缓存）
/// - Step C：引擎装配（buildEngine 回调全量，UI 专属钩子走 uiHooks）
/// - Step D：startRun 主体（原 ChatView.startAgentResponse 服务层版）
///
/// 所有方法 @MainActor：与 ChatView 原实现同隔离域，行为不变。
@MainActor
final class AgentRunService {

    static let shared = AgentRunService()
    private init() {}

    /// UI 专属钩子（无 UI 后台执行时传 nil；ChatView 传 onContextUsage 驱动上下文圆环）。
    struct UIHooks {
        var onContextUsage: (ContextUsageSnapshot) -> Void
    }

    // MARK: - 工具路由（单一事实来源：主会话引擎 / 上下文估算共用）

    /// 装配本轮可用的 Agent 工具。
    /// [S155] 所有 AI 工具（系统能力、会话耦合、ask_user、14 个原直注册工具）均由
    /// 内置 tool 插件包声明驱动（见 ToolPluginManager），这里只统一注册已启用插件的工具。
    func buildToolRouter(sessionID: UUID) -> ToolRouter {
        let toolRouter = ToolRouter()
        // [S155] 会话耦合类工具（文件/浏览器/终端/会话与扩展，共 14 个）已全部迁到
        // 内置 tool 插件包（filetools / browser / shell / workflow），由下方 4.6 的
        // enabledPluginTools 统一产出；不再在此无条件注册。插件关闭后 schema 与执行
        // 均从 ToolRouter 移除，与 memory / Apple 能力工具同一套启停标准。
        // 4.6 tool 类型插件（Stage-6a/6b）：已启用插件的工具统一注册。
        // shell 后端 = 声明式脚本工具；builtin 后端 = 内置系统能力类工具的插件化声明
        // （memory/Apple 系/config/model-use——Swift 执行，包承载归属与启停）。
        // 重名（与内置/先注册插件/MCP）一律拒绝注册并日志——模型按名字精确调用，重名即歧义。
        // 确认走「设置→通用→每次工具调用前确认」全局阀门。
        for tool in ToolPluginManager.shared.enabledPluginTools(sessionID: sessionID) {
            if toolRouter.contains(tool.name) {
                AppLogger.shared.warn(
                    "[ToolPlugin] 工具名与已有工具冲突，拒绝注册: \(tool.name)",
                    category: "Plugin", subsystem: "Tool"
                )
                continue
            }
            toolRouter.register(tool)
        }
        return toolRouter
    }

    /// 发现已启用远端 MCP Server 的工具，并在本轮引擎开始前动态注册。
    /// 单个 Server 失败只更新其健康状态，不阻断本地工具和其他 MCP Server。
    func registerRemoteMCPTools(in toolRouter: ToolRouter, sessionID: UUID) async {
        let store = MCPConfigStore.shared
        let session = SessionManager.shared.session(id: sessionID)
        let disabled = session?.disabledMCPServerIDs ?? []
        let servers = store.servers.filter { $0.isEnabled && !disabled.contains($0.id) }
        // 并行发现（2026-08-07 效率优化）：MCP 服务器互不依赖，串行连接时首轮请求要等
        // 所有服务器耗时之和（最慢的拖累全部）；并行后等待时间 = 最慢单台。
        // 状态读取/写入仍在主线程（markConnecting/bearerToken/updateDiscovery 线程敏感），
        // TaskGroup 闭包只做网络发现。
        var snapshots: [(server: MCPServerConfig, token: String?)] = []
        for server in servers {
            store.markConnecting(id: server.id)
            snapshots.append((server, store.effectiveBearerToken(for: server.id)))
        }
        var results: [UUID: Result<[RemoteMCPTool], Error>] = [:]
        await withTaskGroup(of: (UUID, Result<[RemoteMCPTool], Error>).self) { group in
            for snapshot in snapshots {
                group.addTask {
                    do {
                        let tools = try await MCPToolDiscoveryCache.shared.tools(
                            for: snapshot.server,
                            bearerToken: snapshot.token
                        )
                        return (snapshot.server.id, .success(tools))
                    } catch {
                        return (snapshot.server.id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                results[id] = result
            }
        }
        for server in servers {
            switch results[server.id] {
            case .success(let tools):
                tools.forEach(toolRouter.register)
                store.updateDiscovery(id: server.id, toolCount: tools.count, error: nil)
            case .failure(let error):
                store.updateDiscovery(id: server.id, toolCount: 0, error: error)
                AppLogger.shared.error(
                    String(format: String(localized: "agent_mcp_discover_failed"), server.name, error.localizedDescription),
                    category: "MCP"
                )
            case nil:
                break
            }
        }
    }

    // MARK: - 会话历史

    /// 从会话历史构建发送给模型的 `history`（排除当前轮 user / 本轮 assistant 气泡，
    /// 且过滤掉 tool 角色消息——工具配对存在于引擎的检查点，不在此重建）。
    /// 返回 history 消息及与之一一对应的 session 消息 id（供引擎自动压缩时定位锚点）。
    ///
    /// 2026-08-31 缓存前缀稳定改造（对齐 dsh）：历史只增不减——
    /// 旧的条数窗口（suffix(50)）在溢出后每轮挤掉最旧消息，前缀第一个字节即变，
    /// 服务端前缀缓存全部 miss。上下文长度改由 token 分档压缩（applyPreRunCompression）
    /// 唯一管理；此处仅保留防御性硬上限（maxContextMessages，默认 400），
    /// 防止压缩机制整体失效时无限膨胀——正常会话永远触不到。
    func buildHistory(session: ChatSession, userMessageID: UUID, responseMessageID: UUID)
        -> (messages: [ChatCompletionMessage], sourceIDs: [UUID]) {
        let historyHardCap = max(50, SettingsStore.shared.settings.session.maxContextMessages)
        let sorted = session.messages
            .filter { $0.id != userMessageID && $0.id != responseMessageID }
            .filter { $0.role == .user || ($0.role == .assistant && !$0.content.isEmpty) }
            .sorted {
                if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
                return $0.createdAt < $1.createdAt
            }
        // 2026-08-13「折叠上方」:锚点之上的历史已压缩为摘要——锚点之前消息丢弃,
        // 摘要作为 system 消息置于 history 首位(会话可见结构不变,仅 API 上下文变化)。
        var effective = Array(sorted)
        var prefixSummary: String? = nil
        if let anchorID = session.compactAnchorID,
           let summary = session.compactSummary, !summary.isEmpty,
           let idx = effective.firstIndex(where: { $0.id == anchorID }) {
            prefixSummary = summary
            effective = Array(effective[idx...])
        }
        // 防御性硬上限：仅当压缩链路整体失效导致历史异常膨胀时才裁剪（缓存代价可接受）。
        let historyMessages = effective.suffix(historyHardCap)
        var history: [ChatCompletionMessage] = []
        if let summary = prefixSummary {
            history.append(ChatCompletionMessage(role: "system", content: String(localized: "history_summary_header") + summary))
        }
        for m in historyMessages {
            let role = m.role == .user ? "user" : "assistant"
            // [2026-09-15 缓存治本] 用 `apiContent`（content + 落盘的易变段快照后缀）回放，
            // 与发送侧（`startRun`）逐字节一致 ⇒ 请求序列保持「上一轮 + 尾巴」的纯追加结构，
            // 服务端前缀缓存才能覆盖历史。直接用 `content` 会丢掉快照字节、重新打断前缀。
            var content = m.apiContent
            // 被用户中途打断/停止、或出错的回复：明确标注其不完整且已终止，
            // 避免模型把历史里半截的 assistant 内容当成「需要续写」的对象，
            // 从而略过用户最新消息（如强制发送的队列消息2）继续补全消息1。
            // 软暂停→继续的回复不会被打此标记（onPaused 不置 wasStopped/wasInterrupted），故不受影响。
            if m.role == .assistant, m.wasStopped == true || m.wasInterrupted {
                content += String(localized: "sys_interrupted_reply_hint")
            }
            // 2026-08-12 修复:思考内容不回灌上下文(与 ChatMessage 纪律注释一致)。
            // 历史 assistant 消息只取 content;当前轮内模型需要的 reasoning_content
            // 由 AgentLoopEngine 在 loop 内实时回传(DeepSeek 带 tools 请求要求),
            // 跨轮历史不回灌——避免历史思考文本持续占用 token 并影响后续输出。
            history.append(ChatCompletionMessage(role: role, content: content))
        }
        return (messages: history, sourceIDs: historyMessages.map(\.id))
    }

    // MARK: - 附件过滤

    /// 按端点输入模态能力过滤附件路径：不支持的模态直接剔除，返回被剔除的文件名。
    /// 纯文本模型（四个输入模态全关）会剔除全部附件——附件仍随消息气泡展示，
    /// 但不会编码进请求体，避免服务端 4xx 或静默截断。
    /// 返回三元组：(允许的路径列表, 被剔除的文件名列表, 被剔除的完整路径列表)
    static func filterAttachments(
        _ paths: [String],
        endpoint: ModelRouteEndpoint
    ) -> (allowed: [String], droppedNames: [String], droppedPaths: [String]) {
        guard !paths.isEmpty else { return ([], [], []) }
        var allowed: [String] = []
        var droppedNames: [String] = []
        var droppedPaths: [String] = []
        for path in paths {
            // 唯一判定入口：模态去向不再在此处与 UI/发送侧各判一次。
            if AttachmentRules.disposition(for: path, endpoint: endpoint).isNative {
                allowed.append(path)
            } else {
                droppedNames.append((path as NSString).lastPathComponent)
                droppedPaths.append(path)
            }
        }
        return (allowed, droppedNames, droppedPaths)
    }

// MARK: - 引擎装配（Step B：自 ChatView.buildEngine 迁入，服务层无 UI 亦可装配）

    /// 装配一个全新的 `AgentLoopEngine` + `ChatSessionRuntime`，并接好全部回调（服务层版，UI 钩子经 uiHooks）。
    /// 启动（全新回复）与恢复（冷启动重放开检查点）共用。
    func buildEngine(session: ChatSession, assistantMessage: ChatMessage, routingPlan: ModelRoutingPlan, deepLinkCallback: (xSuccess: URL?, xError: URL?)? = nil, uiHooks: UIHooks? = nil) -> (AgentLoopEngine, ChatSessionRuntime, ToolRouter) {
        let toolRouter = AgentRunService.shared.buildToolRouter(sessionID: session.id)
        // [S200] 当轮用户消息的音频已作为 input_audio 原生送达 → 同轮不向模型暴露
        // apple_speech；否则模型会在已经听见音频的情况下再调 list_dir→apple_speech。
        // 放在 buildEngine 统一处理：新发送 / 重试 / 冷恢复三条路径都命中同一规则。
        if let endpoint = routingPlan.endpoints.first,
           let latestUser = session.messages.last(where: { $0.role == .user }),
           AttachmentRules.containsNativeAudio(latestUser.attachments, endpoint: endpoint),
           toolRouter.unregister("apple_speech") {
            AppLogger.shared.info(
                "[NativeAudio] 本轮音频已原生传入，apple_speech 工具不暴露给模型",
                category: "Agent", subsystem: "Tools")
        }
        let engine = AgentLoopEngine(toolRouter: toolRouter)
        engine.configure(routingPlan: routingPlan)
        // P1-3：子代理委派模型池。未配置「子代理模型」槽位时为 nil，子引擎沿用主路由（旧行为）。
        engine.configure(subagentRoutingPlan: AppState.shared.resolveSubagentRoutingPlan())
        // 绑定任务身份（检查点落盘 key + 续写气泡 ID）
        engine.configure(sessionID: session.id, streamingMessageID: assistantMessage.id)

        // 会话级运行时：登记到 AppState，让引擎与流式缓冲区脱离 ChatView 的生命周期。
        // 回调统一写入 runtime（引用类型，跨视图重建存活）+ 实时落盘到 assistantMessage，
        // 因此返回首页再回来时新建的 ChatView 能直接认领它、继续刷新并保留停止能力。
        // 回调对 runtime 用弱引用避免 runtime↔engine↔closure 循环；appState 在终态时移除
        // runtime，此前始终强持有它，保证完成/出错回调仍能正常触发。
        let runtime = ChatSessionRuntime(sessionID: session.id, engine: engine)
        runtime.streamingMessageID = assistantMessage.id
        // 任务总耗时：用户发送消息即开始计时（段起点；暂停/重试会暂停它）。
        runtime.taskStartOrResume()

        let responseMessageID = assistantMessage.id
        let sessionID = session.id

        engine.onToken = { [weak runtime, assistantMessage] token in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                // 成功收到首个输出 词元 = 重试已成功：移除重试指示器。
                if runtime.retryState != nil {
                    runtime.retryState = nil
                    // 重试期间不计时，恢复输出即继续计时。
                    runtime.taskStartOrResume()
                }
                // 画中画启动时机(用户定 2026-08-08):AI 第一步行动(思考/回复)即开启,无需退后台。
                // ensure 幂等:开关未开/无运行任务/已显示时自动跳过。
                TaskPipController.shared.ensurePipIfRunning()
                // PiP 悬浮窗实时进度：显示「生成中: 已生成文本前缀」(节流在 TaskPipController 内)
                let preview = String(runtime.streamingContent.prefix(30))
                TaskPipController.shared.updateProgress(
                    sessionID: sessionID.uuidString,
                    text: preview.isEmpty ? String(localized: "generating_ellipsis") : String(format: String(localized: "generating_format"), preview)
                )
                // [2026-09-15 治本] 本轮第一个流式事件到达 ⇒ 上一轮正文**确定结束** ⇒ 冻结轮边界，
                // 并用它写死上一轮工具块的位置（与思考锚点同源同时机）。返回 true 说明位置被修正，
                // 必须同步回落盘对象——否则中断/落盘留下的仍是临时位置，切正文时把上一轮句尾劈到工具卡之后。
                if runtime.freezeRoundBoundary() {
                    assistantMessage.toolCalls = runtime.streamingToolEvents
                }
                // 节流：词元 先入缓冲，由 ~100ms 定时器批量刷入 streamingContent（约 10fps），
                // 不再每 token 触发整页重绘；也不再每 令牌 写持久化对象（统一在终态落盘，见 onComplete 等）。
                runtime.bufferToken(token)
            }
        }
        engine.onReasoning = { [weak runtime, assistantMessage] piece, iteration in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                // 重试成功后可能先出思考/工具调用（无文本 词元）→ 同样视为已恢复,清除指示器。
                if runtime.retryState != nil {
                    runtime.retryState = nil
                    runtime.taskStartOrResume()
                }
                // 画中画启动时机(用户定 2026-08-08):AI 第一步行动(思考/回复)即开启
                TaskPipController.shared.ensurePipIfRunning()
                // PiP 悬浮窗实时进度：深度思考阶段
                TaskPipController.shared.updateProgress(sessionID: sessionID.uuidString, text: String(localized: "deep_thinking_ellipsis"))
                // 空/纯空白思考不产生垃圾段（多步 agent 循环里模型可能发空 reasoning_content 事件）。
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                // 节流：reasoning 词元 先入缓冲，由 ~100ms 定时器批量刷入 streamingReasoningSegments（约 10fps），
                // 不再每 词元 触发整段重绘 + 全量重解析 Markdown；也不再每 令牌 写持久化对象
                // （统一在终态落盘，见 onComplete/onError/onInterrupted/onPaused），消除展开态卡顿。
                // [2026-09-15 治本] 与 onToken 同一入口语义：本轮思考到达 = 上一轮已结束 ⇒
                // 冻结轮边界并定稿上一轮工具块位置（思考锚点随后在 commitReasoningBuffer 里取同值）。
                if runtime.freezeRoundBoundary() {
                    assistantMessage.toolCalls = runtime.streamingToolEvents
                }
                runtime.bufferReasoningToken(piece, iteration: iteration)
            }
        }
        engine.onContextUsage = { snapshot in
            MainActor.assumeIsolated {
                // 与引擎压缩判定严格同源的上下文占用快照（含窗口、阈值、明细、真值标记）：
                // 圆环走到刻度线变红那一刻 == 引擎判定 shouldCompact、将压缩历史。
                uiHooks?.onContextUsage(snapshot)
            }
        }
        engine.onTokenUsage = { [assistantMessage] report in
            // [2026-11-21] 全局 + 会话级合并成一次写入：此前 record + recordSession 各 save 一次，
            // 每次用量把整个 settings.json 全量重写两遍（审计 D9）。
            TokenUsageTracker.recordCall(report, sessionID: session.id)
            // [S203] 本条回复的 token 快照：按气泡累计全部模型调用（含多轮工具循环与子代理转发）。
            var usage = assistantMessage.replyUsage ?? ReplyTokenUsage()
            usage.add(report)
            assistantMessage.replyUsage = usage
            // 上下文圆环占比由 engine.onContextUsage 单独驱动（与压缩判定同源），
            // 圆环已不再展示缓存数字，此处只做用量统计落盘。
        }
        engine.onRouteChange = { [session, assistantMessage, weak runtime] modelName in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                session.modelName = modelName
                assistantMessage.replyModelName = modelName
            }
        }
        // 直接引用架构：挂载执行上下文（分配位置与顺序），落盘收集也在 runtime。
        engine.onToolExecutionBegin = { [weak runtime, assistantMessage] exec in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                if runtime.retryState != nil {
                    runtime.retryState = nil
                    runtime.taskStartOrResume()
                }
                // [2026-09-15 治本] 这里只写**临时位置**（供流式期间工具卡即时插入），值可能少记
                // 在途的尾 N 个字符。**权威位置由 `freezeRoundBoundary()` 在「下一轮第一个流式
                // 事件」这一刻定稿** —— 那时上一轮请求已结束、尾 token 必已到齐
                //（真机实测：在这当场取值精确少 2、偶见 4，正是该轮最后一个 content delta 的长度）。
                exec.position = Int(runtime.streamingContent.count + runtime.pendingText.count)
                AppLogger.shared.info(
                    "[ToolPosProbe] tool=\(exec.name) 临时pos=\(exec.position) sc=\(runtime.streamingContent.count) pt=\(runtime.pendingText.count)",
                    category: "Timeline", subsystem: "Bridge")
                let order = runtime.nextTimelineOrder
                runtime.nextTimelineOrder += 1
                runtime.registerStreamingToolExecution(exec, order: Double(order))
                // [S220] finish 后立即通知运行时重建行，失败工具不能一直停在蓝色 running。
                exec.onFinish = { [weak runtime] _, _ in
                    Task { @MainActor in runtime?.notifyToolExecutionStateChanged() }
                }
                // [2026-09-09] 轮次安全锚点：工具开始 = 之前所有内容已安全（重试只丢
                // 锚点之后的半截输出）。同时把最新状态同步进 assistantMessage ——
                // 此前 content 只在四个终态回调同步，工具执行中途的 persist 落的是
                // 旧 content → 中断/被杀时 loop 期间内容全部丢失。
                runtime.markRoundSafePoint()
                assistantMessage.content = runtime.streamingContent
                assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                assistantMessage.toolCalls = runtime.streamingToolEvents
            }
        }
        engine.onComplete = { [weak engine, session, assistantMessage, weak runtime] in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else {
                    // 终态兜底(2026-08-12 修复)：guard 失败(runtime 已释放/被替换,如 /clear、
                    // Siri 取消等"丢弃运行时但不写终态"的路径)时,若该会话已无其他存活引擎,
                    // 仍写回终态——否则 status 永久卡 .running,首页图标转圈不停。
                    Self.terminalFallback(session: session, sessionID: sessionID, status: .completed)
                    return
                }
                // 兜底：整轮完成时清除残留的重试指示器（正常完成路径不应再显示）。
                runtime.retryState = nil
                // 所有流事件由 engine 串行同步投递到 MainActor，完成事件不会越过尾 token。
                // 先提交节流缓冲，确保最后 <100ms 的尾包不丢，再统一落盘最终正文。
                runtime.commitStreamBuffer()
                runtime.commitReasoningBuffer()
                // [2026-09-15 治本] 终态兜底定稿：最后一轮之后不会有"下一个流式事件"，在此冻结
                // 边界即可拿到本轮正文的确定终点（commit 已把尾包并入 streamingContent）。
                runtime.freezeRoundBoundary()
                assistantMessage.content = runtime.streamingContent
                // 任务总耗时：最终回复落盘时结算（含暂停/重试排除后的净时长）。
                if !runtime.taskTimingInvalid, assistantMessage.taskElapsedSeconds == nil {
                    assistantMessage.taskElapsedSeconds = runtime.taskSettle()
                }
                // [2026-11-20] 本轮输出速度快照：整轮成功完成时写一次，之后不再变动。
                // 口径 = 本轮所有调用 ΣdecodeTokens ÷ ΣdecodeMs，与设置里的会话统计同源；
                // 只做消息级展示，不改动会话累计数据。
                if let tps = engine?.runOutputSpeedTPS, tps > 0 {
                    assistantMessage.outputSpeedTPS = tps
                }
                // 最终轮答复文本（区别于 content 拼接全文）：首页列表摘要优先用它。
                if let finalText = engine?.finalReplyText, !finalText.isEmpty {
                    assistantMessage.previewText = finalText
                }
                assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                (runtime as ChatSessionRuntime?)?.finishStreaming()   // [P5] 显式终态：提交最后一帧并置 isFinal
                let toolEvents = runtime.streamingToolEvents
                if !toolEvents.isEmpty {
                    assistantMessage.toolCalls = toolEvents
                }
                let finishedAt = Date()
                assistantMessage.replyModelName = session.modelName
                assistantMessage.replyFinishedAt = finishedAt
                ConversationRuntimeStore.shared.set(session, to: .completed, reason: "run.complete")
                session.updatedAt = finishedAt
                // [四开关合并] isResponding/isPaused 由状态漏斗投影，不再单独写。
                // 终态清除消息级暂停标志：曾被暂停、续跑完成的回复不再残留「已暂停」横幅
                // （该标志由 onPaused 落盘，终态不清除会在 runtime 销毁后经持久化值复活横幅）。
                assistantMessage.setPhase(.finished)
                AppLogger.shared.info(String(format: String(localized: "agent_persist_oncomplete"), assistantMessage.content.count, assistantMessage.toolCalls.count, assistantMessage.reasoningSegments.count, String(format: "%.1f", assistantMessage.taskElapsedSeconds ?? -1)), category: "Agent", subsystem: "Persist")
                AppState.shared?.chatRuntimes[sessionID] = nil
                // [S236] 正常完成事件：ChatView 在收到后按语音输出开关自动朗读这条回复。
                NotificationCenter.default.post(
                    name: .chatReplyCompleted,
                    object: session.id,
                    userInfo: ["messageID": assistantMessage.id]
                )
                // P1-4 升级：整轮 Agent 跑完（成功）后才回跳 x-success，并把回复文本交给等待中的快捷指令。
                if let cb = deepLinkCallback { AppState.shared?.fireDeepLinkSuccess(cb.xSuccess, replyText: assistantMessage.content) }
                // [2026-11-21] 先同步落「终态最小集」，成功后才清检查点：否则进程在
                // "清检查点"与"异步全量写"之间被杀 ⇒ 整轮回复既没落库、也无从恢复（审计 D1）。
                let terminalSaved = SessionManager.shared.persistTerminal(session: session,
                                                                          assistantMessageID: assistantMessage.id)
                if terminalSaved { AgentTaskStore.shared.clear(sessionID: session.id) }
                // 全量对账仍异步（标题/摘要等会话级字段）。
                SessionManager.shared.persist(session)
                // [S243] 首条用户消息只有图片/语音等附件时，首条 AI 回复完成后按回复生成标题。
                self.generateAITitleFromFirstReplyIfNeeded(session: session, assistantMessage: assistantMessage)
                // [2026-09-11 审计修复] 排队消息续跑：与 onInterrupted 同口径——否则
                // headless（快捷指令/Siri 后台）跑完或回复在后台完成时，队列永久滞留。
                AppState.shared?.drainPendingQueueIfNeeded(sessionID: sessionID)
                // iOS 27+ LongRunningIntent 官方路径：performBackgroundTask 轮询此信号作为「完成上报」。
                AppState.shared?.markIntentEngineFinished(sessionID: sessionID, result: .success(assistantMessage.content))
            }
        }
        engine.onRetryState = { [weak runtime, assistantMessage] state in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                switch state.phase {
                case .retrying:
                    // 重试不算任务耗时：暂停计时，恢复输出时继续。
                    runtime.taskPause()
                    // [2026-09-09 治本] 只丢弃**当前轮**的半截输出（回滚到最近安全
                    // 点 = 最后一个工具挂载前），**已完成轮次的内容全部保留**。
                    // 此前清空整个 runtime 状态：请求失败重试 5 次全挂（如 HTTP 402
                    // 余额不足）→ 中断前所有 loop 内容从 UI 和落盘里一起消失
                    //（真机实证 onError 落盘 content=23字，只剩错误提示）。
                    runtime.rollbackToRoundSafePoint()
                    assistantMessage.content = runtime.streamingContent
                    assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                    assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                    assistantMessage.toolCalls = runtime.streamingToolEvents
                    // 显示重试指示器（计数/可展开错误信息/手动重试按钮）
                    runtime.retryState = state
                case .exhausted:
                    // 次数耗尽：指示器转为最终失败态（保留错误详情，不再自动重试）。
                    runtime.retryState = state
                }
            }
        }
        engine.onError = { [session, assistantMessage, weak runtime] error in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else {
                    Self.terminalFallback(session: session, sessionID: sessionID, status: .error)
                    return
                }
                runtime.commitStreamBuffer()
                runtime.commitReasoningBuffer()
                // [2026-09-15 治本] **回滚之前**定稿：回滚会截断正文（丢弃本轮半截输出），
                // 那时再取边界就只剩截断后的长度，会把上一轮工具位置写成错误值。
                // 此处定稿 = 错误发生时的正文终点；随后的回滚只会让位置落到末尾（渲染侧 clamp）。
                runtime.freezeRoundBoundary()
                // [2026-09-09] 最终失败同样先回滚到安全点：已完成轮次内容保留，
                // 只丢当前轮半截输出 —— 否则落盘 content 只剩错误提示。
                runtime.rollbackToRoundSafePoint()
                let kind = MessageErrorKind.classify(error)
                if kind == .cancelledByUser {
                    // 取消不是错误：走 stopped 语义，别污染错误态。
                    assistantMessage.wasStopped = true
                    assistantMessage.errorText = nil
                    assistantMessage.errorKind = nil
                } else {
                    assistantMessage.errorKind = kind.rawValue
                    assistantMessage.errorText = kind.message(underlying: error)
                }
                // [R8 · 2026-11-25] 失败**不再拼进正文**：分类后写独立字段，正文保持回滚后的安全内容。
                assistantMessage.content = runtime.streamingContent
                AppLogger.shared.info(String(format: String(localized: "agent_persist_onerror"), assistantMessage.content.count, assistantMessage.toolCalls.count, assistantMessage.reasoningSegments.count), category: "Agent", subsystem: "Persist")
                // 失败也是终态：结算耗时（if nil 防用户停止路径已结算）。
                if !runtime.taskTimingInvalid, assistantMessage.taskElapsedSeconds == nil {
                    assistantMessage.taskElapsedSeconds = runtime.taskSettle()
                }
                assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                (runtime as ChatSessionRuntime?)?.finishStreaming()   // [P5] 显式终态：提交最后一帧并置 isFinal
                // [R8] 失败不再是"中断"：错误由 errorText 表达（否则读回时又被投影成已中断）。
                if assistantMessage.errorText != nil { assistantMessage.wasInterrupted = false } else { assistantMessage.wasInterrupted = true }
                // 终态落盘前把仍在执行的工具标记「已中断」：否则落空结果文本且 wasInterrupted=false，
                // 恢复后显示红色「失败」，与主动停止（黄色「已取消」）语义不一致。
                for exec in runtime.streamingToolExecutions where exec.result == nil {
                    exec.markInterrupted(text: String(localized: "interrupted"), at: Date())
                }
                let toolEvents = runtime.streamingToolEvents
                if !toolEvents.isEmpty {
                    assistantMessage.toolCalls = toolEvents
                }
                let finishedAt = Date()
                assistantMessage.replyModelName = session.modelName
                assistantMessage.replyFinishedAt = finishedAt
                ConversationRuntimeStore.shared.set(session, to: .error, reason: "run.error")
                session.updatedAt = finishedAt
                // [四开关合并] 同上：状态已由漏斗写入并投影。
                // 终态清除消息级暂停标志：否则曾被暂停的回复在完成后横幅复活
                // （MiniClawChatBridge 在 runtime 销毁后回落读持久化的 message.isPaused）。
                assistantMessage.setPhase(.finished)
                AppState.shared?.chatRuntimes[sessionID] = nil
                // P1-4 升级：整轮 Agent 出错后才回跳 x-error。
                if let cb = deepLinkCallback { AppState.shared?.fireDeepLinkError(cb.xError) }
                // [2026-11-21] 与 onComplete 同序：先同步落终态最小集，成功后才清检查点（审计 D1）。
                let terminalSaved = SessionManager.shared.persistTerminal(session: session,
                                                                          assistantMessageID: assistantMessage.id)
                if terminalSaved { AgentTaskStore.shared.clear(sessionID: session.id) }
                SessionManager.shared.persist(session)
                // [2026-09-11 审计修复] 排队消息续跑：与 onInterrupted 同口径（原仅中断路径有）。
                AppState.shared?.drainPendingQueueIfNeeded(sessionID: sessionID)
                AppState.shared?.markIntentEngineFinished(sessionID: sessionID, result: .failure(AppState.DeepLinkAgentError.failed))
            }
        }
        // 软暂停在安全点落地后触发：把运行时标记为「已暂停」并保留（不移除），
        // 输入栏据此从「暂停」切到「继续」，用户点继续时调用 resumeGeneration() 重放检查点。
        engine.onPaused = { [session, assistantMessage, weak runtime] in
            MainActor.assumeIsolated {
                runtime?.taskPause() // 暂停期间不计任务耗时，继续时 resume 恢复计时
                runtime?.commitStreamBuffer()
                runtime?.commitReasoningBuffer()
                // 暂停即落盘一次当前已产出内容，保证被杀后台/崩溃后可从 message.content / reasoning 恢复。
                if let rt = runtime {
                    // [2026-09-15 治本] 暂停点即本轮的确定终点（此后正文在 resume 后另起）
                    // ⇒ 在此冻结边界、定稿已挂载工具位置（与思考锚点同源同时机）。
                    rt.freezeRoundBoundary()
                    assistantMessage.content = rt.streamingContent
                    assistantMessage.reasoningSegments = rt.streamingReasoningSegments
                    assistantMessage.reasoning = rt.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                    // [2026-11-21] 参数流到一半被打断的工具：LLMClient 不会补发 onToolCall 定稿，
                    // 与 onError/onInterrupted 同口径标记「已中断」——否则落盘成红色失败、结果为空、
                    // 参数半截的工具卡（审计 L8）。
                    for exec in rt.streamingToolExecutions where exec.result == nil {
                        exec.markInterrupted(text: String(localized: "interrupted"), at: Date())
                    }
                    // 2026-08-12 治本:暂停必须与终态一样补全消息——工具调用一并落盘,
                    // 否则重启后"暂停前的工具使用"全部丢失。
                    assistantMessage.toolCalls = rt.streamingToolEvents
                }
                (runtime as ChatSessionRuntime?)?.finishStreaming()   // [P5] 显式终态：提交最后一帧并置 isFinal
                // 2026-08-12 治本:消息级暂停标志落盘,重启后指示器据此恢复。
                assistantMessage.setPhase(.paused)
                // [四开关合并] 暂停档位由 status(.paused) 投影（下一行紧跟漏斗写入）。
                // [2026-11-21] 暂停本身就是用户主动中止重试：不清会让「重试失败」卡片与「已暂停」
                // 并存到下一轮首个流事件为止（审计 L9）。
                runtime?.retryState = nil
                // 2026-08-12 治本:暂停如实写 status(.paused),首页行(@ObservedObject 订阅)
                // 立即停止转圈,不再依赖 reload 时序;@Published statusRaw 自动驱动刷新。
                let pausedAt = Date()
                assistantMessage.replyModelName = session.modelName
                assistantMessage.replyFinishedAt = pausedAt
                ConversationRuntimeStore.shared.set(session, to: .paused, reason: "run.pause")
                session.updatedAt = pausedAt
                // 暂停落盘必须同步完成——异步写会被"暂停后立刻退出 App"丢掉,
                // 导致重启后只剩用户消息(2026-08-12 治本,同步变体与 AgentTaskStore 一致)。
                // [2026-11-21] 改成「只同步写这条气泡 + 会话状态」：语义不变，但不再在主线程
                // 全量 DELETE/INSERT 整个会话（审计 D8）。
                SessionManager.shared.persistTerminal(session: session, assistantMessageID: assistantMessage.id)
            }
        }
        // 中断（无有效内容）：网络失败 / 工具熔断 / 无效工具连续失败等，明确标记为「已中断」，
        // 不再误标为「已完成」，让用户在气泡底部看到明确的失败状态。
        // 子代理生命周期事件：写入会话级 SubagentStore（头像常驻、对话跨轮次保留）。
        // 轻量头像卡片只在此处启动/出错时变化，流式 词元 只写 SubagentConversation，
        // 因此主聊天页不会因子代理流式输出而重绘（防卡顿）。
        engine.onSubagentEvent = { event in
            MainActor.assumeIsolated {
                let sid = session.id
                switch event {
                case .started(let info):
                    SubagentStore.shared.startSubagent(sessionID: sid, info: info)
                case .taskAdded(let info, let task):
                    SubagentStore.shared.addTask(sessionID: sid, info: info, task: task)
                case .token(let info, let piece):
                    SubagentStore.shared.appendToken(sessionID: sid, info: info, piece: piece)
                case .toolCall(let info, let event):
                    SubagentStore.shared.appendToolCall(sessionID: sid, info: info, event: event)
                case .toolResult(let info, let name, let callID, let resultText, let success, let duration):
                    SubagentStore.shared.appendToolResult(sessionID: sid, info: info, callID: callID, name: name, resultText: resultText, success: success, duration: duration)
                case .reasoning(let info, let text, let index, let order):
                    SubagentStore.shared.appendReasoning(sessionID: sid, info: info, text: text, index: index, timelineOrder: order)
                case .error(let info, let desc):
                    SubagentStore.shared.markError(sessionID: sid, info: info, desc: desc)
                case .cancelled(let info):
                    // 取消/中断终态：卡片与详情置「已取消」（P3）。
                    SubagentStore.shared.markCancelled(sessionID: sid, subagentID: info.id)
                case .finished(let info):
                    // 保留头像与对话不移除：子代理完成后头像持续可见，用户可随时回看。
                    SubagentStore.shared.finishSubagent(sessionID: sid, info: info)
                }
            }
        }
        engine.onInterrupted = { [session, assistantMessage, weak runtime] in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else {
                    Self.terminalFallback(session: session, sessionID: sessionID, status: .error)
                    return
                }
                runtime.commitStreamBuffer()
                runtime.commitReasoningBuffer()
                // [2026-09-15 治本] 终态兜底定稿（同 onComplete）：中断点即本轮正文终点。
                runtime.freezeRoundBoundary()
                assistantMessage.content = runtime.streamingContent
                // 中断也是终态：结算耗时（用户停止路径可能已结算）。
                if !runtime.taskTimingInvalid, assistantMessage.taskElapsedSeconds == nil {
                    assistantMessage.taskElapsedSeconds = runtime.taskSettle()
                }
                AppLogger.shared.info(String(format: String(localized: "agent_persist_oninterrupted"), assistantMessage.content.count, assistantMessage.toolCalls.count, assistantMessage.reasoningSegments.count), category: "Agent", subsystem: "Persist")
                assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                (runtime as ChatSessionRuntime?)?.finishStreaming()   // [P5] 显式终态：提交最后一帧并置 isFinal
                assistantMessage.wasInterrupted = true
                // 终态落盘前把仍在执行的工具标记「已中断」：否则落空结果文本且 wasInterrupted=false，
                // 恢复后显示红色「失败」，与主动停止（黄色「已取消」）语义不一致。
                for exec in runtime.streamingToolExecutions where exec.result == nil {
                    exec.markInterrupted(text: String(localized: "interrupted"), at: Date())
                }
                let toolEvents = runtime.streamingToolEvents
                if !toolEvents.isEmpty {
                    assistantMessage.toolCalls = toolEvents
                }
                // [四开关合并] 直接写 status 会绕过漏斗（审计看不见），改走漏斗。
                let finishedAt = Date()
                assistantMessage.replyModelName = session.modelName
                assistantMessage.replyFinishedAt = finishedAt
                ConversationRuntimeStore.shared.set(session, to: .error, reason: "run.interrupt")
                session.updatedAt = finishedAt
                // 终态清除消息级暂停标志（同 onComplete/onError，防横幅经持久化脏值复活）。
                assistantMessage.setPhase(.finished)
                AppState.shared?.chatRuntimes[sessionID] = nil
                // P1-4 升级：整轮 Agent 被中断（无有效内容 / 工具熔断等）后回跳 x-error。
                if let cb = deepLinkCallback { AppState.shared?.fireDeepLinkError(cb.xError) }
                // [2026-11-21] 同上：先同步落终态最小集，成功后才清检查点（审计 D1）。
                let terminalSaved = SessionManager.shared.persistTerminal(session: session,
                                                                          assistantMessageID: assistantMessage.id)
                if terminalSaved { AgentTaskStore.shared.clear(sessionID: session.id) }
                SessionManager.shared.persist(session)
                AppState.shared?.drainPendingQueueIfNeeded(sessionID: sessionID)
                AppState.shared?.markIntentEngineFinished(sessionID: sessionID, result: .failure(AppState.DeepLinkAgentError.failed))
            }
        }
        // [S60 冷恢复] 检查点写完时同步最新 UI 状态并落盘：只靠终态写盘的话，杀进程后
        // 会话气泡里还是旧正文/旧工具状态，重建出来的 runtime 会丢一截。
        // 先提交节流缓冲 + 定稿轮边界（工具 position 才准），再写 assistantMessage + persist。
        engine.onCheckpointSaved = { [weak runtime, assistantMessage, session] in
            MainActor.assumeIsolated {
                guard let runtime, runtime.streamingMessageID == responseMessageID else { return }
                runtime.commitStreamBuffer()
                runtime.commitReasoningBuffer()
                runtime.freezeRoundBoundary()
                assistantMessage.content = runtime.streamingContent
                assistantMessage.reasoningSegments = runtime.streamingReasoningSegments
                assistantMessage.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
                assistantMessage.toolCalls = runtime.streamingToolEvents
                SessionManager.shared.persist(session)
            }
        }
        return (engine, runtime, toolRouter)
    }

// MARK: - System Prompt（Step C：自 ChatView 迁入，服务层无 UI 亦可构建）

    /// 后台队列异步读取文本文件，避免主线程同步 IO 卡顿。
    /// 对齐原则：重 IO 一律 async 化——`withCheckedContinuation` 把阻塞的
    /// `String(contentsOf:)` 卸载到全局队列，主线程在 `await` 期间完全让出。
    func readText(_ url: URL) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: try? String(contentsOf: url, encoding: .utf8))
            }
        }
    }

    /// 会话级 system stable 快照：首轮构建一次并缓存；同会话后续轮次（恢复/重试）复用 stable，
    /// volatile（时间戳/挂载列表）每轮重生成。
    /// 目的：会话中记忆变化（agent 用 memory_write 写记忆 / 退出会话后的记忆总结）不会改写
    /// 本会话的 system 前缀 → 各家提示词缓存（Anthropic 断点 / DeepSeek 自动前缀）不被破坏。
    /// extraSkillName 非 nil（技能注入）时强制重建（技能内容进入 stable）。
    /// 服务层持有缓存（原 ChatView @State 迁入）：类实例跨调用存活，UI 重建不丢缓存。
    /// stable prompt 按会话缓存（2026-08-07 字典化：原单槽在多引擎并发——
    /// 主会话/子代理/复盘引擎——互相覆盖，缓存命中率下降导致每轮重复构建）。
    /// 上限 20 个会话，超出删最旧（字典无序，用首元素近似淘汰，量小无碍）。
    private var stablePromptCache: [UUID: String] = [:]

    // MARK: - 缓存前缀指纹（2026-08-31 诊断）

    /// 按会话记录上一轮请求的前缀指纹。引擎实例每轮重建，指纹必须存在跨轮存活的
    /// AgentRunService 单例上；主会话与子代理（各自 sessionID）互不干扰。
    /// 本类为 @MainActor，字典读写天然串行（引擎侧经 MainActor.run 调用）。
    private var cachePrefixFingerprints: [String: CachePrefixFingerprint] = [:]

    /// 记录本轮指纹并返回与上一轮的差异描述（"first" = 该会话首轮无参照）。
    func recordCachePrefixFingerprint(sessionKey: String, _ fp: CachePrefixFingerprint) -> String {
        let last = cachePrefixFingerprints[sessionKey]
        cachePrefixFingerprints[sessionKey] = fp
        guard let last else { return "first" }
        return fp.diffDescription(against: last)
    }

    func buildSystemPromptCached(with toolRouter: ToolRouter, extraSkillName: String? = nil, sessionID: UUID) async -> (stable: String, volatile: String) {
        // [2026-09-15 OpenAI 官方合规·指令恒定] stable 已与 extraSkillName 解耦——「本轮强制使用的
        // 技能」正文改由 volatile 段尾部注入（见 buildSystemPrompt 2.6）。因此**任何轮次都可复用
        // 同一份 stable**：`/技能` 轮不再让自身与相邻轮次的 system 从插入点起分叉。
        if let stable = stablePromptCache[sessionID] {
            let (_, volatile) = await buildSystemPrompt(with: toolRouter, extraSkillName: extraSkillName, sessionID: sessionID)
            return (stable, volatile)
        }
        let built = await buildSystemPrompt(with: toolRouter, extraSkillName: extraSkillName, sessionID: sessionID)
        if stablePromptCache.count >= 20, let first = stablePromptCache.keys.first {
            stablePromptCache.removeValue(forKey: first)
        }
        stablePromptCache[sessionID] = built.stable
        return built
    }

}


// MARK: - 冷恢复（S60）

extension AgentRunService {
    /// 进入会话时检查冷恢复：从检查点认领/重建 runtime，回填工具与思考段，续跑或停在 paused。
    ///
    /// 场景：进程被杀/后台回收时，磁盘上有 `.running` 检查点且 `session.status == running`。
    /// 这里**只做重建，不碰业务逻辑**——续跑仍走引擎原生 `resume(task)`，避免第二套上下文拼装。
    @MainActor
    func recoverIfNeeded(session: ChatSession) {
        let sid = session.id
        if AppState.shared?.chatRuntimes[sid] != nil {
            AppLogger.shared.info("[Recover] 已有运行时，跳过重建", category: "Agent", subsystem: "Resume")
            return
        }
        guard var task = AgentTaskStore.shared.load(sessionID: sid) else {
            AppLogger.shared.info("[Recover] 无检查点，无需恢复", category: "Agent", subsystem: "Resume")
            return
        }
        let taskStatus = task.status
        AppLogger.shared.info(
            "[Recover] 发现检查点 status=\(task.status.rawValue) loopIteration=\(task.loopIteration) " +
            "bubbleID=\(task.assistantMessageID?.uuidString.prefix(8) ?? "nil") sessionStatus=\(session.status.rawValue)",
            category: "Agent", subsystem: "Resume")
        switch taskStatus {
        case .running, .interrupted, .paused:
            break
        default:
            AppLogger.shared.info("[Recover] 检查点是终态 \(taskStatus.rawValue)，丢弃", category: "Agent", subsystem: "Resume")
            AgentTaskStore.shared.clear(sessionID: sid)
            return
        }
        // 会话已是终态：检查点必过期，丢弃（同旧实现）。
        if session.status == .completed || session.status == .error {
            AppLogger.shared.info("[Recover] 会话已是终态，丢弃过期检查点", category: "Agent", subsystem: "Resume")
            AgentTaskStore.shared.clear(sessionID: sid)
            return
        }
        // 续写气泡必须还在本会话里（防后台/子代理误写的检查点冒泡成主对话）。
        guard let mid = task.assistantMessageID,
              let bubble = session.messages.first(where: { $0.id == mid }) else {
            AppLogger.shared.warn("[Recover] 检查点续写气泡不在本会话，丢弃", category: "Agent", subsystem: "Resume")
            AgentTaskStore.shared.clear(sessionID: sid)
            return
        }
        guard let routingPlan = AppState.shared?.resolveModelRoutingPlan(for: .main),
              routingPlan.endpoints.first != nil else {
            AppLogger.shared.warn("[Recover] 无可用模型路由，保留检查点等待下次进入", category: "Agent", subsystem: "Resume")
            return
        }

        let resumedStatus: SessionStatus = (taskStatus == .paused) ? .paused : .running
        ConversationRuntimeStore.shared.set(session, to: resumedStatus, reason: "restore.resume")

        let (engine, runtime, toolRouter) = buildEngine(
            session: session,
            assistantMessage: bubble,
            routingPlan: routingPlan,
            deepLinkCallback: nil,
            uiHooks: nil
        )
        runtime.taskTimingInvalid = true
        runtime.streamingContent = bubble.content
        runtime.streamingReasoningSegments = bubble.reasoningSegments
        for event in bubble.toolCalls {
            runtime.registerStreamingToolExecution(ToolExecution(restoring: event), order: Double(event.timelineOrder))
        }
        runtime.markRestoredToolsSettled()
        runtime.nextTimelineOrder = (bubble.toolCalls.map(\.timelineOrder) + bubble.reasoningSegments.map(\.timelineOrder)).max().map { $0 + 1 } ?? 1
        bubble.setPhase(taskStatus == .paused ? .paused : .streaming)
        runtime.projectPhase(from: session.status)
        AppState.shared?.chatRuntimes[sid] = runtime

        AppLogger.shared.info(
            "[Recover] 重建 runtime: bubble.content=\(bubble.content.count)字 toolCalls=\(bubble.toolCalls.count) " +
            "reasoningSegments=\(bubble.reasoningSegments.count) status=\(taskStatus.rawValue) byUser=\(taskStatus != .paused)",
            category: "Agent", subsystem: "Resume")

        // 与旧实现一致：自动续跑的检查点不带 pendingUserInputs（排队恢复由 AppState 的队列负责）；
        // paused 保留，等用户点继续时由 resume() 重新 enqueue。
        if taskStatus != .paused { task.pendingUserInputs = [] }

        let preparationTask = Task { @MainActor in
            await registerRemoteMCPTools(in: toolRouter, sessionID: sid)
            guard !Task.isCancelled,
                  AppState.shared?.chatRuntimes[sid] === runtime else { return }
            let (stable, volatile) = await buildSystemPromptCached(with: toolRouter, sessionID: sid)
            engine.setSystemPrompt(stable: stable, volatile: volatile)
            engine.configure(sampling: samplingConfig())
            runtime.mcpPreparationTask = nil
            guard taskStatus != .paused else { return }   // 暂停态等继续手势
            await engine.resume(task)
        }
        runtime.mcpPreparationTask = preparationTask
    }
}

// MARK: - 运行控制：停止 / 软暂停 / 恢复（S61 第一档7）

extension AgentRunService {
    /// 硬停止：立即中止当前回复并落盘「已停止」终态（清检查点，不能冷恢复）。
    /// - Parameter drainQueue: 停完是否继续 drain 排队消息。排队项「立即发送」会用
    ///   false 先自己接管，避免这里抢先把用户刚点的下一条 drain 掉。
    @discardableResult
    @MainActor
    func stopGeneration(session: ChatSession, drainQueue: Bool = true) -> Bool {
        guard let runtime = AppState.shared?.chatRuntimes[session.id] else { return false }
        runtime.mcpPreparationTask?.cancel()
        runtime.mcpPreparationTask = nil
        runtime.engine.cancel()

        // 先提交流式节流缓冲并定稿轮边界，尾部残字与工具 position 才不丢。
        runtime.commitStreamBuffer()
        runtime.commitReasoningBuffer()
        runtime.freezeRoundBoundary()

        let stoppedAt = Date()
        for exec in runtime.streamingToolExecutions where exec.result == nil {
            exec.markInterrupted(text: String(localized: "user_stopped"), at: stoppedAt)
        }
        if let sid = runtime.streamingMessageID,
           let msg = session.messages.first(where: { $0.id == sid }) {
            msg.content = runtime.streamingContent
            msg.wasStopped = true
            msg.setPhase(.finished)
            msg.replyModelName = session.modelName
            msg.replyFinishedAt = stoppedAt
            msg.reasoningSegments = runtime.streamingReasoningSegments
            if !runtime.streamingReasoningSegments.isEmpty {
                msg.reasoning = runtime.streamingReasoningSegments.map { $0.text }.joined(separator: "\n\n")
            }
            if !runtime.taskTimingInvalid, msg.taskElapsedSeconds == nil {
                msg.taskElapsedSeconds = runtime.taskSettle()
            }
            if !runtime.streamingToolExecutions.isEmpty {
                msg.toolCalls = runtime.streamingToolEvents
            }
        }
        ConversationRuntimeStore.shared.set(session, to: .completed, reason: "chat.stop")
        session.updatedAt = stoppedAt
        // 停止是终态，必须同步落盘：否则被杀后留下 isStreaming 空气泡 / 已取消检查点可能复活。
        if let bubbleID = runtime.streamingMessageID {
            SessionManager.shared.persistTerminal(session: session, assistantMessageID: bubbleID)
        } else {
            SessionManager.shared.persistSynchronously(session)
        }
        AppState.shared?.chatRuntimes[session.id] = nil
        // 置空，阻止迟到回调把旧 runtime 的终态写到已被新一轮替换的会话上。
        runtime.streamingMessageID = nil
        AppLogger.shared.info(
            "[Stop] 硬停止 sid=\(session.id.uuidString.prefix(8)) content=\(runtime.streamingContent.count)字",
            category: "Agent", subsystem: "Control")
        if drainQueue { AppState.shared?.drainPendingQueueIfNeeded(sessionID: session.id) }
        return true
    }

    /// 软暂停：只向引擎发暂停请求；到最近安全点由 onPaused 回调落地 `.paused` 检查点。
    @MainActor
    func pauseGeneration(session: ChatSession) {
        guard let runtime = AppState.shared?.chatRuntimes[session.id], runtime.isResponding else { return }
        runtime.engine.pause()
        AppLogger.shared.info("[Pause] 请求软暂停 sid=\(session.id.uuidString.prefix(8))", category: "Agent", subsystem: "Control")
    }

    /// 从 paused 检查点恢复同一轮（同一气泡）——对应引擎原生 `resume(task)`。
    @MainActor
    func resumeGeneration(session: ChatSession) {
        guard let runtime = AppState.shared?.chatRuntimes[session.id], runtime.isPaused else { return }
        guard var task = AgentTaskStore.shared.load(sessionID: session.id) else {
            AppLogger.shared.warn("[Resume] 暂停态缺检查点，降级硬停止", category: "Agent", subsystem: "Control")
            _ = stopGeneration(session: session)
            return
        }
        // 排队消息的磁盘真源是 PendingMessageStore；检查点里的 pending 列表只是旧管道，
        // 这里清空防 resume() 在引擎内又处理一遍造成重复。
        task.pendingUserInputs = []
        task.updatedAt = Date()
        AgentTaskStore.shared.save(task)
        if AppState.shared?.pendingUserMessages[session.id] == nil
            || AppState.shared?.pendingUserMessages[session.id]?.isEmpty == true {
            if let stored = PendingMessageStore.shared.load(for: session.id) {
                AppState.shared?.pendingUserMessages[session.id] = stored
            }
        }
        let sid = session.id
        AppLogger.shared.info("[Resume] 用户点继续 sid=\(sid.uuidString.prefix(8))", category: "Agent", subsystem: "Control")
        Task { @MainActor in
            if let preparationTask = runtime.mcpPreparationTask {
                await preparationTask.value
                runtime.mcpPreparationTask = nil
            }
            guard AppState.shared?.chatRuntimes[sid] === runtime, runtime.isPaused else { return }
            ConversationRuntimeStore.shared.set(session, to: .running, reason: "chat.resume")
            session.updatedAt = Date()
            runtime.taskStartOrResume()
            if let mid = runtime.streamingMessageID,
               let idx = session.messages.firstIndex(where: { $0.id == mid }) {
                session.messages[idx].setPhase(.streaming)
                runtime.streamingContent = session.messages[idx].content
            }
            await runtime.engine.resume(task)
        }
    }
}

// MARK: - [S121] 进会话上下文估算 + MCP 预热

extension AgentRunService {
    /// 进入会话后调用：
    /// 1. **MCP 预热**：先走 `registerRemoteMCPTools` 把远端 MCP 工具表发现/缓存热起来
    ///    （与发送路径同一入口、同一缓存；无服务器时零开销）。
    /// 2. **空闲态上下文估算**：没有引擎快照时，用「同一份 system prompt + 历史 + 工具 schema」
    ///    计算 `ContextUsageSnapshot` 写进 `ContextUsageStore`，让选项菜单里的「上下文占用」
    ///    在尚未发消息/重进会话时也有数据（与引擎压缩判定遵循同一 ContextPolicy 阈值）。
    /// - 只在无活跃 runtime 时写快照；引擎一旦启动，`onContextUsage` 会接管（真值优先）。
    /// - `force`: 已在快照存在时仍重算（切模型等窗口/提示变化后）。
    func prepareContextOnSessionOpen(_ session: ChatSession, force: Bool = false) async {
        let baseline = ContextUsageStore.shared.snapshot(for: session.id)
        // 工具路由 + MCP 发现必须先于 prompt/占用估算：否则估算漏 tools schema（系统性低估）。
        let router = buildToolRouter(sessionID: session.id)
        await registerRemoteMCPTools(in: router, sessionID: session.id)
        guard !Task.isCancelled else { return }
        guard force || baseline == nil else { return }
        // 转场/首帧已基本稳定，再做可能较重的 prompt 构建 + token 扫描（老版本同样延迟 1.2s）。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard !Task.isCancelled else { return }
        guard AppState.shared?.chatRuntimes[session.id] == nil else { return }
        guard let endpoint = AppState.shared?.resolveModelRoutingPlan(for: .main)?.endpoints.first else { return }
        // 等待期间若有真实引擎跑完并写入快照，不要用旧估算覆盖它。
        let after = ContextUsageStore.shared.snapshot(for: session.id)
        if after != baseline { return }
        let (stable, volatile) = await buildSystemPrompt(with: router, sessionID: session.id)
        guard !Task.isCancelled,
              AppState.shared?.chatRuntimes[session.id] == nil,
              ContextUsageStore.shared.snapshot(for: session.id) == baseline else { return }
        var messages: [ChatCompletionMessage] = []
        var systemMessage = ChatCompletionMessage(role: "system", content: stable)
        systemMessage.volatileSuffix = volatile
        messages.append(systemMessage)
        messages.append(contentsOf: buildHistory(session: session,
                                                 userMessageID: UUID(),
                                                 responseMessageID: UUID()).messages)
        let schemas = router.allSchemas()
        let breakdown = await Task.detached(priority: .userInitiated) {
            // 进入空闲会话只是按历史估「下轮上下文」：没有本轮新输入，
            // 不能把历史里最后一条旧 user 消息标成「本轮输入」（S138）。
            ContextUsageEstimator.breakdown(messages: messages,
                                            tools: schemas.isEmpty ? nil : schemas,
                                            hasCurrentUserTurn: false)
        }.value
        guard !Task.isCancelled,
              AppState.shared?.chatRuntimes[session.id] == nil,
              ContextUsageStore.shared.snapshot(for: session.id) == baseline else { return }
        let policy = ContextPolicy(window: endpoint.contextLimitTokens,
                                   reservedOutputTokens: endpoint.maxOutputTokens ?? 0)
        let snapshot = ContextUsageSnapshot(
            tokens: breakdown.total,
            window: endpoint.contextLimitTokens,
            compactThreshold: policy.compactThreshold,
            measured: false,
            breakdown: breakdown,
            updatedAt: Date())
        ContextUsageStore.shared.update(snapshot, for: session.id)
        AppLogger.shared.info("[ContextUsage] enter estimate sid=\(session.id.uuidString.prefix(8)) tokens=\(breakdown.total) window=\(endpoint.contextLimitTokens) system=\(breakdown.system) tools=\(breakdown.tools) history=\(breakdown.history)", category: "Context")
    }
}
