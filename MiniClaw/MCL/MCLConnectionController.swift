import Foundation
import Combine
import UIKit
import Network

/// [MCL] 配对/连接控制状态。只在开发者选项的 MCL 页使用；不触碰本地会话库。
enum MCLConnectionPhase: Equatable {
    case idle
    case pairing
    case refreshing
    case connected
    case reconnecting
    case offline
    case failed

    var isBusy: Bool { self == .pairing || self == .refreshing }
}

/// [MCL] 手机端已配对设备列表的安全展示摘要（不含 pairKey/私钥）。
struct MCLPairedDeviceSummary: Identifiable, Equatable, Sendable {
    var id: String { hostID }
    let hostID: String
    let hostName: String
    let endpoint: String?
    let pairedAt: Date
}

/// [MCL] M2/M3 UI 控制器：邀请 → 配对 → PairRecord(Keychain) → WSS 认证 →
/// snapshot 同步到独立缓存/runtime；定时心跳/刷新与断线重连；断开只影响当前连接，不删除配对。
@MainActor
final class MCLConnectionController: ObservableObject {
    static let shared = MCLConnectionController()

    @Published private(set) var phase: MCLConnectionPhase = .idle
    @Published private(set) var statusDetail: String?
    @Published private(set) var activeHostID: String?
    @Published private(set) var pairedDevices: [MCLPairedDeviceSummary] = []

    private var transport: MCLClientTransport?
    private var activeRecord: MCLPairRecord?
    private let cacheStore: MCLCacheStore
    private let recordStore: MCLPairRecordStore
    private let runtime: MCLRuntimeState
    private let heartbeatPolicy: MCLHeartbeatPolicy
    private let backoffPolicy: MCLBackoffPolicy
    private let refreshEveryHeartbeats: Int
    private var autoTask: Task<Void, Never>?
    private var eventTracker = MCLSequenceTracker()
    private var eventRefreshPending = false
    private var followTransport: MCLClientTransport?
    private var followTask: Task<Void, Never>?
    private var followGeneration = 0
    private var followFrameHandler: ((MCLSessionFollowFrame) -> Void)?
    /// [MCL] M4 feedback: dedicated authenticated socket for background history
    /// prefetch/sync so it never queues behind (or blocks) user prompt sends.
    private var prefetchTransport: MCLClientTransport?
    private var backgroundGeneration = 0
    @Published private(set) var pendingApprovals: [MCLRemoteApprovalRequest] = []
    @Published private(set) var pendingQuestions: [MCLRemoteQuestionRequest] = []
    private var interactionTask: Task<Void, Never>?
    private var immediateSyncTask: Task<Void, Never>?
    private var immediateSyncGeneration = 0
    private var presenceBrowser: NWBrowser?
    private var presenceGeneration = 0

    init(cacheStore: MCLCacheStore = MCLCacheStore(),
         recordStore: MCLPairRecordStore = MCLPairRecordStore(),
         runtime: MCLRuntimeState = .shared,
         heartbeatPolicy: MCLHeartbeatPolicy = MCLHeartbeatPolicy(),
         backoffPolicy: MCLBackoffPolicy = MCLBackoffPolicy(),
         refreshEveryHeartbeats: Int = 4) {
        self.cacheStore = cacheStore
        self.recordStore = recordStore
        self.runtime = runtime
        self.heartbeatPolicy = heartbeatPolicy
        self.backoffPolicy = backoffPolicy
        self.refreshEveryHeartbeats = max(1, refreshEveryHeartbeats)
    }

    var isBusy: Bool { phase.isBusy }
    var hasActiveRecord: Bool { activeRecord != nil }

    /// 模型目录尚未同步；用占位符保持顶栏两行结构，不伪造模型名。
    private var modelName: String {
        if let hostID = activeRecord?.hostID,
           let computer = runtime.computers.first(where: { $0.id == hostID }),
           !computer.modelName.isEmpty {
            return computer.modelName
        }
        return "—"
    }

