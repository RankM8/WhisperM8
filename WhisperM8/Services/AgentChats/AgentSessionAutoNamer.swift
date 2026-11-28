import Foundation

/// Baut aus einem Stück Transcript-JSONL einen kompakten User+Assistant-Excerpt
/// für die Title-Generierung. Pure Funktion, testbar.
enum AgentTranscriptExcerpt {
    static let maxCharacters: Int = 2000
    static let maxMessages: Int = 6
    static let snippetCharLimit: Int = 280

    static func build(fromText text: String, provider: AgentProvider) -> String {
        let lines = text.split(omittingEmptySubsequences: true) { $0.isNewline }
        var entries: [String] = []
        var totalChars = 0

        for line in lines {
            let lineString = String(line)
            guard let event = AgentTranscriptParser.parseLine(lineString, provider: provider) else {
                continue
            }
            let role: String
            switch event {
            case .userMessage: role = "User"
            case .assistantMessageStopped: role = "Assistant"
            default: continue
            }
            guard let body = extractMessageText(line: lineString, provider: provider) else {
                continue
            }
            let cleaned = body
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let snippet = String(cleaned.prefix(snippetCharLimit))
            let formatted = "\(role): \(snippet)"
            entries.append(formatted)
            totalChars += formatted.count
            if entries.count >= maxMessages || totalChars >= maxCharacters {
                break
            }
        }
        return entries.joined(separator: "\n")
    }

    /// P3 S3: Bounded Head-Read statt Voll-Load — der Excerpt bricht ohnehin
    /// nach `maxMessages` ab, Transcripts können aber >50 MB groß sein. Die
    /// ggf. abgeschnittene letzte Zeile ist nicht parsebar und wird vom
    /// Parser übersprungen (gleiches Absorb-Muster wie beim Tail-Read).
    static let headReadBytes: Int = 512 * 1024

    static func build(from url: URL, provider: AgentProvider) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = handle.readData(ofLength: headReadBytes)
        return build(fromText: String(decoding: data, as: UTF8.self), provider: provider)
    }

    private static func extractMessageText(line: String, provider: AgentProvider) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        switch provider {
        case .claude:
            return extractClaudeMessageText(obj)
        case .codex:
            return extractCodexMessageText(obj)
        case .antigravity:
            return nil
        }
    }

    private static func extractClaudeMessageText(_ obj: [String: Any]) -> String? {
        guard let message = obj["message"] as? [String: Any] else { return nil }
        if let str = message["content"] as? String {
            return str
        }
        if let array = message["content"] as? [[String: Any]] {
            let texts = array.compactMap { $0["text"] as? String }
            return texts.isEmpty ? nil : texts.joined(separator: " ")
        }
        return nil
    }

    private static func extractCodexMessageText(_ obj: [String: Any]) -> String? {
        if let array = obj["content"] as? [[String: Any]] {
            let texts = array.compactMap { dict -> String? in
                (dict["text"] as? String) ?? (dict["content"] as? String)
            }
            if !texts.isEmpty { return texts.joined(separator: " ") }
        }
        if let str = obj["text"] as? String { return str }
        if let str = obj["content"] as? String { return str }
        return nil
    }
}

enum AgentTitleGeneratorError: Error, LocalizedError {
    case executableNotFound(AgentProvider)
    case emptyOutput
    case missingTranscript
    case emptyExcerpt
    case unavailableBackendModel
    case nonZeroExit(Int32, stderr: String = "", stdout: String = "")
    case timedOut(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let provider):
            return "Konnte das CLI für \(provider.displayName) nicht finden."
        case .emptyOutput:
            return "Headless-Call lieferte keinen Title."
        case .missingTranscript:
            return "Transcript für die Titelgenerierung noch nicht gefunden."
        case .emptyExcerpt:
            return "Transcript enthält noch keine verwendbaren Nachrichten."
        case .unavailableBackendModel:
            return "Das Backend-Modell der Session ist derzeit nicht verfügbar."
        case .nonZeroExit(let code, _, _):
            return "Headless-Call beendet mit Exit-Code \(code)."
        case .timedOut(let timeout):
            return "Headless-Call nach \(Int(timeout)) Sekunden abgebrochen."
        }
    }
}

