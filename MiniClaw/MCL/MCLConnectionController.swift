import Foundation
import Combine
import UIKit

/// [MCL] 配对/连接控制状态。只在开发者选项的 MCL 页使用；不触碰本地会话库。
enum MCLConnectionPhase: Equatable {
    case idle
    case pairing
    case refreshing
    case connected
    case offline
    case failed

    var isBusy: Bool { self == .pairing || self == .refreshing }
}

/// [MCL] M2/M3 UI 控制器：邀请 → 配对 → PairRecord(Keychain) → WSS 认证 →
/// snapshot 同步到独立缓存/runtime；刷新与断开只影响当前连接，不删除配对。
@MainActor
final class MCLConnectionController: ObservableObject {
    static let shared = MCLConnectionController()

    @Published private(set) var phase: MCLConnectionPhase = .idle
    @Published private(set) var statusDetail: String?
    @Published private(set) var activeHostID: String?

    private var transport: MCLClientTransport?
    private var activeRecord: MCLPairRecord?
    private let cacheStore: MCLCacheStore
    private let recordStore: MCLPairRecordStore
    private let runtime: MCLRuntimeState

    init(cacheStore: MCLCacheStore = MCLCacheStore(),
         recordStore: MCLPairRecordStore = MCLPairRecordStore(),
         runtime: MCLRuntimeState = .shared) {
        self.cacheStore = cacheStore
        self.recordStore = recordStore
        self.runtime = runtime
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
            fail(error)
            return false
        }
        if let previous = activeRecord, previous.hostID != invitation.hostID {
            markOffline(previous.hostID)
        }
        phase = .pairing
        closeTransport()
        let client = MCLPairingClient(
            deviceID: "ios-\(UUID().uuidString)",
            deviceName: UIDevice.current.name
        )
        let nextTransport = MCLClientTransport()
        transport = nextTransport
        do {
            let record = try await nextTransport.completePairing(
                invitation: invitation, client: client, now: now
            )
            try recordStore.save(record)
            activeRecord = record
            activeHostID = record.hostID
            try await nextTransport.openLink(
                invitation: invitation, deviceID: client.deviceID, pairKey: record.pairKey
            )
            try await MCLSnapshotSync(
                transport: nextTransport, cacheStore: cacheStore, runtime: runtime
            ).refresh(hostID: record.hostID, modelName: modelName, now: now)
            phase = .connected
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
            phase = .failed
            statusDetail = String(localized: "mcl_pairing_error_not_paired")
            return false
        }
        phase = .refreshing
        statusDetail = nil
        closeTransport()
        let nextTransport = MCLClientTransport()
        transport = nextTransport
        do {
            guard let endpoint = record.transportHints.lanEndpoints.first else {
                throw MCLClientTransportError.invalidEndpoint
            }
            try await nextTransport.openLink(
                endpoint: endpoint,
                tlsFingerprint: record.transportHints.tlsFingerprint,
                deviceID: record.deviceID,
                pairKey: record.pairKey
            )
            try await MCLSnapshotSync(
                transport: nextTransport, cacheStore: cacheStore, runtime: runtime
            ).refresh(hostID: record.hostID, modelName: modelName, now: now)
            phase = .connected
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// 关闭当前 socket，但保留 Keychain 中的 PairRecord 与缓存；远程页转离线态。
    func disconnect() {
        guard !isBusy else { return }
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

    private func closeTransport() {
        transport?.close()
        transport = nil
    }

    private func markOffline(_ hostID: String) {
        guard let snapshot = cacheStore.load(hostID: hostID) else { return }
        runtime.apply(snapshot: snapshot, isOnline: false)
    }

    private func fail(_ error: Error) {
        closeTransport()
        if let record = activeRecord { markOffline(record.hostID) }
        statusDetail = Self.message(for: error)
        phase = .failed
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
