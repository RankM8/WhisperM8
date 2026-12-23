import Foundation
import Darwin

// MARK: - One-Shot-Runtime-Status für den CLI-Prozess

/// Warum (k)ein Transcript-basierter Status vorliegt — landet 1:1 im
/// `--json`-Output (`transcript.availability`).
enum ChatsTranscriptAvailability: String {
    case available
    case missingExternalSessionID
    case missingTranscript
    case unsupported
}

/// Ergebnis der One-Shot-Ableitung für genau eine Session.
struct ChatsRuntimeInfo: Equatable {
    /// `nil` = keine Meinung möglich → im Output `"unknown"`.
    var status: AgentSessionRuntimeStatus?
    /// `transcriptEstimate` | `supervisorJob` — `app` setzt erst der
    /// Live-Merge über den Control-Socket (Slice 2).
    var source: String
    /// Näherung des letzten Statuswechsels: Event-Timestamp, sonst mtime.
    var since: Date?
    /// Monoton wachsende Revision = Transcript-Größe in Bytes. Vergleichbar
    /// zwischen CLI-Aufrufen; Grundlage von `wait --since`.
    var revision: Int?
    var transcriptPath: String?
    var transcriptSizeBytes: Int?
    var availability: ChatsTranscriptAvailability
}

/// Leitet den Runtime-Status one-shot aus dem Transcript ab — exakt dieselben
/// puren Bausteine wie der `AgentSessionRuntimeWatcher` in der App
/// (`AgentTranscriptLocator` → stat → Tail → `AgentTranscriptParser.lastEvent`
/// → `AgentTranscriptStatusDecider.decide`), nur ohne Event-Loop.
/// Kein MainActor, kein Store, keine Singletons mit Seiteneffekten.
enum ChatsStatusProbe {
    /// 64-KB-Tail wie der Watcher — genug für das letzte semantische Event.
    static let tailReadBytes = 65_536
    /// Persistiert-beendete Sessions, deren Transcript länger ruht, melden
    /// wir als `stopped` statt des Decider-`idle` — one-shot kennen wir den
    /// Prozesszustand nicht, aber „closed + 5 min Ruhe" ist kein lebender Chat.
    static let closedQuietSeconds: TimeInterval = 5 * 60

    /// Pur bis auf das Lesen der einen Datei. Ohne Datei oder bei unklarem
    /// Zustand: Status unbekannt, nie „arbeitet“.
    static func probeAntigravity(statusFile: URL) -> ChatsRuntimeInfo {
        let modified = (try? FileManager.default.attributesOfItem(atPath: statusFile.path))?[.modificationDate] as? Date
        guard let modified, let data = try? Data(contentsOf: statusFile) else {
            return ChatsRuntimeInfo(status: nil, source: "agyStatusLine", since: nil, revision: nil,
                                    transcriptPath: nil, transcriptSizeBytes: nil, availability: .missingTranscript)
        }
        let status: AgentSessionRuntimeStatus?
        switch AntigravityStatusLine.parse(data)?.observation {
        case .busy?: status = .working
        case .waitingForPermission?, .waitingForPlanReview?: status = .awaitingInput
        case .idle?: status = .idle
        case .starting?, .unknown?, nil: status = nil
        }
        return ChatsRuntimeInfo(status: status, source: "agyStatusLine", since: modified, revision: nil,
                                transcriptPath: nil, transcriptSizeBytes: nil, availability: .available)
    }