/// Headless-Prozess-Infrastruktur (Runner, Opt-out-Flags, Fehlerbild), die
/// der `AgentSessionSummarizer` weiter nutzt. Die Titel-Generierung per
/// Modellaufruf ist seit 2026-09-23 entfernt — Titel kommen nativ aus dem
/// Transcript (`NativeSessionTitle`).
enum AgentTitleGenerator {
    /// Persistenz-Opt-outs der Hilfsläufe (P0.4a): interne Printläufe dürfen
    /// keine importierbaren Provider-Sessions hinterlassen.
    static let sessionPersistenceOptOutFlags = ["--no-session-persistence", "--ephemeral"]

    /// Kompatibilitäts-Gate: Lehnt eine ältere CLI eines der Opt-out-Flags als
    /// unbekannte Option ab, liefert dies die argv für genau einen Retry ohne
    /// das Flag (Ergebnis geht vor Junk-Schutz; sichtbar geloggt). Sonst `nil`.
    static func retryArgumentsAfterUnknownOption(arguments: [String], stderr: String) -> [String]? {
        let diagnostic = stderr.lowercased()
        guard diagnostic.contains("unknown option") || diagnostic.contains("unexpected argument")
                || diagnostic.contains("unrecognized option") else { return nil }
        guard let flag = sessionPersistenceOptOutFlags.first(where: {
            arguments.contains($0) && stderr.contains($0)
        }) else { return nil }
        return arguments.filter { $0 != flag }
    }

    /// Default-Process-Runner: spawned das CLI mit den gegebenen Args + ENV,
    /// wartet auf Exit, liefert stdout. Fehlerausgaben bleiben begrenzt im
    /// Fehlerobjekt; Logs enthalten nur Exit-Code und Ausgabelängen.
    /// Läuft mit Scratch-cwd (P0.4a) — ohne explizites cwd erben Hilfsläufe
    /// das App-cwd ("/") und tauchen als Junk-Sessions im Root-Projekt auf.
    static func defaultRunner(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        standardInput: Data? = nil
    ) async throws -> String {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisperm8-headless-scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        do {
            return try await AgentHeadlessCLI().run(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: scratch,
                standardInput: standardInput
            )
        } catch AgentHeadlessCLIError.nonZeroExit(let code, let stderr, let stdout) {
            if let retryArgs = retryArgumentsAfterUnknownOption(arguments: arguments, stderr: stderr + "\n" + stdout) {
                Logger.agentPerformance.warning(
                    "headless_persistence_flag_unsupported — retry ohne Opt-out-Flag (ältere CLI)"
                )
                return try await defaultRunner(
                    executable: executable, arguments: retryArgs, environment: environment,
                    standardInput: standardInput
                )
            }
            Logger.agentPerformance.warning(
                "auto_namer_subprocess_exit code=\(code) stdoutBytes=\(stdout.utf8.count) stderrBytes=\(stderr.utf8.count)"
            )
            throw AgentTitleGeneratorError.nonZeroExit(code, stderr: stderr, stdout: stdout)
        } catch AgentHeadlessCLIError.timedOut(let timeout) {
            Logger.agentPerformance.warning(
                "auto_namer_subprocess_timeout timeout=\(timeout)"
            )
            throw AgentTitleGeneratorError.timedOut(timeout)
        }
    }
}

/// Übernimmt den Titel, den das CLI selbst vergeben hat (`NativeSessionTitle`:
/// Claudes `/rename` > Claudes generierter Titel > erster echter Prompt; Codex:
/// erster Prompt). Seit 2026-09-23 OHNE eigenen Modellaufruf — der frühere
/// Headless-Generator startete pro Session einen `claude -p`/`codex exec`.
/// Läuft bei jedem Turn-Ende (billig: Head/Tail-Lesen off-main), damit ein
/// später eintreffender generierter Titel oder ein `/rename` im Terminal
/// ankommt. Respektiert `AgentChatSession.canAutoRenameTitle`: ein in
/// WhisperM8 vergebener Name gewinnt, bis er aufgehoben wird.
///
/// Exponiert den aktuellen `inFlight`-Set publik fuer UI-Feedback. State-
/// Aenderungen werden via NotificationCenter (`inFlightDidChangeNotification`)
/// gepublisht — die Sidebar haengt sich daran fuer einen Spinner-Indikator.
@MainActor
final class AgentSessionAutoNamer {
    private let store: AgentSessionStore
    /// Sessions mit laufendem oder bereits eingereihtem Auto-Naming-Auftrag.
    private(set) var inFlight: Set<UUID> = [] {
        didSet {
            guard oldValue != inFlight else { return }
            NotificationCenter.default.post(
                name: Self.inFlightDidChangeNotification,
                object: nil
            )
        }
    }
    private struct Request {
        var session: AgentChatSession
        var cwd: String
        var onCompletion: ((Result<String, Error>) -> Void)?
    }

