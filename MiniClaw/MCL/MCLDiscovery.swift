import Foundation
import Network
import Combine

/// [MCL] 附近正在开放配对窗口的 DSH Host（只来自 mDNS TXT；广播不用于建立信任）。
struct MCLDiscoveredHost: Identifiable, Equatable, Sendable {
    var id: String { hostID }
    let hostID: String
    let hostName: String
    let endpoint: String
    let tlsFingerprint: String?
    let protocolVersion: String
    let pairingNonce: String
    let expiresAt: Date
    let version: Int
    let hostPublicKey: String?
    let secret: String?
    let hostModel: String?
    let harnessName: String?
    let computerName: String?

    init(hostID: String, hostName: String, endpoint: String, tlsFingerprint: String?,
         protocolVersion: String, pairingNonce: String, expiresAt: Date,
         version: Int = 1, hostPublicKey: String? = nil, secret: String? = nil,
         hostModel: String? = nil, harnessName: String? = nil, computerName: String? = nil) {
        self.hostID = hostID
        self.hostName = hostName
        self.endpoint = endpoint
        self.tlsFingerprint = tlsFingerprint
        self.protocolVersion = protocolVersion
        self.pairingNonce = pairingNonce
        self.expiresAt = expiresAt
        self.version = version
        self.hostPublicKey = hostPublicKey
        self.secret = secret
        self.hostModel = hostModel
        self.harnessName = harnessName
        self.computerName = computerName
    }

    var canOneClickPair: Bool {
        version == MCLPairingInvitation.currentVersion
            && hostPublicKey?.isEmpty == false
            && secret?.isEmpty == false
    }

    /// 由 mDNS TXT 构造的同一次配对邀请（仅在 Host 配对窗口开放期间存在）。
    var invitation: MCLPairingInvitation? {
        guard canOneClickPair, let hostPublicKey, let secret else { return nil }
        return MCLPairingInvitation(
            pairingID: pairingNonce, hostID: hostID, hostName: hostName,
            hostPublicKey: hostPublicKey, endpoint: endpoint, secret: secret,
            expiresAt: expiresAt, tlsFingerprint: tlsFingerprint, version: version
        )
    }

    /// Apple SF Symbol for the Mac hardware, derived from the broadcast model/name.
    var iconSymbol: String {
        Self.deviceIconSymbol(model: hostModel, hostName: hostName, computerName: computerName)
    }

    /// 弹窗第一行：harness 名（新广播直接带 harnessName；旧广播从 "- " 拆分）。
    var displayHarnessName: String {
        if let harnessName, !harnessName.isEmpty { return harnessName }
        if let parts = Self.splitHostName(hostName) { return parts.harness }
        return hostName
    }

    /// 弹窗第二行：电脑名（新广播带 computerName；旧广播从 "- " 或 hostModel 回退）。
    var displayComputerName: String? {
        if let computerName, !computerName.isEmpty { return computerName }
        if let parts = Self.splitHostName(hostName) { return parts.computer }
        if let hostModel, !hostModel.isEmpty { return hostModel }
        return nil
    }

