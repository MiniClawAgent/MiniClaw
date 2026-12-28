import XCTest
import CryptoKit
import Network
@testable import MiniClaw

final class MCLFeatureGateTests: XCTestCase {
    func testMCLDefaultsOffAndUsesDeveloperKey() {
        XCTAssertFalse(MCLFeature.defaultEnabled)
        XCTAssertEqual(MCLFeature.enabledKey, "dev.mcl.enabled")
        XCTAssertEqual(MCLHomeTab.allCases, [.local, .remote])
    }
}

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

    func testDecodeInvitationTextAcceptsHostJSONAndURI() throws {
        let value = invitation()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = String(decoding: try encoder.encode(value), as: UTF8.self)
        XCTAssertEqual(try MCLPairingCodec.decodeInvitationText(json, now: now), value)
        let uri = try MCLPairingCodec.encode(value)
        XCTAssertEqual(try MCLPairingCodec.decodeInvitationText(uri, now: now), value)
    }

    func testDecodeInvitationTextRejectsMalformedAndExpiredJSON() throws {
        XCTAssertThrowsError(try MCLPairingCodec.decodeInvitationText("not-json", now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .invalidPayload)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let expired = invitation(expiresAt: now.addingTimeInterval(-1))
        let json = String(decoding: try encoder.encode(expired), as: UTF8.self)
        XCTAssertThrowsError(try MCLPairingCodec.decodeInvitationText(json, now: now)) { error in
            XCTAssertEqual(error as? MCLPairingInvitationError, .expired)
        }
    }

    func testDecodeNodeGeneratedPairingQRURI() throws {
        let uri = "mcl://pair?d=eyJ2ZXJzaW9uIjoxLCJwYWlyaW5nSUQiOiJwYWlyLTEiLCJob3N0SUQiOiJob3N0LTEiLCJob3N0TmFtZSI6IlRlc3QgTWFjIiwiaG9zdFB1YmxpY0tleSI6Imhvc3QtcHVibGljLWtleSIsImVuZHBvaW50Ijoid3NzOi8vMTkyLjE2OC4xLjI6NDI4MDAvbWNsL3YxL2xpbmsiLCJzZWNyZXQiOiJvbmUtdGltZS1wYWlyaW5nLXNlY3JldCIsImV4cGlyZXNBdCI6IjIwMjYtMTItMjdUMTI6MDA6MDBaIiwidGxzRmluZ2VycHJpbnQiOiJhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhIn0"
        let now = Date(timeIntervalSince1970: 1_798_369_200) // 2026-12-27T11:00:00Z
        let value = try MCLPairingCodec.decodeInvitationText(uri, now: now)
        XCTAssertEqual(value.version, 1)
        XCTAssertEqual(value.pairingID, "pair-1")
        XCTAssertEqual(value.hostID, "host-1")
        XCTAssertEqual(value.hostName, "Test Mac")
        XCTAssertEqual(value.hostPublicKey, "host-public-key")
        XCTAssertEqual(value.endpoint, "wss://192.168.1.2:42800/mcl/v1/link")
        XCTAssertEqual(value.secret, "one-time-pairing-secret")
        XCTAssertEqual(value.expiresAt, Date(timeIntervalSince1970: 1_798_372_800))
        XCTAssertEqual(value.tlsFingerprint, String(repeating: "a", count: 64))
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

final class MCLProtocolTests: XCTestCase {
    func testEnvelopeRoundTrip() throws {
        let params: MCLJSONValue = .object([
            "sessionId": .string("s1"),
            "limit": .number(50),
            "includeTools": .bool(false),
            "afterSeq": .null,
            "tags": .array([.string("a"), .number(2)])
        ])
        let request = MCLEnvelope.request(id: "req-1", method: "sessions.history", params: params)
        let data = try JSONEncoder().encode(request)
        XCTAssertEqual(try JSONDecoder().decode(MCLEnvelope.self, from: data), request)

        let response = MCLEnvelope.response(id: "req-1", result: .object(["ok": .bool(true)]))
        XCTAssertEqual(try JSONDecoder().decode(MCLEnvelope.self, from: JSONEncoder().encode(response)), response)

        let event = MCLEnvelope.event("message.delta", seq: 12, data: .object(["delta": .string("hi")]))
        XCTAssertEqual(try JSONDecoder().decode(MCLEnvelope.self, from: JSONEncoder().encode(event)), event)
    }

    func testUnknownFieldsAreIgnored() throws {
        let json = #"{"v":1,"type":"req","id":"1","method":"sessions.list","params":{},"futureField":"ignored"}"#
        let decoded = try JSONDecoder().decode(MCLEnvelope.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.method, "sessions.list")
        XCTAssertEqual(decoded.params, .object([:]))
    }

    func testFailureCarriesStructuredError() {
        let value = MCLEnvelope.failure(
            id: "r", error: .init(code: "forbidden", message: "device revoked")
        )
        XCTAssertEqual(value.type, "res")
        XCTAssertEqual(value.ok, false)
        XCTAssertEqual(value.error?.code, "forbidden")
    }

    func testSequenceTrackerRejectsDuplicateAndGap() {
        var tracker = MCLSequenceTracker()
        XCTAssertEqual(tracker.consume(1), .accepted)
        XCTAssertEqual(tracker.consume(1), .duplicate)
        XCTAssertEqual(tracker.consume(3), .gap(expected: 2, received: 3))
        XCTAssertEqual(tracker.lastSeq, 1)
        XCTAssertEqual(tracker.consume(2), .accepted)
        XCTAssertEqual(tracker.consume(3), .accepted)
        tracker.reset(to: 10)
        XCTAssertEqual(tracker.consume(11), .accepted)
        XCTAssertEqual(tracker.consume(10), .duplicate)
    }
}

final class MCLPairKeyAgreementTests: XCTestCase {
    func testHostAndDeviceDeriveSamePairKey() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let hostKey = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-1", deviceID: "device-1", pairingID: "pair-1"
        )
        let deviceKey = try MCLPairKeyAgreement.derivePairKey(
            privateKey: device, peerPublicKey: host.publicKey,
            hostID: "host-1", deviceID: "device-1", pairingID: "pair-1"
        )
        XCTAssertEqual(hostKey, deviceKey)
        XCTAssertEqual(hostKey.count, 32)
    }

    func testPairKeyBindsPairingAndDeviceIdentity() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let base = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "h", deviceID: "d", pairingID: "p1"
        )
        let otherPair = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "h", deviceID: "d", pairingID: "p2"
        )
        let otherDevice = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "h", deviceID: "d2", pairingID: "p1"
        )
        XCTAssertNotEqual(base, otherPair)
        XCTAssertNotEqual(base, otherDevice)
    }

    func testPublicKeyBase64RoundTrip() throws {
        let key = Curve25519.KeyAgreement.PrivateKey().publicKey
        let encoded = MCLPairKeyAgreement.base64(key)
        XCTAssertEqual(MCLPairKeyAgreement.publicKey(base64: encoded)?.rawRepresentation, key.rawRepresentation)
        XCTAssertNil(MCLPairKeyAgreement.publicKey(base64: "not-a-key"))
    }

    func testFixedVectorMatchesNodeCrypto() throws {
        let hostRaw = Data((1...32).map { UInt8($0) })
        let deviceRaw = Data((33...64).map { UInt8($0) })
        let host = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hostRaw)
        let device = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: deviceRaw)
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(host.publicKey.rawRepresentation),
                       "07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c")
        XCTAssertEqual(hex(device.publicKey.rawRepresentation),
                       "5869aff450549732cbaaed5e5df9b30a6da31cb0e5742bad5ad4a1a768f1a67b")
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-1", deviceID: "device-1", pairingID: "pair-1"
        )
        XCTAssertEqual(hex(key), "54f8c3f990645c6e1adf96c15b5bd8dd32570d43fb6ec2ecae0bb0c890589f87")
    }
}

