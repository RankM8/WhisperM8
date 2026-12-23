import Foundation

struct AgentLaunchCommand: Equatable {
    var executablePath: String
    var arguments: [String]
    var workingDirectory: String
    /// Keyboard-Shortcut-Profil fuer den Terminal-Handler. Wird vom Builder
    /// passend zur Session-Art gesetzt (Codex-Chat, Claude-Code-Chat,
    /// Claude-Agents-View). Die Agents-View-TUI nutzt eine eigene Eingabe-
    /// Implementation und braucht andere Byte-Sequenzen (z. B. CSI-u fuer
    /// Shift+Enter statt Backslash-Continuation).
    var keyboardProfile: TerminalKeyboardProfile = .claudeCodeChat
    /// Zusaetzliche Env-Variablen fuer den Launch, gemerged ueber das
    /// LoginShellEnvironment (z. B. `CLAUDE_CONFIG_DIR` fuer Account-Profile).
    var environmentOverrides: [String: String] = [:]
    /// Keys, die auch aus dem geerbten Login-/App-Environment entfernt werden
    /// muessen. Attach nutzt dies, um keine fremden GPT-Kapazitaetswerte zu erben.
    var environmentRemovals: Set<String> = []
    /// `true` wenn der Builder statt des angefragten `--resume` ein
    /// `claude attach` gebaut hat, weil die Session gerade als Background-
    /// Agent beim Supervisor laeuft. Die View unterlaesst dann das
    /// Hook-Bridge-Tracking — die `--settings`-Argumente der Bridge wurden
    /// im Attach-Argv nicht angehaengt.
    var isBackgroundAttachFallback: Bool = false
    /// Gesetzt, wenn der Attach einem Daemon-Abzweig gilt: die neue
    /// Session-ID, auf die der Chat VOR dem Start umgebunden wird.
    var reboundExternalSessionID: String? = nil

    /// Läuft im PTY nur ein `claude attach`-Client (Resume-Fallback ODER
    /// Background-Chat)? Dann gehört der Verlauf dem Worker beim Daemon:
    /// Beim Beenden des Tabs oder der App bekommt er KEIN Ctrl+C — der
    /// Client könnte es an den Worker weiterreichen und dessen Turn abbrechen.
    var isClaudeAttach: Bool {
        arguments.first == "attach"
    }

    /// Bekommt dieser Prozess beim Stoppen (Tab zu, App-Quit, Kontowechsel)
    /// das höfliche 2× Ctrl+C? Nur echte TUIs, die damit Resume-Hinweis und
    /// letzten JSONL-Flush schreiben.
    var sendsInterruptOnStop: Bool {
        !isClaudeAttach
    }
}

enum AgentCommandError: LocalizedError, Equatable {
    case commandNotFound(String)
    case missingProject(String)
    case missingExternalSessionID(String)
    case missingBackgroundShortID(String)
    /// Die Sitzung läuft schon in einem anderen Claude-Prozess (Registry).
    case sessionAlreadyRunning(title: String, pid: Int32)
    /// Ein anderer Chat startet dieselbe Sitzung gerade (noch nicht in der Registry).
    case sessionStartingElsewhere(title: String, otherChat: String)
    /// Die Codex-Sitzung läuft schon (`CodexSessionRunningGuard`).
    case codexSessionRunning(title: String, conflict: CodexRunningConflict)
    /// Die agy-Konversation läuft schon (`AntigravitySessionLock`).
    case antigravitySessionRunning(title: String)
    /// Der vorige agy-Prozess dieses Chats läuft noch aus.
    case antigravityPreviousRunEnding(title: String)

    var errorDescription: String? {
        switch self {
        case .commandNotFound(let command):
            return "\(command) CLI is not installed."
        case .missingProject(let path):
            return "Project folder does not exist: \(path)"
        case .missingExternalSessionID(let title):
            return "Cannot resume \(title): the original agent session ID was not indexed yet. Refresh sessions or start a new chat explicitly."
        case .missingBackgroundShortID(let title):
            return "Cannot attach to background agent \(title): no short ID stored yet. Spawn the agent first."
        case .sessionAlreadyRunning(let title, let pid):
            return String(localized: "Cannot resume \(title): this conversation is already running in another Claude process (PID \(String(pid))). Close that process first, a second start would run the same conversation twice.")
        case .codexSessionRunning(let title, .otherChat(let other)):
            return String(localized: "Cannot resume \(title): this conversation is already running in the chat “\(other)”. Close that chat first; a second Codex process would run the same conversation twice.")
        case .codexSessionRunning(let title, .otherChatEnding(let other, let process)):
            return String(localized: "Cannot resume \(title): the chat “\(other)” was closed, but its Codex process (PID \(String(process.pid))) is still running. Wait a few seconds and try again. If it does not end, use “End Process”.")
        case .codexSessionRunning(let title, .ownPreviousRun(let process)):
            return String(localized: "Cannot resume \(title): the previous run of this chat is still ending (Codex process PID \(String(process.pid))). Wait a few seconds and try again. If it does not end, use “End Process”.")
        case .codexSessionRunning(let title, .outsideApp(let process, true)):
            let pid = process.pid
            return String(localized: "Cannot resume \(title): a Codex process outside WhisperM8 (PID \(String(pid))), probably in a terminal window, was started with this conversation and is still running. Close it there, or use “End Process”. A second Codex process on the same conversation would run it twice.")
        case .codexSessionRunning(let title, .outsideApp(let process, false)):
            let pid = process.pid
            return String(localized: "Cannot resume \(title): this conversation is already running in a Codex process without a terminal (PID \(String(pid))), for example a subagent job. If that job is no longer needed, use “End Process”. A second Codex process would run the same conversation twice.")
        case .antigravityPreviousRunEnding(let title):
            return String(localized: "Cannot resume \(title): the previous run of this chat is still ending. Wait a few seconds and try again.")
        case .antigravitySessionRunning(let title):
            return String(localized: "Cannot resume \(title): this Antigravity conversation is already running, in another chat or a terminal window. Close it there first; a second agy process would run the same conversation twice.")
        case .sessionStartingElsewhere(let title, let otherChat):
            return String(localized: "Cannot resume \(title): the chat “\(otherChat)” is starting this conversation right now. A second start would run the same conversation twice. Close one of the two chats, or try again in a few seconds.")
        }
    }
}

struct AgentCommandBuilder {
    var commandResolver: (String) -> String? = { command in
        if command == "codex" {
            return CodexStatusProbe().commandPath(command)
        }
        return Self.commandPath(command)
    }

    /// Liefert nutzerdefinierte Extra-Argumente für einen Provider (aus AppPreferences).
    /// Standard liest aus `AppPreferences.shared`, im Test überschreibbar.
    var extraArgumentsResolver: (AgentProvider) -> [String] = { provider in
        let raw: String
        switch provider {
        case .codex: raw = AppPreferences.shared.codexExtraArguments
        case .claude: raw = AppPreferences.shared.claudeExtraArguments
        case .antigravity: raw = AppPreferences.shared.antigravityExtraArguments
        }
        return Self.parseArguments(raw)
    }

    /// Hält ein agy-Prozess die Konversation schon? Im Test überschreibbar.
    var antigravityConversationRunning: (String) -> Bool = { conversationID in
        AntigravitySessionLock.isHeld(conversationID: conversationID)
    }

    /// Gibt es agys Sitzungsdatei noch? Im Test überschreibbar.
    var antigravityConversationExists: (String) -> Bool = { conversationID in
        AntigravitySessionLock.conversationExists(conversationID: conversationID)
    }

    /// Läuft der vorige Prozess dieses Chats noch aus (Neustart des Tabs)?
    var antigravityPreviousRunEnding: (UUID) -> Bool = { localID in
        ProcessTerminationLedger.shared.isEnding(localID: localID)
    }

    var codexServiceTierResolver: () -> CodexServiceTier = {
        CodexServiceTier.resolve(AppPreferences.shared.regieChatTier)
    }

