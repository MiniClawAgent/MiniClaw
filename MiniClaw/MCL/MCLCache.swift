import Foundation
import CryptoKit

/// [MCL] 本地快照：只保存远程工作区/会话摘要，与本地 ChatSession/SessionManager 隔离。
struct MCLSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let hostID: String
    let hostName: String
    let modelName: String
    /// [MCL] Display identity from the Host snapshot (agent/harness + computer).
    let harnessName: String?
    let agentName: String?
    let deviceName: String?
    let syncedAt: Date
    let workspaces: [MCLWorkspaceGroup]
    let ungroupedSessions: [MCLSessionSummary]

    init(hostID: String, hostName: String = "", modelName: String = "", syncedAt: Date = Date(),
         workspaces: [MCLWorkspaceGroup], ungroupedSessions: [MCLSessionSummary],
         harnessName: String? = nil, agentName: String? = nil, deviceName: String? = nil,
         schemaVersion: Int = MCLSnapshot.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.hostID = hostID
        self.hostName = hostName
        self.modelName = modelName
        self.harnessName = harnessName
        self.agentName = agentName
        self.deviceName = deviceName
        self.syncedAt = syncedAt
        self.workspaces = workspaces
        self.ungroupedSessions = ungroupedSessions
    }
}

/// [MCL] 独立缓存仓库：Application Support/MCL/<sha256(hostID)>.json。
/// 不写本地会话数据库；删除目录即可清干净。M2/M3 的网络同步写入此仓库。
final class MCLCacheStore {
    let directory: URL

    init(directory: URL = MCLCacheStore.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("MCL", isDirectory: true)
    }

    func load(hostID: String) -> MCLSnapshot? {
        guard let data = try? Data(contentsOf: fileURL(hostID: hostID)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(MCLSnapshot.self, from: data),
              snapshot.schemaVersion == MCLSnapshot.currentSchemaVersion,
              snapshot.hostID == hostID else { return nil }
        return snapshot
    }

    func save(_ snapshot: MCLSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL(hostID: snapshot.hostID), options: .atomic)
    }

    func remove(hostID: String) throws {
        let url = fileURL(hostID: hostID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// 完全移除 MCL 的本地缓存（应用内“完全移除”时调用）。
    func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func fileURL(hostID: String) -> URL {
        let digest = SHA256.hash(data: Data(hostID.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined() + ".json"
        return directory.appendingPathComponent(name)
    }
}
