import Foundation

/// Snapshot der statusrelevanten Einstellungen — als Seam injizierbar, damit
/// Koordinator-Tests ohne UserDefaults laufen.
struct AgentStatusPreferences {
    var hooksEnabled: Bool
    var stopNotificationEnabled: Bool
    var awaitingNotificationEnabled: Bool
    var stopSoundEnabled: Bool
    var stopSoundName: String

    static func current() -> AgentStatusPreferences {
        let prefs = AppPreferences.shared
        // Der Sidebar-Schalter überlagert die Einstellungen an genau dieser
        // Stelle — Ton, Mitteilungen und Subagent-Meldungen lesen alle hier.
        return prefs.agentAlertLevel.applied(to: AgentStatusPreferences(
            hooksEnabled: prefs.isClaudeHooksEnabled,
            stopNotificationEnabled: prefs.isAgentStopNotificationEnabled,
            awaitingNotificationEnabled: prefs.isAgentAwaitingNotificationEnabled,
            stopSoundEnabled: prefs.isAgentStopSoundEnabled,
            stopSoundName: prefs.agentStopSoundName
        ))
    }
}

/// App-weiter Besitzer des Session-Status: konsumiert Hook-Events,
/// Transcript-Entscheidungen und Prozess-Lifecycle, führt sie durch die pure
/// `AgentSessionStateMachine` und schreibt als EINZIGER in den
/// `AgentSessionRuntimeStatusStore`. Effekte (Notification, Ton, Auto-Naming)
/// entstehen ausschließlich aus Zustandswechseln — dadurch sind sie
/// dedupliziert, egal ob Stop-Hook und Transcript-Decider beide feuern.
///
/// Bewusst ein Singleton statt per-Fenster-`@State` (der frühere Zuschnitt):
/// Fenster sind reine Konsumenten. Damit zeigen alle Fenster denselben
/// Status, und ein geschlossenes Ursprungsfenster reißt das Tracking nicht
/// mehr ab (PTYs leben in der globalen `AgentTerminalRegistry` weiter).
@MainActor
final class AgentSessionStatusCoordinator {
    static let shared = AgentSessionStatusCoordinator(callouts: ChatCallouts.shared)
    let callouts: ChatCallouts?
    var statusReplyConfirmed: ((UUID, Date) -> Bool)?

    /// Wartezeit nach dem Launch, bis wir ohne `SessionStart`-Hook degradiert
    /// auf `ready` gehen (Hooks stumm/deaktiviert).
    nonisolated static let defaultLaunchGraceSeconds: TimeInterval = 6

    let statusStore = AgentSessionRuntimeStatusStore()
    /// Stand-Zeile + `statusSince` für den Tab-Switcher. Eigener Store, damit
    /// die Sidebar (beobachtet `statusStore`) von Stand-Zeilen-Updates nichts
    /// mitbekommt — Begründung am Typ.
    let activityStore = AgentSessionActivityStore()
    let hookBridge: ClaudeHookBridge
    let autoNamer: AgentSessionAutoNamer

    let store: AgentSessionStore
    let watcher: AgentSessionRuntimeWatcher
    private let notificationPoster: AgentUserNotificationPosting
    private let playSound: (String) -> Void
    private let loadPreferences: () -> AgentStatusPreferences
    private let launchGraceSeconds: TimeInterval

    /// Registry-Update beim SessionStart-Binding — als Property austauschbar,
    /// damit Tests keine echte Terminal-Registry brauchen.
    var terminalExternalIDUpdater: (UUID, String) -> Void = { sessionID, externalID in
        AgentTerminalRegistry.shared.controller(for: sessionID)?.updateExternalSessionID(externalID)
    }

    /// Session-weites Modellangebot für den `/model`-Picker. Als Closure
    /// injizierbar, damit Tests weder UserDefaults noch globale Preferences
    /// verändern müssen.
    var gptModelsFragmentResolver: (String?) -> [String: Any]? = { sessionModel in
        let preferences = AppPreferences.shared
        guard preferences.claudeGPTBackendEnabled else { return nil }
        return ClaudeGPTModelCatalog.availableModelsFragment(
            defaultModel: "",
            pickerModel: preferences.claudeGPTPickerModel,
            subagentModel: preferences.claudeGPTSubagentModel,
            sessionModel: sessionModel,
            contextWindow: preferences.claudeGPTContextWindow
        )
    }

    /// Gemeinsames Auto-Memory (`autoMemoryDirectory` → Memory von `main`) für
    /// Chats von Zusatzprofilen. Als Closure injizierbar wie der GPT-Katalog.
    var sharedMemoryFragmentResolver: (AgentChatSession, AgentProject) -> [String: Any]? = { session, project in
        ClaudeSharedMemoryPath.settingsFragment(
            provider: session.provider,
            profileName: session.claudeProfileName,
            workingDirectory: project.path,
            profiles: ClaudeAccountProfiles(),
            isEnabled: AppPreferences.shared.isClaudeSharedMemoryEnabled
        )
    }

    private(set) var states: [UUID: AgentSessionLifecycleState] = [:]
    private var notificationThrottle = AgentNotificationThrottle()
    private var launchGraceTasks: [UUID: Task<Void, Never>] = [:]
    /// Sessions, deren Hook-Bridge nachweislich Events liefert. Für sie sind
    /// die Hooks die alleinige Statusquelle: Transcript-Heuristiken werden
    /// ignoriert (Ausnahme: `turnAborted`, weil der Stop-Hook bei
    /// ESC-Interrupts nicht feuert). Vorher durfte der 1,5-s-Transcript-Poll
    /// Hook-Zustände überschreiben — mit den heutigen Claude-JSONL-Zeilentypen
    /// stufte das arbeitende Chats laufend fälschlich auf idle herab.
    private var hookLiveSessions: Set<UUID> = []
    /// Zeitstempel des letzten Hook-Events pro Session — Grundlage der
    /// Stau-Heilung: „working" ohne jedes Hook-Event UND ohne
    /// Transcript-Wachstum ist kein Arbeiten (ESC-Interrupt ohne Stop-Hook,
    /// Vorfall/QA 2026-08-17).
    private var lastHookEventAt: [UUID: Date] = [:]
    /// Ein Timer je Chat am Nutzungslimit (WM8-69, Review H1).
    var usageLimitTimers: [UUID: Task<Void, Never>] = [:]
    /// Wartet vor Ton, Meldung und Zustellung beim Turn-Ende auf einen
    /// frischen Poll (Review H2). Tests ersetzen das durch „sofort“.
    var freshTranscriptBeforeTurnEnd: ((UUID, @escaping () -> Void) -> Void)?
    /// Stößt die Warteschlange eines Chats an (Tests: Spy).
    var hasQueuedPrompts: (UUID) -> Bool = { !AgentPromptQueueStore.shared.openPrompts(for: $0).isEmpty }
    var recordReply: (AgentChatSession, String, UUID?) -> Void = { RegieAttention.shared.finished($0, path: $1, messageID: $2) }
    var deliverQueued: (UUID) -> Void = { AgentPromptQueueDelivery.shared.deliverNext(for: $0) }
    /// Meldet dem Terminal den Turn-Start (Tests: echter Controller ohne Registry).
    var noteTurnStartedInTerminal: (UUID) -> Void = {
        AgentTerminalRegistry.shared.controller(for: $0)?.noteTurnStarted()
    }
    /// Notfrist eines übernommenen Chats ohne Beleg, der bei der Abgabe nicht
    /// ruhte (WM8-97). Lang, weil ein vorgemerkter Auftrag sonst in laufende
    /// Arbeit oder einen Dialog ginge; ein arbeitender Chat meldet sich über
    /// Registry, Hooks oder Verlauf ohnehin viel früher.
    var adoptedUnconfirmedGraceSeconds: TimeInterval = 120
    /// Start eines Claude-Chats, bis sein Eingabefeld zu sehen ist oder ein
    /// Turn beginnt (WM8-100, `+StartupInput`).
    var startupInputSince: [UUID: Date] = [:]
    /// Steht das Eingabefeld am Bildschirm? `nil` = nicht ablesbar (kein
    /// Claude-Chat, Ansicht hochgescrollt). Tests ersetzen die Ablesung.
    var startupInputVisible: (UUID) -> Bool? = AgentSessionStatusCoordinator.liveStartupInputVisible
    /// Offene Abort-Verdachte (ESC beobachtet / `chats interrupt` gesendet),
    /// die nach `abortVerifySeconds` gegen Hook- und Transcript-Aktivität
    /// verifiziert werden.
    private var abortSuspicions: [UUID: AbortSuspicion] = [:]

    struct AbortSuspicion: Equatable {
        var raisedAt: Date
        var lastHookEventAt: Date?
        var transcriptMTime: Date?
    }

    /// Verifikationsfenster eines Abort-Verdachts: lange genug, dass ein
    /// weiterlaufender Turn sich verrät (Streaming schreibt sekündlich ins
    /// JSONL, Tool-Läufe stempeln Hook-Events), kurz genug für ein
    /// responsives Statusbild nach echtem Abbruch.
    nonisolated static let abortVerifySeconds: TimeInterval = 5

    /// Test-Injection für die Transcript-mtime (Default: Tick-Cache des
    /// Watchers) — Muster `terminalExternalIDUpdater`.
    var transcriptMTimeOverride: ((UUID) -> Date?)?

    /// Zurückgestellte SessionStart-IDs pro lokaler Session (Vorfall
    /// 2026-09-30, Chat 06760440): übernommen erst, wenn diese ID einen
    /// echten Turn zeigt. Siehe `externalIDBindingDecision`.
    var pendingExternalIDs: [UUID: String] = [:]

    /// Vom Hook gemeldete Forks. Erst der eigene interaktive Prozess kann eine ID bestätigen.
    var forkExternalIDs: [UUID: Set<String>] = [:]

