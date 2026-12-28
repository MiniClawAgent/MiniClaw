import Foundation
import Combine

/// [MCL] M4 feedback: shared remote-conversation store. When the remote home is
/// active and the host is connected, visible sessions are preloaded and kept in
/// sync in the background so opening a session never starts from an empty page.
/// Interactive prompt/cancel requests stay on the main socket; preload/refresh
/// use the controller's separate background history socket.
@MainActor
final class MCLRemoteSessionStore: ObservableObject {
    static let shared = MCLRemoteSessionStore()

    private let connection: MCLConnectionController
    private let runtime: MCLRuntimeState
    private var models: [String: MCLRemoteConversationModel] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var loopTask: Task<Void, Never>?
    private var started = false

    private var lastPhase: MCLConnectionPhase = .idle
    private var lastHostID: String?
    private var lastActiveIDs: [String: Set<String>] = [:]
    private var pendingRefreshIDs: Set<String> = []
    private var forceRefreshAll = true
    private var tickCount = 0

    init(connection: MCLConnectionController = .shared,
         runtime: MCLRuntimeState = .shared) {
        self.connection = connection
        self.runtime = runtime
    }

    /// Called when the remote home appears. Repeated calls are no-ops.
    func activate() {
        guard !started else { return }
        started = true
        MCLRemoteLog.info("Store", "remote session store activated")
        let runtimePulse = runtime.$computers.combineLatest(
            runtime.$workspaces, runtime.$ungroupedSessions, runtime.$selectedComputerID
        )
        runtimePulse.combineLatest(connection.$phase, connection.$activeHostID)
            .sink { [weak self] _ in
                self?.stateChanged()
            }
            .store(in: &cancellables)
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.backgroundTick()
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    return
                }
            }
        }
        stateChanged()
    }

    /// Returns the shared model for this host/session, creating it on demand.
    /// The view receives the same object the background prefetch has been using.
    func model(hostID: String, summary: MCLSessionSummary) -> MCLRemoteConversationModel {
        let key = modelKey(hostID: hostID, sessionID: summary.id)
        if let existing = models[key] {
            existing.updateSummary(summary)
            return existing
        }
        let model = MCLRemoteConversationModel(
            hostID: hostID, summary: summary, connection: connection
        )
        models[key] = model
        return model
    }

    /// Called when the conversation view is popped (not when a sheet covers it).
    func sessionClosed(hostID: String, sessionID: String) {
        MCLRemoteLog.debug("Store", "session closed host=\(hostID) session=\(sessionID)")
        models[modelKey(hostID: hostID, sessionID: sessionID)]?.leave()
    }

    private func modelKey(hostID: String, sessionID: String) -> String {
        "\(hostID)|\(sessionID)"
    }

    private func visibleSessions() -> [MCLSessionSummary] {
        runtime.workspaces.flatMap(\.sessions) + runtime.ungroupedSessions
    }

    private func stateChanged() {
        let hostID = runtime.selectedComputer?.id ?? ""
        let sessions = visibleSessions()
        for summary in sessions {
            let conversation = model(hostID: hostID, summary: summary)
            if let agentName = runtime.agentName(for: hostID) {
                conversation.updateAgentIdentity(agentName)
            }
        }

        if connection.phase != lastPhase || hostID != lastHostID {
            lastPhase = connection.phase
            lastHostID = hostID
            forceRefreshAll = true
            pendingRefreshIDs.removeAll()
            lastActiveIDs.removeAll()
            tickCount = 0
        }

        let active = Set(sessions.filter { $0.isRunning || $0.needsApproval }.map(\.id))
        let previous = lastActiveIDs[hostID] ?? []
        // Sessions that just stopped running need one final refresh to pick up
        // the committed assistant message even when no phone-side follow is open.
        pendingRefreshIDs.formUnion(previous.subtracting(active))
        lastActiveIDs[hostID] = active
    }

    private func backgroundTick() async {
        let hostID = runtime.selectedComputer?.id ?? ""
        let canSync = connection.phase == .connected
            && !hostID.isEmpty
            && connection.activeHostID == hostID
        guard canSync else {
            tickCount = 0
            return
        }

        let sessions = visibleSessions()
        tickCount += 1
        let refreshAll = forceRefreshAll || tickCount % 5 == 0

        if refreshAll {
            // Newest-first order comes from the snapshot (sessions are already
            // ordered by recent activity), so the first page is visible first.
            if forceRefreshAll {
                MCLRemoteLog.info("Store", "prefetch all host=\(hostID) sessions=\(sessions.count)")
            }
            for summary in sessions {
                guard connection.phase == .connected,
                      connection.activeHostID == hostID else { return }
                await model(hostID: hostID, summary: summary).preload(usingBackground: true)
            }
            forceRefreshAll = false
            pendingRefreshIDs.removeAll()
        } else {
            let active = Set(sessions.filter { $0.isRunning || $0.needsApproval }.map(\.id))
            let refreshIDs = active.union(pendingRefreshIDs)
            guard !refreshIDs.isEmpty else { return }
            for summary in sessions where refreshIDs.contains(summary.id) {
                guard connection.phase == .connected,
                      connection.activeHostID == hostID else { return }
                await model(hostID: hostID, summary: summary).preload(usingBackground: true)
            }
            pendingRefreshIDs.removeAll()
        }
    }
}