    private struct Failure {
        var count: Int
        var retryAfter: Date
    }

    private var completed: Set<UUID> = []
    private var failures: [UUID: Failure] = [:]
    private var pending: [Request] = []
    private var activeCount = 0
    private let maxParallel: Int
    private let now: () -> Date
    private let isEnabled: () -> Bool
    private let titleLoader: (AgentChatSession, String) async throws -> String
    /// Verzichte (WM8-53), die noch nicht im Workspace stehen. Nach einem
    /// App-Start gab der Titel-Geber bei vier, fünf alten Chats in drei
    /// Sekunden einzeln auf; jede Änderung am Workspace kostete die Oberfläche
    /// rund 400 ms (WM8-101, Schritt C1). Jetzt gehen sie gesammelt in einer
    /// Änderung, sobald die Warteschlange leer ist, spätestens nach
    /// `gaveUpFlushDelay`. Bis dahin hält der Backoff (`failures`, ab 15 s)
    /// einen neuen Versuch ohnehin auf.
    private var pendingGaveUp: [UUID: Date] = [:]
    private var gaveUpFlushTask: Task<Void, Never>?
    nonisolated static let gaveUpFlushDelay: TimeInterval = 5

    static let inFlightDidChangeNotification = Notification.Name("AgentSessionAutoNamer.inFlightDidChange")

    init(
        store: AgentSessionStore,
        maxParallel: Int = 2,
        now: @escaping () -> Date = Date.init,
        isEnabled: @escaping () -> Bool = { AppPreferences.shared.isAutoChatRenameEnabled },
        titleLoader: @escaping (AgentChatSession, String) async throws -> String = AgentSessionAutoNamer.loadNativeTitle
    ) {
        self.store = store
        self.maxParallel = max(1, maxParallel)
        self.now = now
        self.isEnabled = isEnabled
        self.titleLoader = titleLoader
    }

    func isInFlight(_ sessionID: UUID) -> Bool {
        inFlight.contains(sessionID)
    }

    /// Jedes Turn-Ende liest den nativen Titel neu (kein Modellaufruf):
    /// Claudes generierter Titel kommt asynchron nach dem ersten Prompt, ein
    /// `/rename` jederzeit. Backoff + Duplikatschutz bleiben aktiv.
    func handleTurnFinished(
        session: AgentChatSession,
        cwd: String,
        onCompletion: ((Result<String, Error>) -> Void)? = nil
    ) {
        completed.remove(session.id)
        // Ein beendeter Turn heißt: der Chat läuft und der Verlauf ist
        // gewachsen. Ein früherer Verzicht (WM8-53) gilt nicht mehr.
        guard !completed.contains(session.id) else { return }
        if let failure = failures[session.id], now() < failure.retryAfter { return }
        enqueue(session: session, cwd: cwd, onCompletion: onCompletion)
    }

    /// Hat der Auto-Namer bei genau diesem Verlaufsstand schon aufgegeben?
    /// Dann bringt ein neuer Versuch nichts, solange der Verlauf nicht wächst
    /// (WM8-53: 15 alte Chats, je ein Versuch alle fünf Minuten, 727 Fehler-
    /// zeilen in sechs Stunden). Ein laufender Chat wird nie übergangen.
    nonisolated static func hasGivenUp(on session: AgentChatSession) -> Bool {
        guard session.status != .running, let gaveUpAt = session.autoNameGaveUpAt else { return false }
        return gaveUpAt == session.lastActivityAt
    }

    /// Automatischer Scan: alte Sessions sind erlaubt, Fehler umgehen aber
    /// NICHT die Wartezeit. Weitere Scans nehmen fällige Versuche wieder auf.
    func generateTitleIfNeeded(
        session: AgentChatSession,
        cwd: String,
        onCompletion: ((Result<String, Error>) -> Void)? = nil
    ) {
        guard !completed.contains(session.id), !Self.hasGivenUp(on: session) else { return }
        if let failure = failures[session.id], now() < failure.retryAfter { return }
        enqueue(session: session, cwd: cwd, onCompletion: onCompletion)
    }