    /// 粘贴 DSH 插件页的邀请 JSON（或 mcl:// URI），完成配对、WSS 认证并拉一次快照。
    @discardableResult
    func pair(invitationText: String, now: Date = Date()) async -> Bool {
        guard !isBusy else { return false }
        statusDetail = nil
        let invitation: MCLPairingInvitation
        do {
            invitation = try MCLPairingCodec.decodeInvitationText(invitationText, now: now)
        } catch {
            statusDetail = Self.message(for: error)
            if activeRecord == nil { phase = .failed }
            return false
        }
        return await pair(invitation: invitation, now: now)
    }

    /// 一键连接：直接使用 mDNS 配对窗口广播中的邀请发起配对（不经过 JSON/扫码）。
    @discardableResult
    func pair(invitation: MCLPairingInvitation, now: Date = Date()) async -> Bool {
        guard !isBusy else { return false }
        statusDetail = nil
        do {
            try invitation.validate(at: now)
        } catch {
            statusDetail = Self.message(for: error)
            if activeRecord == nil { phase = .failed }
            return false
        }
        stopAutoLoop()
        if let previous = activeRecord, previous.hostID != invitation.hostID {
            markOffline(previous.hostID)
        }
        phase = .pairing
        MCLRemoteLog.info("Connection", "pairing start host=\(invitation.hostID) endpoint=\(invitation.endpoint)")
        closeTransport()
        let client = MCLPairingClient(
            deviceID: "ios-\(UUID().uuidString)",
            deviceName: UIDevice.current.name
        )
        let nextTransport = MCLClientTransport()
        transport = nextTransport
        configureEvents(for: nextTransport)
        do {
            let record = try await nextTransport.completePairing(
                invitation: invitation, client: client, now: now
            )
            try recordStore.save(record)
            refreshPairedDevices()
            activeRecord = record
            activeHostID = record.hostID
            try await nextTransport.openLink(
                invitation: invitation, deviceID: client.deviceID, pairKey: record.pairKey
            )
            try await MCLSnapshotSync(
                transport: nextTransport, cacheStore: cacheStore, runtime: runtime
            ).refresh(hostID: record.hostID, modelName: modelName, now: now)
            resetEventTracking()
            phase = .connected
            startAutoLoop()
            startEndpointDiscovery(restart: true)
            MCLRemoteLog.info("Connection", "pairing success host=\(record.hostID) device=\(record.deviceID)")
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// 用已保存的 PairRecord + PairKey 重新认证并拉取最新只读快照。
    @discardableResult
    func refresh(now: Date = Date()) async -> Bool {
        guard !isBusy else { return false }
        guard let record = activeRecord else {
            stopAutoLoop()
            phase = .failed
            statusDetail = String(localized: "mcl_pairing_error_not_paired")
            return false
        }
        stopAutoLoop()
        phase = .refreshing
        statusDetail = nil
        MCLRemoteLog.info("Connection", "manual refresh start host=\(record.hostID)")
        do {
            try await connectAndSync(record: record, now: now)
            phase = .connected
            startAutoLoop()
            MCLRemoteLog.info("Connection", "manual refresh success host=\(record.hostID)")
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// 关闭当前 socket，但保留 Keychain 中的 PairRecord 与缓存；远程页转离线态。
    func disconnect() {
        guard !isBusy else { return }
        stopAutoLoop()
        MCLRemoteLog.info("Connection", "manual disconnect host=\(activeRecord?.hostID ?? "none")")
        closeTransport()
        statusDetail = nil
        if let record = activeRecord {
            markOffline(record.hostID)
            phase = .offline
        } else {
            phase = .idle
        }
    }

    /// App 启动/进入 MCL 页时，用 Keychain 的已配对记录恢复全部可读缓存为离线电脑。
    func restoreCachedComputers() {
        guard phase == .idle, activeRecord == nil else { return }
        let records = (try? recordStore.loadAll()) ?? []
        MCLRemoteLog.info("Connection", "restore paired records=\(records.count)")
        guard !records.isEmpty else { return }
        var newestCached: MCLPairRecord?
        for record in records.reversed() {
            guard let snapshot = cacheStore.load(hostID: record.hostID) else { continue }
            runtime.apply(snapshot: snapshot, isOnline: false)
            newestCached = record
        }
        if let newestCached {
            activeRecord = newestCached
            activeHostID = newestCached.hostID
            runtime.selectComputer(newestCached.hostID)
            phase = .offline
        } else {
            activeRecord = records.first
            activeHostID = records.first?.hostID
        }
    }

    /// [MCL] M3：重开 App / 进入 MCL 页后，如果已有配对记录且当前只是离线缓存，
    /// 自动开始重连循环；不需要用户重新粘贴邀请。用户断开或关闭 MCL 开关即停止。
    func reconnectIfOffline() {
        guard !isBusy, activeRecord != nil else { return }
        guard phase == .offline || phase == .idle || phase == .failed else { return }
        phase = .reconnecting
        statusDetail = nil
        MCLRemoteLog.info("Connection", "auto reconnect scheduled host=\(activeRecord?.hostID ?? "none")")
        startAutoLoop()
    }

    /// [MCL] App 冷启动/回前台/开启总开关时的统一恢复入口：
    /// 先从缓存恢复离线电脑与选中项，再启动已配对设备的自动重连，最后刷新设备列表。
    func activateFromStorage() {
        restoreCachedComputers()
        reconnectIfOffline()
        refreshPairedDevices()
        startEndpointDiscovery(restart: true)
    }

    /// [MCL] M4: read one display-safe history page for an ordinary session.
    func fetchRemoteHistory(sessionID: String, beforeSeq: Int? = nil,
                            maxMessages: Int = 30) async throws -> MCLHistoryPage {
        guard phase == .connected, let transport else {
            throw MCLClientTransportError.notConnected
        }
        return try await transport.fetchSessionHistory(
            sessionID: sessionID, beforeSeq: beforeSeq, maxMessages: maxMessages
        )
    }

    /// Read history on a separate socket for preload/background sync. The main
    /// request socket stays free for interactive prompt/cancel/history.
    func fetchRemoteHistoryInBackground(sessionID: String, beforeSeq: Int? = nil,
                                        maxMessages: Int = 30) async throws -> MCLHistoryPage {
        guard phase == .connected, let record = activeRecord,
              let endpoint = record.transportHints.lanEndpoints.first else {
            throw MCLClientTransportError.notConnected
        }
        if prefetchTransport == nil {
            let generation = backgroundGeneration
            let next = MCLClientTransport()
            try await next.openLink(
                endpoint: endpoint,
                tlsFingerprint: record.transportHints.tlsFingerprint,
                deviceID: record.deviceID,
                pairKey: record.pairKey
            )
            guard phase == .connected, backgroundGeneration == generation else {
                next.close()
                throw MCLClientTransportError.notConnected
            }
            prefetchTransport = next
        }
        do {
            return try await prefetchTransport!.fetchSessionHistory(
                sessionID: sessionID, beforeSeq: beforeSeq, maxMessages: maxMessages
            )
        } catch {
            prefetchTransport?.close()
            prefetchTransport = nil
            throw error
        }
    }

    /// [MCL] M4: send a queued text prompt through the authenticated main socket.
    func sendRemotePrompt(sessionID: String, text: String) async throws -> Bool {
        guard phase == .connected, let transport else {
            throw MCLClientTransportError.notConnected
        }
        return try await transport.sendSessionPrompt(sessionID: sessionID, text: text)
    }

    /// [MCL] M4: stop the active turn in an authorized session.
    func cancelRemoteTurn(sessionID: String) async throws -> Bool {
        guard phase == .connected, let transport else {
            throw MCLClientTransportError.notConnected
        }
        return try await transport.cancelSessionTurn(sessionID: sessionID)
    }

    /// [MCL] M5: settle a pending remote tool approval. The phone only ever
    /// sends an explicit allowed-once / rejected decision; it never auto-approves.
    func answerRemoteApproval(id: String, decision: String) async throws {
        guard phase == .connected, let transport else {
            throw MCLClientTransportError.notConnected
        }
        _ = try await transport.answerSessionApproval(id: id, decision: decision)
        pendingApprovals.removeAll { $0.id == id }
        MCLRemoteLog.info("Approval", "approval answered decision=\(decision)")
    }

    /// [MCL] M5: settle a pending remote ask_user question batch.
    func answerRemoteQuestion(id: String, answers: [MCLRemoteQuestionAnswerItem]) async throws {
        guard phase == .connected, let transport else {
            throw MCLClientTransportError.notConnected
        }
        _ = try await transport.answerSessionQuestion(id: id, answers: answers)
        pendingQuestions.removeAll { $0.id == id }
        MCLRemoteLog.info("Approval", "question answered count=\(answers.count)")
    }

    func dismissPendingApproval(id: String) {
        pendingApprovals.removeAll { $0.id == id }
    }

    func dismissPendingQuestion(id: String) {
        pendingQuestions.removeAll { $0.id == id }
    }

    /// [MCL] M4: open a dedicated follow socket so token deltas and final
    /// events can arrive without blocking the main request socket.
    @discardableResult
    func beginFollowing(sessionID: String,
                        onFrame: @escaping (MCLSessionFollowFrame) -> Void) async throws -> Bool {
        guard let record = activeRecord,
              let endpoint = record.transportHints.lanEndpoints.first else {
            throw MCLClientTransportError.notConnected
        }
        stopFollowing()
        followGeneration += 1
        let generation = followGeneration
        let next = MCLClientTransport()
        next.onEvent = { [weak self] envelope in
            guard envelope.type == "event",
                  envelope.event == "session.follow",
                  let data = envelope.data,
                  let frame = try? MCLSessionFollowFrame.decode(from: data) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.followGeneration == generation else { return }
                self.followFrameHandler?(frame)
            }
        }
        followFrameHandler = onFrame
        do {
            try await next.openLink(
                endpoint: endpoint,
                tlsFingerprint: record.transportHints.tlsFingerprint,
                deviceID: record.deviceID,
                pairKey: record.pairKey
            )
        } catch {
            stopFollowing()
            throw error
        }
        guard followGeneration == generation else {
            // A newer follow (or leave()) superseded this attempt while the
            // socket was opening; close it without touching the newer state.
            next.onEvent = nil
            next.close()
            return false
        }
        followTransport = next
        followTask = Task { [weak self, weak next] in
            do {
                let response = try await next?.request(
                    method: "session.follow",
                    params: .object(["sessionId": .string(sessionID)])
                )
                if let response, response.ok == false {
                    let message = response.error?.message ?? String(localized: "mcl_remote_history_error")
                    await MainActor.run { [weak self] in
                        guard let self, self.followGeneration == generation else { return }
                        self.followFrameHandler?(MCLSessionFollowFrame(type: "error", message: message))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.followGeneration == generation else { return }
                    self.followFrameHandler?(MCLSessionFollowFrame(
                        type: "error",
                        message: MCLRemoteSessionSupport.localizedMessage(for: error)
                    ))
                }
            }
        }
        return true
    }

    /// Close only the dedicated follow socket; the main connection is unchanged.
    func stopFollowing() {
        followGeneration += 1
        followTask?.cancel()
        followTask = nil
        followTransport?.onEvent = nil
        followTransport?.close()
        followTransport = nil
        followFrameHandler = nil
    }

    /// [MCL] 读取 Keychain 中已配对设备的安全摘要供手机端列表显示。
    func refreshPairedDevices() {
        let records = (try? recordStore.loadAll()) ?? []
        pairedDevices = records.map { record in
            MCLPairedDeviceSummary(
                hostID: record.hostID,
                hostName: record.hostName,
                endpoint: record.transportHints.lanEndpoints.first,
                pairedAt: record.createdAt
            )
        }
    }

    /// [MCL] 手机端“忽略配对”：只删除本机 Keychain 记录、缓存与 runtime 电脑；
    /// 不改 Host 端设备白名单（需要在 DSH 控制面板撤销才会让 Host 拒绝）。
    func ignorePairing(hostID: String) {
        let id = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !isBusy else { return }
        if activeRecord?.hostID == id {
            stopAutoLoop()
            closeTransport()
            activeRecord = nil
            activeHostID = nil
            eventRefreshPending = false
            eventTracker.reset()
            phase = .idle
            statusDetail = nil
        }
        try? recordStore.remove(hostID: id)
        try? cacheStore.remove(hostID: id)
        runtime.removeComputer(id)
        refreshPairedDevices()
        if activeRecord == nil { stopEndpointDiscovery() }
    }

    private func closeTransport() {
        stopFollowing()
        stopInteractionLoop()
        immediateSyncTask?.cancel()
        immediateSyncTask = nil
        immediateSyncGeneration &+= 1
        backgroundGeneration += 1
        prefetchTransport?.close()
        prefetchTransport = nil
        transport?.onEvent = nil
        transport?.close()
        transport = nil
    }

    private func markOffline(_ hostID: String) {
        guard let snapshot = cacheStore.load(hostID: hostID) else { return }
        runtime.apply(snapshot: snapshot, isOnline: false)
    }

    private func fail(_ error: Error) {
        MCLRemoteLog.error("Connection", "failed host=\(activeRecord?.hostID ?? "none") error=\(Self.message(for: error))")
        stopAutoLoop()
        closeTransport()
        if let record = activeRecord { markOffline(record.hostID) }
        statusDetail = Self.message(for: error)
        phase = .failed
    }

    // MARK: - [MCL] M2 心跳 / 定时刷新 / 重连

    private func startAutoLoop() {
        stopAutoLoop()
        startInteractionLoop()
        autoTask = Task { [weak self] in
            guard let self else { return }
            await self.autoLoop()
        }
    }

    private func stopAutoLoop() {
        autoTask?.cancel()
        autoTask = nil
        immediateSyncTask?.cancel()
        immediateSyncTask = nil
        immediateSyncGeneration &+= 1
        stopInteractionLoop()
    }

    /// [MCL] M5: poll the Host for approvals/ask_user requests while connected.
    /// The bound is the main socket so the phone can answer through the same
    /// authenticated, serialized request channel.
    private func startInteractionLoop() {
        stopInteractionLoop()
        interactionTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.phase == .connected, let current = self.transport {
                    if let list = try? await current.fetchPendingInteractions() {
                        guard !Task.isCancelled else { return }
                        if self.pendingApprovals != list.approvals {
                            self.pendingApprovals = list.approvals
                        }
                        if self.pendingQuestions != list.questions {
                            self.pendingQuestions = list.questions
                        }
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 900_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func stopInteractionLoop() {
        interactionTask?.cancel()
        interactionTask = nil
        if !pendingApprovals.isEmpty { pendingApprovals = [] }
        if !pendingQuestions.isEmpty { pendingQuestions = [] }
    }

    private func autoLoop() async {
        var missedPongs = 0
        var attempt = 0
        var beatsSinceRefresh = 0
        let interval = UInt64(heartbeatPolicy.interval * 1_000_000_000)
        while !Task.isCancelled {
            switch phase {
            case .connected:
                guard let current = transport, let record = activeRecord else { return }
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                guard phase == .connected, transport === current,
                      activeRecord?.hostID == record.hostID else { return }

                let alive = await ping(current)
                guard !Task.isCancelled else { return }
                guard phase == .connected, transport === current else { return }
                if alive {
                    missedPongs = 0
                    attempt = 0
                    var eventSyncOK = true
                    if eventRefreshPending {
                        eventRefreshPending = false
                        let synced = await backgroundSync(current, record: record)
                        guard !Task.isCancelled else { return }
                        eventSyncOK = synced
                        if !synced, phase == .connected, transport === current {
                            enterReconnecting(hostID: record.hostID)
                        }
                    }
                    if eventSyncOK {
                        beatsSinceRefresh += 1
                        if beatsSinceRefresh >= refreshEveryHeartbeats {
                            beatsSinceRefresh = 0
                            let synced = await backgroundSync(current, record: record)
                            guard !Task.isCancelled else { return }
                            if !synced, phase == .connected, transport === current {
                                enterReconnecting(hostID: record.hostID)
                            }
                        }
                    }
                } else {
                    missedPongs += 1
                    if heartbeatPolicy.isOffline(afterMissedPongs: missedPongs) {
                        enterReconnecting(hostID: record.hostID)
                    }
                }

            case .reconnecting:
                attempt += 1
                let delay = backoffPolicy.delay(forAttempt: attempt, randomUnit: 0.5)
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                } catch {
                    return
                }
                guard !Task.isCancelled, phase == .reconnecting else { return }
                if await reconnectOnce() {
                    guard !Task.isCancelled, phase == .reconnecting else { return }
                    phase = .connected
                    statusDetail = nil
                    missedPongs = 0
                    attempt = 0
                    beatsSinceRefresh = 0
                    startInteractionLoop()
                }

            default:
                return
            }
        }
    }

    private func ping(_ transport: MCLClientTransport) async -> Bool {
        let timeout = min(10, max(2, heartbeatPolicy.interval))
        do {
            try await transport.protocolPing(timeout: timeout)
            return true
        } catch {
            return false
        }
    }

    private func configureEvents(for transport: MCLClientTransport) {
        transport.onEvent = { [weak self] envelope in
            guard envelope.v == MCLProtocol.version,
                  envelope.type == "event",
                  envelope.event == "sessions.changed" else { return }
            Task { @MainActor [weak self] in
                self?.handleEvent(envelope)
            }
        }
    }

    private func handleEvent(_ envelope: MCLEnvelope) {
        guard phase == .connected || phase == .reconnecting else { return }
        guard let seq = envelope.seq else {
            eventRefreshPending = true
            return
        }
        switch eventTracker.consume(seq) {
        case .accepted:
            eventRefreshPending = true
        case .gap:
            eventTracker.reset(to: seq)
            eventRefreshPending = true
        case .duplicate:
            break
        }
        if phase == .connected { scheduleImmediateSync() }
    }

    /// [MCL] `sessions.changed` means a session's running/approval state may have
    /// flipped. Refresh the snapshot promptly (coalesced) so the remote-home
    /// status dot turns busy while any session is working, not after the 15s
    /// heartbeat sleep.
    private func scheduleImmediateSync() {
        guard immediateSyncTask == nil, phase == .connected else { return }
        immediateSyncGeneration &+= 1
        let generation = immediateSyncGeneration
        immediateSyncTask = Task { [weak self] in
            defer {
                if let self, self.immediateSyncGeneration == generation {
                    self.immediateSyncTask = nil
                }
            }
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.phase == .connected,
                  let current = self.transport, let record = self.activeRecord else { return }
            self.eventRefreshPending = false
            let synced = await self.backgroundSync(current, record: record)
            if !synced, self.phase == .connected, self.transport === current {
                self.enterReconnecting(hostID: record.hostID)
            }
        }
    }

    private func resetEventTracking() {
        eventTracker.reset()
        eventRefreshPending = false
    }

    // MARK: - [MCL] Stable endpoint refresh for already-paired phones

    /// Browse the Host's discovery-only `_mcl._tcp` presence record. When the
    /// Mac gets a new DHCP address, the phone replaces only its stored LAN
    /// endpoint (keeping hostID + TLS fingerprint as trust anchors) and
    /// immediately reconnects. Pairing windows are ignored here.
    private func startEndpointDiscovery(restart: Bool = false) {
        guard activeRecord != nil else {
            stopEndpointDiscovery()
            return
        }
        if presenceBrowser != nil && !restart { return }
        stopEndpointDiscovery()
        presenceGeneration &+= 1
        let generation = presenceGeneration
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: "_mcl._tcp", domain: nil),
            using: .tcp
        )
        presenceBrowser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let advertisements = results.compactMap { MCLDiscovery.presence(from: $0) }
            Task { @MainActor [weak self] in
                guard let self, self.presenceGeneration == generation else { return }
                self.handlePresenceAdvertisements(advertisements)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.presenceGeneration == generation else { return }
                    MCLRemoteLog.warn("Discovery", "presence browser failed: \(message)")
                    self.presenceBrowser?.cancel()
                    self.presenceBrowser = nil
                }
            }
        }
        browser.start(queue: .main)
    }

    private func stopEndpointDiscovery() {
        presenceGeneration &+= 1
        presenceBrowser?.cancel()
        presenceBrowser = nil
    }

    private func handlePresenceAdvertisements(_ advertisements: [MCLPresenceAdvertisement]) {
        guard let record = activeRecord else { return }
        guard let advertisement = advertisements.first(where: { $0.hostID == record.hostID }) else {
            return
        }
        let storedFingerprint = record.transportHints.tlsFingerprint?.lowercased() ?? ""
        let advertisedFingerprint = advertisement.tlsFingerprint.lowercased()
        if !storedFingerprint.isEmpty, storedFingerprint != advertisedFingerprint {
            return
        }
        if record.transportHints.lanEndpoints.first == advertisement.endpoint,
           storedFingerprint == advertisedFingerprint {
            return
        }
        let updated = record.updatingLanEndpoint(
            advertisement.endpoint, tlsFingerprint: advertisement.tlsFingerprint
        )
        do {
            try recordStore.save(updated)
        } catch {
            MCLRemoteLog.warn("Discovery", "presence endpoint update failed host=\(record.hostID)")
            return
        }
        let oldEndpoint = record.transportHints.lanEndpoints.first ?? "none"
        MCLRemoteLog.info("Discovery", "endpoint updated host=\(record.hostID) old=\(oldEndpoint) new=\(advertisement.endpoint)")
        activeRecord = updated
        activeHostID = updated.hostID
        switch phase {
        case .reconnecting:
            // Reset the current backoff sleep with the fresh endpoint.
            startAutoLoop()
        case .failed:
            reconnectIfOffline()
        default:
            break
        }
    }

    private func backgroundSync(_ transport: MCLClientTransport,
                                record: MCLPairRecord) async -> Bool {
        do {
            try await MCLSnapshotSync(
                transport: transport, cacheStore: cacheStore, runtime: runtime
            ).refresh(hostID: record.hostID, modelName: modelName, now: Date())
            return true
        } catch {
            MCLRemoteLog.warn("Connection", "background snapshot sync failed host=\(record.hostID) error=\(Self.message(for: error))")
            return false
        }
    }

    private func enterReconnecting(hostID: String) {
        MCLRemoteLog.warn("Connection", "enter reconnecting host=\(hostID)")
        closeTransport()
        markOffline(hostID)
        statusDetail = nil
        phase = .reconnecting
    }

    private func reconnectOnce() async -> Bool {
        guard let record = activeRecord else { return false }
        do {
            try await connectAndSync(record: record, now: Date())
            MCLRemoteLog.info("Connection", "reconnect success host=\(record.hostID)")
            return true
        } catch {
            MCLRemoteLog.warn("Connection", "reconnect attempt failed host=\(record.hostID) error=\(Self.message(for: error))")
            closeTransport()
            return false
        }
    }

    private func connectAndSync(record: MCLPairRecord, now: Date) async throws {
        guard let endpoint = record.transportHints.lanEndpoints.first else {
            throw MCLClientTransportError.invalidEndpoint
        }
        MCLRemoteLog.info("Connection", "connect start host=\(record.hostID) endpoint=\(endpoint)")
        closeTransport()
        let nextTransport = MCLClientTransport()
        transport = nextTransport
        configureEvents(for: nextTransport)
        try await nextTransport.openLink(
            endpoint: endpoint,
            tlsFingerprint: record.transportHints.tlsFingerprint,
            deviceID: record.deviceID,
            pairKey: record.pairKey
        )
        try await MCLSnapshotSync(
            transport: nextTransport, cacheStore: cacheStore, runtime: runtime
        ).refresh(hostID: record.hostID, modelName: modelName, now: now)
        resetEventTracking()
        MCLRemoteLog.info("Connection", "connect success host=\(record.hostID) endpoint=\(endpoint)")
    }

    private static func message(for error: Error) -> String {
        if error is MCLPairingInvitationError {
            return String(localized: "mcl_pairing_error_invalid")
        }
        if error is MCLClientTransportError {
            return String(localized: "mcl_pairing_error_network")
        }
        return String(localized: "mcl_pairing_error_generic")
    }
}