    /// Übernommene Chats dieses Laufs (Neustart ohne Chatverlust).
    var adoptedSessions: Set<UUID> = []

    /// Bindungs-Zustand, der nur im Speicher liegt: zurückgestellte ID und
    /// Fork-Merkliste. Geht bei einem Neustart ohne Chatverlust im Manifest mit.
    struct PendingBinding: Equatable {
        var pendingExternalID: String?
        var forkExternalIDs: [String]
    }

    func pendingBinding(for sessionID: UUID) -> PendingBinding {
        PendingBinding(pendingExternalID: pendingExternalIDs[sessionID],
                       forkExternalIDs: (forkExternalIDs[sessionID] ?? []).sorted())
    }

    /// Übernommener Chat: Zustand aus dem Manifest wieder eintragen. Eine
    /// zurückgestellte ID wird wie bisher erst mit dem ersten echten Turn
    /// gebunden (Hook oder Registry). Forks brauchen zusätzlich den Prozessbeleg.
    func restorePendingBinding(_ binding: PendingBinding, for sessionID: UUID) {
        if let pending = binding.pendingExternalID, !pending.isEmpty {
            pendingExternalIDs[sessionID] = pending
        }
        if !binding.forkExternalIDs.isEmpty {
            forkExternalIDs[sessionID, default: []].formUnion(binding.forkExternalIDs.map { $0.lowercased() })
            if let bound = store.loadWorkspace().sessions.first(where: { $0.id == sessionID })?.externalSessionID {
                releaseForkMark(localID: sessionID, id: bound)
            }
            for candidate in binding.forkExternalIDs { checkCachedFork(localID: sessionID, id: candidate) }
        }
    }

    // MARK: Registry-Zustand (Plan claude-status-aus-registry.md)

    /// Sessions, deren Status aus Claudes eigener Registry kommt
    /// (`<config>/sessions/<pid>.json`). Für sie zählen Hook-Status-Signale
    /// und Transcript-Meinungen nicht mehr; die alten Heilungen sind aus.
    private(set) var registryLiveSessions: Set<UUID> = []
    /// Letzter Registry-Eintrag je lokaler Session (Warte-Art nachziehen).
    private(set) var registryRecords: [UUID: ClaudeSessionRecord] = [:]
    /// Beobachteter Abbruch (ESC im Terminal, `chats interrupt`): Registry
    /// meldet Abbruch und Turn-Ende gleich (`idle`) — ein `idle` kurz nach
    /// dem Abbruch ist kein „fertig“ (keine Meldung, keine Queue-Zustellung).
    var interruptMarks: [UUID: Date] = [:]
    /// Statuszeilen-Brücke der Antigravity-Chats; im Test austauschbar.
    var antigravityBridge: AntigravityStatusBridge = .shared
    /// Heimatordner für agys Sitzungsdateien (Tests setzen einen eigenen).
    var antigravityHome: URL = AntigravityConversationID.agyHome
    /// Zeit der letzten Statusmeldung, mit der agy Arbeit (oder eine Freigabe
    /// bzw. einen Plan) gemeldet hat; für das Nachsehen nach dem Enter.
    var antigravityLastWorkAt: [UUID: Date] = [:]
    /// Schreibungen in agys Sitzungsdateien (Auflage D, Plan Paket 3).
    lazy var antigravityWriteWatch = AntigravityWriteWatch(home: { [weak self] in
        self?.antigravityHome ?? AntigravityConversationID.agyHome
    })
    /// Log der Ablehnungen wegen „geschrieben“ (Tests setzen ein eigenes) und
    /// die letzte Ablehnung je Chat.
    var logAntigravityWritten: (UUID, String) -> Void = { id, line in
        Logger.agentStore.notice("agy_written_refused session=\(id.uuidString, privacy: .public) \(line, privacy: .public)")
    }
    var antigravityLoggedRefusal: [UUID: (refusal: AntigravityLifeSign.Refusal, at: ContinuousClock.Instant)] = [:]
    nonisolated static let interruptWindowSeconds: TimeInterval = 10
    /// Prozessende je Session — späte Registry-Events danach ignorieren.
    private var terminatedAt: [UUID: Date] = [:]
    /// Was der alte Weg (Hooks + Transcript) gesagt hätte — nur für das
    /// Abweichungs-Log während der Umstellung (QA nach `make dev`).
    private var shadowStates: [UUID: AgentSessionLifecycleState] = [:]
    private var shadowDiffSince: [UUID: Date] = [:]
    nonisolated static let shadowDiffLogSeconds: TimeInterval = 5

    /// Verzögerung der Rückfrage-Meldung bei Registry-Status: Der Transcript-Tail
    /// liefert die genaue Warte-Art erst kurz nach dem Registry-Wechsel
    /// (LR-AK-036). 0 = sofort (Tests).
    var registryAwaitingNotificationDelay: TimeInterval = 0.3

    var isRegistryStatusEnabled: () -> Bool = { AppPreferences.shared.isClaudeRegistryStatusEnabled }
    /// Sessions, deren Launch nur SessionStart/SessionEnd-Hooks bekam (S4).
    private(set) var reducedHookSessions: Set<UUID> = []

    /// Installierte Claude-Version (LR-AK-035) — Test-Injection. Ohne Registry
    /// in der CLI (zu alt/unbekannt) bekommt der Launch den vollen Hook-Satz.
    var claudeVersionProvider: () -> ClaudeCLIVersion? = { ClaudeCLIVersionProbe.shared.installedVersion() }

    nonisolated static func usesReducedHooks(
        registryEnabled: Bool,
        isBackground: Bool,
        cliSupportsRegistry: Bool = true
    ) -> Bool {
        registryEnabled && !isBackground && cliSupportsRegistry
    }
    /// Läuft der Chat in einem PTY dieser App? Nur dann gilt Claudes
    /// Registry-Eintrag als sein Status — dieselbe Session kann auch in einem
    /// fremden Terminal laufen (`claude --resume …`).
    var hasRunningTerminal: (UUID) -> Bool = {
        AgentTerminalRegistry.shared.controller(for: $0)?.isRunning ?? false
    }
    var registryRecordLookup: (String) -> ClaudeSessionRecord? = {
        ClaudeRegistryStatusSource.shared.record(forExternalSessionID: $0)
    }
    /// Alle lebenden Registry-Einträge zu einer Session-ID (mehrere Prozesse möglich).
    var foregroundRecordsLookup: (String) -> [ClaudeSessionRecord] = {
        ClaudeRegistryStatusSource.shared.records(forExternalSessionID: $0)
    }
    /// PID des Claude-Prozesses im PTY des Chats (direktes Kind der App).
    var terminalProcessID: (UUID) -> Int32? = {
        AgentTerminalRegistry.shared.controller(for: $0)?.processID
    }
    /// Start und Konto des tatsächlich gestarteten Befehls, nicht das für den
    /// nächsten Start gewählte Profil. Bei Übergabe stammt startedAt aus dem Manifest.
    var foregroundIdentity: (UUID, Int32) -> (start: Date, profile: String)? = { id, pid in
        guard let controller = AgentTerminalRegistry.shared.controller(for: id),
              controller.command.keyboardProfile == .claudeCodeChat, !controller.command.isClaudeAttach,
              let launch = controller.startedAt, let start = ProcessStartTime.of(pid: pid),
              abs(start.timeIntervalSince(launch)) < 2 else { return nil }
        let config = controller.command.environmentOverrides["CLAUDE_CONFIG_DIR"]
        let profile = config.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ClaudeAccountProfiles.mainProfileName
        if let config, ClaudeAccountProfiles().configDir(forProfile: profile).path != config { return nil }
        return (start, profile)
    }
    /// Prozesse, denen die App gerade das Ende geschickt hat (Tab-Neustart,
    /// Kontowechsel): Der auslaufende Vorgänger des eigenen Chats ist nicht fremd.
    var isBeingTerminated: (_ pid: Int32, _ localID: UUID) -> Bool = {
        ProcessTerminationLedger.shared.isBeingTerminated(pid: $0, forLocalID: $1)
    }

    /// Test-Injection: Existiert das Transcript der Claude-Session
    /// (localID, externalID, transcript_path aus dem Hook)? Default prüft
    /// erst den Hook-Pfad, sonst den Locator mit dem Projekt-cwd.
    var transcriptExistsOverride: ((UUID, String, String?) -> Bool)?

    /// Uhr für `statusSince` — in Tests austauschbar.
    var now: () -> Date = { Date() }

    /// Offene Hintergrund-Befehle des gerade beendeten Turns, fürs Journal
    /// (WM8-105); `nil` = unbekannt. Zweiter Wert: Turn-Start. Nur in der
    /// App: Unter `swift test` läse der Live-Weg den echten Workspace.
    var backgroundTaskCount: (UUID, Date?) -> Int? = { id, turnStart in
        AppInstance.isAppBundleProcess
            ? ClaudeBackgroundTaskMonitor.shared.openTaskCountAtTurnEnd(liveSessionID: id, turnStartedAt: turnStart)
            : nil
    }
    /// Liest das Transcript im Hintergrund an: beim Turn-Start und während
    /// des Turns alle `backgroundCatchUpSeconds`, damit das Turn-Ende auf dem
    /// Main Thread kaum noch etwas liest.
    var prefetchBackgroundTasks: (UUID) -> Void = { id in
        guard AppInstance.isAppBundleProcess else { return }
        Task { @MainActor in await ClaudeBackgroundTaskMonitor.shared.prefetch(liveSessionIDs: [id]) }
    }
    var backgroundCatchUpSeconds: TimeInterval = 30
    /// Wann die App den laufenden Turn eines Chats beginnen sah.
    var turnStartedAt: [UUID: Date] = [:]
    /// Chats, für die gerade ein Nachlese-Takt läuft (höchstens einer je Chat).
    var backgroundCatchUpRunning: Set<UUID> = []

