import Foundation

// MARK: - Exit-Code-Vertrag `whisperm8 chats`

/// Eigener Vertrag des `chats`-Namespace (dokumentiert im Hilfetext und in
/// docs/plans/whisperm8-chats-cli/): ein Agent leitet aus Exit-Code + stdout
/// allein den nächsten Schritt ab. `usage = 1` bleibt konsistent zum
/// `agent`-Namespace (Repo-Konvention vor grep-Konvention).
enum ChatsCLIExit {
    static let ok: Int32 = 0
    static let usage: Int32 = 1
    /// Referenz nicht auflösbar ODER mehrdeutig (Kandidaten auf stderr/JSON).
    static let notFound: Int32 = 3
    /// Guard-/Precondition-Konflikt (Selbst-Send, working-Ziel, tote PTY, Drift).
    static let conflict: Int32 = 4
    /// Socket-Befehl, aber App nicht erreichbar.
    static let appUnreachable: Int32 = 5
    /// Anfrage geschickt, keine Antwort in der Frist: vielleicht ausgeführt.
    /// Auch: Text in einem Antigravity-Chat eingefügt, Start nicht bestätigt.
    /// Nie blind wiederholen, erst `chats queue`/`tail` prüfen (WM8-85).
    static let outcomeUnknown: Int32 = 6
    /// Nur `wait`: Timeout ohne Ereignis.
    static let timeout: Int32 = 124
    /// SIGINT während eines blockierenden Befehls.
    static let interrupted: Int32 = 130
}

// MARK: - Dispatch

enum AgentChatsCLICommand {
    static func run(arguments: [String]) async -> Int32 {
        guard let first = arguments.first else {
            CLIIO.out(ChatsCLIHelp.text)
            return ChatsCLIExit.ok
        }
        let rest = Array(arguments.dropFirst())
        switch first {
        case "help", "--help", "-h":
            CLIIO.out(ChatsCLIHelp.text)
            return ChatsCLIExit.ok
        case "list":
            return await ChatsListCommand.run(rest, board: false)
        case "overview":
            // Alias: `list --sort attention --format board` — eine Logik,
            // ein JSON-Schema (Plan Paket 01).
            return await ChatsListCommand.run(rest, board: true)
        case "show":
            return await ChatsShowCommand.run(rest)
        case "tail":
            return await ChatsTailCommand.run(rest)
        case "address":
            return ChatsAddressCommand.run(rest)
        case "wait":
            return ChatsWaitCommand.run(rest)
        case "send":
            return ChatsSendCommand.run(rest)
        case "snapshot":
            return await ChatsSnapshotCommand.run(rest)
        case "since":
            return ChatsChangesCommand.since(rest)
        case "watch":
            return ChatsChangesCommand.watch(rest)
        case "board":
            return await ChatsBoardCommand.run(rest)
        case "enqueue":
            return ChatsQueueCommand.enqueue(rest)
        case "queue":
            return ChatsQueueCommand.list(rest)
        case "dequeue":
            return ChatsQueueCommand.cancel(rest)
        case "interrupt":
            return ChatsInterruptCommand.run(rest)
        case "submit":
            return ChatsSubmitCommand.run(rest)
        case "introduce":
            return ChatsIntroduceCommand.run(rest)
        case "desktop":
            return ChatsDesktopCommand.run(rest)
        case "inbox":
            return ChatsInboxCommand.run(rest)
        case "delivery":
            return ChatsDeliveryCommand.run(rest)
        case "files":
            return ChatsFilesCommand.run(rest)
        case "preview":
            return ChatsPreviewCommand.run(rest)
        case "open":
            return ChatsOpenCommand.run(rest)
        case "close":
            return ChatsCloseCommand.run(rest)
        case "reopen":
            return ChatsReopenCommand.run(rest)
        case "pin":
            return ChatsPinCommand.run(rest, pinned: true)
        case "unpin":
            return ChatsPinCommand.run(rest, pinned: false)
        case "move":
            return ChatsMoveCommand.run(rest)
        case "move-account":
            return ChatsMoveAccountCommand.run(rest)
        case "order":
            return ChatsOrderCommand.run(rest)
        case "window":
            return ChatsWindowCommand.run(rest)
        case "resume":
            return ChatsResumeCommand.run(rest)
        case "new":
            return ChatsNewCommand.run(rest)
        case "rename":
            return ChatsMutationCommand.run(rest, kind: .rename)
        case "group":
            return ChatsMutationCommand.run(rest, kind: .group)
        case "archive":
            return ChatsMutationCommand.run(rest, kind: .archive)
        case "archived":
            return ChatsArchivedCommand.run(rest)
        case "duplicates":
            return ChatsDuplicatesCommand.run(rest)
        case "accounts":
            return ChatsAccountsCommand.run(rest)
        case "unarchive":
            return ChatsUnarchiveCommand.run(rest)
        case "workspace":
            return ChatsWorkspaceCommand.run(rest)
        case "_prompt-guard":
            return ChatsPromptGuardStub.run()
        case "audit":
            return ChatsAuditCommand.run(rest)
        default:
            CLIIO.err("Unbekannter chats-Befehl: \(first)")
            CLIIO.out(ChatsCLIHelp.text)
            return ChatsCLIExit.usage
        }
    }
}

/// `chats _prompt-guard`: Der Send-Guard ist ausgebaut (05.11.2026).
/// Claude-Sessions, die vor dem Update gestartet wurden, rufen den
/// `UserPromptSubmit`-Hook aus ihren alten Settings noch auf — stilles Exit 0
/// statt Fehlermeldung bei jedem Prompt, bis sie neu starten. Das Hook-JSON
/// auf stdin wird trotzdem ganz gelesen: Ein Prompt über der Pipe-Puffergröße
/// (~64 KB, etwa ein eingefügtes Log) liefe sonst beim Schreiben der CLI in
/// ein EPIPE.
enum ChatsPromptGuardStub {
    static func run(input: FileHandle = .standardInput) -> Int32 {
        // Ein Terminal als stdin (Aufruf von Hand) nicht abwarten.
        if isatty(input.fileDescriptor) == 0 {
            _ = try? input.readToEnd()
        }
        return ChatsCLIExit.ok
    }
}

// MARK: - Options + Parser

struct ChatsListOptions: Equatable {
    var project: String?
    var status: String?
    var attentionOnly = false
    var all = false
    /// Deckt sich mit den Sidebar-Filtern der App: active = laufend ∪ offener
    /// Tab ∪ gepinnt · recent = active ∪ Aktivität < 14 Tage · all = alles.
    /// `nil` = Default (recent). `--all` ist Alias für `--scope all`.
    var scope: String?
    var openOnly = false           // nur offene Tabs
    var pinnedOnly = false         // nur gepinnte
    var sort = "activity"          // activity | attention
    var format = "table"           // table | board
    /// Zeilen-Deckel der Tabelle (Board kollabiert idle ohnehin). 0 = kein Limit.
    var limit = 50
    var json = false
}

