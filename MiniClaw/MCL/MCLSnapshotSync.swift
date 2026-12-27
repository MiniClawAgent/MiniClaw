import Foundation

/// [MCL] M3 read-only sync bridge: authenticated transport snapshot → DTO →
/// MCLSnapshot → independent cache → remote-home runtime state.
/// Does not write SessionManager/ChatSession and does not send mutations.
@MainActor
final class MCLSnapshotSync {
    let transport: MCLClientTransport
    let cacheStore: MCLCacheStore
    let runtime: MCLRuntimeState

    init(transport: MCLClientTransport,
         cacheStore: MCLCacheStore = MCLCacheStore(),
         runtime: MCLRuntimeState = .shared) {
        self.transport = transport
        self.cacheStore = cacheStore
        self.runtime = runtime
    }

    /// Pull `sessions.list`, save snapshot atomically to the MCL cache, then
    /// update remote-home state. The hostID comes from the PairRecord.
    @discardableResult
    func refresh(hostID: String, modelName: String, now: Date = Date()) async throws -> MCLSnapshot {
        let snapshot = try await transport.fetchSnapshot(hostID: hostID, modelName: modelName, now: now)
        try runtime.apply(snapshot: snapshot, cacheStore: cacheStore, isOnline: true)
        return snapshot
    }

    /// Restore the last cache with no network and mark the remote computer offline.
    @discardableResult
    func restoreCached(hostID: String) -> Bool {
        guard let snapshot = cacheStore.load(hostID: hostID) else { return false }
        runtime.apply(snapshot: snapshot, isOnline: false)
        return true
    }
}