    init(
        callouts: ChatCallouts? = nil,
        store: AgentSessionStore = AgentSessionStore(),
        hookBridge: ClaudeHookBridge? = nil,
        notificationPoster: AgentUserNotificationPosting = UNAgentUserNotificationPoster(),
        playSound: @escaping (String) -> Void = { SystemSoundCatalog.play($0) },
        loadPreferences: @escaping () -> AgentStatusPreferences = { AgentStatusPreferences.current() },
        launchGraceSeconds: TimeInterval = AgentSessionStatusCoordinator.defaultLaunchGraceSeconds,
        watcher: AgentSessionRuntimeWatcher? = nil
    ) {
        self.callouts = callouts
        self.store = store
        self.hookBridge = hookBridge ?? ClaudeHookBridge()
        self.notificationPoster = notificationPoster
        self.playSound = playSound
        self.loadPreferences = loadPreferences
        self.launchGraceSeconds = launchGraceSeconds
        self.autoNamer = AgentSessionAutoNamer(store: store)
        let watcher = watcher ?? AgentSessionRuntimeWatcher(resolveOnFirstPoll: true)
        self.watcher = watcher
        ClaudeCLIVersionProbe.shared.prewarm()

        self.hookBridge.setDecisionHandler { [weak self] localID, event in
            // Task-Hooks tragen keinen Status, nur den Ordner der Task-Liste.
            if event.hookEventName.isTaskEvent {
                AgentChatTasksStore.shared.handleHookEvent(localSessionID: localID, event: event)
                return
            }
            // Neuer Prozess = neues Team = neue Task-Liste.
            if event.hookEventName == .sessionStart {
                AgentChatTasksStore.shared.sessionDidStart(localSessionID: localID)
            }
            self?.handleHookEvent(localID: localID, event: event)
        }
        antigravityBridge.onUpdate = { [weak self] sessionID, line in
            self?.handleAntigravityStatus(sessionID: sessionID, line: line)
        }
        scheduleAntigravityStartupCleanup()
        callouts?.didEnable = { [weak self] id in
            guard let self, let state = self.states[id] else { return }
            self.callouts?.transition(id, from: .created, to: state, at: self.now(), backgroundWork: false)
            if state == .awaitingInput(.question) { self.watcher.rereadQuestion(id) }
        }
        watcher.onCalloutReset = { id in callouts?.reset(id) }
        watcher.wantsCallouts = { id in callouts?.mode(id).automatic == true }
        watcher.onCallout = { id, observation in callouts?.observe(observation, in: id, now: Date()) }
        watcher.onDecision = { [weak self] sessionID, decision in
            self?.handleTranscriptDecision(sessionID: sessionID, decision: decision)
        }
        watcher.onActivity = { [weak self] sessionID, activity in
            self?.handleTranscriptActivity(sessionID: sessionID, activity: activity)
        }
        watcher.processIDProvider = { [weak self] sessionID in
            self?.terminalProcessID(sessionID)
        }
        watcher.onWorkingCopy = { [weak self] sessionID, copy in
            self?.handleWorkingCopy(sessionID: sessionID, copy: copy)
        }
        watcher.onUsageLimit = { [weak self] sessionID, limit in
            self?.handleUsageLimit(sessionID: sessionID, limit: limit)
        }
        watcher.onPeerMessages = { sessionID, messages in
            Self.auditPeerMessages(sessionID: sessionID, messages: messages)
        }
        // Gespeicherte Limits nach einem Neustart ausdrücklich zu Ende planen.
        Task { @MainActor [weak self] in self?.scheduleStoredUsageLimitEnds() }
    }

    // MARK: - Lifecycle-API (von den Views gerufen)

    /// Ergebnis der Launch-Settings-Vorbereitung. `hooksActive` sagt, ob die
    /// Hook-Bridge tracken soll — eine Settings-Datei kann auch OHNE Hooks
    /// existieren (nur GPT-Katalog-/Worker-Env-Keys), deshalb ist
    /// `settingsFilePath != nil` KEIN gültiger Hooks-Indikator.
    struct LaunchSettingsPreparation {
        var settingsFilePath: String?
        var hooksActive: Bool

        var settingsArguments: [String] {
            guard let settingsFilePath else { return [] }
            return ["--settings", settingsFilePath]
        }

        static let none = LaunchSettingsPreparation(settingsFilePath: nil, hooksActive: false)
    }

    /// Zentrale Settings-Vorbereitung für interaktive UND Background-Launches.
    /// Hooks, GPT-Modellkatalog und internes Worker-Env werden unabhängig
    /// kombiniert.
    /// - Hooks an       → Datei mit Hooks, Tracking aktiv
    /// - GPT-Backend an → `availableModels` in derselben Datei
    /// - Worker-Env     → `env` in derselben Datei
    /// Existiert keines der Fragmente, wird keine Datei geschrieben.
    func prepareLaunchSettings(
        localSessionID: UUID,
        includeGPTModelCatalog: Bool = true,
        workerEnvironment: [String: String]? = nil
    ) -> LaunchSettingsPreparation {
        let hooksEnabled = loadPreferences().hooksEnabled
        let workspace = store.loadWorkspace()
        let session = workspace.sessions.first(where: { $0.id == localSessionID })
        let sessionModel = session?.claudeBackendModel
        let gptModelsFragment = includeGPTModelCatalog
            ? gptModelsFragmentResolver(sessionModel) ?? [:]
            : [:]
        let workerFragment: [String: Any] = workerEnvironment.map { ["env": $0] } ?? [:]
        let memoryFragment: [String: Any] = session.flatMap { session in
            workspace.projects.first(where: { $0.id == session.projectID })
                .flatMap { sharedMemoryFragmentResolver(session, $0) }
        } ?? [:]
        let fragment = ClaudeHookSettingsBuilder.merged([
            gptModelsFragment,
            workerFragment,
            memoryFragment,
        ])
        guard hooksEnabled || !fragment.isEmpty else { return .none }
        // S4: Mit Registry-Status nur noch Binding-/Lebenszyklus-Hooks.
        // Background-Agents behalten den vollen Satz (eigener Status-Pfad).
        let registryEnabled = isRegistryStatusEnabled()
        let isBackground = session?.isBackgroundChat ?? false
        // Version nur abfragen, wenn der reduzierte Satz sonst gewählt würde.
        let cliSupportsRegistry = (registryEnabled && !isBackground)
            ? ClaudeCLIVersion.supportsRegistry(claudeVersionProvider())
            : true
        if registryEnabled, !isBackground, !cliSupportsRegistry {
            Logger.claudeBinding.notice("reduced_hooks_skipped reason=claude_version_without_registry")
        }
        let reducedHooks = Self.usesReducedHooks(
            registryEnabled: registryEnabled,
            isBackground: isBackground,
            cliSupportsRegistry: cliSupportsRegistry)
        if reducedHooks {
            reducedHookSessions.insert(localSessionID)
        } else {
            reducedHookSessions.remove(localSessionID)
        }
        let path = hookBridge.prepareSettingsFile(
            localSessionID: localSessionID,
            extraFragment: fragment,
            includeHooks: hooksEnabled,
            hookEventNames: reducedHooks
                ? ClaudeHookSettingsBuilder.registryModeEventNames
                : ClaudeHookSettingsBuilder.trackedEventNames
        )
        return LaunchSettingsPreparation(
            settingsFilePath: path,
            hooksActive: hooksEnabled && path != nil
        )
    }

    /// Beginnt das Event-File-Tracking nach erfolgtem Launch/Spawn.
    func hookLaunchDidStart(sessionID: UUID) {
        guard loadPreferences().hooksEnabled else { return }
        hookBridge.startTracking(localSessionID: sessionID)
    }

    /// Übernommener Chat: Event-Datei ab dem übergebenen Cursor weiterlesen,
    /// ohne sie zu leeren (`prepareSettingsFile` läuft nicht). Der Satz der
    /// Hooks wird wie beim Start bestimmt, ohne Versionsabfrage (die stand
    /// beim ursprünglichen Start schon fest).
    func hookTrackingAdopted(sessionID: UUID, cursor: UInt64, isBackground: Bool) {
        guard loadPreferences().hooksEnabled else { return }
        if Self.usesReducedHooks(registryEnabled: isRegistryStatusEnabled(), isBackground: isBackground,
                                 cliSupportsRegistry: true) {
            reducedHookSessions.insert(sessionID)
        } else {
            reducedHookSessions.remove(sessionID)
        }
        hookBridge.startTracking(localSessionID: sessionID, resumeAtOffset: cursor)
    }

    /// Cursor der Hook-Event-Datei für das Manifest der Übergabe.
    func hookCursor(sessionID: UUID) -> UInt64? {
        hookBridge.trackingCursor(localSessionID: sessionID)
    }

    /// Prozess (PTY/Spawn) wurde gestartet: Zustand `launching`, Transcript-
    /// Watch anhängen, Grace-Timer für stumme Hooks armieren. Die Hook-
    /// Lebendigkeit wird zurückgesetzt — die neue Prozessinstanz muss erst
    /// wieder beweisen, dass ihre Hooks feuern (Hooks können pro Launch
    /// deaktiviert sein).
    func sessionLaunched(sessionID: UUID) {
        hookLiveSessions.remove(sessionID)
        resetRegistryState(sessionID)
        startupInputSince[sessionID] = now()
        apply(.processLaunched, to: sessionID)

        // Terminals haben weder Transcript noch Hooks: kein Watch, kein
        // Grace-Timer — die Shell ist sofort "ready" (statischer Idle-Punkt).
        if isTerminalSession(sessionID) {
            apply(.launchGraceExpired, to: sessionID)
            return
        }
        // Antigravity: Status aus agys Statuszeile, kein Transcript-Watch.
        if isAntigravitySession(sessionID) {
            antigravityTrackingStarted(sessionID: sessionID, graceSeconds: nil, fresh: true)
            return
        }

        attachWatch(sessionID: sessionID)
        scheduleLaunchGrace(sessionID: sessionID)
    }

