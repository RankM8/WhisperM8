import Foundation

/// Kontingent eines Antigravity-Kontos, wie `agy usage --json` es meldet.
/// Google teilt die Modelle in Gruppen („Gemini Models“, „Claude and GPT
/// models“); jede Gruppe hat ein Wochen- und ein 5-Stunden-Fenster.
struct GeminiUsage: Equatable {
    struct Bucket: Equatable {
        /// Googles Fensterkennung: `weekly` oder `5h`.
        var window: String
        /// Übrig, 0 bis 1.
        var remainingFraction: Double?
        var resetsAt: Date?

        /// Verbraucht in Prozent, dieselbe Lesart wie bei Claude und GPT.
        var usedPercent: Double? {
            guard let remainingFraction, (0...1).contains(remainingFraction) else { return nil }
            return (1 - remainingFraction) * 100
        }

        var isFiveHour: Bool { window == "5h" }
        var isWeekly: Bool { window == "weekly" }
        var period: String {
            if isFiveHour { return String(localized: "5 hours") }
            if isWeekly { return String(localized: "Week") }
            return window
        }
    }

    struct Group: Equatable {
        var name: String
        var buckets: [Bucket]

        var orderedBuckets: [Bucket] {
            buckets.filter(\.isFiveHour) + buckets.filter(\.isWeekly) + buckets.filter { !$0.isFiveHour && !$0.isWeekly }
        }
    }

    var groups: [Group]
    var fetchedAt: Date
}

enum GeminiUsageFetchProblem: Error, Equatable {
    /// `agy` liegt nicht im `PATH`.
    case notInstalled
    /// agy läuft, aber ohne Login.
    case notSignedIn
    /// Anderer Fehler: Zeitüberschreitung, offline, unbekannte Ausgabe.
    case failed
}

/// Liest das Kontingent über Googles eigene CLI (`agy usage --json`). Kein
/// Modellaufruf, kein Token-Auslesen: nur der Befehl, den agy selbst dafür
/// anbietet. Ein Abruf dauert rund zwei Sekunden und läuft nie auf dem Main
/// Thread.
struct GeminiUsageFetcher {
    var runner: ProcessRunner = DefaultProcessRunner()
    var commandResolver: (String) -> String? = { AgentCommandBuilder.commandPath($0) }
    var timeout: TimeInterval = 15
    var now: () -> Date = Date.init

    /// Nur eine Statusabfrage, kein interaktiver Login. Ist das Konto
    /// abgemeldet, gibt es weder alte Werte noch einen zweiten Prozess.
    func fetch() async -> GeminiUsageState {
        guard let agy = commandResolver(AgentProvider.antigravity.cliCommandName) else {
            return GeminiUsageState(problem: .notInstalled)
        }
        let status = try? await run(agy, ["login", "--status"])
        if let status, Self.isNotSignedIn(status.stderr + "\n" + status.stdout) {
            return GeminiUsageState(problem: .notSignedIn)
        }
        let email = status.flatMap { result in
            result.exitCode == 0 ? Self.parseSignedInEmail(result.stdout) : nil
        }
        guard let result = try? await run(agy, ["usage", "--json"]) else {
            return GeminiUsageState(email: email, problem: .failed)
        }
        guard result.exitCode == 0, let usage = Self.parse(Data(result.stdout.utf8), fetchedAt: now()) else {
            if Self.isNotSignedIn(result.stderr + "\n" + result.stdout) {
                return GeminiUsageState(problem: .notSignedIn)
            }
            return GeminiUsageState(email: email, problem: .failed)
        }
        return GeminiUsageState(email: email, usage: usage)
    }

    private func run(_ agy: String, _ arguments: [String]) async throws -> ProcessRunResult {
        try await runner.run(executable: agy, arguments: arguments,
            workingDirectory: FileManager.default.temporaryDirectory.path,
            environmentOverrides: [:], timeout: timeout)
    }

    static func isNotSignedIn(_ output: String) -> Bool {
        let lowered = output.lowercased().replacingOccurrences(of: "_", with: " ")
        return ["not signed in", "signed out", "not logged in", "please sign in", "sign in to view",
                "not authenticated", "unauthenticated", "login required", "sign in required"]
            .contains { lowered.contains($0) }
    }

    static func parseSignedInEmail(_ output: String) -> String? {
        guard let range = output.range(of: "Signed in as ") else { return nil }
        let rest = output[range.upperBound...]
        let email = rest.prefix { !$0.isWhitespace && $0 != "(" }
        let trimmed = email.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.contains("@") ? trimmed : nil
    }

    /// Pur und getestet: liest `command.data.groups` aus der JSON-Ausgabe.
    static func parse(_ data: Data, fetchedAt: Date) -> GeminiUsage? {
        // agy kann trotz Exit 0 einen Fehler und sogar Nutzdaten ausgeben.
        func successful(_ object: [String: Any]) -> Bool {
            if let error = object["error"], !(error is NSNull) { return false }
            guard let status = object["status"] else { return true }
            return (status as? String)?.uppercased() == "SUCCESS"
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], successful(root),
              let command = root["command"] as? [String: Any], successful(command),
              let payload = command["data"] as? [String: Any], successful(payload),
              let rawGroups = payload["groups"] as? [[String: Any]] else { return nil }
        let groups: [GeminiUsage.Group] = rawGroups.compactMap { rawGroup in
            guard let name = rawGroup["name"] as? String else { return nil }
            let buckets: [GeminiUsage.Bucket] = (rawGroup["buckets"] as? [[String: Any]] ?? []).compactMap { raw in
                guard let window = raw["window"] as? String, !window.isEmpty else { return nil }
                // JSON-Bool ist ebenfalls NSNumber. Weder false noch ein
                // fehlender Anteil bedeutet ein aufgebrauchtes Kontingent.
                let fraction = (raw["remaining_fraction"] as? NSNumber).flatMap { number -> Double? in
                    guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                    return number.doubleValue
                }
                return GeminiUsage.Bucket(
                    window: window,
                    remainingFraction: fraction,
                    resetsAt: (raw["reset_time"] as? String).flatMap(parseDate))
            }
            return buckets.isEmpty ? nil : GeminiUsage.Group(name: name, buckets: buckets)
        }
        return groups.isEmpty ? nil : GeminiUsage(groups: groups, fetchedAt: fetchedAt)
    }

    private static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

extension GeminiUsageFetchProblem {
    var displayText: String {
        switch self {
        case .notInstalled:
            return String(localized: "Antigravity CLI (agy) not found")
        case .notSignedIn:
            return String(localized: "Not signed in")
        case .failed:
            return String(localized: "Limits unavailable (agy usage failed)")
        }
    }
}

/// Ein einzelnes Antigravity-Konto. Nur ein vorübergehender Fehler darf
/// Zahlen des letzten Stands behalten, nie ein anderer oder beendeter Login.
struct GeminiUsageState: Equatable {
    var email: String?
    var usage: GeminiUsage?
    var problem: GeminiUsageFetchProblem?

    func isFresh(at now: Date) -> Bool {
        guard problem == nil, let usage else { return false }
        return (0..<60).contains(now.timeIntervalSince(usage.fetchedAt))
    }

    func keepingLastUsage(from previous: Self?) -> Self {
        guard problem == .failed, let previous, let usage = previous.usage else { return self }
        if let email, previous.email?.lowercased() != email.lowercased() { return self }
        return Self(email: previous.email, usage: usage, problem: .failed)
    }
}