    static func probe(entry: ChatsSessionEntry, now: Date = Date(), live: ChatsLiveSnapshot? = nil) -> ChatsRuntimeInfo {
        let session = entry.session
        // Antigravity: Status aus der Statusdatei, die agys Statuszeile im
        // Tab dieses Chats schreibt (gibt es nur, solange agy läuft).
        if session.provider == .antigravity, session.effectiveKind == .chat {
            // Eine liegengebliebene Datei (Absturz) zählt nicht: Ist die
            // Konversation bekannt, muss agy sie gerade halten.
            if let conversation = AntigravityConversationID.validated(session.externalSessionID),
               !AntigravitySessionLock.isHeld(conversationID: conversation) {
                return ChatsRuntimeInfo(status: nil, source: "agyStatusLine", since: nil, revision: nil,
                                        transcriptPath: nil, transcriptSizeBytes: nil, availability: .missingTranscript)
            }
            return probeAntigravity(statusFile: AntigravityStatusPaths().statusFileURL(localSessionID: session.id))
        }
        switch session.effectiveKind {
        case .terminal, .agentView:
            return ChatsRuntimeInfo(status: nil, source: "transcriptEstimate", since: nil,
                                    revision: nil, transcriptPath: nil, transcriptSizeBytes: nil,
                                    availability: .unsupported)
        case .backgroundChat:
            return probeBackground(session: session, now: now)
        case .chat:
            let estimate = probeTranscript(session: session, projectPath: entry.projectPath, now: now)
            guard session.provider == .claude, registryEnabled(),
                  let ext = session.externalSessionID, !ext.isEmpty else { return estimate }
            let records = registryCache.index(now: now)[ext.lowercased()] ?? []
            let ambiguous = entry.sharesConversation || records.count > 1
            let snapshot = live ?? (ambiguous ? liveCache.index(now: now) : nil)
            return resolveRegistry(estimate, entry: entry, records: records, snapshot: snapshot)
        case .subagentJob:
            return probeTranscript(session: session, projectPath: entry.projectPath, now: now)
        }
    }

    static func resolveRegistry(_ estimate: ChatsRuntimeInfo, entry: ChatsSessionEntry,
                                records: [ClaudeSessionRecord], snapshot: ChatsLiveSnapshot?) -> ChatsRuntimeInfo {
        let session = entry.session
        let ambiguous = entry.sharesConversation || records.count > 1
        let own = ChatsRegistrySelection.record(for: entry, records: records, live: snapshot)
        if ambiguous, own == nil {
            // Eine ruhende Datei bleibt ein brauchbarer Ruhebeleg. Arbeit oder
            // eine Rückfrage könnten dagegen zum anderen Tab gehören.
            let live = snapshot?[session.id]
            if live?.runtimeStatus == nil, live?.isAttachedPTY != true,
               estimate.status == .idle || estimate.status == .stopped { return estimate }
            var result = estimate
            result.status = live?.runtimeStatus
            result.source = result.status == nil ? "unknown" : "app"
            result.since = nil
            return result
        }
        return overlayRegistry(estimate, record: own)
    }

    // MARK: - Claudes Registry

    /// Kill-Switch wie in der App (`claudeRegistryStatusEnabled`), aus der
    /// Domain der App gelesen, nicht aus der des CLI-Aufrufs.
    /// Einmal je Prozess angelegt, nicht je Abfrage.
    private static let appPreferences = AppPreferences.appDomain()
    static var registryEnabled: () -> Bool = { appPreferences.isClaudeRegistryStatusEnabled }

    static let registryCache = ChatsRegistryCache {
        Dictionary(grouping: ClaudeSessionRegistry.scan(roots: ClaudeSessionRegistry.roots()), by: { $0.sessionID.lowercased() })
    }

    private static let liveCache = ChatsTimedCache<ChatsLiveSnapshot?> { ChatsLiveMerge.fetch() }

    // MARK: - Codex-Prozesse

    /// Codex-Prozesse je Chat (über `WHISPERM8_SESSION_ID` in ihrer Umgebung),
    /// ein Scan je Sekunde CLI-Laufzeit.
    static let codexProcessCache = ChatsTimedCache<[UUID: Date?]?> { CodexChatProcessIndex.scan() }

    /// Prozesswissen für den Decider: nur Codex-Chats im PTY der App. Subagent-
    /// Jobs (`codex exec`) haben keinen eigenen Chat-Prozess und bleiben
    /// `.unknown`; erben sie die ID ihres Eltern-Chats, zählt der Index sie
    /// nicht mit (`CodexChatProcessIndex.isInteractiveRun`).
    static var codexLiveness: (AgentChatSession, Date) -> CodexProcessLiveness = { session, now in
        guard session.provider == .codex, session.effectiveKind == .chat else { return .unknown }
        return CodexProcessLiveness.of(sessionID: session.id, index: codexProcessCache.index(now: now))
    }

    /// Pur: Claudes eigener Status schlägt die Transcript-Schätzung. Revision
    /// und Transcript-Pfad bleiben (Grundlage von `wait --since`).
    static func overlayRegistry(_ estimate: ChatsRuntimeInfo, record: ClaudeSessionRecord?) -> ChatsRuntimeInfo {
        // `kind: bg` = Session läuft beim Supervisor weiter, nicht im Chat —
        // wie in der App kein Status für den Chat selbst.
        guard let record, !record.isBackground,
              let status = ClaudeSessionRegistry.runtimeStatus(for: record) else { return estimate }
        var info = estimate
        info.status = status
        info.source = "claudeRegistry"
        info.since = record.statusUpdatedAt ?? estimate.since
        return info
    }

