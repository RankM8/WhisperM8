import Foundation

/// Beliebiger JSON-Wert, der beim Lesen und Schreiben unverändert bleibt.
///
/// Gebraucht für Einträge, die dieser Build nicht versteht, aber nicht
/// verlieren darf, etwa Chats mit einem Provider aus einer neueren
/// App-Version im Workspace (`AgentWorkspace.unknownProviderSessions`).
/// Ganze Zahlen bleiben ganze Zahlen (anders als `HandoverJSONValue`, das
/// alle Zahlen als `Double` führt); Werte werden nicht gedeutet.
enum RawJSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([RawJSONValue])
    case object([String: RawJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([RawJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: RawJSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Wert eines Schlüssels, falls dieser Wert ein Objekt ist.
    subscript(key: String) -> RawJSONValue? {
        guard case .object(let dictionary) = self else { return nil }
        return dictionary[key]
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}
