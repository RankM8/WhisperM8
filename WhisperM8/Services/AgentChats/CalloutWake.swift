import Foundation

/// Die Frist begrenzt die Frequenz. Diese zweite Schranke begrenzt die Zahl
/// der Zusatzturns auch bei endlosen Prozessen und über einen Neustart hinweg.
@MainActor
final class CalloutWake {
    nonisolated static let prefix = "[Ansagen] Eigene Hintergrundarbeit läuft. Stand jetzt ansagen."
    private let defaults: UserDefaults
    private var counts: [String: Int]
    private var reserved: [UUID: Date] = [:]
    private(set) var running: [UUID: Date] = [:]
    private static let key = "chatCallouts.wakes.v1"
    private static let maximum = 3

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        counts = defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
    }

    func stopped(_ id: UUID) -> Bool { (counts[id.uuidString] ?? 0) >= Self.maximum }

    func reserve(_ id: UUID, now: Date) {
        guard !stopped(id) else { return }
        counts[id.uuidString, default: 0] += 1
        defaults.set(counts, forKey: Self.key)
        reserved[id] = now.addingTimeInterval(5)
    }

    func fail(_ id: UUID) {
        reserved[id] = nil
        counts[id.uuidString] = Self.maximum
        defaults.set(counts, forKey: Self.key)
    }

    func resume(_ id: UUID) {
        reserved[id] = nil
        if counts.removeValue(forKey: id.uuidString) != nil { defaults.set(counts, forKey: Self.key) }
    }

    func cancel(_ id: UUID) {
        reserved[id] = nil
        running[id] = nil
    }

    // Die App reserviert direkt vor prompt.submit. Ein verspäteter oder nie
    // angenommener Prompt darf den nächsten echten Abschluss nicht verschlucken.
    func handles(_ id: UUID, from old: AgentSessionLifecycleState, to state: AgentSessionLifecycleState, at now: Date) -> Bool {
        if state == .working, old != .working, let expires = reserved.removeValue(forKey: id), now <= expires {
            running[id] = now
        }
        guard running[id] != nil else { return false }
        if state == .working { return true }
        running[id] = nil
        return state == .ready || state == .turnDone
    }

    /// Ein identischer Wortlaut aus einer Nutzereingabe oder einer anderen
    /// Mod ist kein Herkunftsnachweis. Die CLI setzt vor und hinter den Text
    /// ihren eigenen englischen Rahmen.
    nonisolated static func pluginLines(_ row: [String: Any]) -> [Substring] {
        guard row["type"] as? String == "user", let origin = row["origin"] as? [String: Any],
              origin["kind"] as? String == "plugin", origin["name"] as? String == "whisperm8",
              let text = (row["message"] as? [String: Any])?["content"] as? String else { return [] }
        return text.split(whereSeparator: \.isNewline)
    }

    nonisolated static func isInterjection(_ row: [String: Any]) -> Bool {
        guard row["type"] as? String == "attachment", let item = row["attachment"] as? [String: Any] else { return false }
        return item["type"] as? String == "queued_command" || item["humanTurn"] as? Bool == true
    }

    private nonisolated static func readsOnly(_ block: [String: Any]) -> Bool {
        let input = block["input"] as? [String: Any]
        guard input?["run_in_background"] as? Bool != true else { return false }
        switch block["name"] as? String {
        case "Read", "Grep", "Glob", "ToolSearch", "TaskList", "TaskGet", "TaskOutput": return true
        case "mcp__whisperm8__speak": return input?["mode"] == nil
        case "Bash":
            // Keine Shell-Syntax erraten. Nur eindeutig lesende Einzelbefehle.
            guard let command = input?["command"] as? String else { return false }
            return command.range(of: #"^(?:pwd|(?:ls|cat|wc|head|tail)(?:[ \t]+[A-Za-z0-9_./-]+)*)$"#, options: .regularExpression) != nil
        default: return false
        }
    }

    nonisolated static func isStatusReply(_ tail: String) -> Bool {
        guard tail.contains(prefix) else { return false }
        var checkedAnswer = false
        for line in tail.split(separator: "\n").reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }
            if row["isSidechain"] as? Bool == true { continue }
            if isInterjection(row) { return false }
            let content = (row["message"] as? [String: Any])?["content"]
            let blocks = content as? [[String: Any]] ?? []
            switch row["type"] as? String {
            case "assistant":
                // Vor dem Ausblenden dieselben Kriterien wie für die Ansage
                // prüfen. Nur die Schlussantwort zählt, nicht ältere Arbeitssätze.
                if !checkedAnswer, let message = ClaudeTranscriptReader.parseEntry(row),
                   let text = RegieReply.text(message) {
                    checkedAnswer = true
                    if case .reply(let reply) = CalloutObservation.reply(text: text, id: message.id, date: .distantPast),
                       reply.question || reply.important { return false }
                }
                for block in blocks where block["type"] as? String == "tool_use" {
                    if !readsOnly(block) { return false }
                }
            case "user":
                if let result = row["toolUseResult"] as? [String: Any],
                   result["backgroundTaskId"] != nil || result["status"] as? String == "async_launched" { return false }
                if !blocks.isEmpty && blocks.allSatisfy({ $0["type"] as? String == "tool_result" }) { continue }
                return pluginLines(row).contains { $0.hasPrefix(prefix) }
            default: continue
            }
        }
        return false
    }
}

/// Nur die Änderungskennung ist für die Mod lesbar. Der Wunsch selbst bleibt
/// hinter dem authentifizierten Socket. Keine Datei je Turn schreiben.
enum CalloutChange {
    private static let queue = DispatchQueue(label: "com.whisperm8.callout-changes", qos: .utility)
    static func file(_ id: UUID) -> URL {
        AppInstance.applicationSupport.appendingPathComponent("WhisperM8/callout-changes/\(id.uuidString)")
    }

    static func publish(_ id: UUID, removed: Bool = false) {
        queue.async {
            let url = file(id)
            if removed { try? FileManager.default.removeItem(at: url); return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(UUID().uuidString.utf8).write(to: url, options: .atomic)
            } catch { Logger.speechCallouts.info("callout_change_signal_failed") }
        }
    }
}
