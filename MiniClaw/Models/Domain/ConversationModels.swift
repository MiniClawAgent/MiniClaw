//
//  ConversationModels.swift
//  MiniClaw
//
//  [2026-11-21 会话系统重做 · 阶段 1] Domain 层：会话/消息/块的**唯一持久化真源**。
//
//  设计约束（见 MiniClaw-internal-docs/SESSION-SYSTEM-REWRITE-BASELINE-2026-11-21.md §8）：
//  1. 全部是值类型（struct）+ Sendable，可安全跨队列；
//  2. 排序只有一个坐标：`DomainMessage.seq`（会话内单调递增）+ `DomainBlock.seq`；
//     不再有 `position`（字符偏移）/ `timelineOrder` 双坐标；
//  3. UI 状态（展开态、流式态、渲染缓存）不进 Domain；只保留"运行结果"的显式枚举；
//  4. 消息内容以 `[DomainBlock]` 表达（text/thinking/tool/file/question/info），
//     每个块的 payload 是 JSON 字符串，由投影层与渲染层各自解码。
//
//  阶段 1 只做类型与存储镜像（Dual-Write），旧链路继续读旧表，不影响现有行为。
//

import Foundation

// MARK: - 枚举

/// 会话种类：主会话 / 子代理 / 后台（复盘、记忆整理等）。
enum ConversationKind: String, Codable, Sendable, CaseIterable {
    case main
    case subagent
    case background
}

/// 会话运行状态（唯一状态机，替代 `SessionStatus` + `SubagentStatus` 两套）。
enum ConversationRunState: String, Codable, Sendable, CaseIterable {
    case idle
    case running
    case paused
    case completed
    case error
    case retrying
}

/// 单条消息的终态（历史兼容：stopped/interrupted 同时是 UI 展示依据）。
enum MessageOutcome: String, Codable, Sendable, CaseIterable {
    case completed
    case stopped
    case interrupted
    case error
}

/// 块类型（与现有 `AssistantBlockKind` 对齐，但去掉 UI 语义）。
enum DomainBlockKind: String, Codable, Sendable, CaseIterable {
    case text
    case thinking
    case tool
    case file
    case question
    case info
}

// MARK: - 块

/// 消息块：渲染与测量的最小单位。
struct DomainBlock: Codable, Sendable, Equatable, Identifiable {
    /// 稳定身份（正文块由 messageID + 起始 offset 派生，保证同一内容跨启动一致）。
    var id: UUID
    /// 消息内顺序（0 起，单调；流式期只追加，不重排）。
    var seq: Int
    var kind: DomainBlockKind
    /// JSON 负载：text 存 `{"text": "..."}`；tool 存 tool call 事件；question 存请求体；等。
    var payload: String
    /// 展示排序键（同一 seq 内可插入；流式期分配单调递增值，落盘后不再变）。
    var order: Double

    init(id: UUID = UUID(), seq: Int, kind: DomainBlockKind, payload: String, order: Double) {
        self.id = id
        self.seq = seq
        self.kind = kind
        self.payload = payload
        self.order = order
    }
}

// MARK: - 消息

/// 一条消息（user / assistant / system / tool）。
struct DomainMessage: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var sessionID: UUID
    /// 角色原串（user/assistant/system/tool），与旧表 `role_raw` 对齐。
    var role: String
    var createdAt: Date
    /// 会话内单调序号：唯一排序坐标。
    var seq: Int64
    var blocks: [DomainBlock]
    /// 缓存前缀逐字回放的易变段（保留旧 `apiContextSuffix` 的字节纪律）。
    var apiReplaySuffix: String?
    /// 终态；nil = 进行中。
    var outcome: MessageOutcome?
    /// 展示指标（耗时/速度/用量）JSON；属于派生数据，不参与渲染决策。
    var metricsJSON: String?

    init(id: UUID,
         sessionID: UUID,
         role: String,
         createdAt: Date,
         seq: Int64,
         blocks: [DomainBlock] = [],
         apiReplaySuffix: String? = nil,
         outcome: MessageOutcome? = nil,
         metricsJSON: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.role = role
        self.createdAt = createdAt
        self.seq = seq
        self.blocks = blocks
        self.apiReplaySuffix = apiReplaySuffix
        self.outcome = outcome
        self.metricsJSON = metricsJSON
    }

    /// 按 `seq` 排序后的块（消费方不信任存储顺序）。
    var orderedBlocks: [DomainBlock] {
        blocks.sorted { $0.seq == $1.seq ? $0.order < $1.order : $0.seq < $1.seq }
    }
}

// MARK: - 会话

/// 一个会话（主会话 / 子代理 / 后台任务共用）。
struct DomainSession: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var kind: ConversationKind
    /// 子代理归属的主会话；主会话为 nil。
    var parentID: UUID?
    var title: String
    var titleIsPlaceholder: Bool
    var modelName: String
    var agentName: String
    var source: String
    var runState: ConversationRunState
    var isPinned: Bool
    var createdAt: Date
    var updatedAt: Date
    /// 会话级偏好/派生字段（图标、思考档位、压缩锚点、摘要等）统一 JSON，避免 sessions 表继续膨胀。
    var metadataJSON: String?

    init(id: UUID,
         kind: ConversationKind = .main,
         parentID: UUID? = nil,
         title: String,
         titleIsPlaceholder: Bool = false,
         modelName: String,
         agentName: String,
         source: String = "app",
         runState: ConversationRunState = .idle,
         isPinned: Bool = false,
         createdAt: Date,
         updatedAt: Date,
         metadataJSON: String? = nil) {
        self.id = id
        self.kind = kind
        self.parentID = parentID
        self.title = title
        self.titleIsPlaceholder = titleIsPlaceholder
        self.modelName = modelName
        self.agentName = agentName
        self.source = source
        self.runState = runState
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.metadataJSON = metadataJSON
    }
}

// MARK: - 迁移版本

/// 会话 + 消息的只读快照（跨隔离域传输用）。
struct DomainSessionSnapshot: Sendable {
    let session: DomainSession
    let messages: [DomainMessage]
}