    /// Alle Einträge parallel proben (TaskGroup) — Budget: < 2 s bei 50 Sessions.
    static func probeAll(entries: [ChatsSessionEntry], now: Date = Date(), live: ChatsLiveSnapshot? = nil) async -> [UUID: ChatsRuntimeInfo] {
        await withTaskGroup(of: (UUID, ChatsRuntimeInfo).self) { group in
            for entry in entries {
                group.addTask { (entry.session.id, probe(entry: entry, now: now, live: live)) }
            }
            var result: [UUID: ChatsRuntimeInfo] = [:]
            for await (id, info) in group {
                result[id] = info
            }
            return result
        }
    }

    // MARK: - Pfade

    private static func probeTranscript(session: AgentChatSession, projectPath: String, now: Date) -> ChatsRuntimeInfo {
        guard let ext = session.externalSessionID, !ext.isEmpty else {
            return ChatsRuntimeInfo(status: nil, source: "transcriptEstimate", since: nil,
                                    revision: nil, transcriptPath: nil, transcriptSizeBytes: nil,
                                    availability: .missingExternalSessionID)
        }
        let cwd = AgentProjectPath.canonicalProjectPath(session.subagentCwd ?? projectPath)
        guard let url = locateFast(provider: session.provider, externalSessionID: ext, cwd: cwd) else {
            return ChatsRuntimeInfo(status: nil, source: "transcriptEstimate", since: nil,
                                    revision: nil, transcriptPath: nil, transcriptSizeBytes: nil,
                                    availability: .missingTranscript)
        }
        return derive(from: url, provider: session.provider, session: session, source: "transcriptEstimate", now: now)
    }

    private static func probeBackground(session: AgentChatSession, now: Date) -> ChatsRuntimeInfo {
        guard let shortID = session.backgroundShortID, !shortID.isEmpty else {
            return ChatsRuntimeInfo(status: nil, source: "supervisorJob", since: nil,
                                    revision: nil, transcriptPath: nil, transcriptSizeBytes: nil,
                                    availability: .missingExternalSessionID)
        }
        let stateURL = SupervisorJobReader.defaultJobsDirectory
            .appendingPathComponent(shortID)
            .appendingPathComponent("state.json")
        guard let job = SupervisorJobReader.readSingle(stateFileURL: stateURL, shortID: shortID),
              let linkScanPath = job.linkScanPath else {
            return ChatsRuntimeInfo(status: nil, source: "supervisorJob", since: nil,
                                    revision: nil, transcriptPath: nil, transcriptSizeBytes: nil,
                                    availability: .missingTranscript)
        }
        var info = derive(from: URL(fileURLWithPath: linkScanPath), provider: .claude,
                          session: session, source: "supervisorJob", now: now)
        // Supervisor-State ist für terminale Zustände autoritativ — ein
        // failed/stopped Job darf nicht als idle erscheinen, nur weil sein
        // Transcript ruht (GPT-Review).
        switch job.state {
        case "failed", "errored":
            info.status = .errored
        case "stopped", "killed":
            info.status = .stopped
        default:
            break
        }
        return info
    }

    // MARK: - Kern