/// `close` nimmt bewusst NUR explizite Refs (auch mehrere) — kein `--all`,
/// kein Filter-Flag: die Kandidatenauswahl trifft der Aufrufer (Jarvis) über
/// `list --open --json` + Bestätigung, die CLI schließt nie pauschal.
/// `--others`/`--right` sind die einzigen relativen Modi (Anker = genau eine
/// Ref, Wirkung nur im Fenster des Ankers).
struct ChatsCloseOptions: Equatable {
    var refs: [String] = []
    var json = false
    var mode = "explicit"          // explicit | others | right
    /// `--stop`: zusätzlich den laufenden Agenten beenden. Ohne dieses Flag
    /// bleibt `close` rein visuell (Tab zu, Prozess läuft weiter).
    /// Archiviert NICHT und löscht keinen Verlauf — die Session bleibt in der
    /// Sidebar und ist per `resume` wieder hochfahrbar.
    var stop = false
    /// Nur zusammen mit `--stop` erlaubt: hebt den Schutz arbeitender Agenten
    /// auf. Ein laufender Turn wird dadurch mitten in der Arbeit abgebrochen.
    var force = false
}

/// Refs + `--json` — gemeinsame Form der Batch-Befehle ohne Extra-Flags
/// (`pin`, `unpin`).
struct ChatsRefListOptions: Equatable {
    var refs: [String] = []
    var json = false
}

struct ChatsShowOptions: Equatable {
    var ref = ""
    var all = false
    var json = false
    /// Nur Claudes Rückblicke (Lesehilfe für Jarvis' Notizen).
    var recap = false
}

struct ChatsTailOptions: Equatable {
    var ref = ""
    var turns = ChatsTailFormatter.defaultTurns
    var chars = ChatsTailFormatter.defaultMaxChars
    var raw = false
    var all = false
    var json = false
}

enum ChatsCLIParser {
    typealias ParseError = AgentCLIParser.ParseError

    static func parseList(_ arguments: [String]) throws -> ChatsListOptions {
        var options = ChatsListOptions()
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--project":
                options.project = try nextValue(arguments, &index, for: arg)
            case "--status":
                let raw = try nextValue(arguments, &index, for: arg)
                guard AgentSessionRuntimeStatus(rawValue: raw) != nil else {
                    throw ParseError.invalidValue(flag: arg, value: raw, allowed: "working, awaitingInput, idle, stopped, errored")
                }
                options.status = raw
            case "--attention":
                options.attentionOnly = true
            case "--all":
                options.all = true
            case "--scope":
                let raw = try nextValue(arguments, &index, for: arg)
                guard raw == "active" || raw == "recent" || raw == "all" else {
                    throw ParseError.invalidValue(flag: arg, value: raw, allowed: "active, recent, all")
                }
                options.scope = raw
            case "--open":
                options.openOnly = true
            case "--pinned":
                options.pinnedOnly = true
            case "--sort":
                let raw = try nextValue(arguments, &index, for: arg)
                guard raw == "activity" || raw == "attention" else {
                    throw ParseError.invalidValue(flag: arg, value: raw, allowed: "activity, attention")
                }
                options.sort = raw
            case "--format":
                let raw = try nextValue(arguments, &index, for: arg)
                guard raw == "table" || raw == "board" else {
                    throw ParseError.invalidValue(flag: arg, value: raw, allowed: "table, board")
                }
                options.format = raw
            case "--limit":
                let raw = try nextValue(arguments, &index, for: arg)
                guard let value = Int(raw), value >= 0 else {
                    throw ParseError.invalidValue(flag: arg, value: raw, allowed: "Ganzzahl >= 0 (0 = kein Limit)")
                }
                options.limit = value
            case "--json":
                options.json = true
            default:
                throw ParseError.unknownFlag(arg)
            }
            index += 1
        }
        return options
    }

    static func parseClose(_ arguments: [String]) throws -> ChatsCloseOptions {
        var options = ChatsCloseOptions()
        for arg in arguments {
            switch arg {
            case "--json": options.json = true
            case "--stop": options.stop = true
            case "--force": options.force = true
            case "--others", "--right":
                let mode = String(arg.dropFirst(2))
                guard options.mode == "explicit" || options.mode == mode else {
                    throw ParseError.invalidValue(flag: arg, value: options.mode,
                                                  allowed: "entweder --others ODER --right")
                }
                options.mode = mode
            default:
                if arg.hasPrefix("-") { throw ParseError.unknownFlag(arg) }
                options.refs.append(arg)
            }
        }
        guard !options.refs.isEmpty else { throw ParseError.missingShortID }
        if options.mode != "explicit", options.refs.count != 1 {
            throw ParseError.tooManyPositionals
        }
        // Ohne --stop gibt es nichts zu erzwingen: das reine Schließen eines
        // Tabs ist nie destruktiv. `--force` allein wäre also entweder ein
        // Tippfehler oder eine Fehlannahme über die Wirkung — beides soll
        // laut, nicht still danebengehen.
        guard !options.force || options.stop else {
            throw ParseError.invalidValue(flag: "--force", value: "ohne --stop",
                                          allowed: "--force nur zusammen mit --stop")
        }
        return options
    }

    static func parseRefList(_ arguments: [String]) throws -> ChatsRefListOptions {
        var options = ChatsRefListOptions()
        for arg in arguments {
            switch arg {
            case "--json": options.json = true
            default:
                if arg.hasPrefix("-") { throw ParseError.unknownFlag(arg) }
                options.refs.append(arg)
            }
        }
        guard !options.refs.isEmpty else { throw ParseError.missingShortID }
        return options
    }

    static func parseShow(_ arguments: [String]) throws -> ChatsShowOptions {
        var options = ChatsShowOptions()
        var positionals: [String] = []
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--all": options.all = true
            case "--json": options.json = true
            case "--recap": options.recap = true
            default:
                if arg.hasPrefix("-") { throw ParseError.unknownFlag(arg) }
                positionals.append(arg)
            }
            index += 1
        }
        guard positionals.count == 1 else {
            throw positionals.isEmpty ? ParseError.missingShortID : ParseError.tooManyPositionals
        }
        options.ref = positionals[0]
        return options
    }

    static func parseTail(_ arguments: [String]) throws -> ChatsTailOptions {
        var options = ChatsTailOptions()
        var positionals: [String] = []
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--turns":
                options.turns = try positiveInt(arguments, &index, for: arg)
            case "--chars":
                options.chars = try positiveInt(arguments, &index, for: arg)
            case "--raw": options.raw = true
            case "--all": options.all = true
            case "--json": options.json = true
            default:
                if arg.hasPrefix("-") { throw ParseError.unknownFlag(arg) }
                positionals.append(arg)
            }
            index += 1
        }
        guard positionals.count == 1 else {
            throw positionals.isEmpty ? ParseError.missingShortID : ParseError.tooManyPositionals
        }
        options.ref = positionals[0]
        return options
    }

    // MARK: Helpers

    private static func nextValue(_ arguments: [String], _ index: inout Int, for flag: String) throws -> String {
        index += 1
        guard index < arguments.count else { throw ParseError.missingValue(flag) }
        let value = arguments[index]
        if value.hasPrefix("-") { throw ParseError.missingValue(flag) }
        return value
    }

    private static func positiveInt(_ arguments: [String], _ index: inout Int, for flag: String) throws -> Int {
        let raw = try nextValue(arguments, &index, for: flag)
        guard let value = Int(raw), value > 0 else {
            throw ParseError.invalidValue(flag: flag, value: raw, allowed: "positive Ganzzahl")
        }
        return value
    }
}

