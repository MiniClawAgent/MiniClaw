import Foundation
import CryptoKit

/// [MCL] 可更新传输地址提示；不是身份。局域网地址会变，未来可加 relayURL。
struct MCLTransportHints: Codable, Equatable, Sendable {
    var lanEndpoints: [String]
    var relayURL: String?
    /// LAN WSS 自签证书 SHA-256 指纹（小写 hex）。IP 可变，指纹是传输认证锚点。
    var tlsFingerprint: String?

    init(lanEndpoints: [String] = [], relayURL: String? = nil, tlsFingerprint: String? = nil) {
        self.lanEndpoints = lanEndpoints
        self.relayURL = relayURL
        self.tlsFingerprint = tlsFingerprint
    }
}

/// [MCL] 传输无关的长期配对记录（Pair Record / Pair Key）。
/// 设备私钥不进本记录；pairKey 只能存 Keychain/安全存储（后续存储层实现）。
struct MCLPairRecord: Codable, Equatable, Sendable {
    let pairID: String
    let hostID: String
    let hostName: String
    let hostPublicKey: String
    let deviceID: String
    let devicePublicKey: String
    let pairKey: Data
    let scopes: [String]
    let transportHints: MCLTransportHints
    let createdAt: Date
    var lastUsedAt: Date

    init(pairID: String, hostID: String, hostName: String, hostPublicKey: String,
         deviceID: String, devicePublicKey: String, pairKey: Data,
         scopes: [String] = ["sessions"], transportHints: MCLTransportHints = .init(),
         createdAt: Date = Date(), lastUsedAt: Date? = nil) {
        self.pairID = pairID
        self.hostID = hostID
        self.hostName = hostName
        self.hostPublicKey = hostPublicKey
        self.deviceID = deviceID
        self.devicePublicKey = devicePublicKey
        self.pairKey = pairKey
        self.scopes = scopes
        self.transportHints = transportHints
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt ?? createdAt
    }

    func validate() throws {
        guard !pairID.isEmpty, !hostID.isEmpty, !deviceID.isEmpty,
              !hostPublicKey.isEmpty, !devicePublicKey.isEmpty,
              MCLPairKeyAgreement.publicKey(base64: hostPublicKey) != nil,
              MCLPairKeyAgreement.publicKey(base64: devicePublicKey) != nil,
              pairKey.count == MCLPairKeyAgreement.outputByteCount else {
            throw MCLPairRecordError.invalid
        }
    }

    /// [MCL] Refresh only the mutable transport endpoint; identity/PairKey stay intact.
    func updatingLanEndpoint(_ endpoint: String, tlsFingerprint: String? = nil) -> MCLPairRecord {
        var hints = transportHints
        hints.lanEndpoints = [endpoint]
        if let tlsFingerprint, !tlsFingerprint.isEmpty {
            hints.tlsFingerprint = tlsFingerprint
        }
        return MCLPairRecord(
            pairID: pairID, hostID: hostID, hostName: hostName,
            hostPublicKey: hostPublicKey, deviceID: deviceID,
            devicePublicKey: devicePublicKey, pairKey: pairKey,
            scopes: scopes, transportHints: hints,
            createdAt: createdAt, lastUsedAt: Date()
        )
    }
}

enum MCLPairRecordError: Error, Equatable {
    case invalid
}

/// [MCL] 设备发来的配对请求（经 pair/complete 或未来 Relay 携带；不含长期私钥）。
struct MCLPairingRequest: Codable, Equatable, Sendable {
    let pairingID: String
    let deviceID: String
    let deviceName: String
    let devicePublicKey: String
    let secret: String
}

enum MCLPairingWindowError: Error, Equatable {
    case expired
    case wrongSecret
    case wrongPairing
    case alreadyUsed
    case invalidRequest
}

/// [MCL] Host 侧一次性配对窗口：一个 invitation 只能成功消费一次。
struct MCLPairingWindow: Equatable, Sendable {
    let invitation: MCLPairingInvitation
    private(set) var consumed = false

    init(invitation: MCLPairingInvitation) {
        self.invitation = invitation
    }

    mutating func accept(_ request: MCLPairingRequest, now: Date = Date()) throws {
        guard !consumed else { throw MCLPairingWindowError.alreadyUsed }
        do {
            try invitation.validate(at: now)
        } catch MCLPairingInvitationError.expired {
            throw MCLPairingWindowError.expired
        } catch {
            throw MCLPairingWindowError.invalidRequest
        }
        guard request.pairingID == invitation.pairingID else { throw MCLPairingWindowError.wrongPairing }
        guard request.secret == invitation.secret else { throw MCLPairingWindowError.wrongSecret }
        guard !request.deviceID.isEmpty, !request.deviceName.isEmpty,
              MCLPairKeyAgreement.publicKey(base64: request.devicePublicKey) != nil else {
            throw MCLPairingWindowError.invalidRequest
        }
        consumed = true
    }

    /// 成功 accept 之后由 Host 生成长期 Pair Record。
    func makePairRecord(for request: MCLPairingRequest,
                        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
                        now: Date = Date()) throws -> MCLPairRecord {
        guard consumed else { throw MCLPairingWindowError.invalidRequest }
        guard MCLPairKeyAgreement.base64(hostPrivateKey.publicKey) == invitation.hostPublicKey else {
            throw MCLPairingWindowError.invalidRequest
        }
        guard let devicePublicKey = MCLPairKeyAgreement.publicKey(base64: request.devicePublicKey) else {
            throw MCLPairingWindowError.invalidRequest
        }
        let pairKey = try MCLPairKeyAgreement.derivePairKey(
            privateKey: hostPrivateKey,
            peerPublicKey: devicePublicKey,
            hostID: invitation.hostID,
            deviceID: request.deviceID,
            pairingID: invitation.pairingID
        )
        return MCLPairRecord(
            pairID: invitation.pairingID,
            hostID: invitation.hostID,
            hostName: invitation.hostName,
            hostPublicKey: invitation.hostPublicKey,
            deviceID: request.deviceID,
            devicePublicKey: request.devicePublicKey,
            pairKey: pairKey,
            transportHints: MCLTransportHints(lanEndpoints: [invitation.endpoint], tlsFingerprint: invitation.tlsFingerprint),
            createdAt: now
        )
    }
}
