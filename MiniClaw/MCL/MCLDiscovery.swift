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
}

/// [MCL] M2 客户端发现：浏览 `_mcl._tcp`，只展示 TXT 中仍在有效期内的配对窗口。
/// 目前仅作发现/提示；真正配对仍需用户从 DSH 插件页复制邀请 JSON（含一次性 secret）。
@MainActor
final class MCLDiscovery: ObservableObject {
    static let shared = MCLDiscovery()

    @Published private(set) var hosts: [MCLDiscoveredHost] = []
    @Published private(set) var isBrowsing = false
    @Published private(set) var lastError: String?

    private var browser: NWBrowser?
    private var generation = 0
    private var pruneTimer: Timer?

    init() {}

    func start() {
        stop()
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

    func stop() {
        generation += 1
        pruneTimer?.invalidate()
        pruneTimer = nil
        browser?.cancel()
        browser = nil
        isBrowsing = false
        hosts = []
    }

    func pruneExpired(now: Date = Date()) {
        hosts = Self.activeHosts(from: hosts, now: now)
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
        return MCLDiscoveredHost(
            hostID: hostID,
            hostName: hostName,
            endpoint: endpoint,
            tlsFingerprint: value("tlsFingerprint"),
            protocolVersion: version,
            pairingNonce: value("pairingNonce") ?? "",
            expiresAt: expiresAt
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
