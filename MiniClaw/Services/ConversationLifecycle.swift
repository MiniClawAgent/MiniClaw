//
//  ConversationLifecycle.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] 会话生命周期的**唯一入口**：删除与清空。
//
//  为什么要有它：
//  删除/清空原先各自散在 `SessionManager.deleteSession` 与 `ChatView.handleSlashCommand`
//  里做一长串顺序调用（引擎、运行时、排队、检查点、子代理、浏览器、上下文用量、token 记账、
//  工具确认、提问 broker、后台活动、文件目录……）。这套写法的两个固有缺陷：
//    1. **加子系统就忘清理**：新功能只在自己代码里记得清理，删会话时没人提醒你；
//    2. **没有事务边界**：中途失败/早退会留下半套状态（幽灵行、泄漏的 runtime）。
//
//  这里把它改成**注册式清单**：每个要清理的子系统在初始化时登记一步（带 id），
//  删除时统一按清单执行并产出报告。新增子系统时只要登记一步，就自动进入删除路径；
//  报告落 `logs/lifecycle-report.json`，宿主机可直接查看"这次到底跑了哪几步"。
//
//  边界：本文件只管**编排**，不实现具体清理；所有副作用仍是各子系统自己的方法。
//

import Foundation

/// 会话生命周期操作。
@MainActor
final class ConversationLifecycle {
    static let shared = ConversationLifecycle()

    /// 一步清理。`id` 用于报告与排障（"哪一步没跑"比"整体失败"有用得多）。
    struct Step {
        let id: String
        let run: @MainActor (UUID) -> Void
    }

    private var steps: [Step] = []
    private var registered = false

    private init() {}

    /// 登记清理步骤。幂等：只在首次调用时装配。
    ///
    /// 顺序即执行顺序，约定为「先断流 → 再删数据 → 最后清外部资源」：
    /// 引擎还在跑时删数据会产生"写回一个已删除会话"的竞态。
    func registerDefaults() {
        guard !registered else { return }
        registered = true

        // 1. 断流与运行时
        add("runtime.cancel") { id in
            if let runtime = AppState.shared.chatRuntimes[id] {
                runtime.engine.cancel()
            }
            AppState.shared.chatRuntimes[id] = nil
        }
        add("pending.queue") { id in
            AppState.shared.pendingUserMessages[id] = nil
            AppState.shared.pendingManualCompact.remove(id)
            PendingMessageStore.shared.save([], for: id)
            PendingMessageStore.shared.clearDraft(for: id)
        }
        add("agentTask.checkpoint") { id in
            AgentTaskStore.shared.clear(sessionID: id)
        }

        // 2. 子代理与浏览器（同一棵树上的资源）
        add("subagent.store") { id in
            SubagentStore.shared.clearSession(id)
        }
        add("subagent.registry") { id in
            SubagentRuntimeRegistry.shared.clear(sessionID: id)
        }
        add("subagent.mirror") { id in
            SQLiteStore.shared.deleteSubagentMirror(parentID: id)
        }
        add("browser.engine") { id in
            let avatars = SubagentStore.shared.avatars(for: id).map(\.id)
            Task { @MainActor in
                BrowserEngineAdapter.shared.destroySession(id)
                for sub in avatars { BrowserEngineAdapter.shared.destroySession(sub) }
            }
        }

        // 3. 记账与桥
        add("context.usage") { id in ContextUsageStore.shared.clear(sessionID: id) }
        add("token.ledger") { id in TokenUsageTracker.clearSession(sessionID: id) }
        add("tool.confirmation") { id in ToolConfirmationBridge.shared.revokeSession(sessionID: id) }
        add("askuser.broker") { id in
            Task { @MainActor in AskUserBroker.shared.cancel(sessionID: id) }
        }
        add("bg.activity") { id in
            BackgroundTaskController.shared.endSessionActivity(sessionID: id.uuidString)
        }

        // 4. 文件目录（会话隔离目录）
        add("files.router") { id in
            SessionFileRouter.shared.unregister(sessionID: id)
        }
    }

    private func add(_ id: String, _ run: @escaping @MainActor (UUID) -> Void) {
        steps.append(Step(id: id, run: run))
    }

    /// 某一步是否已登记（自检 / 测试用）。
    var stepIDs: [String] { steps.map(\.id) }

    // MARK: - 操作

    /// 删除会话：**先清外部资源，再删数据**。
    ///
    /// 数据删除放在最后一步的原因：任一清理步骤读到会话行都还能读到完整数据；
    /// 反过来先删数据、后清资源时，清理代码若需要读会话就会拿到空。
    func delete(conversationID id: UUID) {
        registerDefaults()
        var ran: [String] = []
        let started = CFAbsoluteTimeGetCurrent()
        for step in steps {
            step.run(id)
            ran.append(step.id)
        }
        report(action: "delete", id: id, ran: ran, startedAt: started)
    }

    /// 清空会话内容（`/clear`）：**保留会话本身**，只清消息与跟消息绑定的运行时状态。
    ///
    /// 与删除的差别：不碰子代理镜像以外的持久结构、不注销目录、不结束记账。
    /// 但同样要走"先断流再清数据"，否则在途引擎会把消息写回来（历史 bug）。
    func clear(conversationID id: UUID) {
        registerDefaults()
        let started = CFAbsoluteTimeGetCurrent()
        var ran: [String] = []
        for step in steps where ["runtime.cancel", "pending.queue", "agentTask.checkpoint",
                                 "subagent.store", "subagent.registry", "subagent.mirror"].contains(step.id) {
            step.run(id)
            ran.append(step.id)
        }
        report(action: "clear", id: id, ran: ran, startedAt: started)
    }

    // MARK: - 报告

    /// 把本次执行了哪些步骤写成 `logs/lifecycle-report.json`（覆盖写，最近一次为准）。
    ///
    /// 为什么落盘而不是只打日志：真机日志通道卡死过一次（12 分钟零输出），
    /// 生命周期这种"少一步就是幽灵数据"的路径必须有不依赖日志的证据。
    private func report(action: String, id: UUID, ran: [String], startedAt: CFAbsoluteTime) {
        let payload: [String: Any] = [
            "action": action,
            "conversationID": id.uuidString,
            "registeredSteps": steps.count,
            "ranSteps": ran,
            "elapsedMS": (CFAbsoluteTimeGetCurrent() - startedAt) * 1000,
            "at": ISO8601DateFormatter().string(from: Date()),
        ]
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: payload,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: dir.appendingPathComponent("lifecycle-report.json"), options: .atomic)
        AppLogger.shared.info("[P6][lifecycle] \(action) id=\(id.uuidString.prefix(8)) "
                              + "steps=\(ran.count)/\(steps.count) ran=\(ran.joined(separator: ","))",
                              category: "Session")
    }
}