    /// Liefert die Env-Overrides fuer das Claude-Account-Profil einer Session
    /// (`CLAUDE_CONFIG_DIR`). Default liest die echten Profile von der Platte,
    /// im Test ueberschreibbar. `nil`/main → leeres Dict.
    var claudeProfileEnvironmentResolver: (String?) -> [String: String] = { profileName in
        ClaudeAccountProfiles().environmentOverrides(forProfile: profileName)
    }

    var proxyModelsResolver: () -> Set<String>? = { ClaudeCodeProxyModelRegistry.shared.knownModels }
    var gptBackendEnabledResolver: () -> Bool = {
        AppPreferences.shared.claudeGPTBackendEnabled
    }

    /// `CLAUDE_CODE_PLUGIN_DIRS` für das Plugin `whisperm8` (Skills +
    /// Jarvis-Board). Leer bei Kill-Switch oder wenn das Plugin nicht abgelegt
    /// ist. Im Test überschreibbar.
    var claudePluginEnvironmentResolver: () -> [String: String] = {
        ClaudePluginBootstrap.launchEnvironment()
    }

    /// Name des GPT-Konto-Profils, den die Session als Request-Header an den
    /// Router traegt. Bei aktivem Kill-Switch IMMER gesetzt — auch „main"
    /// ausdruecklich: ohne Header faellt der Router auf das gerade aktive
    /// Profil zurueck (E4, fuer Sessions von vor dem Update), und ein
    /// main-Chat waere sonst nicht kontostabil (Review-Blocker 2026-09-23).
    /// Ein geloeschtes Profil wird mit Warnung zu „main" statt jeden Request
    /// mit 503 zu beantworten. `nil` nur bei ausgeschaltetem Kill-Switch.
    var gptProfileHeaderResolver: (String?) -> String? = { profile in
        guard AppPreferences.shared.isGPTAccountProfilesEnabled else { return nil }
        guard let profile, profile != GPTAccountProfiles.mainProfileName else {
            return GPTAccountProfiles.mainProfileName
        }
        let profiles = GPTAccountProfiles()
        guard !profiles.environmentOverrides(forProfile: profile).isEmpty,
              profiles.profile(named: profile).isLoggedIn else {
            // Entfernt oder abgemeldet: der Chat laeuft ueber das Hauptkonto,
            // statt ohne GPT-Backend zu starten (Launch-Guard) oder in 503 zu
            // laufen. Der Stempel bleibt, damit ein Re-Login wieder greift.
            Logger.agentStore.warning(
                "gpt_profile_unavailable_fallback_main profile=\(profile, privacy: .public)"
            )
            return GPTAccountProfiles.mainProfileName
        }
        return profile
    }

    /// Env-Variable, ueber die Claude Code jedem Request eigene Header
    /// mitgibt (Format `Name: Wert`, verifiziert 2026-09-16 gegen einen
    /// lokalen Dummy-Endpoint: kommt bei jedem Request inkl. Retries an).
    static let customHeadersEnvironmentKey = "ANTHROPIC_CUSTOM_HEADERS"

    /// Lokales Router-Token (LR-GPT-001), das jeder Router-Request als Header
    /// mitbringt. Nur in der echten App; unter `swift test` bleibt der Wert
    /// `nil`, damit keine Token-Datei entsteht. Wert nie loggen, nie in argv.
    var gptRouterTokenResolver: () -> String? = {
        guard AppInstance.isAppBundleProcess,
              AppPreferences.shared.isGPTRouterAuthEnabled else { return nil }
        return ClaudeGPTRouterToken.shared.current()
    }