// MARK: - Gemeinsame Lade-/Auflösungs-Schicht

/// Geladener Kontext für einen Lese-Befehl: Workspace-Sicht + Identität.
struct ChatsCommandContext {
    var view: ChatsWorkspaceReader.View
    var caller: ChatsCallerIdentity
    var now: Date

    static func load(now: Date = Date()) -> ChatsCommandContext {
        let view = ChatsWorkspaceReader().load()
        return ChatsCommandContext(
            view: view,
            caller: .checked(sessions: { view.workspace.sessions }),
            now: now
        )
    }

    /// Nur Identität, leere Workspace-Sicht — für Befehle, die den Workspace
    /// nachweislich nicht brauchen (spart das Dekodieren der Workspace-Datei).
    static func loadWithoutWorkspace(now: Date = Date()) -> ChatsCommandContext {
        ChatsCommandContext(
            view: ChatsWorkspaceReader.View(
                workspace: .empty, uiState: nil, entries: [], projects: [],
                openTabIDs: [], pinnedSessionIDs: []
            ),
            caller: .checked(sessions: { ChatsWorkspaceReader().load().workspace.sessions }),
            now: now
        )
    }

    /// Default-Scope der Lese-Befehle: aktive Sessions (nicht archiviert,
    /// Aktivität < 14 Tage). `all` hebt beides auf.
    func scopedEntries(all: Bool) -> [ChatsSessionEntry] {
        guard !all else { return view.entries }
        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        return view.entries.filter {
            $0.session.status != .archived && $0.session.lastActivityAt > cutoff
        }
    }

    func isOpen(_ id: UUID) -> Bool { view.openTabIDs.contains(id) }
    func isPinned(_ id: UUID) -> Bool { view.pinnedSessionIDs.contains(id) }

    /// Scope-Auflösung mit App-Semantik (Sidebar-Filter Aktiv/Zuletzt/Alle).
    /// `active` = laufend (Live-Merge) ∪ offener Tab ∪ gepinnt.
    /// `liveAvailable == false` (App zu): persistierter Status `.running`
    /// zählt zusätzlich als aktiv — fängt App-Crash-Reste und extern laufende
    /// Sessions ab (GPT-Review). Läuft die App, ist ihr Live-Status
    /// autoritativ und der persistierte Status wird ignoriert.
    func scopedEntries(scope: String, liveRunningIDs: Set<UUID>, liveAvailable: Bool = true) -> [ChatsSessionEntry] {
        switch scope {
        case "all":
            return view.entries
        case "active":
            return view.entries.filter { entry in
                let id = entry.session.id
                let offlineRunning = !liveAvailable && entry.session.status == .running
                return entry.session.status != .archived
                    && (liveRunningIDs.contains(id) || isOpen(id) || isPinned(id) || offlineRunning)
            }
        default: // recent
            return scopedEntries(all: false)
        }
    }

    enum ResolveOutcome {
        case success(ChatsSessionEntry)
        case failure(Int32)
    }

    /// Ref auflösen und RefError einheitlich nach stderr + Exit-Code mappen.
    func resolve(ref: String, includeArchived: Bool) -> ResolveOutcome {
        let result = SessionRefResolver.resolve(
            ref: ref,
            entries: view.entries,
            selfID: caller.sessionID,
            includeArchived: includeArchived
        )
        switch result {
        case .success(let entry):
            return .success(entry)
        case .failure(.noSelfContext):
            CLIIO.err("@self funktioniert nur innerhalb einer WhisperM8-Session (WHISPERM8_SESSION_ID fehlt).")
            return .failure(ChatsCLIExit.notFound)
        case .failure(.notFound(let ref)):
            CLIIO.err("Keine Session gefunden für: \(ref)")
            return .failure(ChatsCLIExit.notFound)
        case .failure(.ambiguous(let ref, let candidates)):
            CLIIO.err("Fehler: „\(ref)\" ist mehrdeutig (\(candidates.count) Treffer):")
            for candidate in candidates {
                let short = ChatsOutput.shortID(candidate.id)
                CLIIO.err("  \(short)  \(candidate.projectName)/\(candidate.title)")
            }
            CLIIO.err("Präzisiere: projekt/titel oder UUID-Präfix.")
            return .failure(ChatsCLIExit.notFound)
        }
    }
}

// MARK: - list / overview

