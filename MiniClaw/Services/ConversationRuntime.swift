//
//  ConversationRuntime.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] 运行状态的**单一漏斗**。
//
//  现状（收口前）：`session.status` 有 5 处手写点（ChatView 的发送/停止/恢复/续跑、AppIntents、夹具），
//  `runtime.isResponding` / `isPaused` / `streamingMessageID` 又是另一套布尔；两套状态互不校验，
//  于是出现过「status=.running 但 runtime 已释放」「暂停后 status 卡 running」这类僵尸态，
//  并且靠 6 处"冷启动归一"补救。
//
//  本文件的定位（这一步只做**影子校验**，不改行为）：
//  - 所有状态写入都经过 `set(_:to:reason:)`；
//  - 每次写入按 `RunState.canTransition` 校验，非法迁移**记日志 + 计数**，但**仍然放行**（fail-open）；
//  - 计数落 `logs/state-audit.json`，宿主机可直接读（不依赖日志通道）。
//
//  为什么先 fail-open 而不是直接拦：拦错了会把 UI 卡在"转圈"或"暂停"，代价远大于收益。
//  先收集一周真机数据，看清"到底有哪些非法迁移、从哪来"，再决定是修调用点还是收紧状态机。
//

import Foundation

@MainActor
final class ConversationRuntimeStore {
    static let shared = ConversationRuntimeStore()

    /// 旧 `SessionStatus` → 新 `RunState`。
    ///
    /// `retrying` 在新模型里**刻意不存在**（它不是"在跑"也不是"已结束"，落盘后无法恢复语义）。
    /// 映射为 `.running` 并单独计数，用来判断还有多少调用点在写这个死状态。
    nonisolated static func runState(from status: SessionStatus) -> RunState {
        switch status {
        case .idle: return .idle
        case .running: return .running
        case .paused: return .paused
        case .completed: return .completed
        case .error: return .error
        case .retrying: return .running
        }
    }

    /// 逆映射：新模型没有 `retrying`，也**永不产生**它。
    nonisolated static func sessionStatus(from state: RunState) -> SessionStatus {
        switch state {
        case .idle: return .idle
        case .running: return .running
        case .paused: return .paused
        case .completed: return .completed
        case .error: return .error
        case .cancelled: return .completed   // 取消对用户就是"结束了"
        }
    }

    // MARK: - 审计

    private var transitionCounts: [String: Int] = [:]
    private var rejectedCounts: [String: Int] = [:]
    private var legacyRetryingWrites = 0
    private var totalWrites = 0
    /// 四布尔与 status 的不一致计数（规则 → 次数）
    private var coherence: [String: Int] = [:]
    /// 前几条不一致现场（最多 5 条）
    private var coherenceSamples: [String] = []

    /// 唯一写入口。
    ///
    /// - Parameters:
    ///   - reason: 调用点标识（如 `chat.send` / `chat.stop` / `restore.resume`），
    ///     非法迁移的日志里带上它才能定位到具体代码。
    func set(_ session: ChatSession, to newStatus: SessionStatus, reason: String) {
        let from = Self.runState(from: session.status)
        let to = Self.runState(from: newStatus)
        totalWrites += 1

        if newStatus == .retrying {
            legacyRetryingWrites += 1
        }

        let key = "\(from.rawValue)→\(to.rawValue)"
        transitionCounts[key, default: 0] += 1

        if !RunState.canTransition(from: from, to: to) {
            // 影子校验：**不拦**，只记账。等真机数据说明白了再决定要不要强制执行。
            rejectedCounts[key, default: 0] += 1
            AppLogger.shared.warn("[P6][state] 非法迁移 from=\(from.rawValue) to=\(to.rawValue) "
                                  + "reason=\(reason) sid=\(session.id.uuidString.prefix(8))（影子校验：已放行）",
                                  category: "Session")
        }

        session.status = newStatus
        // [单开关 2026-11-24] 真源变化立刻投影到 runtime（唯一写入口 ⇒ 两个派生布尔不可能再矛盾）。
        // 注意 `AppState.shared` 是 `AppState!`：启动早期（SessionManager.load 的僵尸归一）
        // 漏斗就可能被调用，此时 AppState 还没装配 ⇒ **必须**用可选链，不能强解包。
        AppState.shared?.chatRuntimes[session.id]?.projectPhase(from: newStatus)
        // 采样必须**延后一拍**：status 与四布尔是逐个字段更新的（例如 run.start 先写 status
        // 再挂 runtime、run.complete 先写 status 再清 isResponding），同一瞬间判定必然"不一致"。
        // 2026-11-23 实踩：立刻采样得到 running.withoutRuntime / responding.butNotRunning 两条
        // 假阳性——它们描述的是**迁移中的中间态**，不是稳定态。
        // 延后到下一轮 runloop，等这次更新的事务性收尾后再判，剩下的才是真不一致。
        DispatchQueue.main.async { [weak self, weak session] in
            guard let self, let session else { return }
            self.auditCoherence(session, reason: reason)
            self.flushAudit()
        }
        flushAudit()
    }

