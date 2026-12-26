//
//  Conversation.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P1] Domain 领域模型（唯一权威）。
//
//  与既有 `ConversationModels.swift` 的分工：
//  - 旧文件（DomainSession / DomainMessage / ConversationRunState（含 retrying）…）
//    是双写期的存储镜像，本轮保留不动，供旧链路继续读；
//  - 本文件是 P1 的权威模型，新代码只用这一套；两套类型的映射放在迁移层，
//    本文件不 import 旧类型，避免互相拉扯。
//
//  约束：全部值类型 + Sendable；排序唯一坐标是 `seq`（会话内单调），
//  没有 position / timelineOrder 第二坐标；UI 态（展开、流式游标、渲染缓存）
//  一律不进 Domain，这里只留「运行结果」的显式枚举。
//

import Foundation

// MARK: - 会话

/// 一个会话。主会话与子代理共用同一结构，靠 `kind` 区分。
struct Conversation: Sendable, Hashable, Identifiable {
    /// 会话种类。刻意用嵌套类型而不是复用旧的 `ConversationKind`：
    /// 旧枚举里的 `background` 属于旧链路的调度概念，不进入 P1 语义。
    enum Kind: String, Sendable, Hashable, Codable {
        case main
        case subagent
    }

    /// 稳定身份。
    var id: UUID
    var kind: Kind
    /// 归属于哪棵树（主会话的 rootID == 自身 id；子代理指向主会话）。
    var rootID: UUID
    /// 直接父会话；主会话为 nil。
    var parentID: UUID?
    /// 树深度，主会话为 0，子代理逐层 +1。
    var depth: Int
    var runState: RunState
    /// 消息按「数组顺序」保存（store 只追加、不重排），seq 是持久化排序键。
    var messages: [Message]

    // MARK: 会话元数据（T3 补齐）
    //
    // 为什么补：P1 的初版只留了「运行结果」相关字段，首页/设置页真正读的
    // title / updatedAt / 置顶 / 图标 / 摘要 / 压缩锚点全在 v1 行里。
    // 切读后 UI 只能拿 `Conversation`，这些字段必须进模型，否则首页列表无法渲染。
    // 一律给默认值 ⇒ 既有构造点零改动。

    var title: String = ""
    var titleIsPlaceholder: Bool = false
    var createdAt: Date = .distantPast
    var updatedAt: Date = .distantPast
    var modelName: String = ""
    var agentName: String = ""
    var source: String = "app"
    var isPinned: Bool = false
    var reviewedMessageCount: Int = 0
    var icon: String?
    var iconColor: String?
    var thinkingLevel: String?
    var summary: String?
    var compactAnchorID: UUID?
    var compactSummary: String?
    var disabledMCPServerIDs: [UUID]?

    init(id: UUID = UUID(),
         kind: Kind = .main,
         rootID: UUID? = nil,
         parentID: UUID? = nil,
         depth: Int = 0,
         runState: RunState = .idle,
         messages: [Message] = []) {
        self.id = id
        self.kind = kind
        self.rootID = rootID ?? id
        self.parentID = parentID
        self.depth = depth
        self.runState = runState
        self.messages = messages
    }
}

// MARK: - 消息

/// 一条消息。内容全部落在 `blocks` 里，`outcome` 表达终态。
struct Message: Sendable, Hashable, Identifiable {
    /// 角色。只保留会话语义必需的四类；旧表里的 role_raw 由迁移层映射。
    enum Role: String, Sendable, Hashable, Codable {
        case user
        case assistant
        case system
        case tool
    }

    var id: UUID
    /// 会话内单调序号，由 `ConversationStore` 统一分配，插入后不再变。
    var seq: Int64
    var role: Role
    /// 按数组顺序保存；块自身也有 seq，消费方不依赖数组顺序做稳定排序时用 seq。
    var blocks: [Block]
    /// 终态；nil = 仍在进行（流式未收尾）。
    var outcome: Outcome?

    // MARK: 迁移必需字段（T3 补齐）

    /// 消息时间戳。v1 每条都有；首页排序与导出都依赖它。
    var createdAt: Date = .distantPast
    /// **提示词缓存前缀的逐字回放载体**。v1 里 142 条消息中 57 条非空；
    /// 丢了它，下一轮请求就不再以上一轮逐字节开头，缓存命中率直接归零。
    /// 它属于「运行结果」而非 UI 态，因此进 Domain 是合理的。
    var apiContextSuffix: String?
    /// [S208] 上一份完整系统易变段快照（只做增量 diff 基线，不回放给模型）。
    var apiVolatileSnapshot: String?
    /// 首页摘要优先取它（最终轮答复正文）。
    var previewText: String?
    /// 本轮总耗时 / 输出速度：终态快照，旧数据为 nil。
    var taskElapsedSeconds: Double?
    var outputSpeedTPS: Double?
    /// [R8 · 2026-11-25] 失败原因与分类。与 `outcome == .error` 配套：
    /// 存进 `metrics_json`（不新增列，旧包忽略未知键即可，降级安全）。
    var errorText: String?
    var errorKind: String?
    /// [S203] 回复快照（模型名/结束时间/本轮累计 token 用量）随 metrics_json 持久化，兼容旧库缺键。
    var replyModelName: String?
    var replyFinishedAt: Date?
    var replyUsageJSON: String?
    /// [R9 · 2026-11-25] **思考分段**（JSON 数组，含 timelineOrder）。
    /// 以前分段只活在内存、重进就并成一段 ⇒ 多轮回复"塌成一整轮"。
    /// 同样存进 `metrics_json`，不新增列。
    var reasoningSegmentsJSON: String?