    /// Nur die ausdrückliche Einzelaktion darf Backoff/Erfolg umgehen.
    /// Queue-Limit, Duplikatschutz und manuelle Namen bleiben geschützt.
    func forceGenerateTitle(
        session: AgentChatSession,
        cwd: String,
        onCompletion: ((Result<String, Error>) -> Void)? = nil
    ) {
        enqueue(session: session, cwd: cwd, onCompletion: onCompletion)
    }

    func resetAttemptTracking() {
        completed.removeAll()
        failures.removeAll()
        // Laufende/queued Aufträge niemals entmarkieren: sonst könnte ein
        // Reset einen zweiten Subprozess für dieselbe Session zulassen.
    }

    func resetTrackingForTesting() {
        resetAttemptTracking()
    }

    private func enqueue(
        session: AgentChatSession,
        cwd: String,
        onCompletion: ((Result<String, Error>) -> Void)?
    ) {
        guard isEnabled(), session.canAutoRenameTitle,
              !inFlight.contains(session.id),
              let externalID = session.externalSessionID, !externalID.isEmpty else { return }
        inFlight.insert(session.id)
        pending.append(Request(session: session, cwd: cwd, onCompletion: onCompletion))
        startPendingRequests()
    }

    private func startPendingRequests() {
        while activeCount < maxParallel, !pending.isEmpty {
            let request = pending.removeFirst()
            // Während des Wartens kann der User umbenannt/archiviert oder
            // Auto-Naming abgeschaltet haben. Keine unnötigen Modellaufrufe.
            guard isEnabled(),
                  let session = store.loadWorkspace().sessions.first(where: { $0.id == request.session.id }),
                  session.canAutoRenameTitle, session.status != .archived else {
                inFlight.remove(request.session.id)
                continue
            }
            activeCount += 1
            runTitleGeneration(request: request, session: session)
        }
    }

    /// Transcript lokalisieren und den nativen Titel lesen — off-main.
    nonisolated static func loadNativeTitle(session: AgentChatSession, cwd: String) async throws -> String {
        try await Task.detached(priority: .utility) {
            guard let externalID = session.externalSessionID,
                  let url = AgentTranscriptLocator.locate(
                    provider: session.provider, externalSessionID: externalID, cwd: cwd
                  ),
                  FileManager.default.fileExists(atPath: url.path) else {
                throw AgentTitleGeneratorError.missingTranscript
            }
            guard let title = NativeSessionTitle.resolve(
                provider: session.provider, transcriptURL: url,
                // Eigener Name per Chat-ID, dazu jeder Name nach dem Muster: Ein
                // Abzweig (--fork-session) könnte den des Ursprungs mitbringen.
                ignoringCustomTitle: {
                    AgentCommandBuilder.isOwnNativeName($0, sessionID: session.id)
                        || AgentCommandBuilder.looksLikeNativeName($0.lowercased())
                }) else {
                // Noch kein Prompt im Transcript — später erneut versuchen.
                throw AgentTitleGeneratorError.emptyExcerpt
            }
            return title
        }.value
    }

