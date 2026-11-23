//
//  SQLiteConversationPersistence.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] `ConversationPersistence` 的真实现：
//  把新领域模型写进 v2 表（`conversations` / `conversation_messages`）。
//
//  与旧 `SQLiteStore.mirrorSessionLocked` 的分工：
//  - 旧实现从 **v1 行**（`SessionPersistRows`）出发，用旧 `DomainBlock` 编码，是 P1 的过渡镜像；
//  - 本实现从 **新 `Conversation`** 出发，用新 `Block` 编码，是 P6 的目标写路径。
//  两者写同一张表、编码不同，故由 `RewritePhase.domainDualWrite` 保证互斥。
//
//  为什么现在就要它：没有写路径，v2 永远只是"启动时回填一次的陈旧副本"，
//  影子比对就成了自说自话；接上它之后，v2 才能每次落盘都跟着 v1 走。
//

import Foundation

/// SQLite 支撑的会话持久化端口。
///
/// 单库单连接（`SQLiteStore.shared`）：与 v1 写同一条串行队列，
/// 因此「v1 写成功 → v2 写失败」这种半态可以被明确检出并记日志，而不会静默分叉。
struct SQLiteConversationPersistence: ConversationPersistence {
    private let store: SQLiteStore

    init(store: SQLiteStore = .shared) {
        self.store = store
    }

    func loadAll() throws -> [Conversation] {
        store.loadDomainConversations()
    }

    func persist(_ conversation: Conversation) throws {
        if !store.saveDomainConversation(conversation) {
            throw PersistenceError.writeFailed(conversation.id)
        }
    }

    func remove(_ conversationID: UUID) throws {
        store.removeDomainConversation(conversationID)
    }

    enum PersistenceError: Error, LocalizedError {
        case writeFailed(UUID)
        var errorDescription: String? {
            switch self {
            case .writeFailed(let id): return "v2 落盘失败：\(id.uuidString)"
            }
        }
    }
}

/// 把落盘**排到调用方给定的队列**上，而不是在调用线程同步写。
///
/// 为什么需要它：`ConversationStore` 是 @MainActor，`commit()` 会同步调用 `persist`。
/// 若直接用 `SQLiteConversationPersistence`，每次流式增量都会在主线程上做一次
/// 「BEGIN + upsert + DELETE + N×INSERT + COMMIT」，那就是新的卡顿源。
/// 交给 SessionManager 的串行 ioQueue 之后：①不阻塞主线程；②与 v1 写同队列 FIFO，
/// 顺序稳定（v1 先、v2 后）。
struct DeferredConversationPersistence: ConversationPersistence {
    let enqueue: @Sendable (Conversation) -> Void
    let enqueueRemove: @Sendable (UUID) -> Void

    func loadAll() throws -> [Conversation] { SQLiteStore.shared.loadDomainConversations() }
    func persist(_ conversation: Conversation) throws { enqueue(conversation) }
    func remove(_ conversationID: UUID) throws { enqueueRemove(conversationID) }
}

// MARK: - 往返校验

/// 「写进 SQLite 再读回来」是否与源快照逐字段一致。
///
/// 为什么单独做：`[P6][fidelity]` 只验内存映射；本校验覆盖**编码 → SQLite → 解码**
/// 这一段（JSON 列、REAL 时间戳、NULL 语义、消息顺序），这一段出错会静默丢数据。
enum DomainRoundTrip {

    struct Result {
        var sourceCount = 0
        var loadedCount = 0
        var mismatched: [String] = []
        var elapsedMS: Double = 0
        var agree: Bool { sourceCount == loadedCount && mismatched.isEmpty }
    }

    static func verify(source: [Conversation], loaded: [Conversation]) -> Result {
        let started = CFAbsoluteTimeGetCurrent()
        var result = Result()
        result.sourceCount = source.count
        result.loadedCount = loaded.count
        var loadedByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        for conversation in source {
            guard let back = loadedByID.removeValue(forKey: conversation.id) else {
                result.mismatched.append("missing:\(conversation.id.uuidString.prefix(8))")
                continue
            }
            if fingerprint(conversation) != fingerprint(back) {
                result.mismatched.append("diff:\(conversation.id.uuidString.prefix(8))")
            }
        }
        // 读回来多出来的会话也是分叉（孤儿）
        for extra in loadedByID.keys {
            result.mismatched.append("extra:\(extra.uuidString.prefix(8))")
        }
        result.elapsedMS = (CFAbsoluteTimeGetCurrent() - started) * 1000
        return result
    }

    /// 稳定指纹：覆盖全部持久化字段与顺序。任一字段丢失/改变都会变。
    static func fingerprint(_ c: Conversation) -> String {
        var parts: [String] = []
        parts.append("S|\(c.id.uuidString)|\(c.kind.rawValue)|\(c.runState.rawValue)")
        parts.append("\(c.title)|\(c.titleIsPlaceholder ? 1 : 0)|\(c.modelName)|\(c.agentName)|\(c.source)")
        parts.append("\(c.isPinned ? 1 : 0)|\(c.reviewedMessageCount)")
        parts.append("\(Int(c.createdAt.timeIntervalSince1970 * 1000))|\(Int(c.updatedAt.timeIntervalSince1970 * 1000))")
        parts.append("\(c.icon ?? "-")|\(c.iconColor ?? "-")|\(c.thinkingLevel ?? "-")")
        parts.append("\(c.summary ?? "-")|\(c.compactAnchorID?.uuidString ?? "-")|\(c.compactSummary ?? "-")")
        if let ids = c.disabledMCPServerIDs {
            parts.append(ids.map(\.uuidString).sorted().joined(separator: ","))
        } else {
            parts.append("-")
        }
        for m in c.messages {
            parts.append("M|\(m.id.uuidString)|\(m.seq)|\(m.role.rawValue)|\(m.outcome?.rawValue ?? "-")")
            parts.append("\(Int(m.createdAt.timeIntervalSince1970 * 1000))|\(m.apiContextSuffix ?? "-")")
            parts.append("\(m.previewText ?? "-")|\(m.taskElapsedSeconds.map { String($0) } ?? "-")|\(m.outputSpeedTPS.map { String($0) } ?? "-")")
            for b in m.blocks {
                parts.append("B|\(b.id.uuidString)|\(b.seq)|\(b.kind.rawValue)|\(b.text ?? "-")|\(b.payloadJSON ?? "-")")
            }
        }
        return parts.joined(separator: "\u{1F}")
    }

    static func reportLine(_ r: Result) -> String {
        let detail = r.mismatched.isEmpty ? "" : " | \(r.mismatched.prefix(5).joined(separator: " "))"
        return "[P6][roundtrip] \(r.agree ? "AGREE" : "MISMATCH") source=\(r.sourceCount) "
            + "loaded=\(r.loadedCount) ms=\(String(format: "%.1f", r.elapsedMS))\(detail)"
    }
}