    /// Übernommener Chat (Neustart ohne Chatverlust): Der Prozess läuft schon.
    ///
    /// WM8-97: Er bleibt im Startzustand, bis ein echtes Signal kommt
    /// (Registry, Hook ab dem übergebenen Cursor oder Verlauf). Vorher galt er
    /// sofort als „bereit“; die Registry-Quelle startet aber erst nach der
    /// Übernahme, und bis zu ihrem ersten Abgleich stellten Warteschlange und
    /// `chats send` auch in einen arbeitenden Chat oder einen offenen Dialog
    /// zu. Im Startzustand halten beide an (`PromptDeliveryGate`,
    /// `ChatsSendReadinessGuard`); der Übergang nach „bereit“ stößt die
    /// Warteschlange an, ein Turn-Ende ebenso.
    ///
    /// Kommt gar kein Signal, gibt eine Notfrist frei. Ruhte der Chat laut
    /// Manifest bei der Abgabe, ist es die übliche Startfrist; arbeitete er,
    /// stand eine Frage offen oder ist der Zustand unbekannt, die lange
    /// (`adoptedUnconfirmedGraceSeconds`), weil dort ein vorgemerkter Auftrag
    /// Schaden anrichten könnte. Hook- und Registry-Zustand dieses Laufs sind
    /// ohnehin leer; nichts wird verworfen.
    func sessionAdopted(sessionID: UUID, handedOverStatus: AgentSessionRuntimeStatus? = nil) {
        adoptedSessions.insert(sessionID)
        apply(.processLaunched, to: sessionID)
        // Terminals haben weder Registry noch Hooks noch Verlauf: die Shell
        // ist sofort bereit, wie beim normalen Start.
        if isTerminalSession(sessionID) {
            apply(.launchGraceExpired, to: sessionID)
            return
        }
        let restedAtHandover = handedOverStatus == .idle
        // Antigravity: agy lief im Aufbewahrer weiter und schrieb seine
        // Statusdatei; sie wird sofort gelesen.
        if isAntigravitySession(sessionID) {
            antigravityTrackingStarted(
                sessionID: sessionID,
                graceSeconds: restedAtHandover ? launchGraceSeconds : adoptedUnconfirmedGraceSeconds,
                fresh: false)
            return
        }
        attachWatch(sessionID: sessionID)
        scheduleLaunchGrace(sessionID: sessionID,
                            seconds: restedAtHandover ? launchGraceSeconds : adoptedUnconfirmedGraceSeconds)
        Logger.agentStore.info(
            "handover_adopted_unconfirmed session=\(sessionID.uuidString, privacy: .public) handedOver=\(handedOverStatus?.rawValue ?? "unknown", privacy: .public)")
    }

    /// Externe Session-ID wurde (nach)gebunden — Watch mit frischer ID.
    func externalSessionIDBound(sessionID: UUID) {
        if let bound = store.loadWorkspace().sessions.first(where: { $0.id == sessionID })?.externalSessionID {
            releaseForkMark(localID: sessionID, id: bound)
        }
        attachWatch(sessionID: sessionID)
        adoptRegistryRecord(sessionID: sessionID)
    }

    func sessionTerminated(sessionID: UUID, exitCode: Int32?) {
        cancelLaunchGrace(sessionID: sessionID)
        adoptedSessions.remove(sessionID)

        // Background-Agents: Der PTY ist nur ein `claude attach`-Fenster in
        // den Supervisor-Job — sein Exit beendet NICHT den Agenten. Hook-
        // Stream und Transcript-Watch laufen weiter; das echte Ende meldet
        // der `SessionEnd`-Hook (Reducer → `.stopped`). Vorher setzte der
        // Attach-Exit laufende BG-Agents fälschlich auf „beendet".
        if isBackgroundSession(sessionID) {
            return
        }

        hookLiveSessions.remove(sessionID)
        pendingExternalIDs[sessionID] = nil
        forkExternalIDs[sessionID] = nil
        resetRegistryState(sessionID)
        terminatedAt[sessionID] = now()
        startupInputSince[sessionID] = nil
        apply(.processTerminated(exitCode: exitCode), to: sessionID)
        watcher.markTerminated(sessionID: sessionID)
        hookBridge.stopTracking(localSessionID: sessionID)
        antigravityTrackingStopped(sessionID: sessionID)
        // T2: Chat wurde beendet (Ctrl-C/exit/Prozess-Ende) → debounced
        // Zusammenfassung anstossen (Digest-Guard verhindert Doppel-Laeufe).
        // Terminals haben kein Transcript — nichts zusammenzufassen.
        if !isTerminalSession(sessionID), !isAntigravitySession(sessionID) {
            AgentSessionSummarizer.shared.noteSessionTerminated(sessionID: sessionID)
        }
    }

    /// Aktueller Lebenszyklus-Zustand (für Settings-Diagnose/Tests).
    func lifecycleState(for sessionID: UUID) -> AgentSessionLifecycleState? {
        states[sessionID]
    }

    // MARK: - Subagent-Jobs (state.json als Quelle)

    /// Status-Mapping für `.subagentJob`-Sessions. Die laufen NICHT durch
    /// RuntimeWatcher/Transcript-Heuristik — state.json des Supervisors ist
    /// präziser. Die Methode lebt bewusst HIER (Single-Writer-Invariante:
    /// nur der Koordinator schreibt in den `statusStore`), umgeht aber die
    /// PTY-State-Machine — Jobs haben keinen Prozess-Lebenszyklus in dieser
    /// App. Keine neuen `AgentSessionRuntimeStatus`-Fälle: „done+ungelesen =
    /// blau" ist View-Wissen (Kind + Unread), `awaitingInput` ist bei
    /// `--ask-for-approval never` by construction unmöglich.
    func updateSubagentJobStatus(sessionID: UUID, state: AgentJobState.State) {
        switch state {
        case .spawning, .running:
            writeStatus(.working, for: sessionID)
        case .failed:
            writeStatus(.errored, for: sessionID)
        case .done:
            writeStatus(.idle, for: sessionID)
        case .stopped:
            writeStatus(.stopped, for: sessionID)
        case .takenOver:
            // Ab jetzt übernimmt der normale PTY-Status-Pfad.
            writeStatus(nil, for: sessionID)
        }
    }

    // MARK: - Signal-Quellen

    /// Hook-Event aus der Bridge. `SessionStart` bindet zusätzlich die
    /// externe Session-ID an die lokale Session (bisher in
    /// `AgentChatsView.handleClaudeHookEvent`). Jedes Event markiert die
    /// Session als hook-live — ab dann sind Hooks die alleinige Statusquelle.
    func handleHookEvent(localID: UUID, event: ClaudeHookEvent) {
        // Mit reduziertem Hook-Satz (S4) beweist ein SessionStart keinen
        // vollständigen Hook-Strom — ohne Registry-Eintrag muss dann der
        // Transcript-Pfad den Status tragen, deshalb nicht hook-live.
        if !reducedHookSessions.contains(localID) {
            hookLiveSessions.insert(localID)
        }
        lastHookEventAt[localID] = Date()
        if event.hookEventName == .sessionStart {
            bindExternalSessionID(localID: localID, event: event)
        } else {
            resolvePendingBinding(localID: localID, event: event)
        }
        // Events eines ignorierten bg-Forks (derselbe Event-File wie das
        // Vordergrundterminal) betreffen den Vordergrundstatus nicht: ein
        // Fork-Stop meldete sonst einen noch arbeitenden Chat als fertig und
        // löste eine Queue-Zustellung aus (LR-AK-020). Events mit fremder oder
        // fehlender ID laufen unverändert weiter.
        if let eventSessionID = event.sessionID,
           forkExternalIDs[localID]?.contains(eventSessionID.lowercased()) == true {
            return
        }
        if event.hookEventName == .sessionEnd {
            let reason = event.reason ?? "unknown"
            Logger.claudeBinding.info("binding_session_end localID=\(localID.uuidString, privacy: .public) reason=\(reason, privacy: .public)")
        }
        if registryLiveSessions.contains(localID) {
            // Status kommt aus der Registry; Hooks bleiben nur Binding
            // und Detail („Freigabe: Bash …“).
            if let signal = AgentSessionSignal(hookEvent: event) {
                applyShadow(signal, to: localID)
            }
            if event.hookEventName == .permissionRequest,
               states[localID] == .awaitingInput(.permission) {
                activityStore.setAwaiting(.permission, toolName: event.toolName, for: localID)
            }
            return
        }
        guard let signal = AgentSessionSignal(hookEvent: event) else { return }
        apply(signal, to: localID)

        // „Freigabe: Bash …" braucht den Tool-Namen des Permission-Dialogs —
        // den kennt nur das Hook-Event, nicht der Lifecycle-Zustand.
        if event.hookEventName == .permissionRequest,
           states[localID] == .awaitingInput(.permission) {
            activityStore.setAwaiting(.permission, toolName: event.toolName, for: localID)
        }

        // Background-Agents haben keinen PTY: ihr Prozessende IST das
        // `SessionEnd` (Reducer → `.stopped`). Transcript-Watch beenden;
        // die Hook-Bridge bleibt bewusst dran — falls der Reducer je einen
        // In-Place-Reason falsch einschätzt, belebt das nächste
        // `SessionStart`/`UserPromptSubmit` die Session wieder.
        if event.hookEventName == .sessionEnd,
           states[localID] == .stopped,
           isBackgroundSession(localID) {
            watcher.markTerminated(sessionID: localID)
        }
    }