final class MCLPairingWindowTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fixture() throws -> (Curve25519.KeyAgreement.PrivateKey,
                                     Curve25519.KeyAgreement.PrivateKey,
                                     MCLPairingInvitation) {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let invitation = try MCLPairingCodec.makeInvitation(
            hostID: "host-1", hostName: "Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            endpoint: "wss://192.168.1.2:42800/mcl/v1/link",
            tlsFingerprint: "a1b2c3", now: now, ttl: 120
        )
        return (host, device, invitation)
    }

    private func request(_ invitation: MCLPairingInvitation,
                         device: Curve25519.KeyAgreement.PrivateKey) -> MCLPairingRequest {
        MCLPairingRequest(
            pairingID: invitation.pairingID, deviceID: "device-1", deviceName: "iPhone",
            devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            secret: invitation.secret
        )
    }

    func testAcceptThenMakeRecordMatchesDeviceKey() throws {
        let (host, device, invitation) = try fixture()
        let req = request(invitation, device: device)
        var window = MCLPairingWindow(invitation: invitation)
        try window.accept(req, now: now)
        let record = try window.makePairRecord(for: req, hostPrivateKey: host, now: now)
        XCTAssertEqual(record.pairID, invitation.pairingID)
        XCTAssertEqual(record.transportHints.lanEndpoints, [invitation.endpoint])
        XCTAssertEqual(record.transportHints.tlsFingerprint, "a1b2c3")
        let deviceKey = try MCLPairKeyAgreement.derivePairKey(
            privateKey: device, peerPublicKey: host.publicKey,
            hostID: invitation.hostID, deviceID: "device-1", pairingID: invitation.pairingID
        )
        XCTAssertEqual(record.pairKey, deviceKey)
        XCTAssertNoThrow(try record.validate())
        XCTAssertEqual(try JSONDecoder().decode(MCLPairRecord.self, from: JSONEncoder().encode(record)), record)
    }

    func testReplayAndWrongSecretRejected() throws {
        let (_, device, invitation) = try fixture()
        let req = request(invitation, device: device)
        var window = MCLPairingWindow(invitation: invitation)
        try window.accept(req, now: now)
        XCTAssertThrowsError(try window.accept(req, now: now)) { error in
            XCTAssertEqual(error as? MCLPairingWindowError, .alreadyUsed)
        }

        let wrongSecret = MCLPairingRequest(pairingID: req.pairingID, deviceID: req.deviceID,
                                            deviceName: req.deviceName, devicePublicKey: req.devicePublicKey,
                                            secret: "wrong")
        var fresh = MCLPairingWindow(invitation: invitation)
        XCTAssertThrowsError(try fresh.accept(wrongSecret, now: now)) { error in
            XCTAssertEqual(error as? MCLPairingWindowError, .wrongSecret)
        }
        let expiredNow = now.addingTimeInterval(121)
        XCTAssertThrowsError(try fresh.accept(req, now: expiredNow)) { error in
            XCTAssertEqual(error as? MCLPairingWindowError, .expired)
        }
    }

    func testClientAndHostProduceSamePairRecord() throws {
        let (host, device, invitation) = try fixture()
        let client = MCLPairingClient(deviceID: "device-1", deviceName: "iPhone", privateKey: device)
        let req = try client.makeRequest(for: invitation, now: now)
        var window = MCLPairingWindow(invitation: invitation)
        try window.accept(req, now: now)
        let hostRecord = try window.makePairRecord(for: req, hostPrivateKey: host, now: now)
        let clientRecord = try client.makePairRecord(for: invitation, now: now)
        XCTAssertEqual(hostRecord, clientRecord)
    }
}

@MainActor
final class MCLRuntimeStateTests: XCTestCase {
    override func tearDown() {
        MCLRuntimeState.shared.reset()
        super.tearDown()
    }

    func testApplySnapshotPopulatesRemoteHomeWithoutLocalSessions() {
        let state = MCLRuntimeState.shared
        state.reset()
        let session = MCLSessionSummary(id: "s1", title: "任务", relativeTime: "4天",
                                        isRunning: false, needsApproval: true)
        let snapshot = MCLSnapshot(
            hostID: "host-1", hostName: "我的 Mac", modelName: "DSH Model",
            workspaces: [MCLWorkspaceGroup(id: "w1", name: "项目", sessions: [session])],
            ungroupedSessions: [],
            harnessName: "DeepSeek Harness", agentName: "DeepSeek", deviceName: "MacBook Air"
        )
        state.apply(snapshot: snapshot, isOnline: false)
        XCTAssertEqual(state.headerAgentName, "DeepSeek")
        XCTAssertEqual(state.headerDeviceName, "MacBook Air")
        XCTAssertEqual(state.workspaces, snapshot.workspaces)
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
        state.reset()
        XCTAssertNil(state.selectedComputer)
        XCTAssertTrue(state.workspaces.isEmpty)
    }

    func testApplySameHostReplacesWithoutDuplicatingComputers() {
        let state = MCLRuntimeState.shared
        state.reset()
        let first = MCLSnapshot(hostID: "h", hostName: "Mac", modelName: "A", workspaces: [], ungroupedSessions: [])
        let second = MCLSnapshot(hostID: "h", hostName: "Mac 2", modelName: "B", workspaces: [], ungroupedSessions: [])
        state.apply(snapshot: first, isOnline: false)
        state.apply(snapshot: second, isOnline: true)
        XCTAssertEqual(state.computers.count, 1)
        XCTAssertEqual(state.selectedComputer?.name, "Mac 2")
        XCTAssertEqual(state.selectedComputer?.modelName, "B")
        XCTAssertEqual(state.selectedComputer?.isOnline, true)
    }

