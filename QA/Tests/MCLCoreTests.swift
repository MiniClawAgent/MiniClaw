import XCTest
@testable import MiniClaw

final class MCLPairingCodecTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func invitation(expiresAt: Date? = nil, version: Int = MCLPairingInvitation.currentVersion) -> MCLPairingInvitation {
        MCLPairingInvitation(
            pairingID: "pair-1",
            hostID: "host-1",
            hostName: "My Mac",
            hostPublicKey: "AAAA",
            endpoint: "wss://192.168.1.2:42800/mcl/v1/link",
            secret: "secret",
            expiresAt: expiresAt ?? now.addingTimeInterval(120),
            version: version
        )
    }

    func testQRCodecRoundTrip() throws {
        let value = invitation()
        let text = try MCLPairingCodec.encode(value)
        XCTAssertTrue(text.hasPrefix("mcl://pair?d="))
        XCTAssertEqual(try MCLPairingCodec.decode(text, now: now), value)
    }

    func testExpiredInvitationIsRejected() throws {
        let text = try MCLPairingCodec.encode(invitation(expiresAt: now.addingTimeInterval(-1)))
        XCTAssertThrowsError(try MCLPairingCodec.decode(text, now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .expired)
        }
    }

    func testUnsupportedVersionIsRejected() throws {
        let text = try MCLPairingCodec.encode(invitation(version: 99))
        XCTAssertThrowsError(try MCLPairingCodec.decode(text, now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .unsupportedVersion)
        }
    }

    func testInvalidURIAndPayload() {
        XCTAssertThrowsError(try MCLPairingCodec.decode("https://example.com", now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .invalidURI)
        }
        XCTAssertThrowsError(try MCLPairingCodec.decode("mcl://pair?d=not-json", now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .invalidPayload)
        }
    }

    func testMakeInvitationHonorsMaximumTTL() throws {
        let ok = try MCLPairingCodec.makeInvitation(
            hostID: "host", hostName: "Mac", hostPublicKey: "key",
            endpoint: "ws://192.168.1.2:42800", now: now, ttl: 120
        )
        XCTAssertEqual(ok.expiresAt, now.addingTimeInterval(120))
        XCTAssertThrowsError(try MCLPairingCodec.makeInvitation(
            hostID: "host", hostName: "Mac", hostPublicKey: "key",
            endpoint: "ws://192.168.1.2:42800", now: now, ttl: 121
        )) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .invalidInvitation)
        }
    }

    func testRandomSecretsDiffer() {
        XCTAssertNotEqual(MCLPairingCodec.randomSecret(), MCLPairingCodec.randomSecret())
        XCTAssertEqual(MCLPairingCodec.randomSecret(byteCount: 16).count, 22)
    }
}

final class MCLCacheStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MCLCacheStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func snapshot(hostID: String = "host-1", version: Int = MCLSnapshot.currentSchemaVersion) -> MCLSnapshot {
        let running = MCLSessionSummary(id: "s1", title: "任务", relativeTime: "4天",
                                       isRunning: true, needsApproval: false)
        let workspace = MCLWorkspaceGroup(id: "w1", name: "项目", sessions: [running])
        let ungrouped = MCLSessionSummary(id: "s2", title: "聊天", relativeTime: "2天",
                                          isRunning: false, needsApproval: false)
        return MCLSnapshot(hostID: hostID, syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
                           workspaces: [workspace], ungroupedSessions: [ungrouped],
                           schemaVersion: version)
    }

    func testSaveLoadRoundTrip() throws {
        let store = MCLCacheStore(directory: directory)
        let value = snapshot()
        try store.save(value)
        XCTAssertEqual(store.load(hostID: "host-1"), value)
        XCTAssertNil(store.load(hostID: "other-host"))
    }

    func testRemoveHostKeepsOtherHost() throws {
        let store = MCLCacheStore(directory: directory)
        try store.save(snapshot(hostID: "host-1"))
        try store.save(snapshot(hostID: "host-2"))
        try store.remove(hostID: "host-1")
        XCTAssertNil(store.load(hostID: "host-1"))
        XCTAssertNotNil(store.load(hostID: "host-2"))
    }

    func testCorruptOrUnsupportedSchemaIsIgnored() throws {
        let store = MCLCacheStore(directory: directory)
        try store.save(snapshot())
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        try Data("not json".utf8).write(to: files[0])
        XCTAssertNil(store.load(hostID: "host-1"))

        let wrongVersion = MCLCacheStore(directory: directory.appendingPathComponent("v2"))
        try wrongVersion.save(snapshot(version: 99))
        XCTAssertNil(wrongVersion.load(hostID: "host-1"))
    }

    func testRemoveAllClearsMCLDirectoryOnly() throws {
        let store = MCLCacheStore(directory: directory)
        try store.save(snapshot())
        let sibling = directory.deletingLastPathComponent().appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: sibling)
        defer { try? FileManager.default.removeItem(at: sibling) }
        try store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
    }
}
