import Foundation
import CryptoKit
import Security

enum MCLClientTransportError: Error, Equatable {
    case invalidEndpoint
    case missingTLSFingerprint
    case pairingRejected(status: Int, code: String?)
    case invalidPairingResponse
    case invalidHandshakeResponse
    case unexpectedHandshake(String)
    case invalidEnvelope
    case notConnected
    case serverError(MCLProtocolErrorPayload)
    case invalidSnapshotResponse
    case invalidSessionResponse
    case timedOut
}

struct MCLPairingCompleteResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let pairID: String?
    let hostID: String?
    let hostName: String?
    let hostPublicKey: String?
    let deviceID: String?
    let createdAt: String?
}

struct MCLHandshakeMessage: Codable, Equatable, Sendable {
    let v: Int?
    let type: String
    let nonce: String?
    let mac: String?
    let deviceID: String?
}

/// URLSession delegate that pins the LAN Host's self-signed leaf certificate by
/// exact SHA-256 DER fingerprint (hex string from MCLPairingInvitation).
final class MCLTLSPinDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let expectedFingerprintHex: String

    init(expectedFingerprintHex: String) {
        self.expectedFingerprintHex = Self.normalize(expectedFingerprintHex)
    }

    static func normalize(_ value: String) -> String {
        value.replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    static func fingerprint(of certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              Self.fingerprint(of: leaf) == expectedFingerprintHex else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// M2 LAN client transport (pairing HTTP + paired WSS link).
/// It is intentionally isolated from HomeView/SessionManager. Storage of the
/// returned PairRecord and UI wiring remain the caller's responsibility.
/// Used from one logical task chain at a time; marking it Sendable lets the
/// `@MainActor` snapshot sync await its network calls without blocking the UI.
final class MCLClientTransport: @unchecked Sendable {
    private var session: URLSession?
    private var pinDelegate: MCLTLSPinDelegate?
    private var webSocketTask: URLSessionWebSocketTask?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Interleaved Host events encountered while awaiting a request response.
    var onEvent: (@Sendable (MCLEnvelope) -> Void)?
    private let requestGate = MCLAsyncRequestGate()

    deinit { close() }

    func close() {
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
        pinDelegate = nil
    }

    private func pinnedSession(expectedFingerprint: String) throws -> URLSession {
        let normalized = MCLTLSPinDelegate.normalize(expectedFingerprint)
        guard normalized.count == 64 else { throw MCLClientTransportError.missingTLSFingerprint }
        if let session, pinDelegate?.expectedFingerprintHex == normalized { return session }
        session?.invalidateAndCancel()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        let delegate = MCLTLSPinDelegate(expectedFingerprintHex: normalized)
        let value = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        session = value
        pinDelegate = delegate
        return value
    }

    static func pairCompleteURL(for invitation: MCLPairingInvitation) throws -> URL {
        guard var components = URLComponents(string: invitation.endpoint),
              let scheme = components.scheme?.lowercased(),
              scheme == "wss" || scheme == "ws" else {
            throw MCLClientTransportError.invalidEndpoint
        }
        components.scheme = "https"
        components.path = "/mcl/v1/pair/complete"
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw MCLClientTransportError.invalidEndpoint }
        return url
    }

    /// Validate the invitation, submit the device pairing request and return
    /// the locally-derived PairRecord. The HTTP response never carries PairKey.
    func completePairing(invitation: MCLPairingInvitation,
                         client: MCLPairingClient,
                         now: Date = Date()) async throws -> MCLPairRecord {
        guard let fingerprint = invitation.tlsFingerprint else {
            throw MCLClientTransportError.missingTLSFingerprint
        }
        let session = try pinnedSession(expectedFingerprint: fingerprint)
        let url = try Self.pairCompleteURL(for: invitation)
        let requestBody = try client.makeRequest(for: invitation, now: now)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(requestBody)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? decoder.decode(MCLPairingCompleteResponse.self, from: data)
        guard status == 200, decoded?.ok == true else {
            let code = (try? decoder.decode(MCLFailure.self, from: data))?.error.code
            throw MCLClientTransportError.pairingRejected(status: status, code: code)
        }
        return try client.makePairRecord(for: invitation, now: now)
    }

    /// Open the WSS link and perform hello → challenge → HMAC(PairKey, nonce)
    /// → ready. Must be called before `request(method:params:)`.
    func openLink(invitation: MCLPairingInvitation,
                  deviceID: String,
                  pairKey: Data) async throws {
        try await openLink(endpoint: invitation.endpoint,
                           tlsFingerprint: invitation.tlsFingerprint,
                           deviceID: deviceID, pairKey: pairKey)
    }

    /// Reconnect from a saved PairRecord without a pairing invitation/window.
    /// Identity is the long-term PairKey; the TLS fingerprint pins the Host cert.
    func openLink(endpoint: String,
                  tlsFingerprint: String?,
                  deviceID: String,
                  pairKey: Data) async throws {
        guard let fingerprint = tlsFingerprint else {
            throw MCLClientTransportError.missingTLSFingerprint
        }
        guard let url = URL(string: endpoint),
              url.scheme?.lowercased() == "wss" else {
            throw MCLClientTransportError.invalidEndpoint
        }
        let session = try pinnedSession(expectedFingerprint: fingerprint)
        let task = session.webSocketTask(with: url)
        task.resume()
        webSocketTask = task

        try await sendJSONObject(["v": 1, "type": "hello", "deviceId": deviceID])
        let challenge = try await receiveHandshake()
        guard challenge.type == "challenge", let nonce = challenge.nonce else {
            throw MCLClientTransportError.unexpectedHandshake(challenge.type)
        }
        let mac = Self.challengeMAC(nonce: nonce, pairKey: pairKey)
        try await sendJSONObject(["v": 1, "type": "auth", "mac": mac])
        let ready = try await receiveHandshake()
        guard ready.type == "ready" else {
            throw MCLClientTransportError.unexpectedHandshake(ready.type)
        }
    }

    /// Send an MCL request envelope and wait for its matching response.
    /// Requests are serialized on one socket; interleaved events go to `onEvent`.
    func request(method: String, params: MCLJSONValue = .object([:]),
                 id: String = UUID().uuidString) async throws -> MCLEnvelope {
        await requestGate.acquire()
        do {
            let response = try await performRequest(method: method, params: params, id: id)
            await requestGate.release()
            return response
        } catch {
            await requestGate.release()
            throw error
        }
    }

    private func performRequest(method: String, params: MCLJSONValue,
                                id: String) async throws -> MCLEnvelope {
        guard webSocketTask != nil else { throw MCLClientTransportError.notConnected }
        let envelope = MCLEnvelope.request(id: id, method: method, params: params)
        let text = String(data: try encoder.encode(envelope), encoding: .utf8) ?? "{}"
        guard let task = webSocketTask else { throw MCLClientTransportError.notConnected }
        try await task.send(.string(text))

        while true {
            let raw = try await receiveText()
            guard let message = try? decoder.decode(MCLEnvelope.self, from: Data(raw.utf8)) else {
                throw MCLClientTransportError.invalidEnvelope
            }
            if message.type == "event" {
                onEvent?(message)
                continue
            }
            if message.type == "res", message.id == id { return message }
        }
    }

    /// Ask the authenticated Host for its current read-only DSH snapshot and
    /// map it through MCLDSHSnapshotDTO into the App's transport-independent
    /// MCLSnapshot (workspaces / ungrouped / running / pendingApproval).
    func fetchSnapshot(hostID: String, modelName: String,
                       now: Date = Date()) async throws -> MCLSnapshot {
        let response = try await request(method: "sessions.list")
        return try Self.snapshot(from: response, hostID: hostID, modelName: modelName, now: now)
    }

    static func snapshot(from response: MCLEnvelope, hostID: String, modelName: String,
                         now: Date = Date()) throws -> MCLSnapshot {
        guard response.ok == true else {
            throw MCLClientTransportError.serverError(
                response.error ?? MCLProtocolErrorPayload(code: "snapshot-failed", message: "sessions.list failed")
            )
        }
        guard let result = response.result else {
            throw MCLClientTransportError.invalidSnapshotResponse
        }
        let data = try JSONEncoder().encode(result)
        let dto = try JSONDecoder().decode(MCLDSHSnapshotDTO.self, from: data)
        return try dto.makeSnapshot(hostID: hostID, modelName: modelName, now: now)
    }

    /// [MCL] M4: read one display-safe history page for an authorized session.
    func fetchSessionHistory(sessionID: String, beforeSeq: Int? = nil,
                             maxMessages: Int = 30) async throws -> MCLHistoryPage {
        var params: [String: MCLJSONValue] = [
            "sessionId": .string(sessionID),
            "maxMessages": .number(Double(maxMessages)),
        ]
        if let beforeSeq { params["beforeSeq"] = .number(Double(beforeSeq)) }
        let response = try await request(method: "session.history", params: .object(params))
        return try Self.decodeSessionResponse(MCLHistoryPage.self, from: response)
    }

    /// [MCL] M4: admit one queued text prompt through the DSH Host bridge.
    func sendSessionPrompt(sessionID: String, text: String,
                           requestID: String = UUID().uuidString) async throws -> Bool {
        let response = try await request(
            method: "session.prompt",
            params: .object([
                "sessionId": .string(sessionID),
                "requestId": .string(requestID),
                "mode": .string("queue"),
                "text": .string(text),
            ])
        )
        struct Ack: Decodable { let accepted: Bool }
        let ack = try Self.decodeSessionResponse(Ack.self, from: response)
        return ack.accepted
    }

    /// [MCL] M4: cancel the active Agent turn without dropping its inbox.
    func cancelSessionTurn(sessionID: String) async throws -> Bool {
        let response = try await request(
            method: "session.cancel",
            params: .object(["sessionId": .string(sessionID)])
        )
        struct Ack: Decodable { let accepted: Bool }
        let ack = try Self.decodeSessionResponse(Ack.self, from: response)
        return ack.accepted
    }

    /// [MCL] M5: poll pending tool approvals / ask_user requests on the main socket.
    func fetchPendingInteractions() async throws -> MCLPendingInteractions {
        let response = try await request(method: "session.interactions", params: .object([:]))
        return try Self.decodeSessionResponse(MCLPendingInteractions.self, from: response)
    }

    /// [MCL] M5: answer one pending tool approval.
    func answerSessionApproval(id: String, decision: String) async throws -> Bool {
        let response = try await request(
            method: "session.approval.answer",
            params: .object([
                "id": .string(id),
                "decision": .string(decision),
            ])
        )
        struct Ack: Decodable { let resolved: Bool }
        return try Self.decodeSessionResponse(Ack.self, from: response).resolved
    }

    /// [MCL] M5: answer one pending ask_user question batch.
    func answerSessionQuestion(id: String,
                               answers: [MCLRemoteQuestionAnswerItem]) async throws -> Bool {
        let encoded: [MCLJSONValue] = answers.map { answer in
            var object: [String: MCLJSONValue] = [
                "id": .string(answer.id),
                "selected": .array(answer.selected.map { .string($0) }),
            ]
            if let custom = answer.custom, !custom.isEmpty {
                object["custom"] = .string(custom)
            }
            return .object(object)
        }
        let response = try await request(
            method: "session.question.answer",
            params: .object([
                "id": .string(id),
                "answers": .array(encoded),
            ])
        )
        struct Ack: Decodable { let resolved: Bool }
        return try Self.decodeSessionResponse(Ack.self, from: response).resolved
    }

    private static func decodeSessionResponse<T: Decodable>(
        _ type: T.Type, from response: MCLEnvelope
    ) throws -> T {
        guard response.ok == true else {
            throw MCLClientTransportError.serverError(
                response.error ?? MCLProtocolErrorPayload(code: "session-failed", message: "Session request failed")
            )
        }
        guard let result = response.result else {
            throw MCLClientTransportError.invalidSessionResponse
        }
        do {
            let data = try JSONEncoder().encode(result)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MCLClientTransportError.invalidSessionResponse
        }
    }

    /// WebSocket protocol-level heartbeat with a bounded wait. The LAN Host's
    /// `ws` server answers protocol pings automatically while the socket lives.
    func protocolPing(timeout: TimeInterval = 10) async throws {
        guard let task = webSocketTask else { throw MCLClientTransportError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = MCLPingGate(continuation)
            let nanoseconds = UInt64(max(0.05, timeout) * 1_000_000_000)
            let timer = Task {
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                gate.timeout()
            }
            task.sendPing { error in
                timer.cancel()
                if let error { gate.fail(error) } else { gate.succeed() }
            }
        }
    }

    static func challengeMAC(nonce: String, pairKey: Data) -> String {
        let code = HMAC<SHA256>.authenticationCode(
            for: Data(nonce.utf8), using: SymmetricKey(data: pairKey)
        )
        let data = Data(code).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return data
    }

    private func sendJSONObject(_ object: [String: Any]) async throws {
        guard let task = webSocketTask else { throw MCLClientTransportError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: object, options: [])
        guard let text = String(data: data, encoding: .utf8) else {
            throw MCLClientTransportError.invalidHandshakeResponse
        }
        try await task.send(.string(text))
    }

    private func receiveHandshake() async throws -> MCLHandshakeMessage {
        let raw = try await receiveText()
        guard let message = try? decoder.decode(MCLHandshakeMessage.self, from: Data(raw.utf8)) else {
            throw MCLClientTransportError.invalidHandshakeResponse
        }
        return message
    }

    private func receiveText() async throws -> String {
        guard let task = webSocketTask else { throw MCLClientTransportError.notConnected }
        let message = try await task.receive()
        switch message {
        case .string(let value): return value
        case .data(let data): return String(data: data, encoding: .utf8) ?? ""
        @unknown default: throw MCLClientTransportError.invalidEnvelope
        }
    }
}

private struct MCLFailure: Decodable {
    struct Detail: Decodable { let code: String }
    let error: Detail
}

private final class MCLPingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func succeed() { finish(nil) }
    func fail(_ error: Error) { finish(error) }
    func timeout() { finish(MCLClientTransportError.timedOut) }

    private func finish(_ error: Error?) {
        lock.lock()
        guard !finished, let continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }
}

private actor MCLAsyncRequestGate {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
