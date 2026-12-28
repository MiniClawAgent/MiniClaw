import Foundation

/// [MCL] DSH Host snapshot adapter 的 wire DTO（见 MCL/dsh-plugin/lib/lan-server.js
/// 与 `MiniClawLinkService.snapshot()`）。只解码普通 JSON，不依赖 DSH 类型。
struct MCLDSHSessionDTO: Codable, Equatable, Sendable {
    let sessionId: String
    let title: String?
    let displayTitle: String
    let updatedAt: Double?
    let running: Bool
    let pendingApproval: Bool?
    let pendingInput: [String]?
}

struct MCLDSHWorkspaceDTO: Codable, Equatable, Sendable {
    let workspaceId: String
    let name: String
    let sessions: [MCLDSHSessionDTO]
    let hiddenCount: Int?
    let hiddenReasons: [String: Int]?
}

struct MCLDSHSnapshotDTO: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let generatedAt: String?
    let localName: String?
    let harnessName: String?
    let agentName: String?
    let computerName: String?
    let deviceName: String?
    let protocolVersion: String?
    let workspaces: [MCLDSHWorkspaceDTO]
    let ungroupedSessions: [MCLDSHSessionDTO]
    let sessions: [MCLDSHSessionDTO]?

    static let supportedSchemaVersion = 1

    func makeSnapshot(hostID: String, modelName: String, now: Date = Date()) throws -> MCLSnapshot {
        guard schemaVersion == Self.supportedSchemaVersion else {
            throw MCLDSHSnapshotError.unsupportedSchemaVersion
        }
        let generated = Self.parseISO8601(generatedAt)
        let mappedWorkspaces = workspaces.map { workspace in
            MCLWorkspaceGroup(
                id: workspace.workspaceId,
                name: workspace.name,
                sessions: workspace.sessions.map { Self.sessionSummary($0, now: now) },
                hiddenCount: workspace.hiddenCount,
                hiddenReasons: workspace.hiddenReasons
            )
        }
        return MCLSnapshot(
            hostID: hostID,
            hostName: localName ?? hostID,
            modelName: modelName,
            syncedAt: generated ?? now,
            workspaces: mappedWorkspaces,
            ungroupedSessions: ungroupedSessions.map { Self.sessionSummary($0, now: now) },
            harnessName: harnessName,
            agentName: agentName,
            deviceName: deviceName ?? computerName
        )
    }

    private static func sessionSummary(_ dto: MCLDSHSessionDTO, now: Date) -> MCLSessionSummary {
        let date = dto.updatedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        return MCLSessionSummary(
            id: dto.sessionId,
            title: dto.displayTitle,
            relativeTime: date.map { Self.relativeTime(from: $0, now: now) } ?? "",
            isRunning: dto.running,
            needsApproval: dto.pendingApproval ?? false
        )
    }

    private static func relativeTime(from date: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return String(localized: "session_time_within_one_minute") }
        if elapsed < 3600 {
            return String(format: String(localized: "session_time_minutes_format"), Int64(max(1, elapsed / 60)))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = .current
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private static func parseISO8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}

enum MCLDSHSnapshotError: Error, Equatable {
    case unsupportedSchemaVersion
}