    /// Transcript-Watcher-Entscheidung.
    ///
    /// Statusmeinungen (working/idle) zählen NUR für Sessions ohne lebendige
    /// Hook-Bridge (Codex, extern gestartete Claude-Läufe, Hooks deaktiviert).
    /// Für hook-live Sessions ist das Transkript zu unscharf (Meta-Zeilen,
    /// Schreib-Lag, stille Tool-Läufe) — nur zwei Fakten kommen durch:
    /// - `turnAborted` (ESC-Interrupt): der Stop-Hook feuert dabei nicht.
    /// - `turnFinished`-Bookkeeping (Auto-Naming + `lastTurnAt`): bewusst am
    ///   Decider-Pfad belassen — erst wenn das Transkript das Turn-Ende
    ///   zeigt, ist es vollständig genug für den Auto-Namer.
    func handleTranscriptDecision(sessionID: UUID, decision: AgentTranscriptStatusDecider.Decision) {
        if registryLiveSessions.contains(sessionID) {
            applyShadowTranscriptDecision(decision, sessionID: sessionID)
            if decision.turnFinished {
                performTurnFinishedBookkeeping(sessionID: sessionID, replyID: decision.finishedReplyID)
            }
            return
        }
        if decision.turnAborted {
            apply(.turnAborted, to: sessionID)
        } else if !hookLiveSessions.contains(sessionID) {
            switch decision.status {
            case .idle where waitsForRegistryEvidence(sessionID):
                // WM8-97: Der Verlauf hält eine offene Frage, eine Freigabe
                // oder ein langes stilles Tool für „ruht“; das gäbe einen
                // übernommenen Chat zu früh frei. Bis die Registry ihn kennt,
                // zählt vom Verlauf nur Aktivität.
                break
            case .idle:
                apply(.transcriptIdle(turnFinished: decision.turnFinished), to: sessionID)
            case .working, .awaitingInput:
                apply(.transcriptActivity, to: sessionID)
            case .stopped, .errored:
                break // liefert der Decider nicht — defensiv ignorieren
            }
        } else if Self.shouldHealSilentHookWorking(
            decisionStatus: decision.status,
            runtimeStatus: states[sessionID]?.runtimeStatus,
            lastHookEventAt: lastHookEventAt[sessionID],
            now: Date()
        ) {
            // Stilles Netz gegen den working-Stau (Vorfall/QA 2026-08-17):
            // Ein ESC-Interrupt VOR dem ersten Output hinterlässt weder
            // Stop-Hook noch Transcript-Marker — hook-live blieb dann für
            // immer „working". Details am puren Prädikat.
            Logger.claudeBinding.notice(
                "hook_silent_working_healed sessionID=\(sessionID.uuidString, privacy: .public)")
            apply(.turnAborted, to: sessionID)
        }
        if decision.turnFinished {
            performTurnFinishedBookkeeping(sessionID: sessionID, replyID: decision.finishedReplyID)
        }
    }

    // MARK: - working-Stau-Heilung (hook-live ohne Stop-Event)

    /// Frist des stillen Netzes: großzügiger als der 120-s-Transcript-Stall
    /// des Deciders, damit BEIDE Belege (Transcript still + Hooks still)
    /// unabhängig gealtert sind. Restrisiko: eine >3-min-Thinking-Phase
    /// ohne einen einzigen Transcript-Write würde kurz als idle angezeigt —
    /// der nächste Hook-Event (Tool/Stop) korrigiert sofort.
    nonisolated static let hookSilentHealSeconds: TimeInterval = 180

    /// Pure Heilungs-Bedingung fürs stille Netz. STRIKT nur `working`:
    /// `awaitingInput` ist legitim lange still (Permission-Dialoge erzeugen
    /// weder Hook-Events noch Transcript-Writes) und bleibt unangetastet.
    /// `decisionStatus == .idle` heißt: Der Transcript-Decider sieht ein
    /// Turn-Ende ODER seinen 120-s-Stall — zusammen mit >180 s Hook-Stille
    /// ist „arbeitet noch" ausgeschlossen (Streaming schreibt sekündlich,
    /// Tool-Läufe stempeln Pre-/PostToolUse).
    nonisolated static func shouldHealSilentHookWorking(
        decisionStatus: AgentSessionRuntimeStatus,
        runtimeStatus: AgentSessionRuntimeStatus?,
        lastHookEventAt: Date?,
        now: Date
    ) -> Bool {
        guard decisionStatus == .idle,
              runtimeStatus == .working,
              let lastHookEventAt else { return false }
        return now.timeIntervalSince(lastHookEventAt) > hookSilentHealSeconds
    }