    /// Internal statt private: Tests exercisen den Kern mit Temp-Transcripts,
    /// ohne die home-basierten Locator-Roots stubben zu müssen.
    static func derive(
        from url: URL,
        provider: AgentProvider,
        session: AgentChatSession,
        source: String,
        now: Date
    ) -> ChatsRuntimeInfo {
        guard let stat = fileStat(at: url) else {
            return ChatsRuntimeInfo(status: nil, source: source, since: nil,
                                    revision: nil, transcriptPath: url.path, transcriptSizeBytes: nil,
                                    availability: .missingTranscript)
        }

        // Stat-Fast-Path: Ruht die Datei länger als die working-Stall-Schwelle,
        // kann der Decider ohnehin nur idle liefern (awaitingInput kommt nie
        // aus dem Transcript-Schätzer, working nie bei stale mtime) — der
        // 64-KB-Tail-Read entfällt. Bei 1000+ indizierten Sessions ist das der
        // Unterschied zwischen ~0,5 s und mehreren Sekunden pro `list`.
        // Codex schreibt während einer Antwort nichts; lebt sein Prozess,
        // entscheidet der offene Turn im Tail (Decider). Nur dann der Read.
        let codexProcess = provider == .codex ? codexLiveness(session, now) : .unknown
        let codexMayWork: Bool = {
            if case .running = codexProcess { return true }
            return false
        }()
        if now.timeIntervalSince(stat.mtime) > AgentTranscriptStatusDecider.workingStallSeconds, !codexMayWork {
            let isClosedQuiet = (session.status == .closed || session.status == .archived)
                && now.timeIntervalSince(stat.mtime) > closedQuietSeconds
            return ChatsRuntimeInfo(
                status: isClosedQuiet ? .stopped : .idle,
                source: source,
                since: stat.mtime,
                revision: stat.size,
                transcriptPath: url.path,
                transcriptSizeBytes: stat.size,
                availability: .available
            )
        }

        let tail = readTail(at: url, bytes: tailReadBytes) ?? ""
        let lastEvent = AgentTranscriptParser.lastEvent(in: tail, provider: provider)
        let decision = AgentTranscriptStatusDecider.decide(
            lastEvent: lastEvent,
            fileMTime: stat.mtime,
            now: now,
            priorTurnFinishedAt: session.lastTurnAt,
            codexProcess: codexProcess
        )

        var status = decision?.status
        // One-Shot-Korrektur: persistiert-beendete Sessions mit ruhendem
        // Transcript sind `stopped`, nicht `idle` — der Decider kennt den
        // Prozesszustand nicht, wir kennen wenigstens den Workspace-Status.
        if let derived = status, derived == .idle,
           session.status == .closed || session.status == .archived,
           now.timeIntervalSince(stat.mtime) > closedQuietSeconds {
            status = .stopped
        }

        let since: Date? = {
            switch lastEvent {
            case .userMessage(let ts), .assistantMessageOngoing(let ts),
                 .assistantMessageStopped(let ts, _), .toolResult(let ts),
                 .turnInterrupted(let ts), .toolCallPending(let ts, _), .usageLimit(let ts, _, _):
                return ts ?? stat.mtime
            default:
                return stat.mtime
            }
        }()

        return ChatsRuntimeInfo(
            status: status,
            source: source,
            since: since,
            revision: stat.size,
            transcriptPath: url.path,
            transcriptSizeBytes: stat.size,
            availability: .available
        )
    }

    // MARK: - Locate-Fast-Path

