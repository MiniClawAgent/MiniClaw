//
//  ConversationStore.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P1] 会话内存真源 + 唯一写入口执行者。
//
//  职责边界（P1 刻意做小）：
//  1. 持有 `[UUID: Conversation]` 内存真源，对外只给**值类型快照**；
//  2. 唯一写入口 `apply(_:)`：校验 → 副本应用 → 原子替换 → 通知观察者，
//     任一步校验失败则整个命令不生效（事务性）；
//  3. `seq` 只在这里分配（单一单调计数器，消息与块共用），
//     插入永远追加在末尾，删除不回收序号 → 从机制上杜绝「重排 / 回退」；
//  4. 持久化只留抽象（`ConversationPersistence`），P1 默认 no-op，
//     SQLite 实现在 P1 接线时注入，不改本文件调用方。
//
//  刻意**不**做的事：不碰 UserDefaults、不碰 SQLite、不读 UI 状态、不 import UI 层。
//

import Foundation

// MARK: - 持久化抽象

/// 会话持久化端口。真源在内存，端口只负责「把已提交的快照写出去」。
///
/// P1 只提供 no-op 实现，接线时新增 `SQLiteConversationPersistence` 注入即可，
/// 调用方（store）无需改动。
protocol ConversationPersistence: Sendable {
    /// 启动时读出全部会话（含消息/块）。
    func loadAll() throws -> [Conversation]
    /// 整会话覆盖写（快照式，不做增量 diff）。
    func persist(_ conversation: Conversation) throws
    /// 删除整会话。
    func remove(_ conversationID: UUID) throws
}

/// 默认实现：空盘 + 丢弃写入。让 P1 的 store 可以先独立跑起来。
struct NoOpConversationPersistence: ConversationPersistence {
    func loadAll() throws -> [Conversation] { [] }
    func persist(_ conversation: Conversation) throws {}
    func remove(_ conversationID: UUID) throws {}
}

// MARK: - 错误

/// store 的写失败原因。全部是「命令被拒绝」，不产生任何副作用。
enum ConversationStoreError: Error, Equatable, LocalizedError {
    case conversationNotFound(UUID)
    case messageNotFound(UUID)
    case invalidTransition(from: RunState, to: RunState)
    /// 终态 → running 必须由用户重试发起。
    case userRetryRequired(from: RunState, to: RunState)

    var errorDescription: String? {
        switch self {
        case .conversationNotFound(let id):
            return "会话不存在：\(id.uuidString)"
        case .messageNotFound(let id):
            return "消息不存在：\(id.uuidString)"
        case .invalidTransition(let from, let to):
            return "非法状态迁移：\(from.rawValue) → \(to.rawValue)"
        case .userRetryRequired(let from, let to):
            return "终态回到 running 仅允许用户重试：\(from.rawValue) → \(to.rawValue)"
        }
    }
}

/// 观察令牌：注册时返回，注销时原样交回。
struct ObservationToken: Hashable, Sendable {
    let id: UUID
    init(id: UUID = UUID()) { self.id = id }
}

// MARK: - Store

/// 会话内存真源。@MainActor：只允许主线程读写，避免跨隔离域共享引用。
@MainActor
final class ConversationStore {
    /// 观察回调。store 已在 MainActor 上，回调也在主线程同步触发。
    typealias Observer = @MainActor (Conversation) -> Void

    /// 真源。外部只能通过 `snapshot(_:)` / `allSnapshots()` 拿到值拷贝。
    private var storage: [UUID: Conversation] = [:]
    /// 全局单调序号，消息与块共用；删除/加载都不回退。
    private var nextSeqValue: Int64 = 1
    /// conversationID → (tokenID → 回调)。
    private var observers: [UUID: [UUID: Observer]] = [:]
    private let persistence: ConversationPersistence
    /// 持久化失败不阻断内存提交（内存是第一真源），错误留痕供接线期诊断。
    private(set) var lastPersistenceError: Error?

    init(persistence: ConversationPersistence = NoOpConversationPersistence(),
         seed: [Conversation] = []) {
        self.persistence = persistence
        load(from: seed)
    }

    // MARK: 读

    /// 下一个待分配的序号（只读，供测试与接线期断言）。
    var nextSeq: Int64 { nextSeqValue }

    func snapshot(_ conversationID: UUID) -> Conversation? {
        storage[conversationID]
    }