    func testSelectComputerRestoresEachSnapshotAndOnlineState() {
        let state = MCLRuntimeState.shared
        state.reset()
        let a = MCLSnapshot(
            hostID: "host-a", hostName: "A Mac", modelName: "M-A",
            workspaces: [MCLWorkspaceGroup(id: "wa", name: "WA", sessions: [
                MCLSessionSummary(id: "sa", title: "A任务", relativeTime: "1小时",
                                  isRunning: false, needsApproval: false),
            ])],
            ungroupedSessions: []
        )
        let b = MCLSnapshot(
            hostID: "host-b", hostName: "B Mac", modelName: "M-B",
            workspaces: [MCLWorkspaceGroup(id: "wb", name: "WB", sessions: [])],
            ungroupedSessions: [
                MCLSessionSummary(id: "ub", title: "B任务", relativeTime: "2小时",
                                  isRunning: true, needsApproval: false),
            ]
        )
        state.apply(snapshot: a, isOnline: true)
        state.apply(snapshot: b, isOnline: false)
        XCTAssertEqual(state.computers.count, 2)
        XCTAssertEqual(state.selectedComputerID, "host-b")
        XCTAssertEqual(state.ungroupedSessions.map(\.id), ["ub"])

        XCTAssertTrue(state.selectComputer("host-a"))
        XCTAssertEqual(state.selectedComputerID, "host-a")
        XCTAssertEqual(state.workspaces.map(\.id), ["wa"])
        XCTAssertTrue(state.ungroupedSessions.isEmpty)
        XCTAssertEqual(state.selectedComputer?.isOnline, true)

        XCTAssertTrue(state.selectComputer("host-b"))
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
        XCTAssertEqual(state.ungroupedSessions.map(\.id), ["ub"])
        XCTAssertFalse(state.selectComputer("missing"))
        XCTAssertEqual(state.selectedComputerID, "host-b")
    }

    func testSearchRemoteFiltersTitlesAcrossGroupsAndUngrouped() {
        let state = MCLRuntimeState.shared
        state.reset()
        let snapshot = MCLSnapshot(
            hostID: "host", hostName: "Mac", modelName: "M",
            workspaces: [
                MCLWorkspaceGroup(id: "w1", name: "项目", sessions: [
                    MCLSessionSummary(id: "s1", title: "Alpha 修复", relativeTime: "1小时",
                                      isRunning: false, needsApproval: false),
                    MCLSessionSummary(id: "s2", title: "Beta 清理", relativeTime: "2小时",
                                      isRunning: false, needsApproval: false),
                ]),
                MCLWorkspaceGroup(id: "w2", name: "其他", sessions: [
                    MCLSessionSummary(id: "s4", title: "Gamma", relativeTime: "3小时",
                                      isRunning: false, needsApproval: false),
                ]),
            ],
            ungroupedSessions: [
                MCLSessionSummary(id: "s3", title: "ALPHA note", relativeTime: "4小时",
                                  isRunning: false, needsApproval: true),
            ]
        )
        state.apply(snapshot: snapshot, isOnline: true)

        let all = state.searchRemote("   ")
        XCTAssertEqual(all.workspaces.count, 2)
        XCTAssertEqual(all.ungroupedSessions.count, 1)

        let alpha = state.searchRemote("alpha")
        XCTAssertEqual(alpha.workspaces.map(\.id), ["w1"])
        XCTAssertEqual(alpha.workspaces.first?.sessions.map(\.id), ["s1"])
        XCTAssertEqual(alpha.ungroupedSessions.map(\.id), ["s3"])

        XCTAssertTrue(state.searchRemote("zzz").isEmpty)
        XCTAssertEqual(state.workspaces.count, 2)
    }

    func testRemoveComputerSelectsRemainingAndClearsLast() {
        let state = MCLRuntimeState.shared
        state.reset()
        let a = MCLSnapshot(
            hostID: "host-a", hostName: "A", modelName: "M",
            workspaces: [MCLWorkspaceGroup(id: "wa", name: "WA", sessions: [])],
            ungroupedSessions: []
        )
        let b = MCLSnapshot(
            hostID: "host-b", hostName: "B", modelName: "M",
            workspaces: [MCLWorkspaceGroup(id: "wb", name: "WB", sessions: [])],
            ungroupedSessions: []
        )
        state.apply(snapshot: a, isOnline: true)
        state.apply(snapshot: b, isOnline: true)
        XCTAssertTrue(state.removeComputer("host-b"))
        XCTAssertEqual(state.computers.map(\.id), ["host-a"])
        XCTAssertEqual(state.selectedComputerID, "host-a")
        XCTAssertEqual(state.workspaces.map(\.id), ["wa"])
        XCTAssertTrue(state.removeComputer("host-a"))
        XCTAssertTrue(state.computers.isEmpty)
        XCTAssertNil(state.selectedComputerID)
        XCTAssertTrue(state.workspaces.isEmpty)
        XCTAssertFalse(state.removeComputer("missing"))
    }

    func testHasActiveRemoteTaskFromRunningOrApprovalSessions() {
        let state = MCLRuntimeState.shared
        state.reset()
        let idle = MCLSnapshot(
            hostID: "h", hostName: "Mac", modelName: "M",
            workspaces: [MCLWorkspaceGroup(id: "w", name: "W", sessions: [
                MCLSessionSummary(id: "s1", title: "空闲", relativeTime: "1小时",
                                  isRunning: false, needsApproval: false),
            ])],
            ungroupedSessions: []
        )
        state.apply(snapshot: idle, isOnline: true)
        XCTAssertFalse(state.hasActiveRemoteTask)

        let running = MCLSnapshot(
            hostID: "h", hostName: "Mac", modelName: "M",
            workspaces: [MCLWorkspaceGroup(id: "w", name: "W", sessions: [
                MCLSessionSummary(id: "s2", title: "运行中", relativeTime: "1分钟",
                                  isRunning: true, needsApproval: false),
            ])],
            ungroupedSessions: []
        )
        state.apply(snapshot: running, isOnline: true)
        XCTAssertTrue(state.hasActiveRemoteTask)

        let approval = MCLSnapshot(
            hostID: "h", hostName: "Mac", modelName: "M",
            workspaces: [],
            ungroupedSessions: [
                MCLSessionSummary(id: "s3", title: "待审批", relativeTime: "1分钟",
                                  isRunning: false, needsApproval: true),
            ]
        )
        state.apply(snapshot: approval, isOnline: true)
        XCTAssertTrue(state.hasActiveRemoteTask)
    }
}

