//
//  ConversationCommand.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P1] **唯一写入口**。
//
//  `Conversation` 是值类型真源，但任何写操作都不允许绕过 `ConversationStore`：
//  所有变更先表达成 `ConversationCommand`，再由 store 在一个事务里
//  「校验迁移合法性 → 在副本上应用 → 原子替换 → 通知观察者」。
//
//  这么做的收益（P1 验收口径）：
//  1. 写路径可审计：命令是纯数据，可序列化、可重放、可断言；
//  2. 状态机只有一处裁判（store），UI / 引擎 / 子代理都不能自己改 runState；
//  3. seq 只由 store 分配，外部命令**不带 seq、不带时间戳**，
//     从根上消灭「插入重排」「删除后 seq 回退」两类历史 bug。
//
//  命令一律携带 conversationID（而非直接持有 Conversation），
//  因为 store 才是内存真源；调用方只允许拿快照读，不允许拿引用写。
//

import Foundation

/// 会话写操作（唯一写入口的命令集合）。
enum ConversationCommand: Sendable {
    /// 追加一条消息。消息与块的 `seq` 均由 store 分配，命令只描述内容。
    case appendMessage(conversationID: UUID, role: Message.Role, blocks: [BlockRevision])
    /// 更新一条消息的块集合（见 `BlockRevision` 的原地更新 / 追加语义）。
    case updateBlocks(conversationID: UUID, messageID: UUID, blocks: [BlockRevision])
    /// 收尾一条消息：写入终态。
    case finishMessage(conversationID: UUID, messageID: UUID, outcome: Outcome)
    /// 改运行状态。终态回到 running 必须显式 `isUserRetry: true`。
    case setRunState(conversationID: UUID, state: RunState, isUserRetry: Bool = false)
    /// 删除若干消息；seq 计数器不回退（删除不释放序号）。
    case deleteMessages(conversationID: UUID, messageIDs: Set<UUID>)
    /// 整会话删除。
    case deleteConversation(conversationID: UUID)
    /// 用一份**持久化快照**装载/对账整个会话（T3 桥接用）。
    ///
    /// 为什么需要它：v1 行是所有既有数据的来源，投影出的快照要能进 store，
    /// 而 `appendMessage` 会**新分配消息 id**——对既有消息来说那是错的（id 必须稳定）。
    /// `adopt` 只做「整份替换 + 领号推进」，不改写任何 id/seq，因此可以反复对账
    /// （同一快照重复 adopt 是幂等的）。
    ///
    /// 约束：`adopt` 不是业务写操作，**不得**被 UI/引擎用来改内容；业务变更仍走上面五条命令。
    case adopt(Conversation)
}

/// 块的写入描述。
///
/// - `id == nil`：新块，store 分配 id 与新的 seq（追加到末尾，不重排）；
/// - `id != nil`：命中已有块则**原地更新** kind/text/payloadJSON，seq 保持不变；
///   未命中则视为「以指定 id 追加」——仍领新 seq，放在末尾。
///
/// 之所以不直接传 `Block`：块的 seq 是 store 的专属分配权，
/// 允许外部传 seq 就等于把排序权交出去了。
struct BlockRevision: Sendable, Hashable {
    var id: UUID?
    var kind: Block.Kind
    var text: String?
    var payloadJSON: String?

    init(id: UUID? = nil, kind: Block.Kind, text: String? = nil, payloadJSON: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.payloadJSON = payloadJSON
    }

    /// 便捷构造：纯文本块。
    static func text(_ text: String) -> BlockRevision {
        BlockRevision(kind: .text, text: text)
    }
}