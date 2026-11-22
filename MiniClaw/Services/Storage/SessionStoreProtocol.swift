import Foundation

/// [阶段 4 · 运行时单一真源] 主会话「行级」存储抽象。
///
/// 目标（见交接简报 §八）：让主会话与子代理共用同一套行级读写接口，
/// 最终删除子代理的整包 blob 双写。本文件是第一步——**协议化 + 适配器**，
/// 行为保持零变更：`SQLiteStore` 直接成为默认实现，运行时注入点留给测试/迁移。
///
/// 注意：这里刻意只收拢 `SessionManager` 当前实际使用的 6 个方法，
/// 不做「大而全」抽象，避免为了抽象而抽象。
protocol SessionStoreProtocol: Sendable {
    func loadSessionRows() -> [SQLiteStore.SessionPersistRows]
    func saveSessionRows(_ rows: SQLiteStore.SessionPersistRows) -> Bool
    func deleteSessionRows(id: UUID)
    func mirrorDomainIfNeeded(_ rowsList: [SQLiteStore.SessionPersistRows])
    func verifyDomainMirror()
    func saveTerminalState(sessionID: UUID,
                           statusRaw: String,
                           updatedAt: Date,
                           message: SQLiteStore.SessionPersistRows.MessageRow,
                           sortOrder: Int) -> Bool
}

/// 默认实现：直接复用既有单库，行为与协议化之前完全一致。
extension SQLiteStore: SessionStoreProtocol {}