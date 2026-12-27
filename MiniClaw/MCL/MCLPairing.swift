import Foundation

/// [MCL] 一次性配对邀请（二维码/一键连接共用）。
/// 只包含发现/握手所需的公开信息与一次性 secret；不含任何长期私钥。
struct MCLPairingInvitation: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let pairingID: String
    let hostID: String
    let hostName: String
    let hostPublicKey: String
    let endpoint: String
    let secret: String
    let expiresAt: Date
    /// LAN WSS 自签证书 SHA-256 指纹（小写 hex）；由 Host 邀请带出、写进 PairRecord。
    let tlsFingerprint: String?

    init(pairingID: String = UUID().uuidString,
         hostID: String,
         hostName: String,
         hostPublicKey: String,
         endpoint: String,
         secret: String,
         expiresAt: Date,
         tlsFingerprint: String? = nil,
         version: Int = MCLPairingInvitation.currentVersion) {
        self.version = version
        self.pairingID = pairingID
        self.hostID = hostID
        self.hostName = hostName
        self.hostPublicKey = hostPublicKey
        self.endpoint = endpoint
        self.secret = secret
        self.expiresAt = expiresAt
        self.tlsFingerprint = tlsFingerprint
    }

    func isExpired(at now: Date = Date()) -> Bool {
        expiresAt <= now
    }

    func validate(at now: Date = Date()) throws {
        guard version == Self.currentVersion else { throw MCLPairingInvitationError.unsupportedVersion }
        guard !hostID.isEmpty, !hostName.isEmpty, !hostPublicKey.isEmpty,
              !endpoint.isEmpty, !secret.isEmpty, !pairingID.isEmpty else {
            throw MCLPairingInvitationError.invalidInvitation
        }
        guard !isExpired(at: now) else { throw MCLPairingInvitationError.expired }
    }
}

enum MCLPairingInvitationError: Error, Equatable {
    case invalidURI
    case invalidPayload
    case unsupportedVersion
    case invalidInvitation
    case expired
}

/// [MCL] 配对邀请的二维码文本 codec：`mcl://pair?d=<base64url(JSON)>`。
/// 局域网一键连接与扫码连接最终都应解出同一 `MCLPairingInvitation`。
enum MCLPairingCodec {
    static let uriScheme = "mcl"
    static let uriHost = "pair"
    static let maximumTTL: TimeInterval = 120

    static func makeInvitation(hostID: String, hostName: String, hostPublicKey: String,
                               endpoint: String, tlsFingerprint: String? = nil, now: Date = Date(),
                               ttl: TimeInterval = maximumTTL) throws -> MCLPairingInvitation {
        guard ttl > 0, ttl <= maximumTTL else { throw MCLPairingInvitationError.invalidInvitation }
        let invitation = MCLPairingInvitation(
            hostID: hostID, hostName: hostName, hostPublicKey: hostPublicKey,
            endpoint: endpoint, secret: randomSecret(),
            expiresAt: now.addingTimeInterval(ttl), tlsFingerprint: tlsFingerprint
        )
        try invitation.validate(at: now)
        return invitation
    }

    static func encode(_ invitation: MCLPairingInvitation) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(invitation)
        return "\(uriScheme)://\(uriHost)?d=\(base64URLEncode(data))"
    }

    static func decode(_ text: String, now: Date = Date()) throws -> MCLPairingInvitation {
        guard let components = URLComponents(string: text),
              components.scheme == uriScheme,
              components.host == uriHost,
              let encoded = components.queryItems?.first(where: { $0.name == "d" })?.value,
              let data = base64URLDecode(encoded) else {
            throw MCLPairingInvitationError.invalidURI
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let invitation: MCLPairingInvitation
        do {
            invitation = try decoder.decode(MCLPairingInvitation.self, from: data)
        } catch {
            throw MCLPairingInvitationError.invalidPayload
        }
        try invitation.validate(at: now)
        return invitation
    }

    /// Accept either the Host panel's invitation JSON or its `mcl://pair?...`
    /// URI form. Both validate expiry before any network request is attempted.
    static func decodeInvitationText(_ text: String, now: Date = Date()) throws -> MCLPairingInvitation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\(uriScheme)://") {
            return try decode(trimmed, now: now)
        }
        guard let data = trimmed.data(using: .utf8), !trimmed.isEmpty else {
            throw MCLPairingInvitationError.invalidPayload
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let invitation: MCLPairingInvitation
        do {
            invitation = try decoder.decode(MCLPairingInvitation.self, from: data)
        } catch {
            throw MCLPairingInvitationError.invalidPayload
        }
        try invitation.validate(at: now)
        return invitation
    }

    static func randomSecret(byteCount: Int = 32) -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255, using: &generator) }
        return base64URLEncode(Data(bytes))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var value = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 { value += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: value)
    }
}