final class MCLPairRecordStoreTests: XCTestCase {
    private func record(hostID: String, createdAt: TimeInterval) throws -> MCLPairRecord {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: hostID, deviceID: "d", pairingID: "p-\(hostID)"
        )
        return MCLPairRecord(
            pairID: "p-\(hostID)", hostID: hostID, hostName: hostID,
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "d", devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key, createdAt: Date(timeIntervalSince1970: createdAt)
        )
    }

    func testKeychainSaveLoadRemoveUsesIsolatedService() throws {
        let service = "com.neartop.miniclaw.mcl.test." + UUID().uuidString
        let store = MCLPairRecordStore(service: service)
        defer { try? store.removeAll() }

        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "h", deviceID: "d", pairingID: "p"
        )
        let record = MCLPairRecord(
            pairID: "p", hostID: "h", hostName: "Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "d", devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key, createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save(record)
        XCTAssertEqual(try store.load(hostID: "h"), record)
        try store.remove(hostID: "h")
        XCTAssertNil(try store.load(hostID: "h"))
        try store.remove(hostID: "h") // idempotent
    }

    func testLoadAllSortsByCreatedAtDescending() throws {
        let service = "com.neartop.miniclaw.mcl.test." + UUID().uuidString
        let store = MCLPairRecordStore(service: service)
        defer { try? store.removeAll() }
        let older = try record(hostID: "h1", createdAt: 1_800_000_000)
        let newer = try record(hostID: "h2", createdAt: 1_800_000_100)
        try store.save(older)
        try store.save(newer)
        let loaded = try store.loadAll()
        XCTAssertEqual(loaded.map(\.hostID), ["h2", "h1"])
    }

    func testUpdatingLanEndpointKeepsPairIdentityAndPairKey() throws {
        let base = try record(hostID: "h", createdAt: 1_800_000_000)
        let updated = base.updatingLanEndpoint(
            "wss://MacBook-Air-1221.local:42800/mcl/v1/link",
            tlsFingerprint: String(repeating: "b", count: 64)
        )
        XCTAssertEqual(updated.transportHints.lanEndpoints,
                       ["wss://MacBook-Air-1221.local:42800/mcl/v1/link"])
        XCTAssertEqual(updated.transportHints.tlsFingerprint, String(repeating: "b", count: 64))
        XCTAssertEqual(updated.pairID, base.pairID)
        XCTAssertEqual(updated.hostID, base.hostID)
        XCTAssertEqual(updated.pairKey, base.pairKey)
        XCTAssertEqual(updated.devicePublicKey, base.devicePublicKey)
    }
}

final class MCLConnectionPolicyTests: XCTestCase {
    func testBackoffGrowsAndCaps() {
        let policy = MCLBackoffPolicy(initialDelay: 0.5, multiplier: 2, maximumDelay: 30, jitterFraction: 0.2)
        XCTAssertEqual(policy.delay(forAttempt: 0), 0)
        XCTAssertEqual(policy.delay(forAttempt: 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 2), 1.0, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 3), 2.0, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 7), 30.0, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 100), 30.0, accuracy: 0.0001)
    }

    func testBackoffJitterStaysInBand() {
        let policy = MCLBackoffPolicy(initialDelay: 1, multiplier: 2, maximumDelay: 30, jitterFraction: 0.2)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 0), 0.8, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 1), 1.2, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: -5), 0.8, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 5), 1.2, accuracy: 0.0001)
    }

    func testHeartbeatMissesMarkOffline() {
        let policy = MCLHeartbeatPolicy(interval: 15, missedPongLimit: 2)
        XCTAssertFalse(policy.isOffline(afterMissedPongs: 0))
        XCTAssertFalse(policy.isOffline(afterMissedPongs: 1))
        XCTAssertTrue(policy.isOffline(afterMissedPongs: 2))
        XCTAssertEqual(MCLConnectionState.reconnecting(attempt: 3), .reconnecting(attempt: 3))
        XCTAssertNotEqual(MCLConnectionState.connected, .offline)
    }

    func testConnectionPhaseBusyOnlyWhilePairingOrRefreshing() {
        XCTAssertTrue(MCLConnectionPhase.pairing.isBusy)
        XCTAssertTrue(MCLConnectionPhase.refreshing.isBusy)
        XCTAssertFalse(MCLConnectionPhase.connected.isBusy)
        XCTAssertFalse(MCLConnectionPhase.reconnecting.isBusy)
        XCTAssertFalse(MCLConnectionPhase.offline.isBusy)
        XCTAssertFalse(MCLConnectionPhase.failed.isBusy)
    }

    func testRemoteConnectionDotStates() {
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .idle, hasError: false, hasActiveTask: false), .disconnected)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .offline, hasError: false, hasActiveTask: false), .disconnected)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .reconnecting, hasError: false, hasActiveTask: false), .disconnected)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .connected, hasError: false, hasActiveTask: false), .idle)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .connected, hasError: false, hasActiveTask: true), .busy)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .failed, hasError: false, hasActiveTask: false), .error)
        XCTAssertEqual(MCLRemoteConnectionDot.state(
            phase: .connected, hasError: true, hasActiveTask: true), .error)
    }
}