    nonisolated static func splitHostName(_ name: String) -> (computer: String, harness: String)? {
        guard let range = name.range(of: "- ", options: .backwards) else { return nil }
        let computer = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let harness = String(name[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !computer.isEmpty, !harness.isEmpty else { return nil }
        return (computer, harness)
    }

    nonisolated static func deviceIconSymbol(model: String?, hostName: String, computerName: String? = nil) -> String {
        let source = [model, computerName, hostName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        if source.contains("macbookair") { return "macbook" }
        if source.contains("macbookpro") { return "macbook.gen2" }
        if source.contains("macbook") { return "macbook.gen1" }
        if source.contains("imac") { return "desktopcomputer" }
        if source.contains("macmini") { return "macmini" }
        if source.contains("macstudio") { return "macstudio" }
        if source.contains("macpro") { return "macpro.gen3" }
        if source.contains("mac") { return "desktopcomputer" }
        return "pc"
    }
}

/// [MCL] Stable discovery-only record advertised by an already-paired Host.
/// No pairing secret is present; it only lets the phone refresh a changed LAN
/// endpoint while keeping the stored hostID/TLS fingerprint as trust anchors.
struct MCLPresenceAdvertisement: Equatable, Sendable {
    let hostID: String
    let endpoint: String
    let tlsFingerprint: String
}

/// [MCL] 手机端关闭/下拉忽略配对请求的 10 分钟抑制记录（按 Host 持久化）。
/// TEMP(2026-12-27)：全局浮层暂时停用该忽略机制，仅保留存储结构供后期恢复。
struct MCLPairingDismissalStore {
    static let defaultsKey = "mcl.easyPair.dismissedUntil"
    static let duration: TimeInterval = 10 * 60

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isDismissed(hostID: String, now: Date = Date()) -> Bool {
        dismissedUntil(hostID: hostID, now: now) != nil
    }

    func dismissedUntil(hostID: String, now: Date = Date()) -> Date? {
        let map = activeMap(now: now)
        guard let until = map[hostID], until > now.timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: until)
    }

    func dismiss(hostID: String, now: Date = Date(), duration: TimeInterval = Self.duration) {
        var map = activeMap(now: now)
        map[hostID] = now.addingTimeInterval(duration).timeIntervalSince1970
        defaults.set(map, forKey: Self.defaultsKey)
    }

    func nextExpiry(now: Date = Date()) -> Date? {
        let map = activeMap(now: now)
        guard let next = map.values.min() else { return nil }
        return Date(timeIntervalSince1970: next)
    }

    private func activeMap(now: Date) -> [String: TimeInterval] {
        guard let raw = defaults.dictionary(forKey: Self.defaultsKey) else { return [:] }
        let threshold = now.timeIntervalSince1970
        var result: [String: TimeInterval] = [:]
        for (hostID, value) in raw {
            let until: TimeInterval?
            if let number = value as? NSNumber {
                until = number.doubleValue
            } else {
                until = value as? TimeInterval
            }
            if let until, until > threshold { result[hostID] = until }
        }
        if result.count != raw.count {
            defaults.set(result, forKey: Self.defaultsKey)
        }
        return result
    }
}

/// [MCL] M2 客户端发现：浏览 `_mcl._tcp`，只展示 TXT 中仍在有效期内的配对窗口。
/// 配对窗口开放时的 TXT 带短期邀请密钥，手机端可直接一键发起配对；非窗口期间不广播。
@MainActor
final class MCLDiscovery: ObservableObject {
    static let shared = MCLDiscovery()

    @Published private(set) var hosts: [MCLDiscoveredHost] = []
    @Published private(set) var isBrowsing = false
    @Published private(set) var lastError: String?

    private var browser: NWBrowser?
    private var generation = 0
    private var pruneTimer: Timer?
    private var manualLease = false
    private var autoLease = false

    init() {}

    /// MCL 开发者页的列表租约。
    func start() {
        manualLease = true
        syncBrowser()
    }

    func stop() {
        manualLease = false
        syncBrowser()
    }

    /// 首页自动配对弹窗的全局租约；与开发者页租约互不取消。
    func setAutoDiscovery(_ enabled: Bool) {
        autoLease = enabled
        syncBrowser()
    }

    private func syncBrowser() {
        if manualLease || autoLease {
            if browser == nil { startBrowser() }
        } else {
            stopBrowser()
        }
    }

    private func startBrowser() {
        generation += 1
        let currentGeneration = generation
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: "_mcl._tcp", domain: nil),
            using: .tcp
        )
        self.browser = browser
        isBrowsing = true
        lastError = nil
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                switch state {
                case .failed(let error):
                    self.lastError = error.localizedDescription
                    self.isBrowsing = false
                    self.hosts = []
                case .cancelled:
                    self.isBrowsing = false
                case .ready:
                    self.lastError = nil
                default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = Self.parse(results: results, now: Date())
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration, self.browser != nil else { return }
                self.hosts = parsed
            }
        }
        browser.start(queue: .main)
        pruneTimer?.invalidate()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pruneExpired()
            }
        }
    }

    private func stopBrowser() {
        generation += 1
        pruneTimer?.invalidate()
        pruneTimer = nil
        browser?.cancel()
        browser = nil
        isBrowsing = false
        hosts = []
    }

    func pruneExpired(now: Date = Date()) {
        let active = Self.activeHosts(from: hosts, now: now)
        // 每秒清理定时器在没有过期项时不要重复发布，避免无谓刷新顶层卡片与 SwiftUI 树。
        if active != hosts { hosts = active }
    }

    nonisolated static func activeHosts(from hosts: [MCLDiscoveredHost],
                                        now: Date = Date()) -> [MCLDiscoveredHost] {
        hosts.filter { $0.expiresAt > now }
    }

    nonisolated static func parse(results: Set<NWBrowser.Result>, now: Date = Date()) -> [MCLDiscoveredHost] {
        var byHost: [String: MCLDiscoveredHost] = [:]
        for result in results {
            guard let host = host(from: result, now: now) else { continue }
            if let existing = byHost[host.hostID], existing.expiresAt >= host.expiresAt { continue }
            byHost[host.hostID] = host
        }
        return byHost.values.sorted {
            if $0.hostName != $1.hostName { return $0.hostName < $1.hostName }
            return $0.hostID < $1.hostID
        }
    }

    nonisolated static func host(from result: NWBrowser.Result, now: Date = Date()) -> MCLDiscoveredHost? {
        var serviceName: String?
        if case let .service(name, _, _, _) = result.endpoint {
            serviceName = name
        }
        guard case let .bonjour(txt) = result.metadata else { return nil }
        return host(serviceName: serviceName, txt: txt, now: now)
    }

    /// Parse a discovery-only presence service (no pairing window/secret).
    nonisolated static func presence(from result: NWBrowser.Result) -> MCLPresenceAdvertisement? {
        guard case let .bonjour(txt) = result.metadata else { return nil }
        return presence(from: txt)
    }

    nonisolated static func presence(from txt: NWTXTRecord) -> MCLPresenceAdvertisement? {
        func value(_ key: String) -> String? {
            guard case let .string(raw)? = txt.getEntry(for: key) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard value("discoveryOnly") == "1",
              let hostID = value("hostId"),
              let endpoint = value("endpoint"), endpoint.hasPrefix("wss://"),
              value("protocolVersion") == "v1",
              let fingerprint = value("tlsFingerprint"), fingerprint.count == 64 else {
            return nil
        }
        return MCLPresenceAdvertisement(hostID: hostID, endpoint: endpoint, tlsFingerprint: fingerprint)
    }

    /// Pure TXT parser used by tests and NWBrowser results.
    nonisolated static func host(serviceName: String?, txt: NWTXTRecord,
                                 now: Date = Date()) -> MCLDiscoveredHost? {
        func value(_ key: String) -> String? {
            guard case let .string(raw)? = txt.getEntry(for: key) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let hostID = value("hostId"),
              let endpoint = value("endpoint"), endpoint.hasPrefix("wss://"),
              let version = value("protocolVersion"), version == "v1",
              let expiresRaw = value("pairingExpiresAt"),
              let expiresAt = date(from: expiresRaw), expiresAt > now else {
            return nil
        }
        let hostName = value("hostName") ?? serviceName ?? hostID
        let invitationVersion = value("invitationVersion").flatMap(Int.init) ?? 1
        return MCLDiscoveredHost(
            hostID: hostID,
            hostName: hostName,
            endpoint: endpoint,
            tlsFingerprint: value("tlsFingerprint"),
            protocolVersion: version,
            pairingNonce: value("pairingNonce") ?? "",
            expiresAt: expiresAt,
            version: invitationVersion,
            hostPublicKey: value("hostPublicKey"),
            secret: value("secret"),
            hostModel: value("hostModel"),
            harnessName: value("harnessName"),
            computerName: value("computerName")
        )
    }

    private nonisolated static func date(from string: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let value = plain.date(from: string) { return value }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string)
    }
}
