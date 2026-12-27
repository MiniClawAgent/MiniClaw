import Foundation
import CryptoKit

/// [MCL] 设备侧配对逻辑：用一次性邀请构造配对请求，并在 Host 接受后生成同一 Pair Record。
/// 纯逻辑（无网络），与 Host 侧 `MCLPairingWindow` 共用同一邀请/密钥推导规则。
struct MCLPairingClient: Sendable {
    let deviceID: String
    let deviceName: String
    let privateKey: Curve25519.KeyAgreement.PrivateKey

    init(deviceID: String, deviceName: String,
         privateKey: Curve25519.KeyAgreement.PrivateKey = .init()) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.privateKey = privateKey
    }

    var devicePublicKey: String {
        MCLPairKeyAgreement.base64(privateKey.publicKey)
    }

    func makeRequest(for invitation: MCLPairingInvitation, now: Date = Date()) throws -> MCLPairingRequest {
        try invitation.validate(at: now)
        return MCLPairingRequest(
            pairingID: invitation.pairingID,
            deviceID: deviceID,
            deviceName: deviceName,
            devicePublicKey: devicePublicKey,
            secret: invitation.secret
        )
    }

    func makePairRecord(for invitation: MCLPairingInvitation, now: Date = Date()) throws -> MCLPairRecord {
        try invitation.validate(at: now)
        guard let hostPublicKey = MCLPairKeyAgreement.publicKey(base64: invitation.hostPublicKey) else {
            throw MCLPairingInvitationError.invalidInvitation
        }
        let pairKey = try MCLPairKeyAgreement.derivePairKey(
            privateKey: privateKey,
            peerPublicKey: hostPublicKey,
            hostID: invitation.hostID,
            deviceID: deviceID,
            pairingID: invitation.pairingID
        )
        return MCLPairRecord(
            pairID: invitation.pairingID,
            hostID: invitation.hostID,
            hostName: invitation.hostName,
            hostPublicKey: invitation.hostPublicKey,
            deviceID: deviceID,
            devicePublicKey: devicePublicKey,
            pairKey: pairKey,
            transportHints: MCLTransportHints(lanEndpoints: [invitation.endpoint], tlsFingerprint: invitation.tlsFingerprint),
            createdAt: now
        )
    }
}