    /// Der `AgentTranscriptLocator` ist für Einzel-Lookups gebaut; pro Session
    /// aufgerufen wird er bei hunderten Sessions O(n·m):
    /// - Codex walkt pro Lookup rekursiv über `~/.codex/sessions` (FileManager-
    ///   Enumerator + ICU-Vergleich je Dateiname),
    /// - Claude liest pro Lookup alle Profile neu (`claudeProjectsRoots()`)
    ///   und listet bei fehlender Datei sämtliche Projekt-Ordner aller Roots.
    /// Gemessen 30.09.2026 (4058 Sessions, davon 511 Codex- und viele Claude-
    /// Sessions ohne Datei): `chats list --scope all --limit 0` 65–74 s.
    ///
    /// Deshalb hier: Roots einmal pro Prozess, je Provider ein Index aus EINEM
    /// Walk, der sich bei Fehltreffern höchstens alle 2 s neu aufbaut (Dateien,
    /// die nach dem Index-Bau entstehen — relevant für `chats wait`).
    static func locateFast(provider: AgentProvider, externalSessionID: String, cwd: String) -> URL? {
        switch provider {
        case .claude:
            // Stufe 1 wie im Locator: deterministischer Pfad, main zuerst.
            if let url = AgentTranscriptLocator.locateClaude(
                externalSessionID: externalSessionID,
                cwd: cwd,
                roots: claudeProjectsRoots,
                globFallback: false
            ) {
                return url
            }
            // Stufe 2 über den Index statt Glob — gleiche Verifikation wie im
            // Locator: Treffer in fremdem Ordner nur, wenn der JSONL-Kopf
            // denselben cwd trägt.
            let encoded = AgentTranscriptLocator.encodeClaudeCwd(cwd)
            return claudeTranscriptIndex.lookup(externalSessionID) { candidates in
                candidates.first { url in
                    url.deletingLastPathComponent().lastPathComponent != encoded
                        && FileManager.default.fileExists(atPath: url.path)
                        && AgentTranscriptLocator.transcriptHeadMatchesCwd(url, expectedCwd: cwd)
                }
            }
        case .codex:
            return codexTranscriptIndex.lookup(externalSessionID.lowercased()) { url in
                FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
        case .antigravity:
            return nil
        }
    }

    private static let claudeProjectsRoots = ClaudeAccountProfiles().claudeProjectsRoots()

    /// Claude-Session-ID (Dateistamm) → alle `<root>/<projekt>/<id>.jsonl`.
    private static let claudeTranscriptIndex = ThrottledTranscriptIndex<[URL]> {
        buildClaudeTranscriptIndex(rootPaths: claudeProjectsRoots.map(\.path))
    }

    /// Codex-Session-ID (36-Zeichen-Suffix des Dateistamms) → JSONL-URL.
    private static let codexTranscriptIndex = ThrottledTranscriptIndex<URL> {
        let dir = AppInstance.home
            .appendingPathComponent(".codex")
            .appendingPathComponent("sessions")
        return buildCodexTranscriptIndex(rootPath: dir.path)
    }

    /// Flacher Claude-Index über `<root>/<projekt>/*.jsonl` (eine Ebene, wie
    /// der Locator; Subagent-Transcripts liegen tiefer und zählen nicht).
    /// POSIX-only aus demselben Grund wie `buildCodexTranscriptIndex`.
    static func buildClaudeTranscriptIndex(rootPaths: [String]) -> [String: [URL]] {
        let fileManager = FileManager.default
        var index: [String: [URL]] = [:]
        for root in rootPaths {
            guard let projectNames = try? fileManager.contentsOfDirectory(atPath: root) else { continue }
            for projectName in projectNames where !projectName.hasPrefix(".") {
                let projectPath = (root as NSString).appendingPathComponent(projectName)
                guard let names = try? fileManager.contentsOfDirectory(atPath: projectPath) else { continue }
                for name in names where name.hasSuffix(".jsonl") && !name.hasPrefix(".") {
                    let stem = String(name.dropLast(".jsonl".count))
                    let path = (projectPath as NSString).appendingPathComponent(name)
                    index[stem, default: []].append(URL(fileURLWithPath: path))
                }
            }
        }
        return index
    }

    /// Baut den Codex-Index ausschließlich über POSIX-Pfade auf.
    ///
    /// `FileManager.enumerator(at:includingPropertiesForKeys:)` wirkt zwar wie
    /// ein reiner Dateisystem-Walk, fragt auf macOS aber URL-Ressourcenwerte
    /// über LaunchServices/XPC ab. Wenn dieser Dienst hängt, blockiert der
    /// gesamte CLI-Prozess synchron — genau das wurde bei `chats overview`
    /// beobachtet. `contentsOfDirectory(atPath:)` plus `lstat` bleibt dagegen
    /// auf dem lokalen Dateisystem und folgt außerdem keinen Symlinks.
    static func buildCodexTranscriptIndex(rootPath: String) -> [String: URL] {
        let fileManager = FileManager.default
        var directories = [rootPath]
        var index: [String: URL] = [:]

        while let directory = directories.popLast() {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else {
                continue
            }
            for name in names where !name.hasPrefix(".") {
                let path = (directory as NSString).appendingPathComponent(name)
                var metadata = stat()
                guard lstat(path, &metadata) == 0 else { continue }

                switch metadata.st_mode & S_IFMT {
                case S_IFDIR:
                    directories.append(path)
                case S_IFREG where name.hasSuffix(".jsonl"):
                    let stem = String(name.dropLast(".jsonl".count))
                    guard stem.count >= 36 else { continue }
                    let candidate = String(stem.suffix(36)).lowercased()
                    if UUID(uuidString: candidate) != nil {
                        index[candidate] = URL(fileURLWithPath: path)
                    }
                default:
                    continue
                }
            }
        }
        return index
    }

    // MARK: - File-Helfer (eigene Kopien — die Watcher-Pendants sind private)

    static func fileStat(at url: URL) -> AgentTranscriptFileStat? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        return AgentTranscriptFileStat(mtime: mtime, size: (attrs[.size] as? Int) ?? 0)
    }