    /// Wert fuer `ANTHROPIC_CUSTOM_HEADERS` (eine Zeile `Name: Wert` je Header).
    func customHeadersValue(profile: String?) -> String? {
        var lines: [String] = []
        if let profile {
            lines.append("\(ClaudeGPTMixRouter.profileHeaderName): \(profile)")
        }
        if let token = gptRouterTokenResolver(), ClaudeGPTRouterToken.isWellFormed(token) {
            lines.append("\(ClaudeGPTRouterToken.headerName): \(token)")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    var gptFastModeEnabledResolver: () -> Bool = {
        AppPreferences.shared.claudeGPTFastModeEnabled
    }

    var gptRouterPortResolver: () -> Int = {
        AppPreferences.shared.claudeGPTRouterPort
    }

    var gptSubagentModelResolver: () -> String = {
        AppPreferences.shared.claudeGPTSubagentModel
    }

    /// Früheres „Standard-Modell für neue Claude-Chats" — seit 2026-09-23
    /// ohne UI und ohne Wirkung (ein Altwert darf den Picker nicht mehr
    /// prägen). Bleibt als Test-Naht erhalten.
    var gptDefaultModelResolver: () -> String = { "" }

    /// Explizites Modell fuer den einen Custom-Eintrag im `/model`-Picker.
    /// Leer behaelt die automatische Ableitung aus Standard-/Canonical-Modell.
    var gptPickerModelResolver: () -> String = {
        AppPreferences.shared.claudeGPTPickerModel
    }

    /// Gewähltes GPT-Kontextprofil. Bis 272k gilt es für die gemeinsame
    /// Allowlist; das erweiterte 900k-Profil lässt per Modellguard nur die
    /// verifizierten Modelle zu (Sol/Terra/Luna/GPT-5.4) und kompaktifiziert
    /// durch Claude Codes interne Reserve um 830k.
    /// Der prozessweite Auto-Compact-Deckel bleibt davon getrennt bei 1M, damit
    /// native 1M-Modelle in derselben Mischsession nicht begrenzt werden.
    var gptContextWindowResolver: () -> Int = {
        AppPreferences.shared.claudeGPTContextWindow
    }

    static let routerAutoCompactCeiling = 1_000_000
    static let gptContextEnvironmentKeys = [
        "CLAUDE_CODE_MAX_CONTEXT_TOKENS",
        "CLAUDE_CODE_AUTO_COMPACT_WINDOW",
        "WHISPERM8_GPT56_CONTEXT_WINDOW",
    ]

    /// Lokalisiert das Claude-Transcript einer Session ueber ALLE Account-
    /// Roots (main + Profile) — (externalSessionID, cwd) → JSONL-URL.
    /// Default: echter Datei-Lookup, im Test ueberschreibbar.
    var claudeTranscriptLocator: (String, String) -> URL? = { externalSessionID, cwd in
        AgentTranscriptLocator.locate(provider: .claude, externalSessionID: externalSessionID, cwd: cwd)
    }

    /// Bereits gestarteter Chat OHNE gebundene externe ID (Hook-Bindung
    /// ausgefallen): findet die Session, deren Transcript nachweislich existiert
    /// (Hook-Event-File des Chats, jüngster Turn mit Datei) — dann wird sie
    /// fortgesetzt statt still ein neuer, leerer Chat zu starten (LR-AK-021).
    /// Kein Beleg (Chat geöffnet, nie benutzt) → `nil` → Frischstart wie bisher.
    var unboundResumeResolver: (AgentChatSession, AgentProject) -> String? = { session, project in
        // Läuft auf dem Main-Thread: nur das Dateiende lesen und keine ID nehmen,
        // die schon ein anderer Chat trägt (Ersatz-Chat).
        let bound = AgentSessionStore.externalIDsBound(in: AgentSessionStore().loadWorkspace(), except: session.id)
        return ClaudeExternalIDRecovery.unboundResumeCandidate(
            eventFileURL: ClaudeHookPaths().eventFileURL(localSessionID: session.id),
            projectPath: project.path,
            boundExternalIDs: bound
        )?.sessionID
    }

    /// `false` = Resume→Attach-Fallback aus. Nur für den Rückweg, nachdem ein
    /// `claude attach` gescheitert ist und der Worker im Roster fehlt
    /// (`AgentAttachRecovery`): Der Start nimmt dann das normale `--resume`
    /// und kann nie wieder in einen Attach münden.
    var backgroundAttachAllowed = true

    /// Darf ein Auslöser (`chats resume`, Grid-Fokus) den Tab starten? Ja,
    /// solange kein Prozess läuft — auch wenn ein beendeter Controller noch
    /// den letzten Terminal-Stand zeigt.
    /// - Parameter refusesNewStarts: Nach einer geglückten Abgabe (Neustart ohne
    ///   Chatverlust) startet die App nichts mehr. Geprüft am Anfang des
    ///   Start-Wegs, also bevor die Hook-Event-Datei des Chats geleert wird
    ///   (Vic zu Befund 2).
    static func allowsTriggeredLaunch(controllerIsRunning: Bool?, refusesNewStarts: Bool = false) -> Bool {
        !refusesNewStarts && controllerIsRunning != true
    }

    /// Argumente für `claude attach`: nur die Short-ID, nie Startoptionen.
    /// `claude attach <id|name>` kennt keine Optionen (CLI 2.1.322) und bricht
    /// bei Extras wie `--dangerously-skip-permissions` mit seinem Usage-Text
    /// ab — der Tab blieb dann tot stehen, obwohl der Agent weiterlief. Die
    /// Optionen des Chats trägt der Worker ohnehin selbst (`respawnFlags`).
    static func attachArguments(shortID: String) -> [String] {
        ["attach", shortID]
    }

    /// Liefert den Supervisor-Worker, der die Session gerade als Background-
    /// Agent hostet, auch als Daemon-Abzweig unter neuer ID; `nil` wenn keiner
    /// laeuft. (externalSessionID, profileName) → Treffer. Default liest das
    /// Daemon-Roster des passenden Account-Profils; im Test ueberschreibbar.
    var backgroundWorkerResolver: (String, String?) -> SupervisorRosterReader.WorkerMatch? = { sessionID, profileName in
        SupervisorRosterReader.attachTarget(
            forSessionID: sessionID,
            configDir: ClaudeAccountProfiles().configDir(
                forProfile: profileName ?? ClaudeAccountProfiles.mainProfileName
            )
        )
    }

    /// Lebender Vordergrund-Prozess, der die Claude-Sitzung schon führt
    /// (Registry aller Konten, siehe `ClaudeSessionRunningGuard`). Gibt es
    /// ihn, startet kein `--resume`. Im Test überschreibbar.
    var runningSessionProcessResolver: (String) -> ClaudeSessionRecord? = { sessionID in
        ClaudeSessionRunningGuard.liveLookup(sessionID: sessionID)
    }

    /// Reserviert die fortzusetzende Sitzung für den Chat; liefert den Namen
    /// des Chats, der sie gerade selbst startet (`ClaudeSessionLaunchReservations`).
    /// Standard: keine Reservierung — nur der echte Startpfad bindet sie an,
    /// damit Builder-Aufrufe ohne Start (Tests, Vorschau) nichts belegen.
    /// Jeder weitere Startpfad mit `--resume` muss sie ebenfalls anbinden
    /// (heute nur `AgentSessionDetailView.prepareCommand`). Der Attach-Pfad
    /// kehrt vorher zurück: `claude attach` startet keinen zweiten Prozess
    /// auf der Sitzung, der Rückweg mit `--resume` läuft wieder hier durch.
    var launchReservation: (_ sessionID: String, _ localID: UUID) -> String? = { _, _ in nil }

    /// Läuft die Codex-Sitzung schon (anderer Chat der App oder fremder
    /// Prozess)? Standard: keine Prüfung — nur der echte Startpfad bindet sie
    /// an (`CodexSessionRunningGuard`), mit vorher abseits des Main Threads
    /// gelesener Prozessliste.
    var codexRunningConflict: (_ sessionID: String, _ localID: UUID) -> CodexRunningConflict? = { _, _ in nil }

    /// Notbremse `codexStartGuardEnabled`: aus = Codex setzt ohne
    /// Doppelstart-Prüfung und ohne Reservierung fort.
    var codexStartGuardEnabled = true
    /// Claude-Chats mit festem Namen starten (`--name`, WM8-85). Ab Werk aus,
    /// damit Tests feste Argumentlisten behalten; der Startweg der App
    /// schaltet es ein.
    var nativeNameEnabled = false

    /// Liefert die Login-Shell des Users für `.terminal`-Sessions.
    /// Default liest `$SHELL` (von launchd auch für GUI-Apps gesetzt) und
    /// fällt auf `/bin/zsh` zurück, wenn die Variable fehlt oder auf kein
    /// ausführbares Binary zeigt. Im Test überschreibbar.
    var shellResolver: () -> String = {
        Self.resolveLoginShell(
            fromEnvironment: ProcessInfo.processInfo.environment["SHELL"],
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        )
    }

    /// Pure Auflösung der Login-Shell — separat, damit sie ohne echtes
    /// Filesystem testbar ist.
    static func resolveLoginShell(
        fromEnvironment shellValue: String?,
        isExecutable: (String) -> Bool
    ) -> String {
        let trimmed = shellValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, trimmed.hasPrefix("/"), isExecutable(trimmed) {
            return trimmed
        }
        return "/bin/zsh"
    }

    /// Parsed eine Whitespace-getrennte Argument-Zeile.
    /// Unterstützt einfache Quotes für Argumente mit Leerzeichen: `--text "hello world"`.
    static func parseArguments(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var result: [String] = []
        var current = ""
        var quote: Character? = nil
        for ch in trimmed {
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    /// Fester Name eines Claude-Chats für Claudes eigene Nachrichten
    /// (`claude --name`, WM8-85): der Kopf des Titels bis „·“ oder „:“ als
    /// Kürzel, dazu acht Zeichen der Chat-ID. Die ID macht ihn eindeutig und
    /// stabil, der Kopf lesbar; `ListAgents` zeigt ihn im selben Konto.
    /// Projekt aus einem Supervisor-Titel („Jarvis: Supervisor WhisperM8“ →
    /// „WhisperM8“), sonst `nil`. Nur der Kopf „Jarvis“ zählt; „Ex-Jarvis: …“
    /// ist kein Supervisor mehr.
    static func supervisorProject(_ title: String) -> String? {
        let parts = title.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0].lowercased() == "jarvis" else { return nil }
        var rest = parts[1].components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? ""
        if rest.lowercased().hasPrefix("supervisor") {
            rest = String(rest.dropFirst("supervisor".count)).trimmingCharacters(in: .whitespaces)
        }
        return rest.isEmpty ? nil : rest
    }

    static func nativeName(for session: AgentChatSession) -> String {
        // Nie aus einem Titel ableiten, der selbst schon dieser Name ist: Sonst
        // wüchse er bei jedem Start (…-1a2b3c4d-1a2b3c4d, Vic zu WM8-85).
        var title = session.title
        let suffix = "-" + nativeIDSuffix(session.id)
        while title.lowercased().hasSuffix(suffix) { title = String(title.dropLast(suffix.count)) }
        // Platzhalter eines frischen Chats ergäben „neue-session-…“ in ListAgents,
        // der Linie über dem Feld und Claudes Liste (Vic): dann nur „chat-<id>“.
        if isPlaceholderTitle(title) { return "chat-" + nativeIDSuffix(session.id) }
        var head = title.components(separatedBy: CharacterSet(charactersIn: "·:")).first ?? ""
        // Supervisor-Chats heißen „Jarvis: Supervisor <Projekt>“. Nur mit dem Kopf
        // hießen sie in ListAgents alle „jarvis-…“; ein Chat aus einem anderen
        // Projekt fand per Name den falschen Supervisor (WM8-119).
        if let project = supervisorProject(title) { head += " " + project }
        let folded = head.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
            .lowercased()
        var slug = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        slug = String(slug.prefix(24))
        while slug.hasSuffix("-") { slug.removeLast() }
        let id = String(session.id.uuidString.prefix(8)).lowercased()
        return slug.isEmpty ? "chat-\(id)" : "\(slug)-\(id)"
    }

    /// Titel, die ein frischer Chat von der App bekommt, bevor er benannt ist.
    static func isPlaceholderTitle(_ title: String) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty || normalized == "neue session" || normalized == "terminal"
            || normalized.hasSuffix(" chat")
    }

    static func nativeIDSuffix(_ id: UUID) -> String {
        String(id.uuidString.prefix(8)).lowercased()
    }

    /// Ist das der feste Name dieses Chats (auch mit einem anderen Titelkopf
    /// als heute)? Für die Titel-Übernahme (`AgentSessionAutoNamer`).
    static func isOwnNativeName(_ value: String, sessionID: UUID) -> Bool {
        let lower = value.lowercased()
        return lower == "chat-" + nativeIDSuffix(sessionID) || lower.hasSuffix("-" + nativeIDSuffix(sessionID))
            && looksLikeNativeName(lower)
    }

    /// Sieht wie ein Name aus, den die App vergibt (`kopf-1a2b3c4d`, nur
    /// Kleinbuchstaben, Ziffern, Bindestriche). Für Stellen ohne Chat-ID
    /// (Indexer); ein echtes /rename hat praktisch nie diese Form.
    static func looksLikeNativeName(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*-[0-9a-f]{8}$"#, options: .regularExpression) != nil
    }

    static func argumentsContainNameFlag(_ arguments: [String]) -> Bool {
        arguments.contains { $0 == "--name" || $0 == "-n" || $0.hasPrefix("--name=") }
    }

    static func argumentsContainResumeFlag(_ arguments: [String]) -> Bool {
        arguments.contains { argument in
            switch argument {
            case "-c", "--continue", "-r", "--resume":
                return true
            default:
                return argument.hasPrefix("--resume=")
            }
        }
    }

    func normalizedGPTContextWindow() -> Int {
        AppPreferences.normalizedClaudeGPTContextWindow(
            gptContextWindowResolver()
        )
    }

    /// Router-Kern-Env fuer jede direkt von WhisperM8 gestartete Claude-CLI bei
    /// aktivem GPT-Backend. Background-Launches geben denselben Snapshot sowohl
    /// an den `--bg`-Dispatcher als auch tief gemergt in die session-scoped
    /// Settings-Datei fuer den Supervisor-Worker. Der Attach-Pfad entfernt die
    /// drei Kontextwerte gezielt wieder, behaelt aber Router-/Profil-Env.
    func gptRouterCoreEnvironment() -> [String: String]? {
        guard gptBackendEnabledResolver() else { return nil }

        let fastModeEnabled = gptFastModeEnabledResolver()
        let configuredPickerModel = gptPickerModelResolver()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultModel = gptDefaultModelResolver()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pickerModel = configuredPickerModel.isEmpty
            ? (defaultModel.isEmpty ? ClaudeGPTModelAlias.autoModel : defaultModel)
            : configuredPickerModel
        let contextWindow = normalizedGPTContextWindow()
        let effectivePickerModel = ClaudeGPTModelAlias.supportedEffectiveModel(
            pickerModel,
            fastEnabled: fastModeEnabled,
            contextWindow: contextWindow
        ) ?? ClaudeGPTModelAlias.fallbackEffectiveModel(
            fastEnabled: fastModeEnabled,
            contextWindow: contextWindow
        )
        let isFastPickerModel = effectivePickerModel.hasSuffix("-fast")
        let pickerDescription = Self.gptPickerDescription(
            fast: isFastPickerModel,
            contextWindow: contextWindow
        )
        let gptContextWindow = String(contextWindow)
        var environment = [
            "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(gptRouterPortResolver())",
            // Der Router reicht alles, was nicht GPT ist, unverändert an
            // Anthropic durch. Ohne diesen Hinweis hält Claude Code die lokale
            // Adresse für ein fremdes Gateway und schaltet die Modellliste vom
            // Server ab (`[servedCatalog] off (not_first_party)`). Der Picker
            // zeigte dann nur noch die alte Bootstrap-Option „Fable 5.1“ statt
            // Fable 5.2 (Diagnose 10.11.2026, CLI 2.1.322). Interne CLI-Variable:
            // fällt sie in einer späteren Version weg, gilt wieder das alte
            // Verhalten, sonst ändert sich nichts.
            "_CLAUDE_CODE_ASSUME_FIRST_PARTY_BASE_URL": "1",
            "ANTHROPIC_CUSTOM_MODEL_OPTION": effectivePickerModel,
            "ANTHROPIC_CUSTOM_MODEL_OPTION_NAME": effectivePickerModel,
            "ANTHROPIC_CUSTOM_MODEL_OPTION_DESCRIPTION": pickerDescription,
            "CLAUDE_CODE_ALWAYS_ENABLE_EFFORT": "1",
            // `CLAUDE_CODE_MAX_CONTEXT_TOKENS` prozessweit im Router-Core-Env:
            // Nur so bekommt auch ein /model-Wechsel auf ein GPT-Modell in
            // einer als Claude gestarteten Session das große Fenster (Env ist
            // beim Prozessstart fix). Die Sorge des Rückbaus vom 17.08.2026
            // (57b41b9: "realer Fable-Chat lief mit 200k") ist per Messreihe
            // vom 18.08.2026 (CLI 2.1.234, Mock-Upstream, siehe Commit)
            // ausgeräumt: sonnet[1m]/fable[1m] werden mit gesetztem Wert NICHT
            // gekappt, natives sonnet wird NICHT aufgeblasen, und der
            // suffixlose fable-Alias blockt bei >200k MIT wie OHNE Variable
            // identisch — der 200k-Fall von damals war dieser prä-existierende
            // Alias-Effekt (deshalb steht fable[1m] im Picker-Katalog), nicht
            // die Variable. Seit CLI 2.1.233 wirkt sie nur auf Modelle, deren
            // ID nicht mit `claude-` beginnt.
            "CLAUDE_CODE_MAX_CONTEXT_TOKENS": gptContextWindow,
            "CLAUDE_CODE_AUTO_COMPACT_WINDOW": String(Self.routerAutoCompactCeiling),
            "WHISPERM8_GPT56_CONTEXT_WINDOW": gptContextWindow,
        ]
        let subagentModel = gptSubagentModelResolver()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !subagentModel.isEmpty {
            let effectiveSubagentModel = ClaudeGPTModelAlias.supportedSubagentModel(
                subagentModel,
                fastEnabled: fastModeEnabled,
                contextWindow: contextWindow
            ) ?? ClaudeGPTModelAlias.fallbackEffectiveModel(
                fastEnabled: fastModeEnabled,
                contextWindow: contextWindow
            )
            environment["CLAUDE_CODE_SUBAGENT_MODEL"] = effectiveSubagentModel
        }
        // Auch Hintergrund-Agents und Hilfslaeufe (Core-Env) tragen das
        // Router-Token; die Session-Variante ergaenzt unten das Profil.
        if let headers = customHeadersValue(profile: nil) {
            environment[Self.customHeadersEnvironmentKey] = headers
        }
        return environment
    }

    /// Gemeinsamer Modellstempel für interaktive Starts und Headless-Hilfsläufe.
    func effectiveClaudeBackendModel(_ backendModel: String?) -> String? {
        let fastModeEnabled = gptFastModeEnabledResolver()
        guard gptBackendEnabledResolver() else { return nil }
        let model = backendModel?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !model.isEmpty else { return nil }
        let contextWindow = normalizedGPTContextWindow()
        if let supported = ClaudeGPTModelAlias.supportedEffectiveModel(
            model,
            fastEnabled: fastModeEnabled,
            contextWindow: contextWindow
        ) {
            return supported
        }

        // Das 900k-Profil trägt nicht jedes Modell (nur die 1M-Klasse laut
        // Katalog). Ein für den normalen 272k-Vertrag bekanntes Modell
        // fällt bei einem FRISCHEN Start auf das Frontier-Modell zurück,
        // statt still ohne GPT-Stempel als Claude zu starten. Unbekannte
        // GPT-IDs bleiben weiterhin abgelehnt; Resume/Fork folgt
        // unverändert der Transcript-Wahl und benötigt für diese Modelle
        // das Standardprofil.
        guard contextWindow == ClaudeGPTContextProfile.extended900K.rawValue,
              let canonical = ClaudeGPTModelAlias.canonicalGPTModel(model),
              ClaudeGPTModelAlias.maximumContextWindow(for: canonical) != nil else {
            return nil
        }
        return ClaudeGPTModelAlias.fallbackEffectiveModel(
            fastEnabled: fastModeEnabled,
            contextWindow: contextWindow
        )
    }

    /// Beschreibung des Custom-Eintrags im /model-Picker — Modellliste aus
    /// dem Codex-Katalog, damit neue Modelle ohne Codeänderung erscheinen.
    static func gptPickerDescription(fast: Bool, contextWindow: Int) -> String {
        let models = ClaudeGPTModelAlias.supportedModelsSummary(contextWindow: contextWindow)
        let supportedDescription = contextWindow > ClaudeGPTModelAlias.maximumKnownSharedContextWindow
            ? "erweitertes 900k-Profil (1M-Klasse laut Codex-Katalog): \(models)"
            : "unterstützt laut Codex-Katalog: \(models)"
        return fast
            ? "Priority-Tier (schneller, mehr Credits) — \(supportedDescription)"
            : "Standard-Tier — \(supportedDescription)"
    }

    /// Zusaetzliche CLI-Argumente, die VOR den session-spezifischen Args
    /// eingefuegt werden — z. B. `--settings <path>` fuer die Hook-Bridge
    /// (Phase 5). `nil` wenn kein zusaetzlicher Inject gewuenscht ist.
    var extraLaunchArguments: [String] = []

    func command(for session: AgentChatSession, project: AgentProject) throws -> AgentLaunchCommand {
        guard FileManager.default.fileExists(atPath: project.path) else {
            throw AgentCommandError.missingProject(project.path)
        }

        // Terminals sind kein Agent-Launch: der `provider` ist nur ein
        // Schema-Platzhalter, das Kommando ist immer die Login-Shell.
        if session.isTerminal {
            if let command = session.terminalCommand, !command.isEmpty {
                return Self.terminalRunCommand(command, project: project)
            }
            return terminalCommand(project: project)
        }

        switch session.provider {
        case .codex:
            return try codexCommand(for: session, project: project)
        case .claude:
            return try claudeCommand(for: session, project: project)
        case .antigravity:
            return try antigravityCommand(for: session, project: project)
        }
    }

    /// Googles Antigravity-CLI im Projektordner. Ein Startauftrag geht als
    /// `--prompt-interactive` mit (die Sitzung bleibt danach interaktiv).
    /// Kein `--mode`, kein `--model`: Das entscheidet agy nach den eigenen
    /// Einstellungen des Nutzers, Zusatz-Argumente kommen aus den
    /// Einstellungen. Mit gebundener Konversation (agys Statuszeile meldet sie)
    /// setzt ein erneuter Start sie mit `--conversation` fort, sonst beginnt er
    /// eine neue. Nie `-p`/`--print`, nie `--continue` (das wählte nur die
    /// letzte Konversation des Ordners).
    /// Entfernt aus den Zusatz-Argumenten den kopflosen Lauf (`-p`/`--print`/
    /// `--prompt` samt Wert) und alles, was die App selbst setzt (Startauftrag,
    /// Konversation, `--settings`): Der Startauftrag der App gewinnt immer.
    static func withoutHeadlessFlags(_ arguments: [String]) -> [String] {
        let result = AntigravityLaunchArguments.filter(arguments)
        if !result.removed.isEmpty {
            Logger.agentStore.notice("antigravity_headless_flag_dropped count=\(result.removed.count)")
        }
        return result.kept
    }

    private func antigravityCommand(for session: AgentChatSession, project: AgentProject) throws -> AgentLaunchCommand {
        guard let executable = commandResolver(AgentProvider.antigravity.cliCommandName) else {
            throw AgentCommandError.commandNotFound("Antigravity")
        }
        // Eigene Argumente vor die Zusatz-Argumente: Steht dort ein `--`, läse
        // agy alles danach als freie Argumente. `extraLaunchArguments` trägt
        // `--settings <datei>` der Statuszeilen-Brücke.
        var arguments: [String] = extraLaunchArguments
        if session.hasLaunchedInitialPrompt,
           let conversationID = AntigravityConversationID.validated(session.externalSessionID) {
            if !antigravityConversationExists(conversationID) {
                // agy hat die Konversation gelöscht: frisch starten statt nie
                // wieder; die neue Konversation bindet die Statuszeile.
                Logger.agentStore.notice(
                    "agy_resume_conversation_missing conversation=\(conversationID, privacy: .public)")
            } else if antigravityConversationRunning(conversationID) {
                // Nie zwei agy-Prozesse auf einer Konversation.
                Logger.agentStore.error(
                    "agy_resume_blocked conversation=\(conversationID, privacy: .public)")
                if antigravityPreviousRunEnding(session.id) {
                    throw AgentCommandError.antigravityPreviousRunEnding(title: session.title)
                }
                throw AgentCommandError.antigravitySessionRunning(title: session.title)
            } else {
                arguments.append(contentsOf: ["--conversation", conversationID])
            }
        } else if !session.hasLaunchedInitialPrompt,
           let initialPrompt = session.initialPrompt, !initialPrompt.isEmpty {
            // Mit `=`: ein Auftrag, der mit `-` beginnt, ist so nie ein Schalter.
            arguments.append("--prompt-interactive=\(initialPrompt)")
        }
        arguments.append(contentsOf: Self.withoutHeadlessFlags(extraArgumentsResolver(.antigravity)))
        return AgentLaunchCommand(
            executablePath: executable,
            arguments: arguments,
            workingDirectory: project.path,
            keyboardProfile: .antigravityChat
        )
    }

    /// Terminal-Tab mit festem Befehl (`chats new --provider terminal
    /// --command`): `/bin/sh -c` im Projektordner, keine Login-Shell. Endet der
    /// Befehl, endet sein Prozess; der Tab bleibt stehen, erneut läuft der
    /// Befehl nur über den Knopf „Befehl erneut ausführen“.
    static func terminalRunCommand(_ command: String, project: AgentProject) -> AgentLaunchCommand {
        AgentLaunchCommand(
            executablePath: "/bin/sh",
            arguments: ["-c", command],
            workingDirectory: project.path,
            keyboardProfile: .plainShell
        )
    }

    /// Baut den Launch für einen normalen Terminal-Tab: die Login-Shell des
    /// Users, interaktiv + als Login-Shell gestartet (`-i -l`), damit
    /// .zprofile/.zshrc gesourct werden und PATH/Prompt/Aliases exakt wie in
    /// Terminal.app aussehen. Keine Session-Args, kein Resume — jede neue
    /// Shell ist frisch.
    private func terminalCommand(project: AgentProject) -> AgentLaunchCommand {
        AgentLaunchCommand(
            executablePath: shellResolver(),
            arguments: ["-i", "-l"],
            workingDirectory: project.path,
            keyboardProfile: .plainShell
        )
    }

    private func codexCommand(for session: AgentChatSession, project: AgentProject) throws -> AgentLaunchCommand {
        guard let executable = commandResolver("codex") else {
            throw AgentCommandError.commandNotFound("Codex")
        }

        let extra = extraArgumentsResolver(.codex)
        let serviceTierArguments = codexServiceTierResolver().configArguments
        // Subagent-Jobs hängen am Parent-PROJEKT, arbeiten aber ggf. in
        // einem eigenen cwd (Worktree) — Resume/Übernahme muss dort laufen.
        let workingDirectory = session.subagentCwd ?? project.path

        if session.hasLaunchedInitialPrompt {
            guard let externalSessionID = session.externalSessionID else {
                throw AgentCommandError.missingExternalSessionID(session.title)
            }
            // Nie zwei Prozesse auf einer Sitzung: erst ein laufender Prozess,
            // dann ein gleichzeitiger Start (Reservierung, eigener Schlüssel).
            if codexStartGuardEnabled, let conflict = codexRunningConflict(externalSessionID, session.id) {
                Logger.agentStore.error(
                    "codex_resume_blocked session=\(externalSessionID, privacy: .public) conflict=\(String(describing: conflict), privacy: .private)"
                )
                throw AgentCommandError.codexSessionRunning(title: session.title, conflict: conflict)
            }
            if codexStartGuardEnabled, let holder = launchReservation("codex:\(externalSessionID)", session.id) {
                Logger.agentStore.error(
                    "codex_resume_blocked_starting session=\(externalSessionID, privacy: .public)"
                )
                throw AgentCommandError.sessionStartingElsewhere(title: session.title, otherChat: holder)
            }
            var arguments: [String] = ["resume"]
            arguments.append(contentsOf: extra)
            arguments.append(contentsOf: [
                "-C", workingDirectory,
                "-m", session.model,
                "-c", "model_reasoning_effort=\(session.reasoningEffort)",
            ])
            arguments.append(contentsOf: serviceTierArguments)
            arguments.append(contentsOf: [
                externalSessionID
            ])
            return AgentLaunchCommand(
                executablePath: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                keyboardProfile: .codexChat
            )
        }

        var arguments: [String] = []
        arguments.append(contentsOf: extra)
        arguments.append(contentsOf: [
            "-C", project.path,
            "-m", session.model,
            "-c", "model_reasoning_effort=\(session.reasoningEffort)"
        ])
        arguments.append(contentsOf: serviceTierArguments)
        for imagePath in session.imagePaths {
            arguments.append(contentsOf: ["--image", imagePath])
        }
        if let initialPrompt = session.initialPrompt, !initialPrompt.isEmpty {
            arguments.append(initialPrompt)
        }

        return AgentLaunchCommand(
            executablePath: executable,
            arguments: arguments,
            workingDirectory: project.path,
            keyboardProfile: .codexChat
        )
    }

    private func claudeCommand(for session: AgentChatSession, project: AgentProject) throws -> AgentLaunchCommand {
        guard let executable = commandResolver("claude") else {
            throw AgentCommandError.commandNotFound("Claude")
        }

        // Account-Profil der Session (Multi-Account): laeuft die Session unter
        // einem Zusatz-Account, bekommt der Launch dessen CLAUDE_CONFIG_DIR.
        // Der Stempel ist Session-stabil — Resume MUSS unter demselben
        // Config-Dir laufen, unter dem die Session erstellt wurde. (Fuer
        // Resumes wird der Stempel unten zusaetzlich gegen den realen
        // Transcript-Ablageort verifiziert — die Platte ist SSoT.)
        let profileEnvironment = claudeProfileEnvironmentResolver(session.claudeProfileName)

        let routerEnabled = gptBackendEnabledResolver()
        let gptBackendModel = effectiveClaudeBackendModel(session.claudeBackendModel)

        // Der Router gilt bewusst fuer jede Claude-PTY-Session. So koennen
        // auch Sessions ohne GPT-Stempel spaeter per `/model` wechseln und
        // konfigurierte GPT-Subagents verwenden.
        // Plugin `whisperm8` für jeden Claude-Start (Chat, Resume, Attach,
        // Agents-View): alle Pfade laufen durch `applyRouterEnvironment`.
        let pluginEnvironment = claudePluginEnvironmentResolver()
        let applyRouterEnvironment: ([String: String]) -> [String: String] = {
            profileEnvironment in
            let baseEnvironment = profileEnvironment.merging(pluginEnvironment) { _, plugin in plugin }
            guard let routerEnvironment = gptRouterCoreEnvironment() else {
                return baseEnvironment
            }

            var environment = baseEnvironment.merging(routerEnvironment) { _, router in router }
            // GPT-Konto der Session als Header — beim Spawn eingefroren, also
            // session-stabil wie CLAUDE_CONFIG_DIR. Subagents erben das Env
            // und damit das Konto ihrer Elternsession.
            if let gptProfile = gptProfileHeaderResolver(session.gptProfileName),
               gptProfile == GPTAccountProfiles.mainProfileName
                || GPTAccountProfiles.isValidProfileName(gptProfile) {
                environment[Self.customHeadersEnvironmentKey] =
                    customHeadersValue(profile: gptProfile)
            }
            // Bewusst KEIN Haiku-Ersatz und kein Concurrency-Deckel mehr
            // (2026-09-23): Hintergrundaufgaben, Web Search, Fetch und Claudes
            // native Session-Titel laufen über echtes Haiku — der Router reicht
            // claude-* an Anthropic durch. Der frühere GPT-Ersatz scheiterte im
            // 900k-Profil (Web Search tot, keine Titel in GPT-Sessions), und
            // für den Deckel auf 3 parallele Tool-Calls fand sich kein Beleg.
            return environment
        }

        // Claude Agents View ist ein separater Subcommand (`claude agents`)
        // mit eigener TUI fuer Background-Sessions. Kein --resume,
        // kein --session-id, keine Hook-Bridge — das ist ein
        // Dashboard, kein Chat.
        if session.isAgentView {
            var arguments: [String] = ["agents"]
            // User-defined claude-Args koennen z. B. `--setting-sources` setzen.
            arguments.append(contentsOf: extraArgumentsResolver(.claude))
            return AgentLaunchCommand(
                executablePath: executable,
                arguments: arguments,
                workingDirectory: project.path,
                keyboardProfile: .claudeAgentsView,
                environmentOverrides: applyRouterEnvironment(profileEnvironment)
            )
        }

        // Background-Agent: vom Claude-Supervisor-Daemon gehostet, von uns
        // per `claude --bg "<prompt>"` gespawnt (separater Process, siehe
        // `BackgroundAgentSpawner`) und hier per `claude attach <short-id>`
        // in den PTY-Tab geklemmt. Voraussetzung: die Short-ID ist
        // bekannt — den Spawn-Pfad bauen wir nicht hier, weil er kein
        // PTY ist.
        if session.isBackgroundChat {
            guard let shortID = session.backgroundShortID, !shortID.isEmpty else {
                throw AgentCommandError.missingBackgroundShortID(session.title)
            }
            let arguments = Self.attachArguments(shortID: shortID)
            var attachEnvironment = applyRouterEnvironment(profileEnvironment)
            // Der Attach-Prozess kennt das reale Worker-Fenster nicht: Claude
            // Code 2.1.216 persistiert die drei Kontextwerte nicht garantiert
            // in den Supervisor-Worker. Ohne Metadaten zeigt die Statusline den
            // vom Worker gemeldeten Wert statt faelschlich 272k zu erfinden.
            for key in Self.gptContextEnvironmentKeys {
                attachEnvironment.removeValue(forKey: key)
            }
            return AgentLaunchCommand(
                executablePath: executable,
                arguments: arguments,
                workingDirectory: project.path,
                keyboardProfile: .claudeCodeChat,
                environmentOverrides: attachEnvironment,
                environmentRemovals: Set(Self.gptContextEnvironmentKeys)
            )
        }

        // Resume-Ziel bestimmen: Fork-Quelle vor gebundener eigener ID.
        var resumeSessionID: String?
        var isFork = false
        if let forkSource = session.forkSourceSessionID, !forkSource.isEmpty,
           (session.externalSessionID?.isEmpty ?? true) {
            // Fork: vom Stand der Quell-Session resumen, aber in eine NEUE
            // Session-ID abzweigen (Original bleibt unangetastet). Greift nur
            // solange die eigene ID noch nicht gebunden ist — sobald der
            // SessionStart-Hook `externalSessionID` gesetzt hat, läuft der
            // Resume über die neue Fork-ID (Pfad unten).
            resumeSessionID = forkSource
            isFork = true
        } else if session.hasLaunchedInitialPrompt,
                  let externalSessionID = session.externalSessionID,
                  !externalSessionID.isEmpty {
            // Resume NUR mit einer real von Claude vergebenen, gebundenen ID.
            resumeSessionID = externalSessionID
        } else if session.hasLaunchedInitialPrompt,
                  session.externalSessionID?.isEmpty ?? true,
                  let recovered = unboundResumeResolver(session, project) {
            // Gestartet, aber ohne Bindung — Transcript existiert nachweislich.
            resumeSessionID = recovered
            Logger.claudeBinding.notice("resume_unbound_recovered localID=\(session.id.uuidString, privacy: .public) id=\(recovered, privacy: .public)")
        }

        let resumeTranscriptURL = resumeSessionID.flatMap { id in
            if let profile = session.confirmedProfile {
                return AgentTranscriptLocator.locateClaude(externalSessionID: id, cwd: project.path, profile: profile)
            }
            return claudeTranscriptLocator(id, project.path)
        }
        // Ein Read pro Launch: beide Resume-Stempel (GPT-Legacy und nativer
        // 1M-Alias) lesen dasselbe letzte Assistant-Modell.
        let restoredTranscriptModel = resumeTranscriptURL.flatMap {
            ClaudeTranscriptReader.lastAssistantModel(fileURL: $0)
        }
        let legacyResumeModel: String? = {
            guard routerEnabled,
                  let restoredModel = restoredTranscriptModel,
                  ClaudeGPTModelAlias.hasMemorySuffix(restoredModel) else {
                return nil
            }
            return ClaudeGPTModelAlias.supportedEffectiveModel(
                restoredModel,
                fastEnabled: false,
                contextWindow: normalizedGPTContextWindow()
            )
        }()
        // Nativer 1M-Stempel: Transcripts speichern die Modell-ID suffixlos,
        // und Claude Codes `jw()` erkennt 1M NUR am String `[1m]`. Ohne
        // Stempel faellt die CLI bei leeren Modell-Metadaten (nach einem
        // CLI-Update regelmaessig der Fall) auf 200000 zurueck — die Session
        // laeuft dann mit 200k statt 1M. Siehe ClaudeNativeContextAlias.
        // Bewusst unabhaengig von `routerEnabled`: das ist ein reiner
        // Claude-Pfad und gilt auch ohne GPT-Backend.
        let nativeOneMillionResumeModel: String? = {
            guard let restoredModel = restoredTranscriptModel else { return nil }
            return ClaudeNativeContextAlias.oneMillionAlias(
                forTranscriptModel: restoredModel
            )
        }()

        var arguments: [String] = []
        // Vom Caller injizierte Args (z. B. `--settings <hook-settings.json>`)
        // kommen ganz vorne, damit Claude sie sicher beim Parse sieht.
        arguments.append(contentsOf: extraLaunchArguments)
        let userArguments = extraArgumentsResolver(.claude)
        // Nur Erststarts bekommen den normalen GPT-Modellstempel. Resume/Fork
        // restaurieren grundsaetzlich die Transcript-Wahl. Einzige Ausnahme:
        // alte GPT-Transcripts mit `[1m]` erhalten den suffixlosen, aus dem
        // letzten Assistant-Payload gelesenen Modellwert, weil der Router den
        // kapazitaetsverfaelschenden Suffix heute ablehnt. User-Extras folgen
        // danach und behalten last-flag-wins.
        let hasResumeArgument = resumeSessionID != nil
            || Self.argumentsContainResumeFlag(arguments)
            || Self.argumentsContainResumeFlag(userArguments)
        let shouldApplyGPTModelStamp = !hasResumeArgument && gptBackendModel != nil
        if !session.hasLaunchedInitialPrompt, let model = session.claudeStartModel {
            // Zwischen Anlage und PTY-Start kann der Router ausgefallen sein.
            guard !hasResumeArgument else { throw ClaudeStartModel.Problem.conflictingArguments }
            try ClaudeStartModel.validate(model, provider: "claude", builder: self, proxyModels: proxyModelsResolver())
            try ClaudeStartModel.checkArguments(arguments)
            arguments.append(contentsOf: ["--model", model])
        } else if shouldApplyGPTModelStamp, let gptBackendModel {
            arguments.append(contentsOf: ["--model", gptBackendModel])
        } else if hasResumeArgument, let legacyResumeModel {
            arguments.append(contentsOf: ["--model", legacyResumeModel])
        } else if hasResumeArgument, let nativeOneMillionResumeModel {
            // Reiner Kapazitaets-Stempel: dasselbe Modell, nur mit `[1m]` —
            // wechselt die Modellwahl der Session also nicht.
            arguments.append(contentsOf: ["--model", nativeOneMillionResumeModel])
        }
        // User-defined extras (z. B. --dangerously-skip-permissions) vor dem
        // Resume-Block, damit sie auch beim Resume durchgehen.
        arguments.append(contentsOf: userArguments)
        // Sonst: frischer Start OHNE `--session-id`. Claude vergibt die Session-
        // ID selbst; SessionStart-Hook + Indexer-Merge binden die REALE, von
        // Claude geschriebene ID nach (Weg B / Superset-Prinzip). Ein erzwungenes
        // `--session-id` war die Wurzel der „No conversation found"-Fehler —
        // Claude persistierte nicht zuverlässig unter der vorgegebenen ID, und
        // beim Resume zeigte die ID dann ins Leere.

        // Resume-Selbstheilung: `claude --resume` sucht das Transcript NUR im
        // `projects/`-Root seines Config-Dirs. Zeigt der Session-Stempel auf
        // einen anderen Root als den, in dem die JSONL wirklich liegt (z. B.
        // veralteter Stempel, extern verschobenes Transcript, historischer
        // Env-Leak), waere der Chat „No conversation found" — deshalb schlaegt
        // der REALE Ablageort den Stempel. Kein Fund (z. B. Transcript noch
        // nicht geschrieben) → Stempel wie bisher.
        var effectiveProfileEnvironment = profileEnvironment
        var effectiveProfileName = session.claudeProfileName
        if let resumeSessionID,
           let transcript = resumeTranscriptURL {
            let actualProfile = ClaudeAccountProfiles.profileName(forTranscriptPath: transcript.path)
            if actualProfile != session.claudeProfileName {
                Logger.agentStore.warning(
                    "claude_profile_stamp_mismatch session=\(resumeSessionID, privacy: .public) stamped=\(session.claudeProfileName ?? "main", privacy: .public) actual=\(actualProfile ?? "main", privacy: .public) — Launch folgt dem realen Transcript-Root"
                )
                effectiveProfileName = actualProfile
                effectiveProfileEnvironment = claudeProfileEnvironmentResolver(actualProfile)
            }
        }

        // Attach-Fallback: Laeuft die Resume-Session gerade als Background-
        // Agent beim Supervisor (z. B. versehentlich per Left-Arrow /
        // `/background` gebackgroundet), wuerde `claude --resume` mit
        // "currently running as a background agent" abbrechen und den User
        // in die CLI schicken. Stattdessen klemmen wir uns direkt per
        // `claude attach <short-id>` an den laufenden Worker — die Session
        // laeuft dann normal interaktiv im Tab weiter. Forks bleiben Forks:
        // `--resume --fork-session` ist auch fuer bg-Sessions erlaubt und
        // laesst das Original bewusst weiterlaufen.
        if backgroundAttachAllowed, !isFork, let resumeSessionID,
           let worker = backgroundWorkerResolver(resumeSessionID, effectiveProfileName) {
            let workerShortID = worker.shortID
            // Daemon-Abzweig: der Worker führt die Unterhaltung unter neuer ID
            // weiter — der Chat wird vor dem Start darauf umgebunden, damit
            // auch der Rückweg (A) diese ID nimmt und nie einen zweiten Prozess
            // auf dem alten Stand startet.
            let reboundID = worker.sessionID.caseInsensitiveCompare(resumeSessionID) == .orderedSame
                ? nil : worker.sessionID
            Logger.agentStore.info(
                "resume_attach_fallback session=\(resumeSessionID, privacy: .public) worker=\(workerShortID, privacy: .public) rebound=\(reboundID ?? "-", privacy: .public) — Session laeuft als Background-Agent, attach statt --resume"
            )
            let attachArguments = Self.attachArguments(shortID: workerShortID)
            var attachEnvironment = applyRouterEnvironment(effectiveProfileEnvironment)
            // Gleicher Grund wie im Background-Chat-Attach oben: der Attach-
            // Prozess kennt das reale Worker-Kontextfenster nicht — keine
            // GPT-Kontextwerte erben oder erfinden.
            for key in Self.gptContextEnvironmentKeys {
                attachEnvironment.removeValue(forKey: key)
            }
            return AgentLaunchCommand(
                executablePath: executable,
                arguments: attachArguments,
                workingDirectory: project.path,
                keyboardProfile: .claudeCodeChat,
                environmentOverrides: attachEnvironment,
                environmentRemovals: Set(Self.gptContextEnvironmentKeys),
                isBackgroundAttachFallback: true,
                reboundExternalSessionID: reboundID
            )
        }

        // Nie zwei Prozesse auf einer Sitzung: Läuft sie schon in einem
        // anderen Vordergrund-Prozess, wird nicht fortgesetzt. Ein Abzweig
        // (`--fork-session`) bekommt eine neue ID und darf.
        if !isFork, let resumeSessionID,
           let running = runningSessionProcessResolver(resumeSessionID) {
            Logger.agentStore.error(
                "resume_blocked_session_running session=\(resumeSessionID, privacy: .public) pid=\(running.pid) profile=\(running.profileName, privacy: .public)"
            )
            throw AgentCommandError.sessionAlreadyRunning(title: session.title, pid: running.pid)
        }
        // Gleichzeitiger Start: der andere Prozess steht noch nicht in der Registry.
        if !isFork, let resumeSessionID,
           let holder = launchReservation(resumeSessionID, session.id) {
            Logger.agentStore.error(
                "resume_blocked_session_starting session=\(resumeSessionID, privacy: .public) holder=\(holder, privacy: .private)"
            )
            throw AgentCommandError.sessionStartingElsewhere(title: session.title, otherChat: holder)
        }

        if nativeNameEnabled, !Self.argumentsContainNameFlag(arguments) {
            arguments.append(contentsOf: ["--name", Self.nativeName(for: session)])
        }

        if let resumeSessionID {
            arguments.append(contentsOf: ["--resume", resumeSessionID])
            if isFork {
                arguments.append("--fork-session")
            }
        }

        if !session.hasLaunchedInitialPrompt,
           let initialPrompt = session.initialPrompt,
           !initialPrompt.isEmpty {
            if session.claudeStartModel != nil && initialPrompt.hasPrefix("-") { arguments.append("--") }
            arguments.append(initialPrompt)
        }

        effectiveProfileEnvironment = applyRouterEnvironment(effectiveProfileEnvironment)

        // `CLAUDE_CODE_MAX_CONTEXT_TOKENS` kommt seit dem 18.08.2026 bereits
        // prozessweit aus dem Router-Core-Env (Messreihe: für `claude-*`
        // neutral, siehe `gptRouterCoreEnvironment()`). Der Launch-Pfad
        // stempelt GPT-Sessions weiterhin explizit — bewusst redundant, damit
        // GPT-Sessions auch dann das richtige Fenster tragen, wenn das
        // Core-Env einmal nicht anliegt (z. B. Background-Attach-Pfade, die
        // Kontextwerte gezielt filtern).
        if routerEnabled, gptBackendModel != nil || legacyResumeModel != nil {
            effectiveProfileEnvironment["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] =
                String(normalizedGPTContextWindow())
        }

        return AgentLaunchCommand(
            executablePath: executable,
            arguments: arguments,
            workingDirectory: project.path,
            keyboardProfile: .claudeCodeChat,
            environmentOverrides: effectiveProfileEnvironment
        )
    }

    /// Baut die Argv fuer einen `claude --bg`-Spawn-Subprocess. Wird vom
    /// `BackgroundAgentSpawner` benutzt — der Spawn selbst ist *kein*
    /// PTY-Launch, sondern ein einmaliger Subprocess der die Short-ID
    /// auf stdout druckt und dann beendet. Wir bauen die Args trotzdem
    /// hier zentral, damit Spawn und Attach in derselben Code-Linie liegen.
    ///
    /// Reihenfolge: Das interne `--settings` muss vor `--bg` stehen, damit
    /// Claude die Hook-Konfiguration vor dem Session-Setup einliest. Wenn diese
    /// interne Datei gesetzt ist, werden konkurrierende User-`--settings` aus
    /// den Extras entfernt; ohne interne Datei bleiben die Extras unverändert.
    /// `--agent` und `--permission-mode` sind optionale Flags vor dem Prompt.
    static func backgroundSpawnArguments(
        initialPrompt: String,
        settingsFilePath: String? = nil,
        subAgent: String? = nil,
        permissionMode: String? = nil,
        extraArguments: [String] = []
    ) -> [String] {
        var args: [String] = []
        var effectiveExtraArguments = extraArguments
        if let path = settingsFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            var sanitizedArguments: [String] = []
            var index = 0
            while index < extraArguments.count {
                let argument = extraArguments[index]
                if argument == "--settings" {
                    // Claude konsumiert nach der separaten Form immer genau das
                    // naechste Token als Wert — auch wenn es wie ein Flag aussieht.
                    index += 1
                    if index < extraArguments.count {
                        index += 1
                    }
                } else if argument.hasPrefix("--settings=") {
                    index += 1
                } else {
                    sanitizedArguments.append(argument)
                    index += 1
                }
            }
            effectiveExtraArguments = sanitizedArguments
            args.append(contentsOf: ["--settings", path])
        }
        args.append("--bg")
        if let agent = subAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty {
            args.append(contentsOf: ["--agent", agent])
        }
        if let mode = permissionMode?.trimmingCharacters(in: .whitespacesAndNewlines), !mode.isEmpty {
            args.append(contentsOf: ["--permission-mode", mode])
        }
        args.append(contentsOf: effectiveExtraArguments)
        args.append(initialPrompt)
        return args
    }

    static func commandPath(_ command: String) -> String? {
        if let cached = AgentCommandPathCache.shared.path(for: command) {
            return cached
        }

        let startedAt = Date()
        if let path = which(command) {
            AgentCommandPathCache.shared.store(path, for: command)
            Logger.agentPerformance.debug("agent_command_resolve command=\(command, privacy: .public) source=which durationMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))")
            return path
        }

        // `~/.local/bin` = nativer Claude-Code-Installer, `~/.claude/local` =
        // Alias-Ziel von `claude install` (migrate-installer). Beide liegen
        // außerhalb der Brew-/System-Pfade und fehlen im launchd-PATH.
        let fallbackDirectories = [
            "\(NSHomeDirectory())/.local/bin",
            "\(NSHomeDirectory())/.claude/local",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ]
        // Versionsmanager (Volta, Bun, npm-global, mise, asdf, nvm, fnm) zuletzt:
        // dieselbe Liste nutzt die CLI-Erkennung, damit „installiert“ = „startbar“.
        for directory in fallbackDirectories + AgentCLISearchPaths.extraDirectories() {
            let path = "\(directory)/\(command)"
            if FileManager.default.isExecutableFile(atPath: path) {
                AgentCommandPathCache.shared.store(path, for: command)
                Logger.agentPerformance.debug("agent_command_resolve command=\(command, privacy: .public) source=fallback durationMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))")
                return path
            }
        }

        Logger.agentPerformance.debug("agent_command_resolve command=\(command, privacy: .public) source=missing durationMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))")
        return nil
    }

    private static func which(_ command: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = [command]
        // Ohne korrigiertes Env sucht `which` nur im minimalen launchd-PATH
        // der GUI-App und findet user-installierte CLIs (claude unter
        // ~/.local/bin, mise-shims, ...) nicht.
        process.environment = LoginShellEnvironment.shared.processEnvironment()
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let path = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return path?.isEmpty == false ? path : nil
        } catch {
            return nil
        }
    }
}

private final class AgentCommandPathCache {
    static let shared = AgentCommandPathCache()

    private let lock = NSLock()
    private var paths: [String: String] = [:]

    func path(for command: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return paths[command]
    }

    func store(_ path: String, for command: String) {
        lock.lock()
        paths[command] = path
        lock.unlock()
    }
}