enum ChatsListCommand {
    static func run(_ arguments: [String], board: Bool) async -> Int32 {
        let options: ChatsListOptions
        do {
            var parsed = try board
                ? ChatsCLIParser.parseList(arguments)
                : ChatsCLIParser.parseList(arguments)
            if board {
                parsed.sort = "attention"
                parsed.format = "board"
            }
            options = parsed
        } catch {
            CLIIO.err(error.localizedDescription)
            return ChatsCLIExit.usage
        }

        let context = ChatsCommandContext.load()
        // Live-Merge zuerst — der App-Status (laufende PTYs) speist sowohl den
        // active-Scope als auch den Status-Merge.
        let live = ChatsLiveMerge.fetch()
        let liveRunningIDs = live?.attachedIDs ?? []

        // Scope auflösen: explizites --scope gewinnt, sonst --all → all, sonst
        // recent. --open/--pinned sind explizite Mitgliedschafts-Filter (offener
        // Tab / gepinnt) und dürfen NICHT recency-begrenzt sein — sie decken
        // sich mit den App-Sektionen (alle offenen Tabs / „Gepinnt N"), also
        // vollen Scope nehmen, wenn kein expliziter --scope gesetzt ist.
        let membershipFilter = options.openOnly || options.pinnedOnly
        let effectiveScope = options.scope
            ?? (options.all || membershipFilter ? "all" : "recent")
        var entries = context.scopedEntries(scope: effectiveScope, liveRunningIDs: liveRunningIDs,
                                            liveAvailable: live != nil)

        if options.openOnly { entries = entries.filter { context.isOpen($0.session.id) } }
        if options.pinnedOnly { entries = entries.filter { context.isPinned($0.session.id) } }

        if let projectFragment = options.project {
            let normalized = SessionRefResolver.normalize(projectFragment)
            let matchingProjects = Set(context.view.projects.filter {
                SessionRefResolver.normalize($0.name).contains(normalized)
                    || SessionRefResolver.normalize(($0.path as NSString).lastPathComponent).contains(normalized)
            }.map(\.id))
            guard !matchingProjects.isEmpty else {
                CLIIO.err("Kein Projekt gefunden für: \(projectFragment)")
                return ChatsCLIExit.notFound
            }
            entries = entries.filter { matchingProjects.contains($0.session.projectID) }
        }

        // Erst planen, dann proben: bestimmt der Runtime-Status das Ergebnis
        // nicht (kein --status/--attention/--sort attention/Board), steht die
        // Auswahl schon über `lastActivityAt` fest — dann werden nur die
        // tatsächlich ausgegebenen Sessions geprobt statt aller ~2.700.
        let plan = ChatsListPlanner.plan(entries: entries, options: options)
        let runtimeByID = await ChatsStatusProbe.probeAll(entries: plan.candidates, now: context.now, live: live)
        var items: [(entry: ChatsSessionEntry, runtime: ChatsRuntimeInfo)] = plan.candidates.map {
            let estimate = runtimeByID[$0.session.id] ?? ChatsRuntimeInfo(
                status: nil, source: "transcriptEstimate", since: nil, revision: nil,
                transcriptPath: nil, transcriptSizeBytes: nil, availability: .unsupported)
            return ($0, ChatsLiveMerge.merge(estimate: estimate, live: live?[$0.session.id]))
        }

        if let statusFilter = options.status {
            items = items.filter { $0.runtime.status?.rawValue == statusFilter }
        }

        let boardModel = AttentionModelBuilder.build(items: items, now: context.now)
        var boardItems = boardModel.items
        if options.attentionOnly {
            boardItems = boardItems.filter { $0.category == .needsYou || $0.category == .freshDone }
        }
        if options.sort == "activity" {
            boardItems.sort { $0.entry.session.lastActivityAt > $1.entry.session.lastActivityAt }
        }

        // Limit greift für JSON und Tabelle gleichermaßen. Im Fast-Path hat der
        // Planner schon gekürzt; hier fällt nur noch der Rest an, wenn der
        // Runtime-Status das Ergebnis-Set mitbestimmt hat. Board bleibt
        // ungekürzt — es kollabiert idle ohnehin und ist das Lagebild.
        var truncated = plan.truncated
        if plan.limitAfterProbe, options.format != "board",
           options.limit > 0, boardItems.count > options.limit {
            boardItems = Array(boardItems.prefix(options.limit))
            truncated = true
        }

        let queuedCounts = AgentPromptQueueLogic.openCounts(
            in: AgentPromptQueueStore.read(from: AgentPromptQueueStore.defaultFileURL()))

        if options.json {
            let payload = ChatsOutput.listJSON(
                items: boardItems,
                counts: boardModel.counts,
                selfID: context.caller.sessionID,
                generatedAt: context.now,
                live: live != nil,
                openTabIDs: context.view.openTabIDs,
                pinnedIDs: context.view.pinnedSessionIDs,
                totalInScope: plan.totalInScope,
                truncated: truncated,
                countsCoverFullScope: plan.countsCoverFullScope,
                queuedCounts: queuedCounts,
                liveStatuses: live,
                orderInfo: ChatsOrderInfo.byID(workspace: context.view.workspace, uiState: context.view.uiState)
            )
            CLIIO.out(ChatsOutput.encodeJSON(payload))
            if truncated {
                CLIIO.err("Zeige \(boardItems.count) von \(plan.totalInScope) Sessions — mehr mit --limit N (0 = alle).")
            }
        } else if options.format == "board" {
            ChatsOutput.printBoard(items: boardItems, counts: boardModel.counts,
                                   selfID: context.caller.sessionID, showAll: options.all, now: context.now,
                                   openTabIDs: context.view.openTabIDs, pinnedIDs: context.view.pinnedSessionIDs,
                                   queuedCounts: queuedCounts)
        } else {
            if truncated {
                CLIIO.err("Zeige \(boardItems.count) von \(plan.totalInScope) Sessions — mehr mit --limit N (0 = alle).")
            }
            ChatsOutput.printTable(items: boardItems, selfID: context.caller.sessionID, now: context.now,
                                   openTabIDs: context.view.openTabIDs, pinnedIDs: context.view.pinnedSessionIDs)
        }
        return ChatsCLIExit.ok
    }
}

// MARK: - show

/// `chats show <ref> --recap`: Claudes Rückblicke knapp, neueste zuerst.
enum ChatsRecapOutput {
    static func note(provider: AgentProvider, isEmpty: Bool) -> String? {
        guard isEmpty else { return nil }
        switch provider {
        case .claude:
            return "Noch kein Rückblick — Claude schreibt ihn nur, während du woanders bist (abschaltbar in /config)."
        case .codex:
            return "Codex-Chats schreiben keinen Rückblick."
        case .antigravity:
            return "Antigravity-Chats schreiben keinen Rückblick."
        }
    }

    static func json(entry: ChatsSessionEntry, recaps: [ClaudeRecap], now: Date) -> [String: Any] {
        var payload: [String: Any] = [
            "schemaVersion": 1,
            "generatedAt": ChatsOutput.iso(now),
            "ref": ChatsOutput.shortID(entry.session.id),
            "sessionID": entry.session.id.uuidString,
            "title": entry.session.title,
            "provider": entry.session.provider.rawValue,
            "recaps": recaps.map { recap -> [String: Any] in
                ["at": recap.at.map(ChatsOutput.iso) ?? NSNull(), "text": recap.text]
            },
        ]
        if let note = note(provider: entry.session.provider, isEmpty: recaps.isEmpty) { payload["note"] = note }
        return payload
    }

    static func lines(entry: ChatsSessionEntry, recaps: [ClaudeRecap], now: Date) -> [String] {
        var lines = ["Rückblicke · \(ChatsOutput.shortID(entry.session.id)) · \(entry.session.title)"]
        if let note = note(provider: entry.session.provider, isEmpty: recaps.isEmpty) {
            lines.append("  \(note)")
        }
        for recap in recaps {
            let age = recap.at.map { "vor " + ChatsOutput.relative(from: $0, to: now) } ?? "Zeit unbekannt"
            lines.append("  \(age): \(recap.text)")
        }
        return lines
    }
}

