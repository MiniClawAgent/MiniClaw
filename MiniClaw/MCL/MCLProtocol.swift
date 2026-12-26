import Foundation

enum MCLProtocol {
    static let version = 1
    static let maxEnvelopeBytes = 1_048_576
}

/// Minimal JSON value for MCL request/result/event payloads.
/// Keeps protocol envelopes typed without binding the public layer to DSH internals.
enum MCLJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([MCLJSONValue])
    case object([String: MCLJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MCLJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: MCLJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unsupported MCL JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

struct MCLProtocolErrorPayload: Codable, Equatable, Sendable {
    let code: String
    let message: String
}

/// MCL wire envelope (plan §8.3). `type` is req/res/event.
struct MCLEnvelope: Codable, Equatable, Sendable {
    let v: Int
    let type: String
    let id: String?
    let method: String?
    let params: MCLJSONValue?
    let ok: Bool?
    let result: MCLJSONValue?
    let error: MCLProtocolErrorPayload?
    let event: String?
    let seq: Int?
    let data: MCLJSONValue?

    static func request(id: String = UUID().uuidString, method: String,
                        params: MCLJSONValue = .object([:])) -> MCLEnvelope {
        MCLEnvelope(v: MCLProtocol.version, type: "req", id: id, method: method, params: params,
                    ok: nil, result: nil, error: nil, event: nil, seq: nil, data: nil)
    }

    static func response(id: String, result: MCLJSONValue = .object([:])) -> MCLEnvelope {
        MCLEnvelope(v: MCLProtocol.version, type: "res", id: id, method: nil, params: nil,
                    ok: true, result: result, error: nil, event: nil, seq: nil, data: nil)
    }

    static func failure(id: String, error: MCLProtocolErrorPayload) -> MCLEnvelope {
        MCLEnvelope(v: MCLProtocol.version, type: "res", id: id, method: nil, params: nil,
                    ok: false, result: nil, error: error, event: nil, seq: nil, data: nil)
    }

    static func event(_ event: String, seq: Int, data: MCLJSONValue = .object([:])) -> MCLEnvelope {
        MCLEnvelope(v: MCLProtocol.version, type: "event", id: nil, method: nil, params: nil,
                    ok: nil, result: nil, error: nil, event: event, seq: seq, data: data)
    }
}

enum MCLSequenceTrackerOutcome: Equatable, Sendable {
    case accepted
    case duplicate
    case gap(expected: Int, received: Int)
}

/// Per-stream event cursor gate: ignore duplicates, do not advance past a gap.
struct MCLSequenceTracker: Equatable, Sendable {
    private(set) var lastSeq: Int

    init(lastSeq: Int = 0) {
        self.lastSeq = lastSeq
    }

    mutating func consume(_ seq: Int) -> MCLSequenceTrackerOutcome {
        if seq <= lastSeq { return .duplicate }
        if seq != lastSeq + 1 { return .gap(expected: lastSeq + 1, received: seq) }
        lastSeq = seq
        return .accepted
    }

    /// Snapshot/resume establishes the authoritative cursor before incremental events.
    mutating func reset(to seq: Int = 0) {
        lastSeq = seq
    }
}