    /// 全部会话快照。按「首条消息 seq、再按 id」稳定排序，与插入顺序无关。
    func allSnapshots() -> [Conversation] {
        storage.values.sorted {
            let lhs = $0.messages.first?.seq ?? Int64.max
            let rhs = $1.messages.first?.seq ?? Int64.max
            if lhs != rhs { return lhs < rhs }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func message(in conversationID: UUID, messageID: UUID) -> Message? {
        storage[conversationID]?.messages.first { $0.id == messageID }
    }

    // MARK: 观察

    /// 注册观察者：该会话每次成功提交后回调一次（拿到提交后的快照）。
    @discardableResult
    func observe(_ conversationID: UUID,
                 _ handler: @escaping Observer) -> ObservationToken {
        let token = ObservationToken()
        observers[conversationID, default: [:]][token.id] = handler
        return token
    }

    /// 注销观察者；令牌无效时静默忽略。
    func removeObserver(_ token: ObservationToken) {
        for key in Array(observers.keys) {
            observers[key]?.removeValue(forKey: token.id)
            if observers[key]?.isEmpty == true {
                observers.removeValue(forKey: key)
            }
        }
    }

    // MARK: 装配（迁移 / 启动）

    /// 从值类型快照装配真源：**保持传入的 messages 顺序，不排序、不重排**；
    /// 序号计数器取「已有最大值 + 1」，保证加载后新写入的 seq 严格大于历史。
    func load(from snapshots: [Conversation]) {
        storage.removeAll(keepingCapacity: true)
        var maxSeq: Int64 = 0
        for conversation in snapshots {
            storage[conversation.id] = conversation
            for message in conversation.messages {
                maxSeq = max(maxSeq, message.seq)
                for block in message.blocks {
                    maxSeq = max(maxSeq, block.seq)
                }
            }
        }
        nextSeqValue = max(nextSeqValue, maxSeq + 1)
    }

    // MARK: 唯一写入口

    /// 应用一条命令。事务性：
    /// 1. 取出会话副本并**先做全部校验**（存在性、状态迁移、用户重试标记）；
    /// 2. 校验通过后才分配 seq、改副本；
    /// 3. 最后一步原子替换真源 + 持久化 + 通知。
    ///
    /// 任一步抛错 → 真源、seq 计数器、观察者都不会被污染。
    func apply(_ command: ConversationCommand) throws {
        switch command {
        case let .appendMessage(conversationID, role, revisions):
            var conversation = try requireConversation(conversationID)
            var message = Message(seq: 0, role: role)
            // 先校验完再领号，避免校验失败的命令吃掉序号。
            message.seq = allocateSeq()
            message.blocks = revisions.map { makeBlock(from: $0, existing: nil) }
            conversation.messages.append(message)
            commit(conversation)

        case let .updateBlocks(conversationID, messageID, revisions):
            var conversation = try requireConversation(conversationID)
            guard let index = conversation.messages.firstIndex(where: { $0.id == messageID }) else {
                throw ConversationStoreError.messageNotFound(messageID)
            }
            apply(revisions: revisions, to: &conversation.messages[index].blocks)
            commit(conversation)

        case let .finishMessage(conversationID, messageID, outcome):
            var conversation = try requireConversation(conversationID)
            guard let index = conversation.messages.firstIndex(where: { $0.id == messageID }) else {
                throw ConversationStoreError.messageNotFound(messageID)
            }
            conversation.messages[index].outcome = outcome
            commit(conversation)

        case let .setRunState(conversationID, state, isUserRetry):
            var conversation = try requireConversation(conversationID)
            let from = conversation.runState
            guard RunState.canTransition(from: from, to: state) else {
                throw ConversationStoreError.invalidTransition(from: from, to: state)
            }
            guard !RunState.requiresUserRetry(from: from, to: state) || isUserRetry else {
                throw ConversationStoreError.userRetryRequired(from: from, to: state)
            }
            conversation.runState = state
            commit(conversation)

        case let .deleteMessages(conversationID, messageIDs):
            var conversation = try requireConversation(conversationID)
            // 幂等：不存在的 id 静默忽略；seq 不回收，后续写入仍严格递增。
            conversation.messages.removeAll { messageIDs.contains($0.id) }
            commit(conversation)

        case let .adopt(snapshot):
            // 整份替换：id / seq 全部沿用快照，不再分配；序号计数器只前进不回退。
            var maxSeq = nextSeqValue
            for message in snapshot.messages {
                maxSeq = max(maxSeq, message.seq)
                for block in message.blocks {
                    maxSeq = max(maxSeq, block.seq)
                }
            }
            nextSeqValue = maxSeq
            commit(snapshot)

        case let .deleteConversation(conversationID):
            guard storage.removeValue(forKey: conversationID) != nil else {
                throw ConversationStoreError.conversationNotFound(conversationID)
            }
            observers.removeValue(forKey: conversationID)
            do { try persistence.remove(conversationID) } catch { lastPersistenceError = error }
        }
    }

    // MARK: 内部

    private func requireConversation(_ conversationID: UUID) throws -> Conversation {
        guard let conversation = storage[conversationID] else {
            throw ConversationStoreError.conversationNotFound(conversationID)
        }
        return conversation
    }

    private func allocateSeq() -> Int64 {
        defer { nextSeqValue += 1 }
        return nextSeqValue
    }

    /// 原地更新已命中的块（保 seq、保位置），未命中的按给定顺序追加并领新号。
    /// 未被 revision 提到的块保持原样——`updateBlocks` 是「更新 + 追加」，不是整表覆盖。
    private func apply(revisions: [BlockRevision], to blocks: inout [Block]) {
        for revision in revisions {
            if let id = revision.id, let index = blocks.firstIndex(where: { $0.id == id }) {
                blocks[index].kind = revision.kind
                blocks[index].text = revision.text
                blocks[index].payloadJSON = revision.payloadJSON
            } else {
                blocks.append(makeBlock(from: revision, existing: nil))
            }
        }
    }

    private func makeBlock(from revision: BlockRevision, existing: Block?) -> Block {
        if var block = existing {
            block.kind = revision.kind
            block.text = revision.text
            block.payloadJSON = revision.payloadJSON
            return block
        }
        return Block(id: revision.id ?? UUID(),
                     seq: allocateSeq(),
                     kind: revision.kind,
                     text: revision.text,
                     payloadJSON: revision.payloadJSON)
    }

    private func commit(_ conversation: Conversation) {
        storage[conversation.id] = conversation
        do {
            try persistence.persist(conversation)
        } catch {
            lastPersistenceError = error
        }
        notify(conversation)
    }

    private func notify(_ conversation: Conversation) {
        guard let handlers = observers[conversation.id] else { return }
        for handler in handlers.values {
            handler(conversation)
        }
    }
}