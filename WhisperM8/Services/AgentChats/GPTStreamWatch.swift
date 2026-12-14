import Foundation

struct GPTStreamLimits {
    let idle: TimeInterval
    let total: TimeInterval

    // Die bisherige Netzfrist bleibt auch für stille Denkphasen erhalten.
    // Aktive Antworten bekommen bis zum Doppelten, aber nie unbegrenzt Zeit.
    static let production = Self(idle: 600, total: 1_200)
    static let standard = Self(idle: 600, total: 600)
}

/// Beobachtet nur den Messages-Strom des lokalen Proxys. Keine Prompt-Erkennung:
/// Vorberechnung, /compact und normale Antworten sprechen dasselbe Protokoll.
struct GPTStreamWatch {
    enum Outcome: String {
        case completed, outputLimit, contextLimit, streamError, incomplete
        case idle, total, transportError, clientClosed, cancelled, httpError, nonStream
    }

    let limits: GPTStreamLimits
    let start: TimeInterval
    private(set) var firstProgress: TimeInterval?
    private(set) var lastProgress: TimeInterval
    private(set) var deltas = 0
    private(set) var outputBytes = 0
    private(set) var failure: Outcome?
    private var stopped = false
    private var outputLimit = false
    private var parser = EventParser()

    init(limits: GPTStreamLimits, start: TimeInterval) {
        self.limits = limits
        self.start = start
        lastProgress = start
    }

    var deadline: TimeInterval { min(start + limits.total, lastProgress + limits.idle) }

    func expiration(at now: TimeInterval) -> Outcome? {
        guard now >= deadline else { return nil }
        return start + limits.total <= lastProgress + limits.idle ? .total : .idle
    }

    var eof: Outcome {
        if let failure { return failure }
        guard stopped else { return .incomplete }
        return outputLimit ? .outputLimit : .completed
    }

    mutating func ingest(_ data: Data, at now: TimeInterval) {
        guard failure == nil else { return }
        if let expired = expiration(at: now) { failure = expired; return }
        for byte in data {
            guard let event = parser.consume(byte) else { continue }
            switch event {
            case .error(let context):
                failure = context ? .contextLimit : .streamError
                return
            case .stop: stopped = true
            case .outputLimit: outputLimit = true
            case .progress(let bytes):
                guard !stopped else { failure = .incomplete; return }
                if firstProgress == nil { firstProgress = now }
                lastProgress = now
                deltas += 1
                outputBytes += bytes
            }
        }
    }

    /// Maximal ein begrenztes Event, unabhängig von den HTTP-Chunkgrenzen.
    /// Große oder unbekannte Events fließen weiter, verlängern aber keine Frist.
    private struct EventParser {
        enum Event { case progress(Int), stop, outputLimit, error(context: Bool) }
        private var line = [UInt8]()
        private var data = Data()
        private var name: String?
        private var afterCR = false
        private var size = 0
        private var hasLine = false
        private static let limit = 64 * 1_024

        mutating func consume(_ byte: UInt8) -> Event? {
            if afterCR {
                afterCR = false
                if byte == 10 { return nil }
            }
            if byte != 10 && byte != 13 {
                hasLine = true
                size += 1
                if size <= Self.limit { line.append(byte) }
                return nil
            }
            afterCR = byte == 13
            if hasLine {
                hasLine = false
                defer { line.removeAll(keepingCapacity: true) }
                guard size <= Self.limit else { return nil }
                if line.starts(with: "data:".utf8) {
                    if !data.isEmpty { data.append(10) }
                    data.append(contentsOf: line.dropFirst(5))
                } else if line.starts(with: "event:".utf8) {
                    name = String(decoding: line.dropFirst(6), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                }
                return nil
            }
            defer { data.removeAll(keepingCapacity: true); name = nil; size = 0 }
            guard size <= Self.limit else { return nil }
            return classify()
        }

        private func classify() -> Event? {
            if name == "error" {
                return .error(context: ClaudeGPTMixRouter.upstreamErrorDiagnostics(from: data).isContextLimit)
            }
            guard !data.isEmpty, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String else { return nil }
            if type == "error" {
                return .error(context: ClaudeGPTMixRouter.upstreamErrorDiagnostics(from: data).isContextLimit)
            }
            guard name == nil || name == type else { return nil }
            if type == "message_stop" { return .stop }
            guard let delta = json["delta"] as? [String: Any] else { return nil }
            if type == "message_delta" {
                switch delta["stop_reason"] as? String {
                case "max_tokens": return .outputLimit
                case "model_context_window_exceeded": return .error(context: true)
                default: return nil
                }
            }
            guard type == "content_block_delta", json["_ccp_synthetic"] == nil,
                  delta["_ccp_synthetic"] == nil else { return nil }
            let field: String
            switch delta["type"] as? String {
            case "text_delta": field = "text"
            case "thinking_delta": field = "thinking"
            case "input_json_delta": field = "partial_json"
            default: return nil
            }
            guard let value = delta[field] as? String, !value.isEmpty else { return nil }
            return .progress(field == "text" ? value.utf8.count : 0)
        }
    }
}