    private func runTitleGeneration(request: Request, session: AgentChatSession) {
        let sessionID = session.id
        Task {
            let result: Result<String, Error>
            do {
                let title = try await titleLoader(session, request.cwd)
                guard !title.isEmpty else { throw AgentTitleGeneratorError.emptyExcerpt }
                if title != session.title {
                    try store.applyAutoGeneratedTitle(id: sessionID, title: title)
                }
                failures.removeValue(forKey: sessionID)
                completed.insert(sessionID)
                // Ein noch nicht geschriebener Verzicht gilt nicht mehr.
                pendingGaveUp.removeValue(forKey: sessionID)
                if session.autoNameGaveUpAt != nil {
                    try? store.setAutoNameGaveUp(id: sessionID, at: nil)
                }
                Logger.agentPerformance.info(
                    "auto_named session=\(sessionID.uuidString, privacy: .public) provider=\(session.provider.rawValue, privacy: .public)"
                )
                result = .success(title)
            } catch {
                completed.remove(sessionID)
                let count = min((failures[sessionID]?.count ?? 0) + 1, 16)
                let awaitingTranscript: Bool
                switch error {
                case AgentTitleGeneratorError.missingTranscript, AgentTitleGeneratorError.emptyExcerpt:
                    awaitingTranscript = true
                default:
                    awaitingTranscript = false
                }
                let delay = min(awaitingTranscript ? 300.0 : 3600.0,
                                (awaitingTranscript ? 15.0 : 60.0) * pow(2, Double(count - 1)))
                failures[sessionID] = Failure(count: count, retryAfter: now().addingTimeInterval(delay))
                // Kein Verlauf oder kein echter Prompt bei einem Chat, der
                // nicht läuft: Das ändert sich erst, wenn der Verlauf wächst.
                // Den Verzicht am Chat merken (übersteht einen Neustart) und
                // nur einmal leise loggen statt alle fünf Minuten als Fehler.
                let givesUp = awaitingTranscript && session.status != .running
                if givesUp {
                    noteGaveUp(sessionID, at: session.lastActivityAt)
                    Logger.agentPerformance.info(
                        "auto_naming_gave_up session=\(sessionID.uuidString, privacy: .public) attempt=\(count)"
                    )
                } else if awaitingTranscript {
                    // Läuft noch: der Verlauf kommt gleich, kein Fehler.
                    Logger.agentPerformance.info(
                        "auto_naming_waiting session=\(sessionID.uuidString, privacy: .public) attempt=\(count) retrySeconds=\(delay)"
                    )
                } else {
                    // Keine beliebigen localizedDescription-Texte loggen: CLI-
                    // Ausgaben können Secrets oder Inhalte des Prompts enthalten.
                    Logger.agentPerformance.warning(
                        "auto_naming_failed session=\(sessionID.uuidString, privacy: .public) attempt=\(count) retrySeconds=\(delay)"
                    )
                }
                result = .failure(error)
            }
            activeCount -= 1
            // Vor dem Freigeben: Wer auf `inFlight` wartet, sieht den Verzicht
            // schon geschrieben, wenn mit diesem Auftrag die Arbeit endet.
            if activeCount == 0, pending.isEmpty { flushGaveUp() }
            inFlight.remove(sessionID)
            request.onCompletion?(result)
            startPendingRequests()
        }
    }

    /// Verzicht vormerken; geschrieben wird gesammelt (`flushGaveUp`).
    private func noteGaveUp(_ sessionID: UUID, at date: Date) {
        pendingGaveUp[sessionID] = date
        guard gaveUpFlushTask == nil else { return }
        gaveUpFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.gaveUpFlushDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushGaveUp()
        }
    }

    /// Alle vorgemerkten Verzichte in einer Änderung am Workspace.
    func flushGaveUp() {
        gaveUpFlushTask?.cancel()
        gaveUpFlushTask = nil
        guard !pendingGaveUp.isEmpty else { return }
        let marks = pendingGaveUp
        pendingGaveUp = [:]
        try? store.setAutoNameGaveUp(marks)
    }
}

extension AgentSessionStore {
    /// Merkt (oder löscht mit `nil`), bei welchem Verlaufsstand der
    /// automatische Titel aufgegeben wurde (WM8-53). Bewusst nicht über
    /// `updateSession`: das setzte `lastActivityAt` auf jetzt, der Chat
    /// spränge nach oben und der Verzicht gälte sofort nicht mehr.
    func setAutoNameGaveUp(id: UUID, at date: Date?) throws {
        try mutateWorkspaceIfChanged { workspace in
            guard let index = workspace.sessions.firstIndex(where: { $0.id == id }),
                  workspace.sessions[index].autoNameGaveUpAt != date else { return false }
            workspace.sessions[index].autoNameGaveUpAt = date
            return true
        }
    }

    /// Mehrere Verzichte in einer Änderung (WM8-101, Schritt C1): ein
    /// Durchlauf über die Chats statt einer Änderung samt Auswertung der
    /// Oberfläche je Chat. Unveränderte zählen nicht; ohne Änderung nichts.
    func setAutoNameGaveUp(_ marks: [UUID: Date]) throws {
        guard !marks.isEmpty else { return }
        try mutateWorkspaceIfChanged { workspace in
            var changed = false
            for index in workspace.sessions.indices {
                guard let date = marks[workspace.sessions[index].id],
                      workspace.sessions[index].autoNameGaveUpAt != date else { continue }
                workspace.sessions[index].autoNameGaveUpAt = date
                changed = true
            }
            return changed
        }
    }
}