final class MCLDSHSnapshotTests: XCTestCase {
    private let json = #"""
    {
      "schemaVersion": 1,
      "generatedAt": "2026-12-27T18:00:00.000Z",
      "localName": "Test Mac",
      "protocolVersion": "v1",
      "workspaces": [{
        "workspaceId": "ws-1",
        "name": "Alpha",
        "sessions": [{
          "sessionId": "s1", "title": "Alpha work", "displayTitle": "Alpha work",
          "updatedAt": 1798370000000, "running": true,
          "pendingApproval": true, "pendingInput": ["approval"]
        }]
      }],
      "sessions": [],
      "ungroupedSessions": [{
        "sessionId": "s2", "title": null, "displayTitle": "loose-cwd",
        "updatedAt": 1798370000000, "running": false,
        "pendingApproval": null, "pendingInput": null
      }],
      "counts": { "workspaces": 1, "sessions": 2, "ungroupedSessions": 1 },
      "diagnostics": { "excluded": {}, "pendingStateUnavailable": 1 }
    }
    """#

    func testDecodeDSHSnapshotIntoMCLSnapshot() throws {
        let dto = try JSONDecoder().decode(MCLDSHSnapshotDTO.self, from: Data(json.utf8))
        let now = Date(timeIntervalSince1970: 1798377200) // 2 hours after updatedAt
        let snapshot = try dto.makeSnapshot(hostID: "host-1", modelName: "DeepSeek-V4", now: now)
        XCTAssertEqual(dto.schemaVersion, 1)
        XCTAssertEqual(snapshot.hostID, "host-1")
        XCTAssertEqual(snapshot.hostName, "Test Mac")
        XCTAssertEqual(snapshot.modelName, "DeepSeek-V4")
        XCTAssertEqual(snapshot.workspaces.count, 1)
        XCTAssertEqual(snapshot.workspaces[0].id, "ws-1")
        XCTAssertEqual(snapshot.workspaces[0].name, "Alpha")
        XCTAssertEqual(snapshot.workspaces[0].sessions[0].id, "s1")
        XCTAssertEqual(snapshot.workspaces[0].sessions[0].title, "Alpha work")
        XCTAssertTrue(snapshot.workspaces[0].sessions[0].isRunning)
        XCTAssertTrue(snapshot.workspaces[0].sessions[0].needsApproval)
        XCTAssertFalse(snapshot.workspaces[0].sessions[0].relativeTime.isEmpty)
        XCTAssertEqual(snapshot.ungroupedSessions[0].id, "s2")
        XCTAssertEqual(snapshot.ungroupedSessions[0].title, "loose-cwd")
        XCTAssertFalse(snapshot.ungroupedSessions[0].needsApproval)
    }

    func testUnsupportedSnapshotSchemaRejected() throws {
        var value = try JSONDecoder().decode(MCLDSHSnapshotDTO.self, from: Data(json.utf8))
        value = MCLDSHSnapshotDTO(
            schemaVersion: 99, generatedAt: value.generatedAt, localName: value.localName,
            harnessName: value.harnessName, agentName: value.agentName,
            computerName: value.computerName, deviceName: value.deviceName,
            protocolVersion: value.protocolVersion, workspaces: value.workspaces,
            ungroupedSessions: value.ungroupedSessions, sessions: value.sessions
        )
        XCTAssertThrowsError(try value.makeSnapshot(hostID: "h", modelName: "m")) { error in
            XCTAssertEqual(error as? MCLDSHSnapshotError, .unsupportedSchemaVersion)
        }
    }
}

final class MCLClientTransportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPairCompleteURLMapsSecureEndpoint() throws {
        let invitation = MCLPairingInvitation(
            hostID: "h", hostName: "Mac", hostPublicKey: "key",
            endpoint: "wss://192.168.1.2:42800/mcl/v1/link?x=1#frag",
            secret: "s", expiresAt: now.addingTimeInterval(60), tlsFingerprint: String(repeating: "a", count: 64)
        )
        let url = try MCLClientTransport.pairCompleteURL(for: invitation)
        XCTAssertEqual(url.absoluteString, "https://192.168.1.2:42800/mcl/v1/pair/complete")
        let bad = MCLPairingInvitation(
            hostID: "h", hostName: "Mac", hostPublicKey: "key",
            endpoint: "http://192.168.1.2:42800/mcl/v1/link", secret: "s",
            expiresAt: now.addingTimeInterval(60)
        )
        XCTAssertThrowsError(try MCLClientTransport.pairCompleteURL(for: bad)) { error in
            XCTAssertEqual(error as? MCLClientTransportError, .invalidEndpoint)
        }
    }

    func testChallengeMACMatchesNode() throws {
        let host = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((1...32).map { UInt8($0) }))
        let device = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((33...64).map { UInt8($0) }))
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-1", deviceID: "device-1", pairingID: "pair-1"
        )
        XCTAssertEqual(MCLClientTransport.challengeMAC(nonce: "test-nonce", pairKey: key),
                       "k2_CylqbjQRu3nnJ-ahUwWXPe6XQqtc10fHmGAvXK98")
    }

    func testFingerprintNormalization() {
        let value = "AA:bb:CC:00".lowercased().replacingOccurrences(of: ":", with: "")
        XCTAssertEqual(MCLTLSPinDelegate.normalize("AA:bb:CC:00"), value)
    }

    func testCompletePairingRejectsMissingFingerprintBeforeNetwork() async {
        let invitation = MCLPairingInvitation(
            hostID: "h", hostName: "Mac", hostPublicKey: "key",
            endpoint: "wss://127.0.0.1:1/mcl/v1/link", secret: "s",
            expiresAt: now.addingTimeInterval(60)
        )
        let client = MCLPairingClient(deviceID: "d", deviceName: "iPhone")
        let transport = MCLClientTransport()
        do {
            _ = try await transport.completePairing(invitation: invitation, client: client, now: now)
            XCTFail("expected missing fingerprint")
        } catch {
            XCTAssertEqual(error as? MCLClientTransportError, .missingTLSFingerprint)
        }
    }

    func testSnapshotResponseMapsToSnapshot() throws {
        let json = #"{"schemaVersion":1,"generatedAt":"2026-12-27T18:00:00.000Z","localName":"Remote Mac","protocolVersion":"v1","workspaces":[],"ungroupedSessions":[]}"#
        let result = try JSONDecoder().decode(MCLJSONValue.self, from: Data(json.utf8))
        let response = MCLEnvelope.response(id: "r", result: result)
        let snapshot = try MCLClientTransport.snapshot(
            from: response, hostID: "host-1", modelName: "DeepSeek-V4", now: now
        )
        XCTAssertEqual(snapshot.hostName, "Remote Mac")
        XCTAssertEqual(snapshot.modelName, "DeepSeek-V4")
        XCTAssertTrue(snapshot.workspaces.isEmpty)
    }

    func testSnapshotResponseFailureThrowsServerError() {
        let response = MCLEnvelope.failure(
            id: "r", error: MCLProtocolErrorPayload(code: "denied", message: "no")
        )
        XCTAssertThrowsError(try MCLClientTransport.snapshot(
            from: response, hostID: "h", modelName: "m", now: now
        )) { error in
            XCTAssertEqual(error as? MCLClientTransportError,
                           .serverError(MCLProtocolErrorPayload(code: "denied", message: "no")))
        }
    }

    func testProtocolPingWithoutConnectionThrowsNotConnected() async {
        let transport = MCLClientTransport()
        do {
            try await transport.protocolPing(timeout: 0.1)
            XCTFail("expected notConnected")
        } catch {
            XCTAssertEqual(error as? MCLClientTransportError, .notConnected)
        }
    }
}

@MainActor
final class MCLSnapshotCacheApplyTests: XCTestCase {
    func testCacheApplyAndRestoreCachedOffline() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MCLSnapshotCacheApplyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MCLCacheStore(directory: dir)
        let state = MCLRuntimeState.shared
        state.reset()
        defer { state.reset() }
        let session = MCLSessionSummary(id: "s1", title: "任务", relativeTime: "2小时",
                                        isRunning: false, needsApproval: true)
        let snapshot = MCLSnapshot(
            hostID: "host-1", hostName: "Remote Mac", modelName: "DeepSeek-V4",
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
            workspaces: [MCLWorkspaceGroup(id: "w1", name: "项目", sessions: [session])],
            ungroupedSessions: [],
            harnessName: "DeepSeek Harness", agentName: "DeepSeek", deviceName: "MacBook Air"
        )
        try state.apply(snapshot: snapshot, cacheStore: cache, isOnline: true)
        XCTAssertEqual(state.headerAgentName, "DeepSeek")
        XCTAssertEqual(state.headerDeviceName, "MacBook Air")
        XCTAssertEqual(cache.load(hostID: "host-1"), snapshot)
        XCTAssertEqual(state.selectedComputer?.isOnline, true)

        state.reset()
        let sync = MCLSnapshotSync(transport: MCLClientTransport(), cacheStore: cache)
        XCTAssertTrue(sync.restoreCached(hostID: "host-1"))
        XCTAssertEqual(state.headerDeviceName, "MacBook Air")
        XCTAssertEqual(state.headerAgentName, "DeepSeek")
        XCTAssertEqual(state.workspaces, snapshot.workspaces)
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
        XCTAssertFalse(sync.restoreCached(hostID: "other-host"))
    }
}

@MainActor
final class MCLConnectionControllerTests: XCTestCase {
    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MCLConnectionControllerTests-\(UUID().uuidString)", isDirectory: true)
    }

    func testPairRejectsMalformedInvitationWithoutRecord() async throws {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let controller = MCLConnectionController(
            cacheStore: MCLCacheStore(directory: dir), recordStore: store,
            runtime: .shared
        )
        let ok = await controller.pair(
            invitationText: "not a pairing invitation",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertFalse(ok)
        XCTAssertEqual(controller.phase, .failed)
        XCTAssertNotNil(controller.statusDetail)
        XCTAssertFalse(controller.hasActiveRecord)
        XCTAssertTrue(try store.loadAll().isEmpty)
    }

    func testRefreshWithoutRecordFailsSafely() async {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let controller = MCLConnectionController(
            cacheStore: MCLCacheStore(directory: dir), recordStore: store,
            runtime: .shared
        )
        let ok = await controller.refresh()
        XCTAssertFalse(ok)
        XCTAssertEqual(controller.phase, .failed)
        XCTAssertFalse(controller.hasActiveRecord)
        XCTAssertTrue(controller.statusDetail?.isEmpty == false)
    }

    func testRestoreCachedComputersLoadsKeychainRecordAndOfflineSnapshot() throws {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let state = MCLRuntimeState.shared
        state.reset()

        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-restore", deviceID: "device-restore", pairingID: "pair-restore"
        )
        let record = MCLPairRecord(
            pairID: "pair-restore", hostID: "host-restore", hostName: "离线 Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "device-restore",
            devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key,
            transportHints: MCLTransportHints(
                lanEndpoints: ["wss://127.0.0.1:1/mcl/v1/link"],
                tlsFingerprint: String(repeating: "a", count: 64)
            ),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save(record)

        let snapshot = MCLSnapshot(
            hostID: "host-restore", hostName: "离线 Mac", modelName: "—",
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
            workspaces: [MCLWorkspaceGroup(id: "w-cache", name: "缓存项目", sessions: [
                MCLSessionSummary(id: "s-cache", title: "离线任务", relativeTime: "1小时",
                                  isRunning: false, needsApproval: false),
            ])],
            ungroupedSessions: []
        )
        let cache = MCLCacheStore(directory: dir)
        try cache.save(snapshot)

        let controller = MCLConnectionController(cacheStore: cache, recordStore: store, runtime: state)
        controller.restoreCachedComputers()

        XCTAssertEqual(controller.phase, .offline)
        XCTAssertEqual(controller.activeHostID, "host-restore")
        XCTAssertEqual(state.selectedComputerID, "host-restore")
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
        XCTAssertEqual(state.workspaces, snapshot.workspaces)
        XCTAssertEqual(controller.statusDetail, nil)
    }

    func testReconnectIfOfflineStartsAutoLoopAndDisconnectStopsIt() throws {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let state = MCLRuntimeState.shared
        state.reset()

        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-reconnect", deviceID: "device-reconnect", pairingID: "pair-reconnect"
        )
        let record = MCLPairRecord(
            pairID: "pair-reconnect", hostID: "host-reconnect", hostName: "重连 Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "device-reconnect",
            devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key,
            transportHints: MCLTransportHints(
                lanEndpoints: ["wss://127.0.0.1:1/mcl/v1/link"],
                tlsFingerprint: String(repeating: "b", count: 64)
            ),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save(record)
        let cache = MCLCacheStore(directory: dir)
        try cache.save(MCLSnapshot(
            hostID: "host-reconnect", hostName: "重连 Mac", modelName: "—",
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
            workspaces: [], ungroupedSessions: []
        ))
        let controller = MCLConnectionController(cacheStore: cache, recordStore: store, runtime: state)
        controller.restoreCachedComputers()
        XCTAssertEqual(controller.phase, .offline)
        XCTAssertFalse(state.selectedComputer?.isOnline ?? true)

        controller.reconnectIfOffline()
        XCTAssertEqual(controller.phase, .reconnecting)
        XCTAssertNil(controller.statusDetail)

        controller.disconnect()
        XCTAssertEqual(controller.phase, .offline)
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
    }

    func testActivateFromStorageRestoresCacheAndStartsReconnectOnAppLaunch() throws {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let state = MCLRuntimeState.shared
        state.reset()

        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-launch", deviceID: "device-launch", pairingID: "pair-launch"
        )
        let record = MCLPairRecord(
            pairID: "pair-launch", hostID: "host-launch", hostName: "启动 Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "device-launch",
            devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key,
            transportHints: MCLTransportHints(
                lanEndpoints: ["wss://127.0.0.1:1/mcl/v1/link"],
                tlsFingerprint: String(repeating: "c", count: 64)
            ),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save(record)
        let cache = MCLCacheStore(directory: dir)
        let snapshot = MCLSnapshot(
            hostID: "host-launch", hostName: "启动 Mac", modelName: "—",
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
            workspaces: [MCLWorkspaceGroup(id: "w-launch", name: "启动缓存", sessions: [
                MCLSessionSummary(id: "s-launch", title: "退出前会话", relativeTime: "1分钟",
                                  isRunning: false, needsApproval: false),
            ])],
            ungroupedSessions: []
        )
        try cache.save(snapshot)

        let controller = MCLConnectionController(cacheStore: cache, recordStore: store, runtime: state)
        controller.activateFromStorage()

        XCTAssertEqual(controller.pairedDevices.map(\.hostID), ["host-launch"])
        XCTAssertEqual(controller.phase, .reconnecting)
        XCTAssertEqual(controller.activeHostID, "host-launch")
        XCTAssertEqual(state.selectedComputerID, "host-launch")
        XCTAssertEqual(state.selectedComputer?.isOnline, false)
        XCTAssertEqual(state.workspaces, snapshot.workspaces)
        XCTAssertEqual(state.workspaces.first?.sessions.first?.title, "退出前会话")

        controller.disconnect()
        XCTAssertEqual(controller.phase, .offline)
    }

    func testIgnorePairingRemovesPhoneRecordCacheAndComputer() throws {
        let dir = tempDirectory()
        let store = MCLPairRecordStore(service: "com.neartop.miniclaw.mcl.test." + UUID().uuidString)
        defer {
            try? store.removeAll()
            try? FileManager.default.removeItem(at: dir)
            MCLRuntimeState.shared.reset()
        }
        let state = MCLRuntimeState.shared
        state.reset()
        let host = Curve25519.KeyAgreement.PrivateKey()
        let device = Curve25519.KeyAgreement.PrivateKey()
        let key = try MCLPairKeyAgreement.derivePairKey(
            privateKey: host, peerPublicKey: device.publicKey,
            hostID: "host-ignore", deviceID: "device-ignore", pairingID: "pair-ignore"
        )
        let record = MCLPairRecord(
            pairID: "pair-ignore", hostID: "host-ignore", hostName: "忽略 Mac",
            hostPublicKey: MCLPairKeyAgreement.base64(host.publicKey),
            deviceID: "device-ignore",
            devicePublicKey: MCLPairKeyAgreement.base64(device.publicKey),
            pairKey: key,
            transportHints: MCLTransportHints(
                lanEndpoints: ["wss://127.0.0.1:1/mcl/v1/link"],
                tlsFingerprint: String(repeating: "c", count: 64)
            ),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save(record)
        let cache = MCLCacheStore(directory: dir)
        try cache.save(MCLSnapshot(
            hostID: "host-ignore", hostName: "忽略 Mac", modelName: "—",
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000),
            workspaces: [], ungroupedSessions: []
        ))
        let controller = MCLConnectionController(cacheStore: cache, recordStore: store, runtime: state)
        controller.restoreCachedComputers()
        controller.refreshPairedDevices()
        XCTAssertEqual(controller.pairedDevices.map(\.hostID), ["host-ignore"])
        XCTAssertEqual(controller.pairedDevices.first?.hostName, "忽略 Mac")
        XCTAssertEqual(controller.pairedDevices.first?.endpoint, "wss://127.0.0.1:1/mcl/v1/link")

        controller.ignorePairing(hostID: "host-ignore")
        XCTAssertNil(try store.load(hostID: "host-ignore"))
        XCTAssertNil(cache.load(hostID: "host-ignore"))
        XCTAssertTrue(state.computers.isEmpty)
        XCTAssertNil(state.selectedComputerID)
        XCTAssertTrue(controller.pairedDevices.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.activeHostID)
    }
}

final class MCLDiscoveryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func txt(overrides: [String: String] = [:]) -> NWTXTRecord {
        var values: [String: String] = [
            "hostId": "host-mdns",
            "protocolVersion": "v1",
            "hostName": "附近 Mac",
            "computerName": "MacBook-Air",
            "endpoint": "wss://192.168.1.9:42800/mcl/v1/link",
            "hostModel": "MacBook Air",
            "harnessName": "DeepSeek Harness",
            "hostPublicKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "tlsFingerprint": String(repeating: "a", count: 64),
            "pairingNonce": "pair-nonce",
            "pairingExpiresAt": "2027-01-15T08:01:00Z",
            "secret": "one-time-secret",
        ]
        values.merge(overrides) { _, new in new }
        return NWTXTRecord(values)
    }

    func testParseValidDiscoveryTXT() throws {
        let host = try XCTUnwrap(MCLDiscovery.host(
            serviceName: "Fallback (MCL)", txt: txt(), now: now
        ))
        XCTAssertEqual(host.id, "host-mdns")
        XCTAssertEqual(host.hostName, "附近 Mac")
        XCTAssertEqual(host.endpoint, "wss://192.168.1.9:42800/mcl/v1/link")
        XCTAssertEqual(host.protocolVersion, "v1")
        XCTAssertEqual(host.pairingNonce, "pair-nonce")
        XCTAssertEqual(host.expiresAt, now.addingTimeInterval(60))
        XCTAssertEqual(host.tlsFingerprint, String(repeating: "a", count: 64))
        XCTAssertEqual(host.hostModel, "MacBook Air")
        XCTAssertEqual(host.harnessName, "DeepSeek Harness")
        XCTAssertEqual(host.computerName, "MacBook-Air")
        XCTAssertEqual(host.displayHarnessName, "DeepSeek Harness")
        XCTAssertEqual(host.displayComputerName, "MacBook-Air")
        XCTAssertEqual(host.iconSymbol, "macbook")
        XCTAssertTrue(host.canOneClickPair)
        let invitation = try XCTUnwrap(host.invitation)
        XCTAssertEqual(invitation.hostID, host.hostID)
        XCTAssertEqual(invitation.hostName, host.hostName)
        XCTAssertEqual(invitation.endpoint, host.endpoint)
        XCTAssertEqual(invitation.secret, "one-time-secret")
        XCTAssertEqual(invitation.hostPublicKey, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
        XCTAssertEqual(invitation.tlsFingerprint, host.tlsFingerprint)
        XCTAssertEqual(invitation.pairingID, host.pairingNonce)
    }

    func testParseDiscoveryOnlyPresenceTXT() throws {
        let fingerprint = String(repeating: "b", count: 64)
        let presence = try XCTUnwrap(MCLDiscovery.presence(from: NWTXTRecord([
            "discoveryOnly": "1",
            "hostId": "host-presence",
            "protocolVersion": "v1",
            "endpoint": "wss://MacBook-Air-1221.local:42800/mcl/v1/link",
            "tlsFingerprint": fingerprint,
        ])))
        XCTAssertEqual(presence.hostID, "host-presence")
        XCTAssertEqual(presence.endpoint, "wss://MacBook-Air-1221.local:42800/mcl/v1/link")
        XCTAssertEqual(presence.tlsFingerprint, fingerprint)
        XCTAssertNil(MCLDiscovery.presence(from: NWTXTRecord([
            "hostId": "host-presence",
            "protocolVersion": "v1",
            "endpoint": "wss://MacBook-Air-1221.local:42800/mcl/v1/link",
            "tlsFingerprint": fingerprint,
        ])))
        XCTAssertNil(MCLDiscovery.presence(from: NWTXTRecord([
            "discoveryOnly": "1",
            "hostId": "host-presence",
            "protocolVersion": "v1",
            "endpoint": "wss://MacBook-Air-1221.local:42800/mcl/v1/link",
            "tlsFingerprint": "short",
        ])))
    }

    func testParseDiscoveryFallsBackToServiceNameWhenHostNameMissing() throws {
        let record = txt(overrides: ["hostName": "   "])
        let host = try XCTUnwrap(MCLDiscovery.host(
            serviceName: "Fallback Mac (MCL)", txt: record, now: now
        ))
        XCTAssertEqual(host.hostName, "Fallback Mac (MCL)")
    }

    func testDiscoveryWithoutPairingSecretCannotOneClickPair() throws {
        let host = try XCTUnwrap(MCLDiscovery.host(
            serviceName: "No secret", txt: txt(overrides: ["secret": ""]), now: now
        ))
        XCTAssertFalse(host.canOneClickPair)
        XCTAssertNil(host.invitation)
    }

    func testParseDiscoveryRejectsExpiredOrMalformedRecords() {
        XCTAssertNil(MCLDiscovery.host(
            serviceName: "Expired", txt: txt(overrides: ["pairingExpiresAt": "2027-01-15T07:59:59Z"]), now: now
        ))
        XCTAssertNil(MCLDiscovery.host(
            serviceName: "Bad endpoint", txt: txt(overrides: ["endpoint": "http://192.168.1.9:42800"]), now: now
        ))
        XCTAssertNil(MCLDiscovery.host(
            serviceName: "Wrong version", txt: txt(overrides: ["protocolVersion": "v2"]), now: now
        ))
        let missingHostID = NWTXTRecord([
            "protocolVersion": "v1", "endpoint": "wss://192.168.1.9:42800/mcl/v1/link",
            "pairingExpiresAt": "2027-01-15T08:01:00Z",
        ])
        XCTAssertNil(MCLDiscovery.host(serviceName: "No host id", txt: missingHostID, now: now))
        let missingExpiry = NWTXTRecord([
            "hostId": "host", "protocolVersion": "v1",
            "endpoint": "wss://192.168.1.9:42800/mcl/v1/link",
        ])
        XCTAssertNil(MCLDiscovery.host(serviceName: "No expiry", txt: missingExpiry, now: now))
    }

    func testDiscoveryPrunesExpiredHostsWithoutGoodbye() {
        let active = MCLDiscoveredHost(
            hostID: "active", hostName: "活跃 Mac", endpoint: "wss://192.168.1.9/link",
            tlsFingerprint: nil, protocolVersion: "v1", pairingNonce: "n1",
            expiresAt: now.addingTimeInterval(30)
        )
        let expired = MCLDiscoveredHost(
            hostID: "expired", hostName: "过期 Mac", endpoint: "wss://192.168.1.10/link",
            tlsFingerprint: nil, protocolVersion: "v1", pairingNonce: "n2",
            expiresAt: now.addingTimeInterval(-1)
        )
        let alive = MCLDiscovery.activeHosts(from: [active, expired], now: now)
        XCTAssertEqual(alive.map(\.hostID), ["active"])
    }

    func testDeviceIconMappingUsesHardwareThenFallsBackToPC() {
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "MacBook Air", hostName: "x"), "macbook")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "MacBook Pro", hostName: "x"), "macbook.gen2")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: nil, hostName: "MacBook-Air-1221.local"), "macbook")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: nil, hostName: "Macmini9,1"), "macmini")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "Mac mini", hostName: "x"), "macmini")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "Mac Studio", hostName: "x"), "macstudio")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "Mac Pro", hostName: "x"), "macpro.gen3")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "iMac", hostName: "x"), "desktopcomputer")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "Mac", hostName: "x"), "desktopcomputer")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: "Windows PC", hostName: "x"), "pc")
        XCTAssertEqual(MCLDiscoveredHost.deviceIconSymbol(model: nil, hostName: "unknown-host"), "pc")
    }

    func testDisplayNameFallsBackToSplittingLegacyCombinedHostName() {
        let combined = MCLDiscoveredHost(
            hostID: "legacy", hostName: "MacBook-Air- DeepSeek Harness",
            endpoint: "wss://192.168.1.9/mcl/v1/link", tlsFingerprint: nil,
            protocolVersion: "v1", pairingNonce: "n1", expiresAt: now.addingTimeInterval(30)
        )
        XCTAssertEqual(combined.displayHarnessName, "DeepSeek Harness")
        XCTAssertEqual(combined.displayComputerName, "MacBook-Air")
        XCTAssertEqual(combined.iconSymbol, "macbook")

        let plain = MCLDiscoveredHost(
            hostID: "plain", hostName: "Nearby Mac",
            endpoint: "wss://192.168.1.10/mcl/v1/link", tlsFingerprint: nil,
            protocolVersion: "v1", pairingNonce: "n2", expiresAt: now.addingTimeInterval(30)
        )
        XCTAssertEqual(plain.displayHarnessName, "Nearby Mac")
        XCTAssertNil(plain.displayComputerName)
    }

    func testPairingDismissalSuppressesHostForTenMinutesAndPersists() {
        let suite = "MCLDismissalTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MCLPairingDismissalStore(defaults: defaults)
        XCTAssertFalse(store.isDismissed(hostID: "host", now: now))
        XCTAssertNil(store.nextExpiry(now: now))

        store.dismiss(hostID: "host", now: now)
        XCTAssertTrue(store.isDismissed(hostID: "host", now: now.addingTimeInterval(599)))
        XCTAssertEqual(store.nextExpiry(now: now), now.addingTimeInterval(600))
        XCTAssertFalse(store.isDismissed(hostID: "host", now: now.addingTimeInterval(600)))
        XCTAssertNil(store.nextExpiry(now: now.addingTimeInterval(600)))

        store.dismiss(hostID: "a", now: now)
        store.dismiss(hostID: "b", now: now.addingTimeInterval(10))
        let reloaded = MCLPairingDismissalStore(defaults: defaults)
        XCTAssertTrue(reloaded.isDismissed(hostID: "a", now: now.addingTimeInterval(100)))
        XCTAssertTrue(reloaded.isDismissed(hostID: "b", now: now.addingTimeInterval(100)))
        XCTAssertEqual(reloaded.nextExpiry(now: now.addingTimeInterval(100)), now.addingTimeInterval(600))
    }
}