    /// 四布尔与 status 的一致性检查（**只记账**，不改任何状态）。
    ///
    /// 「四布尔」= `runtime.isResponding` / `runtime.isPaused` / 消息级 `isStreaming` /
    /// 消息级 `isPaused`。它们是历史演化出的四套表达同一件事的开关，且与 `status` 互不校验——
    /// 僵尸态（status 转圈但 runtime 已释放、暂停后 status 卡 running、流式残留）都从这儿来。
    ///
    /// 这一步只回答一个问题：**真机上它们到底对不对得上**。不收口、不修调用点。
    func auditCoherence(_ session: ChatSession, reason: String) {
        let runtime = AppState.shared.chatRuntimes[session.id]
        let streamingMessages = session.messages.filter(\.isStreaming).count
        let pausedMessages = session.messages.filter(\.isPaused).count

        func note(_ rule: String, _ detail: @autoclosure () -> String) {
            coherence[rule, default: 0] += 1
            if coherenceSamples.count < 5 {
                coherenceSamples.append("\(rule) reason=\(reason) sid=\(session.id.uuidString.prefix(8)) \(detail())")
            }
        }

        // [四开关合并 2026-11-24] 结构不变式：runtime 的 phase 必须是 session.status 的投影。
        // 若这条不成立，说明有人绕过了漏斗直接改状态（或投影没跟上）——这是"四个开关打架"的根。
        if let runtime, runtime.phase != ChatSessionRuntime.phase(for: session.status) {
            note("phase.notProjected", "phase=\(runtime.phase.rawValue) status=\(session.status.rawValue)")
        }

        switch session.status {
        case .running:
            if runtime == nil {
                note("running.withoutRuntime", "no runtime")
            } else if runtime?.isResponding != true {
                note("running.notResponding", "isResponding=\(runtime?.isResponding == true)")
            }
            if runtime?.isPaused == true {
                note("running.butPaused", "isPaused=true")
            }
        case .paused:
            if runtime == nil {
                note("paused.withoutRuntime", "no runtime")
            } else if runtime?.isResponding == true {
                note("paused.butResponding", "isResponding=true")
            }
        default:
            if runtime?.isResponding == true {
                note("responding.butNotRunning", "status=\(session.status.rawValue)")
            }
            if streamingMessages > 0 {
                note("streaming.afterStop", "msgs=\(streamingMessages)")
            }
        }
        if pausedMessages > 0 && session.status != .paused {
            note("msgPaused.butNotPaused", "msgs=\(pausedMessages) status=\(session.status.rawValue)")
        }
    }

    /// 把审计结果写成 `logs/state-audit.json`（覆盖写；状态变更频率低，写文件成本可忽略）。
    private func flushAudit() {
        let payload: [String: Any] = [
            "totalWrites": totalWrites,
            "legacyRetryingWrites": legacyRetryingWrites,
            "transitions": transitionCounts,
            "rejected": rejectedCounts,
            "coherence": coherence,
            "coherenceSamples": coherenceSamples,
            "at": ISO8601DateFormatter().string(from: Date()),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("state-audit.json"), options: .atomic)
    }
}