enum ChatsShowCommand {
    static func run(_ arguments: [String]) async -> Int32 {
        let options: ChatsShowOptions
        do {
            options = try ChatsCLIParser.parseShow(arguments)
        } catch {
            CLIIO.err(error.localizedDescription)
            return ChatsCLIExit.usage
        }

        let context = ChatsCommandContext.load()
        let entry: ChatsSessionEntry
        switch context.resolve(ref: options.ref, includeArchived: options.all) {
        case .success(let resolved): entry = resolved
        case .failure(let code): return code
        }

        let estimate = ChatsStatusProbe.probe(entry: entry, now: context.now)
        if options.recap {
            // Nur der Transcript-Pfad zählt — kein Live-Abruf bei der App.
            let recaps = entry.session.provider == .claude
                ? estimate.transcriptPath.map { ClaudeRecapReader.recaps(fileURL: URL(fileURLWithPath: $0)) } ?? []
                : []
            if options.json {
                CLIIO.out(ChatsOutput.encodeJSON(ChatsRecapOutput.json(entry: entry, recaps: recaps, now: context.now)))
            } else {
                for line in ChatsRecapOutput.lines(entry: entry, recaps: recaps, now: context.now) { CLIIO.out(line) }
            }
            return ChatsCLIExit.ok
        }

        let live = ChatsLiveMerge.fetch()
        let runtime = ChatsLiveMerge.merge(estimate: estimate, live: live?[entry.session.id])

        let isOpen = context.isOpen(entry.session.id)
        let isPinned = context.isPinned(entry.session.id)
        // Vorgemerkte Folgeaufträge direkt von Disk — auch bei geschlossener
        // App muss sichtbar sein, was noch aussteht.
        let queued = AgentPromptQueueLogic.visiblePrompts(
            for: entry.session.id,
            in: AgentPromptQueueStore.read(from: AgentPromptQueueStore.defaultFileURL()))

        // Modell der letzten Antwort (nur Claude; ein Rückwärts-Scan).
        let transcriptModel = entry.session.provider == .claude
            ? runtime.transcriptPath.flatMap {
                ClaudeTranscriptReader.lastAssistantModel(fileURL: URL(fileURLWithPath: $0))
            }
            : nil

        // Blockadeerklärung: warum fließt ein wartender Auftrag nicht ab?
        let transcriptModifiedAt = runtime.transcriptPath.flatMap { path -> Date? in
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        let blockReason = ChatsQueueBlockExplainer.reason(
            openCount: queued.filter(\.isOpen).count,
            runtimeStatus: runtime.status?.rawValue,
            statusSince: runtime.since,
            transcriptModifiedAt: transcriptModifiedAt,
            hasProcess: live?[entry.session.id]?.isAttachedPTY ?? (runtime.status != .stopped),
            now: context.now)
        let history = ChatsStatusJournal.recent(sessionID: entry.session.id, limit: 6)

        if options.json {
            var payload = ChatsOutput.sessionJSON(
                entry: entry, runtime: runtime,
                selfID: context.caller.sessionID, live: live != nil,
                liveStatus: live?[entry.session.id],
                isOpen: isOpen, isPinned: isPinned
            )
            payload["schemaVersion"] = 1
            payload["generatedAt"] = ChatsOutput.iso(context.now)
            payload["order"] = ChatsOrderInfo.byID(workspace: context.view.workspace, uiState: context.view.uiState)[entry.session.id] ?? NSNull()
            payload["detail"] = ChatsOutput.detailJSON(entry: entry, transcriptModel: transcriptModel)
            let waiting = queued.filter(\.isOpen)
            var queueDict: [String: Any] = [
                "openCount": waiting.count,
                "needsReviewCount": queued.filter(\.needsReview).count,
                "prompts": queued.map { prompt in
                    ChatsQueueSupport.json(
                        for: prompt,
                        position: waiting.firstIndex { $0.id == prompt.id }.map { $0 + 1 })
                },
            ]
            if let code = ChatsQueueBlockExplainer.code(for: blockReason) {
                queueDict["blockReason"] = code
                queueDict["blockExplanation"] = ChatsQueueBlockExplainer.line(for: blockReason) ?? ""
            }
            payload["queue"] = queueDict
            if !history.isEmpty {
                payload["statusHistory"] = history.map { entry -> [String: Any] in
                    [
                        "at": ChatsOutput.iso(entry.at),
                        "from": entry.from ?? NSNull(),
                        "to": entry.to ?? NSNull(),
                        "signal": entry.signal,
                        "source": entry.source,
                    ]
                }
            }
            CLIIO.out(ChatsOutput.encodeJSON(payload))
        } else {
            ChatsOutput.printShow(entry: entry, runtime: runtime,
                                  selfID: context.caller.sessionID, now: context.now,
                                  isOpen: isOpen, isPinned: isPinned,
                                  transcriptModel: transcriptModel)
            if let summary = ChatsQueueSupport.summary(open: queued) {
                CLIIO.out("")
                CLIIO.out("── WARTESCHLANGE " + String(repeating: "─", count: 36))
                CLIIO.out(summary)
                let waiting = queued.filter(\.isOpen)
                for prompt in queued {
                    CLIIO.out("  " + ChatsQueueSupport.line(
                        for: prompt,
                        position: waiting.firstIndex { $0.id == prompt.id }.map { $0 + 1 },
                        now: context.now))
                }
                if let explanation = ChatsQueueBlockExplainer.line(for: blockReason) {
                    CLIIO.out(explanation)
                }
            }
            if !history.isEmpty {
                CLIIO.out("")
                CLIIO.out("── STATUSVERLAUF " + String(repeating: "─", count: 36))
                for entry in history {
                    let from = entry.from ?? "–"
                    let to = entry.to ?? "–"
                    CLIIO.out("  \(ChatsOutput.relative(from: entry.at, to: context.now)) her  "
                              + "\(from) → \(to)  (\(entry.signal), \(entry.source))")
                }
            }
        }
        return ChatsCLIExit.ok
    }
}

// MARK: - tail

enum ChatsTailCommand {
    static func run(_ arguments: [String]) async -> Int32 {
        let options: ChatsTailOptions
        do {
            options = try ChatsCLIParser.parseTail(arguments)
        } catch {
            CLIIO.err(error.localizedDescription)
            return ChatsCLIExit.usage
        }

        let context = ChatsCommandContext.load()
        let entry: ChatsSessionEntry
        switch context.resolve(ref: options.ref, includeArchived: options.all) {
        case .success(let resolved): entry = resolved
        case .failure(let code): return code
        }

        let runtime = ChatsStatusProbe.probe(entry: entry, now: context.now)
        guard runtime.availability == .available, let path = runtime.transcriptPath else {
            // Kein Transcript ist eine gültige Antwort, kein Fehler (Plan Paket 01).
            let reason: String
            switch runtime.availability {
            case .missingExternalSessionID:
                reason = "Session hat noch keine externe Session-ID — Transcript entsteht mit dem ersten Prompt."
            case .missingTranscript:
                reason = "Transcript-Datei nicht gefunden (evtl. bereinigt oder Session nie gestartet)."
            case .unsupported:
                reason = "Session-Art \(entry.session.effectiveKind.displayName) hat kein eigenes Transcript."
            case .available:
                reason = ""
            }
            if options.json {
                CLIIO.out(ChatsOutput.encodeJSON([
                    "schemaVersion": 1,
                    "availability": runtime.availability.rawValue,
                    "turns": [Any](),
                ]))
            } else {
                CLIIO.out("Kein Transcript verfügbar: \(reason)")
            }
            return ChatsCLIExit.ok
        }

        let fileURL = URL(fileURLWithPath: path)
        // Tail-Bytes proportional zum Zeichen-Budget wählen — Standard 256 KB
        // reicht für die Default-Turns; große Budgets lesen mehr.
        let tailBytes = max(262_144, options.chars * 8)
        let transcript = entry.session.provider == .claude || entry.session.effectiveKind == .backgroundChat
            ? ClaudeTranscriptReader.readTail(fileURL: fileURL, tailBytes: tailBytes)
            : CodexTranscriptReader.readTail(fileURL: fileURL, tailBytes: tailBytes)

        if options.raw {
            guard let text = ChatsTailFormatter.lastAssistantText(transcript: transcript) else {
                CLIIO.out("Keine Assistant-Message im Tail gefunden.")
                return ChatsCLIExit.ok
            }
            if options.json {
                CLIIO.out(ChatsOutput.encodeJSON(["schemaVersion": 1, "raw": text]))
            } else {
                CLIIO.outRaw(text + "\n")
            }
            return ChatsCLIExit.ok
        }

        let rendered = ChatsTailFormatter.render(
            transcript: transcript, turns: options.turns, maxChars: options.chars
        )
        if options.json {
            CLIIO.out(ChatsOutput.encodeJSON([
                "schemaVersion": 1,
                "availability": "available",
                "turnCount": rendered.turnCount,
                "truncated": rendered.wasTruncated,
                "text": rendered.text,
            ]))
        } else {
            let header = "\(entry.projectName)/\(entry.session.title) · \(entry.session.provider.rawValue)"
                + " · \(runtime.status?.rawValue ?? "unknown")"
                + (runtime.transcriptSizeBytes.map { " · Transcript \(ChatsOutput.byteString($0))" } ?? "")
            CLIIO.err(header)
            if rendered.wasTruncated {
                CLIIO.err("Hinweis: Ausgabe auf \(options.chars) Zeichen gekürzt (--chars).")
            }
            CLIIO.out(rendered.text)
        }
        return ChatsCLIExit.ok
    }
}

// MARK: - Hilfetext

enum ChatsCLIHelp {
    static let text = """
    whisperm8 chats — Agent-Sessions sehen und verwalten (Jarvis-CLI)

    LESEN (App optional; ohne App: Status aus Transcripts geschätzt)
      whisperm8 chats list [--project P] [--status S] [--attention]
                           [--scope active|recent|all] [--open] [--pinned] [--all]
                           [--sort activity|attention] [--format table|board]
                           [--limit N] [--json]
                           Tabelle/JSON zeigen höchstens 50 (--limit 0 = alle);
                           die Kürzung meldet eine Zeile auf stderr.
                           JSON: „account“ = Claude-Konto jedes Claude-Chats
                           („main“ fürs Hauptkonto), null bei Codex/Terminal.
      whisperm8 chats overview [--json]        Alias: list --sort attention --format board
      whisperm8 chats show <ref> [--all] [--json]
      whisperm8 chats show <ref> --recap [--json]
                           Nur Claudes eigene Rückblicke („Ziel ist … Zuletzt …“),
                           die drei neuesten — Lesehilfe für Board-Notizen.
                           Codex-Chats und Chats ohne Rückblick: leere Liste.
      whisperm8 chats tail <ref> [--turns N] [--chars N] [--raw] [--all] [--json]
      whisperm8 chats address <ref> [--json]
                           uds:-Adresse eines laufenden Claude-Chats für natives
                           SendMessage({to: "uds:…"}) — über alle Claude-Konten.
                           Nicht erreichbar (Codex, gestoppt, kein Postfach) →
                           Exit 4, dann `send`/`enqueue` nehmen.
      whisperm8 chats wait [--ref R]… [--until attention|idle|statusChange]
                           [--since REV] [--timeout SEC] [--json]
      whisperm8 chats audit [--limit N] [--session <ref>] [--json]
      whisperm8 chats archived [query] [--project P] [--group G] [--provider claude|codex|antigravity]
                               [--since D] [--until D] [--content "text"] [--limit N] [--json]
                               Archiv durchsuchen (D: yyyy-MM-dd oder 14d/8w)
      whisperm8 chats duplicates [--json]
                               Chats mit derselben externen Sitzung; nennt, welcher
                               bleibt, und schlägt die übrigen zum Archivieren vor
      whisperm8 chats accounts [--json]
                               Claude-Konten mit letztem Limit-Stand und freien
                               Limit-Zurücksetzungen (Anzahl, Art, Ablauf, ob gerade
                               nutzbar). Nur von Disk, keine Live-Abfrage, kein
                               Einlösen. JSON: wm8.accounts/1.

    HANDELN (App muss laufen — sonst Exit 5)
      Für Agenten: Jeder Text an einen fremden Chat braucht vorher das Ja des Nutzers,
      bei send ebenso wie bei enqueue und bei resume mit Auftrag. Ohne Rückfrage gehen
      nur Meldungen an den eigenen Supervisor über den im Auftrag genannten Rückweg und
      Aufträge, die der Nutzer schon freigegeben hat.
      whisperm8 chats send <ref> [--] "<prompt>" [--answer] [--no-queue] [--if-status S,S] [--no-submit]
                      [--force] [--json] [--wait-started[=Sekunden]]
                               Arbeitet ein Claude-Chat und ist sein Feld frei, geht der Text
                               sofort hinein; Claude liest ihn nach dem laufenden Schritt.
                               „Eingereiht“ heißt: angenommen, noch nicht gelesen. Bis zum
                               Turn-Ende warten: enqueue.
                               Geht es nicht sofort (Rückfrage offen, startet, Entwurf im
                               Feld, Limit, Bildpfad im Text), wird vorgemerkt statt abgesagt;
                               --no-queue sagt wie früher ab (Exit 4).
                               --answer: auch in eine offene Rückfrage (sonst nie, auch
                               nicht mit --force). Mit --if-status wird nie automatisch
                               vorgemerkt. Terminal-Tab ohne Einfüge-Modus (read, laufender
                               Befehl): Text wie getippt, jeder Zeilenumbruch ist ein Enter.
                               --wait-started (Standard 20 s, sonst =N): wartet, bis der Chat arbeitet;
                               meldet gestartet, vorgemerkt oder nicht angekommen mit Grund
                               (am Limit, wartet auf Antwort, gestoppt; Exit 0/4/124).
                               Am Nutzungslimit lehnt send ab (notReady), enqueue stellt danach zu.
    FÜR AGENTEN (maschinenlesbarer Vertrag — Textausgabe ist nur Diagnose)
      whisperm8 chats snapshot [--include idle] [--limit N] [--json]
                               Kompaktes Lagebild über ALLE Sessions
                               (wm8.overview/1). Zähler decken den vollen
                               Bestand, die Liste nur das Handlungsrelevante;
                               Kürzung wird in `coverage` ausgewiesen.
      whisperm8 chats since --cursor <c> [--limit N] [--json]
                               Änderungen seit Cursor (wm8.changes/1).
                               `gap: true` = Cursor abgelaufen → snapshot ziehen.
      whisperm8 chats watch [--cursor <c>] [--interval S] [--timeout S]
                               NDJSON-Strom derselben Ereignisse; für Sidecars.
                               Enthält auch Board-Ereignisse ("kind": "board").

    JARVIS-BOARD (ein Board je Jarvis-Session, Ablage jarvis-board.json)
      whisperm8 chats board [--owner @self|<ref>] [--all] [--json]
                               Board lesen (auch bei geschlossener App, wm8.board/1).
                               Sortiert: needsYou, done, running, parked; darin
                               ältestes updatedAt zuerst. Kein Board → isActive
                               false, entries leer (Exit 0).
      whisperm8 chats board set <ref> [--light needsYou|running|done|parked]
                          [--mission "…"] [--work "…"] [--needs "…"] [--blocker "…"] [--json]
                               Eintrag auf dem EIGENEN Board anlegen/ändern; nicht
                               genannte Felder bleiben, neu ohne --light = running.
                               mission = Ziel, work = Arbeitspaket (woran er
                               arbeitet, kein Einzelschritt), needs = Eingriff des
                               Users, blocker = was ihn aufhält. --next ist der
                               alte Name von --work. Texte einzeilig, max. 160
                               Zeichen. Legt das Board bei Bedarf an (aktiv).
                               Der eigene Chat nie.
      whisperm8 chats board milestone <ref> "<text>" [--json]
                               Meilenstein (Ergebnis: Commit, Tests grün,
                               Entscheidung) vorn anhängen; Zeit setzt die App,
                               die 20 neuesten bleiben. Chat muss auf dem Board
                               stehen.
      whisperm8 chats board remove <ref> [--json]        Eintrag entfernen
      whisperm8 chats board clear [--json]               alle Einträge entfernen
      whisperm8 chats board activate|deactivate [--json] eigenes Board ein-/ausschalten

      whisperm8 chats enqueue <ref> -- "<prompt>" [--json]
                               Folgeauftrag vormerken. Anders als `send` kein
                               Status-Guard: ein ARBEITENDER Chat ist der
                               Normalfall. Zustellung beim nächsten Turn-Ende,
                               höchstens einmal, in Einstell-Reihenfolge. Ist
                               der Chat frei, geht es sofort raus.
      whisperm8 chats queue [<ref>] [--json]             Was wartet? (auch bei geschlossener App)
      whisperm8 chats dequeue <ref> <ID|Nr>… | --all
                               Offene Aufträge stornieren. Sicher ist die
                               Kurz-ID aus `chats queue <ref>`; eine Nummer
                               verschiebt sich, sobald vorn zugestellt wird.
      whisperm8 chats interrupt <ref> [--force] [--clear-input] [--json]
                               ESC an working-Session. --clear-input schickt
                               danach ein Ctrl+C hinterher und leert den
                               Composer (die CLI legt den abgebrochenen Prompt
                               sonst dorthin zurück) — löscht auch einen
                               etwaigen User-Entwurf, deshalb opt-in.
      whisperm8 chats submit <ref> [--json]
                               Schickt den Text ab, der im Eingabefeld eines
                               ruhenden Claude-Chats steht (liegengebliebener
                               Auftrag), ohne neuen Text. Nie in eine Freigabe.
      whisperm8 chats delivery [instant [--only <ref>] | queue] [--json]
                               Notbremse der Sofort-Zustellung, auch für Chats. `queue`:
                               `send` an arbeitende Chats wartet wieder bis zum Turn-Ende.
                               `instant`: wieder sofort (ab Werk). Ohne Angabe der Stand;
                               Exit 4, wenn sie an ist, aber nicht wirkt.
      whisperm8 chats introduce <Name> [--json]
                               Nur für einen Chat der Claude-Desktop-App: Name, unter
                               dem er schreibt. Sonst gilt sein Titel bis zum Doppelpunkt.
      whisperm8 chats desktop [on | off] [--json]
                               Chats der Desktop-App und in WhisperM8 schreiben sich
                               direkt (ab Werk an, ohne Bestätigung). `off` schaltet beide
                               Richtungen ab. An einen Desktop-Chat gehen `send` und
                               `enqueue` wie an jeden anderen.
      whisperm8 chats inbox [--wait | --ack ID | --reject ID] [--session ID]
                               Für das Plugin whisperm8 in einem Desktop-Chat: seine
                               Nachrichten abholen.
      whisperm8 chats preview [--json] -- <Dateipfad>    In der Ablage des eigenen Chats zeigen
      whisperm8 chats files folder                         Privater Ausgabeordner für diesen Chat
      whisperm8 chats files list                           Namen, IDs und Stand der eigenen Ablage
      whisperm8 chats files remove <ID> --confirm <Stand>  Eintrag entfernen, Original behalten
      whisperm8 chats files clear --confirm <Stand>        Eigene Ablage leeren, Originale behalten
      whisperm8 chats open <ref> [--json]
      whisperm8 chats close <ref> [<ref>…] [--json]      NUR den UI-Tab schließen — Session,
                                                         PTY, Pin und Transcript bleiben
      whisperm8 chats close <ref> --stop [--force]       Tab schließen UND den laufenden Agenten
                                                         beenden. Archiviert nicht, löscht keinen
                                                         Verlauf — resume bleibt möglich.
                                                         Arbeitende Agenten sind geschützt: der
                                                         ganze Aufruf scheitert mit Exit 4, bis
                                                         --force es ausdrücklich erzwingt.
      whisperm8 chats close --others|--right <ref>       alle anderen / rechts vom Anker (dessen Fenster)
      whisperm8 chats reopen [--json]                    zuletzt geschlossenen Tab wiederherstellen
      whisperm8 chats pin <ref> [<ref>…] [--json]        Sidebar-Pin setzen (unpin: entfernen)
      whisperm8 chats order [--tabs] <ref> [<ref>…] [--last <ref>]… [--dry-run] [--json]
                           Reihenfolge der Chats eines Projekts in der Seitenleiste
                           setzen; die Projekt-Ansicht folgt. Genannte Chats
                           kommen in dieser Folge nach vorn, --last ans Ende, die
                           übrigen behalten ihre Folge dazwischen. Alle Chats
                           müssen im selben Projekt liegen. --dry-run: Vorschau.
                           --tabs: dasselbe für die Tabs eines Fensters; die Tabs
                           des Projekts rücken als Block an die Stelle des ersten,
                           Tabs anderer Projekte behalten ihre Folge.
      whisperm8 chats move <ref> --window <primary|id>   Tab in anderes (bestehendes) Fenster
      whisperm8 chats window list [--json]               Fenster-Inventar (IDs für move)
      whisperm8 chats resume <ref> [--prompt "…" | -- "…"] [--json]
                               geschlossenen Chat wieder hochfahren; mit Auftrag
                               geht er raus, sobald das Eingabefeld steht
      whisperm8 chats new --project <pfad|name> [--provider claude|codex|antigravity|terminal] [--title T] [--prompt "…"] [--command "…"]
                          [--account <profil>] [--model <id>] [--json]
                               --model: nur Claude Code, nur beim Erststart. Kein Wechsel des Standards.
                               Claude-Konto: ohne --account das in WhisperM8 unter
                               Einstellungen → Konten aktive Konto. Abgemeldet,
                               abgelaufen oder verschwunden → Abbruch (Exit 3),
                               nie still main. --account main = Hauptkonto;
                               Groß-/Kleinschreibung egal. Die Meldung nennt das
                               Konto (--json: session.account/accountSource).
      whisperm8 chats move-account <ref> [<ref>…] --to <profil> [--dry-run] [--json]
                               Bestehende Claude-Chats in ein anderes Claude-Konto
                               umziehen (wie „Zu Account verschieben" in der App:
                               Transcript wandert, Stempel folgt, Journal für
                               „Letzten Kontowechsel rückgängig machen").
                               --dry-run zeigt nur die Vorschau. Übersprungen mit
                               Grund: laufend, Hintergrund-Agent, kein Claude-Chat,
                               schon im Zielkonto, Kollision, Ziel nicht eingeloggt
                               oder Login abgelaufen. --to main zieht zurück ins
                               Hauptkonto. Exit 0 = alle im Zielkonto, 4 = nicht alle.
      whisperm8 chats move-account <ref>… --to <profil> --stop-and-resume [--force]
                               Ruhende laufende Chats anhalten, nach dem
                               Prozessende umziehen und zum Neustart vormerken
                               (startet beim Anzeigen des Tabs); die eigene
                               Session nie. Beschäftigte Chats (Turn, Rückfrage,
                               Hintergrund-Tasks) und Chats mit vermutlich
                               ungesendetem Entwurf hält es nicht an, sondern merkt
                               sie vor: sie wechseln nach dem Turn (outcome
                               scheduled; --dry-run zeigt wouldSchedule). Das gilt
                               nur bei eingeschaltetem accountSwitchAfterTurnEnabled,
                               sonst bleiben sie übersprungen. --force hält sie
                               sofort an.
                               Hat das Zielkonto den Ordner nie freigegeben
                               (Trust-Dialog), wird ohne --force nichts angehalten
                               und nichts vorgemerkt (stopBlocked trustMissing):
                               der Neustart bliebe im Dialog „No, exit“ hängen.
                               Ausweg: den Ordner einmal im Zielkonto öffnen und
                               freigeben, oder --force.
      whisperm8 chats rename <ref> "<titel>" | --reset [--json]
      whisperm8 chats group <ref> "<gruppe>" | --clear [--json]
      whisperm8 chats archive <ref> [--force] [--json]
      whisperm8 chats unarchive <ref> [--resume|--open] [--json]
                               nur Archiv-Markierung entfernen; Start/Fokus NUR
                               über die expliziten Flags (Compound)
      whisperm8 chats workspace list [--json]            Grid-Workspaces (Sidebar-Sektion)
      whisperm8 chats workspace create "<name>" [--color #RRGGBB] [<ref> …] [--json]
                               Workspace anlegen; weitere <ref>s füllen die Slots
                               in Reihenfolge (Kapazität wächst passend mit).
      whisperm8 chats workspace open <name|id> [--slot N] [--json]
                               Workspace sichtbar machen + Fenster nach vorn.
                               Rein visuell: startet keine Prozesse, ändert keine
                               Slots. --slot N fokussiert die Kachel (1-basiert);
                               leerer Slot ist kein Fehler. Gehört der Workspace
                               einem anderen Fenster, wird dieses fokussiert.
      whisperm8 chats workspace rename <name|id> "<neu>" [--json]
      whisperm8 chats workspace add <name|id> <ref> [--slot N] [--json]
                               --slot N jenseits der aktuellen Stufe erweitert das
                               Grid automatisch (bis 3×3); ein vorhandenes Mitglied
                               wird mit --slot N verschoben/getauscht.
      whisperm8 chats workspace remove <name|id> <ref> [--keep-slot] [--json]
                               nur Slot — Tab/Prozess bleiben. Default kompaktiert
                               (übrige rücken nach vorn, Stufe fällt); --keep-slot
                               lässt den Slot leer stehen (Positionen stabil).
      whisperm8 chats workspace delete <name|id> [--force] [--json]
                               Gruppe löschen — Slots sind Referenzen, Chats/Tabs
                               bleiben. Belegte Workspaces verlangen --force.

    REFERENZEN (<ref>)
      projekt/titel-fragment   Fuzzy, muss eindeutig sein (sonst Exit 3 + Kandidaten)
      titel-fragment           Fuzzy über alle Projekte
      UUID oder Präfix ≥ 8     exakt — WhisperM8-ID oder Session-ID der CLI
                               (Transcript-Dateiname <id>.jsonl)
      @self                   die aufrufende Session (WHISPERM8_SESSION_ID)

    EXIT-CODES
      0 ok · 1 Usage · 3 nicht gefunden/mehrdeutig · 4 Guard-Konflikt
      5 App nicht erreichbar · 6 Ausgang unklar (keine Antwort in der Frist, oder in
      Antigravity eingefügt, aber nicht bestätigt; nicht wiederholen, erst
      chats queue/tail und den Chat prüfen) · 124 wait-Timeout · 130 unterbrochen

    Alle --json-Objekte tragen schemaVersion und markieren geschätzte Status
    mit "source": "transcriptEstimate". Ergebnis auf stdout, Rest auf stderr.
    """
}