    init(id: UUID = UUID(),
         seq: Int64,
         role: Role,
         blocks: [Block] = [],
         outcome: Outcome? = nil) {
        self.id = id
        self.seq = seq
        self.role = role
        self.blocks = blocks
        self.outcome = outcome
    }
}

// MARK: - 块

/// 消息块：渲染与测量的最小单位。
struct Block: Sendable, Hashable, Identifiable {
    /// 块类型（对齐旧 `AssistantBlockKind`，去掉 UI 语义）。
    enum Kind: String, Sendable, Hashable, Codable {
        case text
        case thinking
        case toolCall
        case toolResult
        case attachment
    }

    var id: UUID
    /// 消息内单调序号，由 store 分配；只追加，不重排。
    var seq: Int64
    var kind: Kind
    /// 纯文本块直接存文本；结构化内容走 `payloadJSON`。
    var text: String?
    /// 结构化负载（JSON 字符串），由投影层 / 渲染层各自解码。
    var payloadJSON: String?

    init(id: UUID = UUID(),
         seq: Int64,
         kind: Kind,
         text: String? = nil,
         payloadJSON: String? = nil) {
        self.id = id
        self.seq = seq
        self.kind = kind
        self.text = text
        self.payloadJSON = payloadJSON
    }
}

// MARK: - 运行状态 / 终态

/// 会话运行状态（P1 唯一状态机）。
///
/// 刻意**不含 `retrying`**：旧 `ConversationRunState.retrying` / `SessionStatus.retrying`
/// 是死状态——它既不是「在跑」也不是「已结束」，落盘后无法恢复出有用的语义，
/// 双写期还会与 running 互相覆盖。重试只是 running 内部的一次尝试，
/// 由重试轮次（attempt）表达，不再占用状态位。
enum RunState: String, Sendable, Hashable, Codable, CaseIterable {
    case idle
    case running
    case paused
    case completed
    case error
    case cancelled
}

/// 单条消息的终态（stopped / interrupted 同时是历史兼容语义）。
enum Outcome: String, Sendable, Hashable, Codable, CaseIterable {
    case completed
    case stopped
    case interrupted
    case error
    /// [R7b · 2026-11-24] 暂停：模型侧已经停下、但这一轮内容还可以续写。
    /// 与 `stopped` 的区别是**语义**：stopped 是用户终止本轮；paused 是等用户点「继续」。
    case paused

    // [R7a · 2026-11-24] **解码兜底**：未知 outcome 降级成 `.completed` 并告警，不再整条抛错。
    //
    // 为什么必须现在做：R7 要给这个枚举加 `paused`，而**旧包读新库**时 `Codable` 遇到未知
    // 原始值会 throw ⇒ 整个会话加载失败（不是"少一个状态"，是"这条会话打不开"）。
    // 有了这一层，"未来加枚举值"才是**增量**而不是**破坏性变更**。
    //
    // 口径：降级值刻意选 `.completed` —— 它是最保守的"已收尾"，不会误触发"继续"入口，
    // 也不会把内容当流式重放。未知值原样记进 `lastUnknownRaw` 供测试与诊断。
    // `nonisolated(unsafe)`：decode 可能发生在任意队列，这里只做诊断计数（写入竞争不影响正确性）。
    nonisolated(unsafe) private(set) static var unknownRawCount = 0
    nonisolated(unsafe) private(set) static var lastUnknownRaw: String?

    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let known = Outcome(rawValue: raw) {
            self = known
            return
        }
        Outcome.unknownRawCount += 1
        Outcome.lastUnknownRaw = raw
        AppLogger.shared.warn("[Domain] 未知 outcome=\(raw) → 降级 completed（数据库里可能来自更新版本的包）",
                              category: "Domain")
        self = .completed
    }
}

// MARK: - 状态迁移表

extension RunState {
    /// 合法迁移表，唯一判定入口。`from == to` 视为合法（幂等调用，不产生变化），
    /// 便于引擎重复上报状态时不炸。
    ///
    /// - idle → running
    /// - running → paused / completed / error / cancelled
    /// - paused → running / completed / error
    /// - completed / error / cancelled → running（**仅用户重试**）
    ///
    /// 最后一条在表里是合法的，但「是否用户发起」无法从状态本身看出，
    /// 由 `ConversationCommand.setRunState(isUserRetry:)` 携带，store 负责拦截。
    static func canTransition(from: RunState, to: RunState) -> Bool {
        if from == to { return true }
        switch (from, to) {
        case (.idle, .running):
            return true
        case (.running, .paused), (.running, .completed),
             (.running, .error), (.running, .cancelled):
            return true
        case (.paused, .running), (.paused, .completed), (.paused, .error):
            return true
        case (.completed, .running), (.error, .running), (.cancelled, .running):
            // 终态回到 running 只有一条合法路径：用户点了重试。
            return true
        default:
            return false
        }
    }

    /// 该迁移是否必须由用户重试触发（终态 → running）。
    static func requiresUserRetry(from: RunState, to: RunState) -> Bool {
        guard to == .running else { return false }
        switch from {
        case .completed, .error, .cancelled:
            return true
        default:
            return false
        }
    }
}