    /// Abort-Verdacht anmelden — Trigger: `chats interrupt` (App sendet ESC)
    /// oder ein beobachtetes ESC im Terminal einer working-Session. Startet
    /// das Verifikationsfenster; bestätigt wird NUR, wenn der Turn sich in
    /// `abortVerifySeconds` weder über ein Hook-Event noch über
    /// Transcript-Wachstum als lebendig erweist. Damit bleibt ein ESC, das
    /// in der TUI etwas anderes tat (Menü zu, Rewind-Picker), folgenlos.
    func suspectTurnAborted(_ sessionID: UUID) {
        // Antigravity meldet seinen Zustand wie die Registry selbst: Marke
        // setzen, das folgende „ruht“ wird dann kein „fertig“.
        if registryLiveSessions.contains(sessionID) || antigravityBridge.isTracking(sessionID) {
            interruptMarks[sessionID] = now()
            return
        }
        guard hookLiveSessions.contains(sessionID),
              states[sessionID]?.runtimeStatus == .working else { return }
        abortSuspicions[sessionID] = AbortSuspicion(
            raisedAt: Date(),
            lastHookEventAt: lastHookEventAt[sessionID],
            transcriptMTime: currentTranscriptMTime(sessionID))
        Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(Self.abortVerifySeconds * 1_000_000_000))
            self?.verifyAbortSuspicion(sessionID)
        }
    }

    /// Verifikationsschritt (internal, damit Tests ihn ohne 5-s-Sleep direkt
    /// treiben können). Konsumiert den Verdacht in jedem Fall.
    func verifyAbortSuspicion(_ sessionID: UUID) {
        guard let suspicion = abortSuspicions.removeValue(forKey: sessionID) else { return }
        guard states[sessionID]?.runtimeStatus == .working else { return }
        guard lastHookEventAt[sessionID] == suspicion.lastHookEventAt else { return }
        guard currentTranscriptMTime(sessionID) == suspicion.transcriptMTime else { return }
        Logger.claudeBinding.notice(
            "turn_abort_confirmed sessionID=\(sessionID.uuidString, privacy: .public)")
        apply(.turnAborted, to: sessionID)
    }

    private func currentTranscriptMTime(_ sessionID: UUID) -> Date? {
        transcriptMTimeOverride?(sessionID)
            ?? watcher.cachedTranscriptMTime(sessionID: sessionID)
    }

    // MARK: - Claudes Registry als Statusquelle

    /// Neuer/geänderter Registry-Eintrag (`ClaudeRegistryStatusSource`).
    /// Zuordnung zuerst über den eigenen Prozess, dann die ID. Hintergrundprozesse, Terminals und
    /// Codex bleiben auf ihren bisherigen Wegen.
    func handleRegistryRecord(_ record: ClaudeSessionRecord) {
        // `kind: bg`: Läuft die Session eines Chats per `/background` beim
        // Supervisor weiter, trägt sie dieselbe Session-ID — ihr Eintrag
        // belebte sonst den gestoppten PTY-Chat (Status „arbeitet“ ohne
        // Terminal, Fertig-Meldung für einen Chat ohne Prozess).
        guard isRegistryStatusEnabled(), !record.isBackground else { return }
        let owner = foregroundOwner(of: record)
        guard let sessionID = owner ?? registrySessionID(for: record) ?? bindPendingExternalID(from: record) else { return }
        // Ohne eigenes PTY gehört der Prozess nicht zu diesem Chat (fremdes
        // Terminal, Headless-Lauf): sonst kämen Ton und Meldungen für einen
        // Lauf außerhalb der App, und endete er mitten im Turn, bliebe der
        // Chat für immer „arbeitet“ — ohne PTY meldet niemand das Ende.
        guard hasRunningTerminal(sessionID), terminalProcessID(sessionID).map({ $0 == record.pid }) ?? true else { return }
        if let ended = terminatedAt[sessionID], now().timeIntervalSince(ended) < 5 { return }
        let previous = registryRecords[sessionID]
        if let previous, previous.pid == record.pid, let timestamp = previous.statusUpdatedAt,
           let incoming = record.statusUpdatedAt, incoming < timestamp { return }
        guard record.status != nil else { return }
        let change: ConversationChange
        if owner != nil {
            guard let result = reconcileForegroundBinding(localID: sessionID, record: record) else { return }
            change = result
        } else { change = .unchanged }
        guard var observation = registryObservation(for: record, previous: previous, sessionID: sessionID) else { return }
        if change == .deferred, previous?.sessionID != record.sessionID {
            watcher.unwatch(sessionID: sessionID)
            activityStore.setTranscriptDetail(nil, for: sessionID)
        }
        if change != .unchanged, case .idle = observation { observation = .idle(interrupted: true) }
        if !registryLiveSessions.contains(sessionID) {
            registryLiveSessions.insert(sessionID)
            shadowStates[sessionID] = states[sessionID]
            abortSuspicions[sessionID] = nil
            Logger.claudeBinding.info(
                "registry_live sessionID=\(sessionID.uuidString, privacy: .public) account=\(record.profileName, privacy: .public) pid=\(record.pid, privacy: .public)")
        }
        let priorState = states[sessionID]
        registryRecords[sessionID] = record
        apply(.registryStatus(observation), to: sessionID)
        // Direkter Wechsel auf einen freien Prompt ist kein Turn-Ende. Beim
        // Start und nach einem echten Turn stößt bereits der normale Pfad an.
        if change == .switched, priorState != .launching, case .ready = states[sessionID],
           hasQueuedPrompts(sessionID) { deliverQueued(sessionID) }
        updateRegistryAwaitingToolName(sessionID)
        noteShadowDiff(sessionID)
    }

    /// Zurückgestellte externe ID (`/clear`, frische Vordergrund-Session nach
    /// `/background`, siehe `externalIDBindingDecision`): Früher löste sie das
    /// erste Turn-Event dieser ID auf — mit dem reduzierten Hook-Satz gibt es
    /// keins mehr, der Chat blieb an der alten ID hängen (kein Status mehr,
    /// `--resume` mit dem Verlauf von vor `/clear`). Claude meldet den ersten
    /// Turn selbst: `busy`/`waiting` unter der zurückgestellten ID bindet sie.
    func bindPendingExternalID(from record: ClaudeSessionRecord) -> UUID? {
        guard record.status == .busy || record.status == .waiting,
              let localID = pendingExternalIDs.first(where: { $0.value == record.sessionID })?.key,
              forkExternalIDs[localID]?.contains(record.sessionID.lowercased()) != true,
              terminalProcessID(localID).map({ $0 == record.pid }) ?? true,
              hasRunningTerminal(localID) else { return nil }
        guard setExternalSessionID(localID: localID, newID: record.sessionID, adoptRecord: false) else { return nil }
        pendingExternalIDs[localID] = nil
        Logger.claudeBinding.info(
            "binding_resolved_by_registry localID=\(localID.uuidString, privacy: .public) id=\(record.sessionID, privacy: .public)")
        return localID
    }

    /// Registry-Datei weg (Prozess beendet). Das Ende selbst meldet der
    /// PTY-Pfad (`processTerminated`); extern gestartete Sessions fallen
    /// zurück auf den Transcript-Pfad.
    func handleRegistryRecordRemoved(_ record: ClaudeSessionRecord) {
        // Zuerst der Chat, dem genau dieser Prozess gemeldet wurde.
        let owner = registryRecords.first { $0.value.pid == record.pid && $0.value.sessionID == record.sessionID }?.key
        guard let sessionID = owner ?? registrySessionID(for: record),
              registryLiveSessions.contains(sessionID) else { return }
        // Beim Resume endet der alte Prozess, während der neue mit derselben
        // Session-ID schon läuft — dessen Ende betrifft den Chat nicht mehr.
        if let current = registryRecords[sessionID],
           current.pid != record.pid || !Self.sameSessionID(current.sessionID, record.sessionID) { return }
        resetRegistryState(sessionID)
    }

    /// Pur: Warte-Art aus `waitingFor` + jüngstem Transcript-Detail.
    /// `waitingFor` allein trennt Plan- und Tool-Freigabe nicht (beides
    /// `permission prompt`, gemessen 17.10.2026); der Tail zeigt das Tool.
    nonisolated static func registryAwaitingKind(
        waitingFor: String?,
        detail: AgentSessionActivity.Detail?
    ) -> AwaitingInputKind {
        switch detail {
        case .question:
            // Das Tail-Detail bleibt nach einer beantworteten Frage stehen
            // (Tool-Ergebnisse werden übersprungen), bis die nächste
            // Assistant-Zeile gelesen ist. Meldet Claude selbst schon eine
            // Freigabe, gilt die (WM8-66; gemessen an 2.1.325: Frage =
            // `input needed`, Freigabe = `permission prompt`).
            return waitingFor == "permission prompt" ? .permission : .question
        case .tool(let name, _):
            // `input needed` heißt Frage/Elicitation — das letzte Tool im Tail
            // kann längst abgeschlossen sein (LR-AK-036).
            if waitingFor == "input needed" { return .question }
            return name == "ExitPlanMode" ? .planApproval : .permission
        case .reply, nil:
            return waitingFor == "input needed" ? .question : .permission
        }
    }

    private func registryObservation(
        for record: ClaudeSessionRecord,
        previous: ClaudeSessionRecord?,
        sessionID: UUID
    ) -> ClaudeRegistryObservation? {
        switch record.status {
        case .busy:
            // Ein neuer Turn (Wechsel IN busy) entwertet einen ÄLTEREN
            // Abbruch-Merker — sonst verschluckte er dessen Turn-Ende. Ein ESC
            // nach Claudes Wechsel (Prompt geschickt und sofort abgebrochen,
            // die Registry-Meldung kommt erst danach an) gilt diesem Turn.
            if previous?.status != .busy, let mark = interruptMarks[sessionID],
               mark < (record.statusUpdatedAt ?? .distantFuture) {
                interruptMarks[sessionID] = nil
            }
            return .busy
        case .waiting:
            return .waiting(Self.registryAwaitingKind(
                waitingFor: record.waitingFor,
                detail: activityStore.activity(for: sessionID)?.detail))
        case .idle, .shell:
            return .idle(interrupted: consumeInterruptMark(sessionID))
        case nil:
            return nil
        }
    }

    func consumeInterruptMark(_ sessionID: UUID) -> Bool {
        guard let mark = interruptMarks.removeValue(forKey: sessionID),
              now().timeIntervalSince(mark) <= Self.interruptWindowSeconds else { return false }
        // Nur ein bestätigter Abbruch schluckt das „fertig“: Ein ESC kurz vor
        // dem echten Turn-Ende (oder eines, das nichts abbrach) verschluckte
        // sonst Meldung und Queue-Zustellung (LR-AK-034). Bestätigung = Claudes
        // eigener Marker `[Request interrupted by user]` im Transcript-Ende.
        // Ohne lesbares Transcript bleibt es beim bisherigen Verhalten.
        return interruptConfirmed(sessionID) ?? true
    }

    /// Test-Naht für `interruptConfirmed`.
    var interruptConfirmationOverride: ((UUID) -> Bool?)?

    private func interruptConfirmed(_ sessionID: UUID) -> Bool? {
        if let interruptConfirmationOverride { return interruptConfirmationOverride(sessionID) }
        guard let url = watcher.cachedTranscriptURL(sessionID: sessionID) else { return nil }
        return Self.transcriptTailShowsInterrupt(url: url)
    }

    /// Steht im letzten Abschnitt des Transcripts (nach der letzten
    /// Assistenten-Zeile) Claudes Abbruch-Marker?
    nonisolated static func transcriptTailShowsInterrupt(url: URL, tailBytes: Int = 16_384) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        for line in lines.reversed() {
            if line.contains(AgentTranscriptParser.interruptMarkerPrefix) { return true }
            if line.contains("\"type\":\"assistant\"") { return false }
        }
        return false
    }

    /// Transcript-Detail kam nach dem Registry-Wechsel → Warte-Art nachziehen.
    private func refineRegistryAwaiting(_ sessionID: UUID) {
        guard registryLiveSessions.contains(sessionID),
              case .awaitingInput(let current) = states[sessionID],
              let record = registryRecords[sessionID], record.status == .waiting else { return }
        let kind = Self.registryAwaitingKind(
            waitingFor: record.waitingFor,
            detail: activityStore.activity(for: sessionID)?.detail)
        if kind != current {
            apply(.registryStatus(.waiting(kind)), to: sessionID)
        }
        updateRegistryAwaitingToolName(sessionID)
    }

    /// „Freigabe: Bash …“: Tool-Name aus dem Tail statt aus dem
    /// `PermissionRequest`-Hook.
    private func updateRegistryAwaitingToolName(_ sessionID: UUID) {
        guard registryLiveSessions.contains(sessionID),
              states[sessionID] == .awaitingInput(.permission),
              case .tool(let name, _)? = activityStore.activity(for: sessionID)?.detail,
              activityStore.activity(for: sessionID)?.awaitingToolName != name else { return }
        activityStore.setAwaiting(.permission, toolName: name, for: sessionID)
    }

    /// Nach der Bindung der externen ID den schon bekannten Eintrag übernehmen.
    func adoptRegistryRecord(sessionID: UUID) {
        guard isRegistryStatusEnabled(),
              let ext = store.loadWorkspace().sessions.first(where: { $0.id == sessionID })?.externalSessionID,
              let record = ownRegistryRecord(sessionID: sessionID, externalID: ext) ?? registryRecordLookup(ext)
        else { return }
        handleRegistryRecord(record)
    }

    private func resetRegistryState(_ sessionID: UUID) {
        registryLiveSessions.remove(sessionID)
        registryRecords[sessionID] = nil
        interruptMarks[sessionID] = nil
        shadowStates[sessionID] = nil
        shadowDiffSince[sessionID] = nil
        terminatedAt[sessionID] = nil
    }

    /// Der Eintrag des eigenen Prozesses zur ID — bei doppelt vergebenen IDs
    /// oder nach `/background` nicht der eines anderen Prozesses.
    private func ownRegistryRecord(sessionID: UUID, externalID: String) -> ClaudeSessionRecord? {
        guard let pid = terminalProcessID(sessionID) else { return nil }
        return foregroundRecordsLookup(externalID).first { $0.pid == pid && !$0.isBackground }
    }

    /// Chat zu einem Registry-Eintrag. Tragen mehrere Chats dieselbe ID (nach
    /// einer Fehlbindung), gehört der Eintrag dem, dessen PTY-Prozess ihn
    /// schreibt (PID). Ein Chat mit bekannter, anderer PID ist sicher nicht der
    /// Schreiber; ohne passenden Kandidaten dann der erste ohne bekannte PID
    /// (etwa ein archivierter Doppel-Eintrag, den der Terminal-Guard verwirft),
    /// sonst niemand — der Prozess gehört keinem dieser Chats.
    private func registrySessionID(for record: ClaudeSessionRecord) -> UUID? {
        Self.registryOwner(of: record, sessions: store.loadWorkspace().sessions, processID: terminalProcessID)
    }

    /// Pur: siehe `registrySessionID(for:)`.
    nonisolated static func registryOwner(
        of record: ClaudeSessionRecord,
        sessions: [AgentChatSession],
        processID: (UUID) -> Int32?
    ) -> UUID? {
        // Erst exakt (Claude schreibt die IDs klein), nur ohne Treffer ohne Groß/Klein.
        let wanted = record.sessionID
        var candidates = sessions.filter { session in
            session.provider == .claude && session.externalSessionID == wanted
                && !session.isBackgroundChat && !session.isTerminal
        }
        if candidates.isEmpty {
            candidates = sessions.filter { session in
                guard session.provider == .claude, let id = session.externalSessionID,
                      sameSessionID(id, wanted) else { return false }
                return !session.isBackgroundChat && !session.isTerminal
            }
        }
        guard candidates.count > 1 else { return candidates.first?.id }
        return candidates.first(where: { processID($0.id) == record.pid })?.id
            ?? candidates.first(where: { processID($0.id) == nil })?.id
    }

    /// Gleiche Sitzungs-ID ohne Rücksicht auf Groß/Klein, aber billig: Läuft je
    /// Registry-Ereignis über alle Sitzungen auf dem Main Thread (echter
    /// Workspace 5.824). `caseInsensitiveCompare` kostete dort rund 227 µs je
    /// Aufruf statt 18 µs (Vic, 13.11.2026). Deshalb erst `==`, dann nur bei
    /// gleicher Länge ein Byte-Vergleich, der ASCII-Buchstaben gleich behandelt
    /// (`registryOwner` fragt ihn ohnehin nur, wenn `==` nichts findet).
    nonisolated static func sameSessionID(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard lhs.utf8.count == rhs.utf8.count else { return false }
        // Billige Vorprüfung: Bei UUIDs weicht fast immer schon das erste Byte ab.
        if let a = lhs.utf8.first, let b = rhs.utf8.first, a | 0x20 != b | 0x20 { return false }
        // Native Strings liegen zusammenhängend im Speicher: direkt die Bytes
        // vergleichen (bei UUIDs weicht fast immer schon das erste ab).
        let fast = lhs.utf8.withContiguousStorageIfAvailable { left in
            rhs.utf8.withContiguousStorageIfAvailable { right in foldedEqual(left, right) }
        }
        if let result = fast ?? nil { return result }
        return foldedEqual(Array(lhs.utf8), Array(rhs.utf8))
    }

    /// Nur A–Z/a–z dürfen sich unterscheiden, und nur im Bit 0x20.
    private nonisolated static func foldedEqual<C: RandomAccessCollection>(_ left: C, _ right: C) -> Bool
    where C.Element == UInt8 {
        guard left.count == right.count else { return false }
        var l = left.startIndex, r = right.startIndex
        while l != left.endIndex {
            let a = left[l], b = right[r]
            if a != b {
                let folded = a | 0x20
                guard folded == b | 0x20, folded >= 0x61, folded <= 0x7A else { return false }
            }
            left.formIndex(after: &l)
            right.formIndex(after: &r)
        }
        return true
    }

    // MARK: Schatten des alten Wegs (nur Log)

    private func applyShadow(_ signal: AgentSessionSignal, to sessionID: UUID) {
        let old = shadowStates[sessionID] ?? states[sessionID] ?? .created
        shadowStates[sessionID] = AgentSessionStateMachine.reduce(state: old, signal: signal).state
        noteShadowDiff(sessionID)
    }

    /// Spiegelt die Transcript-Regeln von `handleTranscriptDecision` auf den
    /// Schatten — ohne die zeitbasierten Heilungen (die bleiben im Log als
    /// Abweichung sichtbar, genau das soll die QA zählen).
    private func applyShadowTranscriptDecision(
        _ decision: AgentTranscriptStatusDecider.Decision,
        sessionID: UUID
    ) {
        if decision.turnAborted {
            applyShadow(.turnAborted, to: sessionID)
        } else if !hookLiveSessions.contains(sessionID) {
            switch decision.status {
            case .idle: applyShadow(.transcriptIdle(turnFinished: decision.turnFinished), to: sessionID)
            case .working, .awaitingInput: applyShadow(.transcriptActivity, to: sessionID)
            case .stopped, .errored: break
            }
        }
    }

    /// Loggt Abweichungen Registry ↔ alter Weg, die länger als
    /// `shadowDiffLogSeconds` dauern (kurze Versätze sind normal).
    private func noteShadowDiff(_ sessionID: UUID) {
        guard registryLiveSessions.contains(sessionID),
              let current = states[sessionID]?.runtimeStatus,
              let shadow = shadowStates[sessionID]?.runtimeStatus else { return }
        if current == shadow {
            if let since = shadowDiffSince.removeValue(forKey: sessionID),
               now().timeIntervalSince(since) >= Self.shadowDiffLogSeconds {
                Logger.claudeBinding.info(
                    "registry_status_diff_resolved sessionID=\(sessionID.uuidString, privacy: .public) ms=\(Int(self.now().timeIntervalSince(since) * 1000), privacy: .public)")
            }
            return
        }
        guard shadowDiffSince[sessionID] == nil else { return }
        let since = now()
        shadowDiffSince[sessionID] = since
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.shadowDiffLogSeconds * 1_000_000_000))
            guard let self, self.shadowDiffSince[sessionID] == since,
                  let registry = self.states[sessionID]?.runtimeStatus,
                  let old = self.shadowStates[sessionID]?.runtimeStatus else { return }
            Logger.claudeBinding.info(
                "registry_status_diff sessionID=\(sessionID.uuidString, privacy: .public) registry=\(registry.rawValue, privacy: .public) old=\(old.rawValue, privacy: .public)")
        }
    }

    // MARK: - Stand-Zeile (Tab-Switcher)

    /// Neue Stand-Zeile aus dem Transcript-Tail (Watcher meldet nur
    /// Änderungen). Für hook-live Sessions genauso wie für Codex — der
    /// Inhalt ist keine Statusmeinung, nur die Beschreibung.
    func handleTranscriptActivity(sessionID: UUID, activity: AgentSessionActivity?) {
        activityStore.setTranscriptDetail(activity?.detail, for: sessionID)
        refineRegistryAwaiting(sessionID)
    }

    /// Einziger Schreibpfad in den `statusStore`. Setzt `statusSince` NUR bei
    /// echtem Wechsel — wiederholte Signale desselben Status (jedes
    /// PreToolUse ist „working") dürfen die Dauer nicht zurücksetzen.
    ///
    /// Der Gleichheits-Guard steht VOR dem Write: `setStatus` ist bei
    /// gleichem Wert ohnehin ein No-op, `clear` auf einen fehlenden Eintrag
    /// aber nicht — die Mutation feuerte `@Published` und damit
    /// `objectWillChange` an alle beobachtenden Views, ohne dass sich etwas
    /// geändert hatte (z. B. bei jedem Subagent-`takenOver`).
    private func writeStatus(_ status: AgentSessionRuntimeStatus?, for sessionID: UUID, statusOnly: Bool = false) {
        let previous = statusStore.status(for: sessionID)
        guard previous != status else { return }
        if let status {
            statusStore.setStatus(status, for: sessionID)
        } else {
            statusStore.clear(sessionID: sessionID)
        }
        if status != nil, !statusOnly {
            activityStore.noteStatusChange(for: sessionID, at: now())
        } else if status == nil {
            activityStore.clearStatusSince(for: sessionID)
        }
        // Statistik: Agenten-Zeit und gleichzeitige Chats (O(1), nur ein Set).
        StatisticsCollectors.noteAgentStatus(status, for: sessionID)
    }

    /// Warte-Art aus dem Lifecycle-Zustand in die Stand-Zeile spiegeln. Bei
    /// gleicher Art bleibt ein vorhandener Tool-Name stehen (wiederholtes
    /// PermissionRequest), jeder andere Zustand räumt sie ab.
    private func updateAwaitingKind(_ state: AgentSessionLifecycleState, for sessionID: UUID) {
        let current = activityStore.activity(for: sessionID)
        if case .awaitingInput(let kind) = state {
            guard current?.awaitingKind != kind else { return }
            activityStore.setAwaiting(kind, toolName: nil, for: sessionID)
        } else if current?.awaitingKind != nil {
            activityStore.setAwaiting(nil, toolName: nil, for: sessionID)
        }
    }

    // MARK: - State-Machine-Anbindung

    func apply(_ signal: AgentSessionSignal, to sessionID: UUID) {
        let oldState = states[sessionID] ?? .created
        let transition = AgentSessionStateMachine.reduce(state: oldState, signal: signal)
        states[sessionID] = transition.state

        // Sendeschutz bleibt aktiv, aber der Stand setzt weder die Board-Wache
        // noch den Auftragsbeginn zurück und löst keine Abschlussaktionen aus.
        let started = callouts?.wake.running[sessionID]
        let statusOnly = callouts?.wake.handles(sessionID, from: oldState, to: transition.state, at: now()) == true
        writeStatus(transition.state.runtimeStatus, for: sessionID, statusOnly: statusOnly)
        updateAwaitingKind(transition.state, for: sessionID)
        if statusOnly {
            if let started, transition.state.runtimeStatus == .idle {
                finishCallout(sessionID, started: started, signal: signal, transition: transition)
            }
            return
        }
        publishTransition(transition, from: oldState, signal: signal, sessionID: sessionID)
    }

    func publishTransition(_ transition: AgentSessionStateMachine.Transition, from oldState: AgentSessionLifecycleState,
                           signal: AgentSessionSignal, sessionID: UUID, replayingStart: Date? = nil) {
        // Turn-Ende: Läuft noch ein Hintergrund-Befehl, ist der Chat nicht
        // fertig, Claude macht nach dessen Ende von selbst weiter (WM8-105).
        let turnEnded = oldState.runtimeStatus == .working && transition.state.runtimeStatus == .idle
        // Kurze Antwort an wen, und wen schrieb der Chat an (WM8-119): nur zwei
        // Nachschlagen im Speicher, nur beim Turn-Ende.
        let contacts: (repliedTo: UUID?, messaged: [UUID]) = turnEnded
            ? TurnContactLedger.shared.turnContext(for: sessionID, turnStartedAt: turnStartedAt[sessionID], endedAt: now())
            : (nil, [])
        let tasks = turnEnded ? backgroundTaskCount(sessionID, turnStartedAt[sessionID]) : nil
        callouts?.transition(sessionID, from: oldState, to: transition.state, at: replayingStart ?? now(),
                             backgroundWork: (tasks ?? 0) > 0, replayingStart: replayingStart != nil)
        ChatsStatusJournal.shared.append(
            sessionID: sessionID,
            from: oldState.runtimeStatus?.rawValue,
            to: transition.state.runtimeStatus?.rawValue,
            signal: Self.journalLabel(for: signal),
            source: registryLiveSessions.contains(sessionID) ? "registry"
                : antigravityBridge.isTracking(sessionID) ? "agyStatusLine"
                : hookLiveSessions.contains(sessionID) ? "hook" : "transcript",
            backgroundTasks: tasks,
            repliedTo: contacts.repliedTo, messaged: contacts.messaged)

        for effect in transition.effects {
            perform(effect, sessionID: sessionID)
        }
        // Ein Turn beginnt: was getippt im Eingabefeld stand, gilt als
        // abgeschickt. Ohne das blieb die konservative Entwurfs-Schätzung nach
        // Tasten in Dialogen (1/2/y ohne Enter) stehen und blockte send/Queue
        // dauerhaft (Review W4b zu LR-CLI-002). Von der App eingefügter Text
        // bleibt vermerkt: Den Turn kann der Chat von selbst begonnen haben
        // (WM8-121).
        if case .working = transition.state, oldState.runtimeStatus != .working {
            noteTurnStartedInTerminal(sessionID)
            startupInputSince[sessionID] = nil
            turnStartedAt[sessionID] = replayingStart ?? now()
            prefetchBackgroundTasks(sessionID)
            keepBackgroundTasksRead(sessionID)
        }
        // Chat ist nach dem Start bereit: ein während `launching`
        // zurückgestellter Folgeauftrag geht jetzt raus (LR-CLI-003).
        if case .launching = oldState, case .ready = transition.state,
           pendingExternalIDs[sessionID] == nil || registryRecords[sessionID]?.status == .idle {
            deliverQueued(sessionID)
        }
    }

    private func perform(_ effect: AgentSessionEffect, sessionID: UUID) {
        let preferences = loadPreferences()
        switch effect {
        case .turnCompleted:
            afterFreshTranscript(sessionID) { [weak self] in
                guard let self else { return }
                // Am Nutzungslimit ist nichts fertig: kein Ton, keine Meldung,
                // keine Zustellung (WM8-69).
                if self.store.loadWorkspace().sessions.first(where: { $0.id == sessionID })?.activeUsageLimit() != nil {
                    Logger.claudeBinding.notice("turn_end_at_usage_limit sessionID=\(sessionID.uuidString, privacy: .public)")
                    return
                }
                if preferences.stopSoundEnabled {
                    self.playSound(preferences.stopSoundName)
                }
                if preferences.stopNotificationEnabled {
                    self.postNotification(kind: .turnCompleted, sessionID: sessionID)
                }
                // Turn-Ende ist der einzige sichere Zustellzeitpunkt für
                // vorgemerkte Folgeaufträge. Bewusst NICHT bei `inputRequested`:
                // dort wartet der Chat auf die Antwort zu einer konkreten Frage —
                // ein Folgeauftrag würde als diese Antwort gelesen.
                self.deliverQueued(sessionID)
            }
        case .inputRequested(let reason):
            if preferences.awaitingNotificationEnabled {
                if registryLiveSessions.contains(sessionID), registryAwaitingNotificationDelay > 0 {
                    // Art kann der Tail noch nachziehen: kurz warten, dann die
                    // aktuelle Art melden — nur wenn der Chat noch wartet.
                    let delay = registryAwaitingNotificationDelay
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        guard let self, case .awaitingInput(let kind) = self.states[sessionID] else { return }
                        self.postNotification(kind: .inputRequested(kind), sessionID: sessionID)
                    }
                } else {
                    postNotification(kind: .inputRequested(reason), sessionID: sessionID)
                }
            }
        }
    }

    /// Notification für einen abgeschlossenen Subagent-Turn (done/failed).
    /// Wird vom `AgentJobWorkspaceSync` bei ECHTEN Phasen-Übergängen
    /// aufgerufen — nie beim initialen Einlesen. Respektiert dieselbe
    /// Präferenz wie die Chat-Fertigmeldung; lautlos (kein Sound-Pfad).
    func postSubagentNotification(sessionID: UUID, failed: Bool) {
        guard loadPreferences().stopNotificationEnabled else { return }
        postNotification(kind: failed ? .subagentFailed : .subagentCompleted, sessionID: sessionID)
    }

    private func postNotification(kind: AgentSessionUserNotification.Kind, sessionID: UUID) {
        let workspace = store.loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == sessionID }) else { return }
        let project = workspace.projects.first(where: { $0.id == session.projectID })
        let notification = AgentSessionUserNotification(
            kind: kind,
            localSessionID: sessionID,
            title: session.title,
            projectName: project?.name
        )
        guard notificationThrottle.shouldPost(notification, now: Date()) else {
            Logger.agentStore.info(
                "session_notification_throttled kind=\(kind.logLabel, privacy: .public) session=\(sessionID.uuidString, privacy: .public)")
            return
        }
        // Nur echte Mitteilungen; der Dauerlauf zählt sie je Chat (doppelte
        // Fertig-Meldung nach einer Übergabe = Fehler).
        Logger.agentStore.notice(
            "session_notification_posted kind=\(kind.logLabel, privacy: .public) session=\(sessionID.uuidString, privacy: .public)")
        notificationPoster.post(notification)
    }

    /// Übernommener Claude-Chat im Startzustand, dessen Status die Registry
    /// liefern wird (WM8-97). Hintergrund-Chats und Codex melden sich dort
    /// nicht; für sie bleibt der Verlauf der Beleg.
    func waitsForRegistryEvidence(_ sessionID: UUID) -> Bool {
        guard adoptedSessions.contains(sessionID), case .launching = states[sessionID],
              isRegistryStatusEnabled(),
              let session = store.loadWorkspace().sessions.first(where: { $0.id == sessionID })
        else { return false }
        return session.provider == .claude && !session.isBackgroundChat && !session.isTerminal
    }

    private func isBackgroundSession(_ sessionID: UUID) -> Bool {
        store.loadWorkspace().sessions
            .first(where: { $0.id == sessionID })?
            .isBackgroundChat ?? false
    }

    /// Terminals: kein Verlauf, keine Hooks — fester Bereit-Punkt statt Watch.
    private func isTerminalSession(_ sessionID: UUID) -> Bool {
        store.loadWorkspace().sessions
            .first(where: { $0.id == sessionID })?
            .isTerminal ?? false
    }

    /// Antigravity-Chats: Status aus agys Statuszeile
    /// (`AgentSessionStatusCoordinator+Antigravity`).
    func isAntigravitySession(_ sessionID: UUID) -> Bool {
        store.loadWorkspace().sessions
            .first(where: { $0.id == sessionID })
            .map { $0.provider == .antigravity && !$0.isTerminal } ?? false
    }

    /// Eigene Prompts in Claudes Warteschlange (Controller: „Jetzt senden“).
    func queuedOwnPrompts(sessionID: UUID) -> Int {
        watcher.queuedOwnPrompts(sessionID: sessionID)
    }

    // MARK: - Watch/Binding-Helfer

    /// Hängt den Transcript-Watcher an (idempotent) — vormals
    /// `AgentChatsView.attachWatcher`.
    func attachWatch(sessionID: UUID, externalID: String? = nil) {
        let workspace = store.loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == sessionID }),
              session.provider != .antigravity,
              let project = workspace.projects.first(where: { $0.id == session.projectID }) else {
            return
        }
        watcher.watch(
            sessionID: session.id,
            provider: session.provider,
            externalSessionID: externalID ?? session.externalSessionID,
            cwd: project.path,
            priorTurnFinishedAt: session.lastTurnAt,
            usageLimit: session.usageLimit, confirmedProfile: session.confirmedProfile
        )
    }

    /// Ort eines Chats hat sich geändert (WM8-60): am Chat merken. Der
    /// Watcher hat schon eingeordnet; der Store schreibt nur bei Änderung.
    func handleWorkingCopy(sessionID: UUID, copy: AgentWorkingCopy) {
        do {
            let shared = try store.setWorkingCopy(copy, for: sessionID)
            watcher.updateSharedWorkingCopies(shared)
        } catch {
            Logger.debug("Failed to record working copy: \(error.localizedDescription)")
        }
    }

    /// Persistiert `lastTurnAt` und stößt den Auto-Namer an — vormals
    /// `AgentChatsView.handleTurnFinished`.
    private func performTurnFinishedBookkeeping(sessionID: UUID, replyID: UUID?) {
        let workspace = store.loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == sessionID }),
              let project = workspace.projects.first(where: { $0.id == session.projectID }) else {
            return
        }

        recordReply(session, project.path, replyID)
        autoNamer.handleTurnFinished(session: session, cwd: project.path) { _ in }

        do {
            try store.recordTurnEnded(id: sessionID)
        } catch {
            Logger.debug("Failed to record turn ended: \(error.localizedDescription)")
        }
    }

    // MARK: - Launch-Grace (stumme Hooks)

    func scheduleLaunchGrace(sessionID: UUID, seconds: TimeInterval? = nil) {
        cancelLaunchGrace(sessionID: sessionID)
        let seconds = seconds ?? launchGraceSeconds
        launchGraceTasks[sessionID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // Reducer neutralisiert das Signal, falls längst nicht mehr
            // `launching` — kein Zustands-Check nötig.
            self?.launchGraceTasks[sessionID] = nil
            self?.launchGraceFired(sessionID: sessionID)
        }
    }

    private func cancelLaunchGrace(sessionID: UUID) {
        launchGraceTasks[sessionID]?.cancel()
        launchGraceTasks[sessionID] = nil
    }
}
