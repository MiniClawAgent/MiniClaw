import Foundation
import CryptoKit

/// [MCL] X25519 ECDH + HKDF-SHA256 pair-key derivation.
/// Both Host and device compute the same 32-byte key from their own private key and
/// the peer public key; pairingID/hostID/deviceID are bound into HKDF info.
enum MCLPairKeyAgreement {
    static let outputByteCount = 32

    static func derivePairKey(privateKey: Curve25519.KeyAgreement.PrivateKey,
                              peerPublicKey: Curve25519.KeyAgreement.PublicKey,
                              hostID: String,
                              deviceID: String,
                              pairingID: String) throws -> Data {
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey)
        let secretData = shared.withUnsafeBytes { Data($0) }
        let info = Data("mcl-pair-v1|\(pairingID)|\(hostID)|\(deviceID)".utf8)
        let salt = Data("mcl-pair-salt-v1|\(hostID)".utf8)
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secretData),
            salt: salt,
            info: info,
            outputByteCount: outputByteCount
        )
        return key.withUnsafeBytes { Data($0) }
    }

    static func base64(_ key: Curve25519.KeyAgreement.PublicKey) -> String {
        key.rawRepresentation.base64EncodedString()
    }

    static func publicKey(base64 string: String) -> Curve25519.KeyAgreement.PublicKey? {
        guard let data = Data(base64Encoded: string),
              let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) else {
            return nil
        }
        return key
    }
}