    static func readTail(at url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            let offset = UInt64(max(0, Int64(size) - Int64(bytes)))
            try handle.seek(toOffset: offset)
            let data = handle.readData(ofLength: bytes)
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}

// MARK: - Transcript-Index mit gedrosseltem Neuaufbau

/// Thread-sicherer Transcript-Index für den CLI-Prozess (`probeAll` fragt
/// parallel aus einer TaskGroup). `resolve` validiert einen Treffer (Datei
/// kann seit dem Index-Bau gelöscht/rotiert sein) und liefert `nil` für
/// „unbrauchbar". Bei Fehltreffer baut der Index sich neu auf, aber höchstens
/// einmal pro `minRebuildInterval`: so zahlen hunderte fehlende Dateien in
/// einem Lauf genau einen Walk statt einen pro Session.
final class ThrottledTranscriptIndex<Value>: @unchecked Sendable {
    private let build: () -> [String: Value]
    private let now: () -> Date
    private let minRebuildInterval: TimeInterval
    private let lock = NSLock()
    private var index: [String: Value]?
    private var builtAt: Date = .distantPast

    init(
        minRebuildInterval: TimeInterval = 2,
        now: @escaping () -> Date = Date.init,
        build: @escaping () -> [String: Value]
    ) {
        self.build = build
        self.now = now
        self.minRebuildInterval = minRebuildInterval
    }

    func lookup<Result>(_ key: String, resolve: (Value) -> Result?) -> Result? {
        lock.lock()
        defer { lock.unlock() }
        if index == nil { rebuild() }
        if let value = index?[key], let result = resolve(value) { return result }
        guard now().timeIntervalSince(builtAt) >= minRebuildInterval else { return nil }
        rebuild()
        if let value = index?[key], let result = resolve(value) { return result }
        return nil
    }

    /// Nur unter `lock` aufrufen.
    private func rebuild() {
        index = build()
        builtAt = now()
    }
}

/// Status und Adresse dürfen bei geteilten Kennungen nie den jüngsten
/// Schreiber raten. Der Control-Socket kennt die PID genau dieses Tabs.
enum ChatsRegistrySelection {
    static func record(for entry: ChatsSessionEntry, records: [ClaudeSessionRecord],
                       live: ChatsLiveSnapshot?) -> ClaudeSessionRecord? {
        let chat = entry.session
        guard chat.provider == .claude, let key = chat.externalSessionID?.lowercased(), !key.isEmpty else { return nil }
        let matches = records.filter { $0.sessionID.lowercased() == key }
        if chat.isBackgroundChat {
            let workers = matches.filter { $0.isBackground && $0.jobID == chat.backgroundShortID && $0.jobID != nil }
            return workers.count == 1 ? workers.first : nil
        }
        guard chat.effectiveKind == .chat else { return nil }
        let ownPID = live?[chat.id]?.pid
        if entry.sharesConversation || matches.count > 1 || ownPID != nil {
            guard let live, let pid = ownPID, pid > 0, live[chat.id]?.isAttachedPTY == true,
                  !live.entries.contains(where: { $0.key != chat.id && $0.value.pid == pid }) else { return nil }
            let own = matches.filter { $0.pid == pid }
            guard own.count == 1, let record = own.first, record.kind == "interactive", record.jobID == nil,
                  AccountMovePlanner.normalize(chat.claudeProfileName) == AccountMovePlanner.normalize(record.profileName)
            else { return nil }
            return record
        }
        guard matches.count == 1, let record = matches.first, !record.isBackground,
              AccountMovePlanner.normalize(chat.claudeProfileName) == AccountMovePlanner.normalize(record.profileName),
              live?.entries.contains(where: { $0.key != chat.id && $0.value.pid == record.pid }) != true else { return nil }
        return record
    }
}

/// Registry-Index für einen CLI-Lauf: höchstens 1 s alt, damit `wait`-
/// Schleifen frische Werte sehen und `list` nicht je Session neu scannt.
typealias ChatsRegistryCache = ChatsTimedCache<[String: [ClaudeSessionRecord]]>

/// Ein Index, der je CLI-Lauf höchstens `maxAge` alt wird (Registry,
/// Codex-Prozesse).
final class ChatsTimedCache<Value>: @unchecked Sendable {
    private let build: () -> Value
    private let maxAge: TimeInterval
    private let lock = NSLock()
    private var cached: Value?
    private var builtAt: Date = .distantPast

    init(maxAge: TimeInterval = 1, build: @escaping () -> Value) {
        self.build = build
        self.maxAge = maxAge
    }

    func index(now: Date) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let cached, abs(now.timeIntervalSince(builtAt)) < maxAge { return cached }
        let fresh = build()
        cached = fresh
        builtAt = now
        return fresh
    }
}
