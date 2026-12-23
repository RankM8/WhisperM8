import SwiftUI

struct AgentSessionActionRequest: Equatable {
    enum Kind: Equatable {
        case start
        case restart
    }

    let id = UUID()
    let sessionID: UUID
    let kind: Kind
}

struct AgentSessionDetailView: View {
    let project: AgentProject
    let session: AgentChatSession
    @ObservedObject var terminalRegistry: AgentTerminalRegistry
    var actionRequest: AgentSessionActionRequest?
    let actionStore: AgentWindowStore
    let actionWindowID: UUID
    /// Grid-Panes: unterdrückt Auto-Launch (`shouldLaunchOnOpen`) und den
    /// automatischen Terminal-Fokus beim Mount/Session-Wechsel — nur die
    /// Fokus-Pane darf beides, sonst spawnt ein Preset-Wechsel bis zu vier
    /// PTYs und die Panes kämpfen um den First-Responder. Explizite
    /// Start-Aktionen (Button, actionRequest) bleiben unberührt.
    var suppressesAutoActivation: Bool = false
    var onStateChanged: () -> Void
    /// Runtime-Watcher-Hooks. Aufrufer (AgentChatsView) reicht hier Closures
    /// rein, die intern `runtimeWatcher?.watch(...)` etc. aufrufen — so muss
    /// die Detail-View nichts vom Watcher selbst wissen.
    var onSessionLaunched: (UUID) -> Void = { _ in }
    var onExternalSessionIDBound: (UUID) -> Void = { _ in }
    /// Wird gerufen direkt VOR dem Claude-Launch: schreibt die
    /// `--settings`-Datei (Hook-Bridge + GPT-Katalog) und liefert Args +
    /// hooksActive-Flag. Der Default erlaubt der View, im Test-Setup
    /// ohne Coordinator zu laufen.
    var onPrepareLaunchSettings: (UUID) -> AgentSessionStatusCoordinator.LaunchSettingsPreparation = { _ in .none }
    /// Wird gerufen direkt NACH dem Launch um Hook-Tail-Polling zu starten.
    var onClaudeHookLaunched: (UUID) -> Void = { _ in }
    /// Neuer Chat im Projekt dieser Session (Leerzustand bei gelöschtem Verlauf).
    var onNewChatInProject: (() -> Void)?

    @State private var store = AgentSessionStore()
    @State private var errorMessage: String?
    @State private var originalOffer: (chat: AgentChatSession, profile: String)?
    /// Hinweis aus dem Rückfall der Übernahme (Punkt 11): steht im selben
    /// Banner, übersteht aber den erfolgreichen Start, bis man ihn schließt.
    @State private var fallbackNotice: String?
    /// Sperr-Meldung der Codex-Startsperre mit einem Prozess, den der Nutzer
    /// beenden darf („Prozess beenden“).
    @State private var codexEndable: CodexEndableState?
    @State private var codexEndConfirming = false
    @State private var showRestartConfirmation = false
    @State private var restartControllerID: UUID?
    /// Launch scheiterte an fehlender CLI: geführter Leerzustand statt Balken (LR-AU-022).
    @State private var missingCLI: AgentCLI?
    /// Lokal gecachtes Transcript fuer die Offline-Ansicht. Wird beim Mount
    /// / Session-Wechsel asynchron via TranscriptReader von der JSONL der
    /// jeweiligen CLI geladen — verhindert dass jedes Re-Render erneut
    /// parsen muss.
    @State private var cachedTranscript: AgentChatTranscript?
    @State private var isLoadingTranscript = false
    /// Tail-first: initial nur das Dateiende parsen. 17-MB-Transcripts
    /// froren die App beim Voll-Read ein — mehr Verlauf holt der User
    /// explizit nach (×4-Eskalation pro Klick).
    private static let initialTailBytes = 512 * 1024
    /// Obergrenze des Nachlade-Fensters: ×4-Wachstum lief sonst unbegrenzt
    /// (512 KB → … → 128 MB) — ein voll geparster 100-MB-Chat killt die App
    /// über Speicher + Timeline-Build. 32 MiB decken monatelange Verläufe;
    /// darüber verschwindet der Nachlade-Button.
    private static let maxTailBytes = 32 * 1024 * 1024
    @State private var transcriptTailBytes = AgentSessionDetailView.initialTailBytes
    /// Feedback-Zustand des Nachladens (Spinner/„✓ N geladen"/Anfang).
    @State private var historyState = TranscriptHistoryState.idle
    /// Message-Zahl vor dem laufenden Nachladen — für das „✓ N"-Delta.
    @State private var countBeforeEarlierLoad: Int?
    /// Nachgeholter Fokus-Launch (Grid-Fokuswechsel) läuft bereits — schützt
    /// vor doppelter Hook-Vorbereitung bei schnellem Fokus-Hin-und-Her.
    @State private var focusLaunchInFlight = false
    /// Wer gerade in diesen Chat schreibt, ohne dass es der eigene Tab ist
    /// (Mitlesen, WM8-110); `nil` = niemand.
    @State private var readAlongWriter: AgentSessionReadAlong.Writer?
    private var isReadingAlong: Bool { readAlongWriter != nil }
    /// Persistierter Terminal-Stand der beendeten Session (Stufe 1) — zeigt
    /// den echten CLI-Exit inkl. Resume-Hinweis, ohne JSONL zu laden.
    /// Gleicher globaler Modus wie im Container — steuert hier, ob der
    /// Transcript-Load aufgeschoben werden darf (Terminal-Modus braucht
    /// kein JSONL) und wird beim Umschalten nachgeholt.

    /// Bei der Wiederaufnahme übersprungen (zweiter Chat auf derselben
    /// Sitzung): sagen, welcher Chat die Unterhaltung führt.
    private func showCollectiveStartNotice() {
        if let notice = AgentCollectiveStartNotices.shared.takeMessage(for: session.id) {
            errorMessage = notice
        }
    }

    /// Zustand des Knopfs im Banner (`AgentSessionNoticeBanner`).
    private var bannerCodexEndPhase: AgentSessionNoticeBanner.CodexEndPhase? {
        switch codexEndable?.phase {
        case .ready: return .ready
        case .ending: return .ending
        case .notEnded: return .notEnded
        case .signalFailed: return .signalFailed
        case nil: return nil
        }
    }

    /// „Prozess beenden“: bei Codex im Terminal erst die Rückfrage.
    private func requestCodexEnd() {
        guard let state = codexEndable else { return }
        if state.needsConfirmation {
            codexEndConfirming = true
        } else {
            endCodexProcess(force: false)
        }
    }

    /// Text der Rückfrage vor dem Beenden eines Codex im Terminal.
    static func codexTerminalQuitMessage(pid: Int32) -> String {
        String(localized: "This quits the Codex process (PID \(String(pid))) in the other terminal window, whatever it is working on right now. If it has moved on to another conversation there, that work is interrupted too.")
    }

    /// Beendet den Prozess aus der Sperr-Meldung und startet den Chat danach
    /// neu (die Sperre prüft dabei ohnehin noch einmal).
    private func endCodexProcess(force: Bool) {
        guard let state = codexEndable, state.phase != .ending, state.sessionID == session.id else { return }
        codexEndable?.phase = .ending
        let process = state.process
        let chatID = state.sessionID
        Task.detached(priority: .userInitiated) {
            let outcome = await CodexProcessTerminator().end(process, force: force)
            Logger.agentStore.notice(
                "codex_process_end pid=\(process.pid) force=\(force) outcome=\(String(describing: outcome), privacy: .public)")
            await MainActor.run {
                // Inzwischen anderer Chat in dieser Ansicht oder Meldung
                // weggeklickt: Ergebnis verwerfen, nichts neu starten.
                guard codexEndable?.sessionID == chatID, session.id == chatID else { return }
                switch outcome {
                case .ended, .notTheSameProcess:
                    codexEndable = nil
                    errorMessage = nil
                    guard !focusLaunchInFlight else { return }
                    focusLaunchInFlight = true
                    launchAfterCacheWarmup()
                case .stillRunning:
                    codexEndable?.phase = .notEnded
                case .signalFailed:
                    codexEndable?.phase = .signalFailed
                }
            }
        }
    }

    private var controller: AgentTerminalController? {
        terminalRegistry.controller(for: session.id)
    }

    var body: some View {
        let _ = PerformanceCounters.shared.count(.bodySessionDetail)
        VStack(spacing: 0) {
            // Launch-/Repair-Fehler sichtbar machen (Review-Befund 2026-07-13:
            // errorMessage wurde gesetzt, aber nie gerendert — abgebrochene
            // Launches wirkten wie ein No-op bzw. verschwundener Verlauf).
            if errorMessage != nil || fallbackNotice != nil {
                AgentSessionNoticeBanner(
                    errorMessage: errorMessage,
                    fallbackNotice: fallbackNotice,
                    codexEndPhase: errorMessage == nil ? nil : bannerCodexEndPhase,
                    onEndProcess: requestCodexEnd,
                    onForceQuit: { endCodexProcess(force: true) },
                    onClose: {
                        // Erst der Fehler samt Codex-Zustand, dann der Hinweis.
                        if errorMessage != nil {
                            errorMessage = nil
                            codexEndable = nil
                            codexEndConfirming = false
                        } else {
                            fallbackNotice = nil
                        }
                    }
                )
                .confirmationDialog(
                    "Quit the Codex in that terminal?",
                    isPresented: $codexEndConfirming,
                    presenting: codexEndable?.process
                ) { _ in
                    Button("Quit Codex", role: .destructive) { endCodexProcess(force: false) }
                    Button("Cancel", role: .cancel) {}
                } message: { process in
                    Text(Self.codexTerminalQuitMessage(pid: process.pid))
                }
            }
            if let offered = originalOffer, offered.chat.id == session.id, controller?.isRunning != true {
                HStack {
                    Text("The last conversation could not be found. Resume the original in account “\(offered.profile)”?")
                    Spacer()
                    Button("Resume original conversation") { resumeOriginal(offered.chat, profile: offered.profile) }
                    Button("Cancel") { originalOffer = nil }
                }.padding(10)
            }
            if let missingCLI, controller == nil {
                AgentCLIMissingView(cli: missingCLI, onInstalled: { self.missingCLI = nil })
            } else if let controller {
                AgentTerminalView(controller: controller)
                    .background(AgentTheme.background)
                    // Meldungen warten wegen des Eingabefelds (WM8-123): Pille oben
                    // rechts als Überlagerung, damit sich die Höhe des Terminals
                    // nie ändert und Claudes Feld links frei bleibt; eigene
                    // Ansicht, damit nur sie auf den Hinweis reagiert.
                    // Ein Klick auf die Pille springt ans Ende des Terminals und
                    // lässt die Warteschlange gleich neu nachsehen.
                    .overlay {
                        QueueHoldStrip(sessionID: session.id, onActivate: { [weak controller] in
                            controller?.scrollHistoryToBottom()
                            AgentPromptQueueDelivery.shared.noteReturnedToBottom(session.id)
                        })
                    }
            } else if session.isTerminal {
                // Terminal ohne laufenden Controller (App-Neustart oder Tab
                // wurde geschlossen): es gibt kein Transcript, das man zeigen
                // könnte — klarer Ended-State mit Ein-Klick-Neustart.
                terminalEndedView
            } else if isLoadingTranscript {
                loadingView
            } else {
                // Universal-Fallback fuer geschlossene Sessions: Timeline
                // (Variante E) mit Roh-Umschalter; leere Transcripts landen
                // im eingebauten Empty-State der Roh-View (z. B. wenn die
                // JSONL noch nicht existiert).
                if let readAlongWriter { AgentReadAlongBanner(writer: readAlongWriter) }
                AgentTranscriptContainerView(
                    transcript: cachedTranscript,
                    session: session,
                    isWorking: isReadingAlong,
                    onLoadEarlierHistory: transcriptTailBytes < Self.maxTailBytes
                        ? { loadEarlierHistory() } : nil,
                    history: historyState,
                    loadHint: tailWindowHint,
                    showsSummaryCard: !session.isSubagentJob,
                    onNewChatInProject: onNewChatInProject
                )
            }
        }
        .onAppear {
            PerformanceCounters.shared.count(.appearSessionDetail)
            attachToAdoptedController()
            showCollectiveStartNotice()
            // Punkt 11: Hinweis aus dem Rückfall der Übernahme.
            if let notice = HandoverFallbackLaunchQueue.shared.takeNotice(for: session.id) {
                fallbackNotice = notice
            }
            if suppressesAutoActivation, session.shouldLaunchOnOpen == true {
                launchFromHandoverFallbackIfQueued()
            }
            if !suppressesAutoActivation {
                if session.shouldLaunchOnOpen == true { startIfNeeded() }
                // Direkt nach dem Mount Tastaturfokus auf das Terminal setzen,
                // damit der User sofort tippen kann und nicht im Sidebar-Filter
                // hängenbleibt. `focusTerminal` is async-dispatched — okay wenn
                // das View jetzt erst mountet.
                controller?.focusTerminal()
            }
            loadTranscriptIfNeeded()
        }
        .onChange(of: session.id) { _, _ in
            originalOffer = nil
            errorMessage = nil
            fallbackNotice = HandoverFallbackLaunchQueue.shared.takeNotice(for: session.id)
            codexEndable = nil
            codexEndConfirming = false
            showCollectiveStartNotice()
            cachedTranscript = nil
            isLoadingTranscript = false
            transcriptTailBytes = Self.initialTailBytes
            historyState = .idle
            countBeforeEarlierLoad = nil
            if !suppressesAutoActivation {
                if session.shouldLaunchOnOpen == true { startIfNeeded() }
                // Wechsel zwischen offenen Chats: dem neuen Terminal Fokus geben.
                controller?.focusTerminal()
            }
            loadTranscriptIfNeeded()
        }
        .onChange(of: actionRequest) { _, request in
            handleActionRequest(request)
        }
        .modifier(SessionActionReceiver(store: actionStore, windowID: actionWindowID, sessionID: session.id,
            runningControllerID: { controller.flatMap { $0.isRunning ? $0.id : nil } },
            perform: { handleActionRequest($0) }))
        // Mitlesen (WM8-110): neu prüfen bei Registry-Änderung zu dieser
        // Sitzung, neuem Stand der geplanten Läufe, Erscheinen oder Ende des
        // eigenen Prozesses (K1) und im Takt des Nachladens.
        .onReceive(AgentSessionReadAlong.changes(for: session.externalSessionID)) { _ in
            refreshReadAlong()
        }
        .onChange(of: terminalRegistry.controller(for: session.id) != nil) { _, _ in refreshReadAlong() }
        .onChange(of: session.externalSessionID) { _, _ in
            refreshReadAlong()
            loadTranscriptIfNeeded()
        }
        .task(id: session.id) { refreshReadAlong() }
        .task(id: isReadingAlong ? session.id : nil) {
            guard isReadingAlong else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: AgentSessionReadAlong.refreshInterval)
                guard !Task.isCancelled, isReadingAlong else { return }
                loadTranscriptIfNeeded()
                refreshReadAlong()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: HandoverFallbackLaunchQueue.noticeDidChange)) { note in
            guard (note.object as? UUID) == session.id,
                  let notice = HandoverFallbackLaunchQueue.shared.takeNotice(for: session.id) else { return }
            fallbackNotice = notice
        }
        .confirmationDialog(
            String(localized: "Restart this chat?"),
            isPresented: $showRestartConfirmation
        ) {
            Button(String(localized: "Restart"), role: .destructive) {
                guard let restartControllerID, controller?.id == restartControllerID,
                      controller?.isRunning == true, !terminalRegistry.refusesNewStarts else { return }
                restartTerminal()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "The chat is busy or has text you have not sent. Restarting stops the current turn and discards that text."))
        }
        // `whisperm8 chats resume`: Der Control-Handler setzt
        // `shouldLaunchOnOpen = true` — ist der Tab aber BEREITS offen und
        // selektiert, feuert weder onAppear noch der Session-ID-Wechsel
        // (GPT-Review-Befund). Dieser Trigger holt den Launch dann nach;
        // Guards wie beim Grid-Fokus-Nachholen (kein Controller, keine
        // laufende Vorbereitung, nicht unterdrückt).
        .onChange(of: session.shouldLaunchOnOpen) { wasSet, isSet in
            if suppressesAutoActivation, isSet == true, wasSet != true {
                launchFromHandoverFallbackIfQueued()
                return
            }
            // Ein beendeter Prozess (z. B. gescheitertes `claude attach`)
            // hinterlässt einen nicht laufenden Controller — `resume` muss
            // auch diesen Tab neu starten (Befund 11.11.2026).
            guard isSet == true, wasSet != true, !suppressesAutoActivation else { return }
            startIfNeeded()
        }
        // Grid-Fokusmodell (Plan F9): Wird eine bisher unterdrückte Pane zur
        // Fokus-Pane (suppressesAutoActivation false), holt sie Launch +
        // Tastaturfokus GENAU EINMAL nach — die View remountet beim
        // Fokuswechsel nicht (stabile .id), onAppear feuert also nicht
        // erneut (Review-Finding: Offline-Panes starteten nie). Der Launch
        // läuft nur ohne existierenden Controller UND ohne bereits laufende
        // Vorbereitung — ein schnelles Hin-und-Her darf die Hook-Vorbereitung
        // nicht doppelt anstoßen (Review-Finding: doppeltes SessionStart-
        // Tracking).
        .onChange(of: suppressesAutoActivation) { wasSuppressed, isSuppressed in
            guard wasSuppressed, !isSuppressed else { return }
            if session.shouldLaunchOnOpen == true { startIfNeeded() }
            controller?.focusTerminal()
        }
        .onChange(of: terminalRegistry.controller(for: session.id) != nil) { _, hasController in
            if hasController {
                focusLaunchInFlight = false
            } else {
                // Prozess gerade beendet: der Terminate-Pfad hat den Snapshot
                // synchron persistiert — jetzt laden, damit der beendete Chat
                // direkt als eingefrorenes Terminal erscheint.
                    loadTranscriptIfNeeded()
            }
        }
    }

    /// Laedt das Transcript fuer die aktuelle Session aus der JSONL-Datei
    /// der jeweiligen CLI. Nur wenn kein Live-Controller laeuft und eine
    /// externe Session-ID bekannt ist. Asynchron weil JSONL gross sein
    /// kann (mehrere MB / Sekunden zum Parsen).
    private func loadTranscriptIfNeeded() {
        guard controller == nil else {
            cachedTranscript = nil
            isLoadingTranscript = false
            return
        }
        // Agent View hat keinen eigenen Transcript-Stream — die JSONLs der
        // einzelnen Background-Sessions liegen jeweils dort wo Claude sie
        // schreibt, nicht unter dem Agent-View-Tab. Empty-State zeigen.
        guard !session.isAgentView else {
            cachedTranscript = nil
            isLoadingTranscript = false
            return
        }
        // Background-Chats sind erst nach erfolgreichem Spawn an eine JSONL
        // gebunden — und auch dann ueber die vom Supervisor gewaehlte UUID,
        // nicht ueber externalSessionID. Transcript-Loading folgt in Phase 3
        // (per Indexer-Lookup via cwd + lastActivityAt). Bis dahin: skip.
        guard !session.isBackgroundChat else {
            cachedTranscript = nil
            isLoadingTranscript = false
            return
        }
        guard let externalID = session.externalSessionID, !externalID.isEmpty else {
            cachedTranscript = nil
            isLoadingTranscript = false
            return
        }
        let provider = session.provider
        let cwd = project.path
        let targetSessionID = session.id
        let confirmedProfile = session.confirmedProfile
        let tailBytes = transcriptTailBytes
        // Spinner nur beim Erst-Load — beim Nachladen von Verlauf bleibt
        // der bestehende Inhalt stehen (kein Flackern).
        if cachedTranscript == nil { isLoadingTranscript = true }
        Task.detached(priority: .userInitiated) {
            // Geteilter LRU-Cache (Plan F12): Workspace-Wechsel mounten bis
            // zu 9 Offline-Panes — Cache-Hits liefern sofort, Misses teilen
            // sich den Read (global max. 2 parallel) statt CPU und SSD
            // gleichzeitig zu fluten. Frische via Datei-Identität
            // (Größe + mtime); Tail-Read bleibt bounded, egal wie groß die
            // JSONL ist.
            let transcript = await AgentTranscriptCache.shared.transcript(
                for: AgentTranscriptCache.Key(
                    provider: provider,
                    externalSessionID: externalID,
                    cwd: cwd,
                    tailBytes: tailBytes, confirmedProfile: confirmedProfile
                )
            )
            await MainActor.run {
                // Falls der User waehrend des Loads umgeschaltet hat,
                // diese Antwort verwerfen.
                guard targetSessionID == session.id, externalID == session.externalSessionID else { return }
                cachedTranscript = transcript
                isLoadingTranscript = false
                // Nachlade-Feedback: „✓ N geladen" bzw. Anfang erreicht —
                // der Klick hat IMMER eine sichtbare Wirkung.
                if let before = countBeforeEarlierLoad {
                    countBeforeEarlierLoad = nil
                    historyState = TranscriptHistoryState(
                        isLoading: false,
                        lastLoadedDelta: max(0, (transcript?.messages.count ?? 0) - before),
                        reachedStart: transcript?.hasTruncatedHead != true
                    )
                }
            }
        }
    }

    /// „Früheren Verlauf laden": Lesefenster vervierfachen und neu laden.
    /// Explizite User-Aktion — so bleibt auch ein 50-MB-Chat beherrschbar
    /// (512 KB → 2 MB → 8 MB → …), statt beim Öffnen alles zu parsen.
    private func loadEarlierHistory() {
        guard cachedTranscript?.hasTruncatedHead == true, countBeforeEarlierLoad == nil,
              transcriptTailBytes < Self.maxTailBytes else { return }
        countBeforeEarlierLoad = cachedTranscript?.messages.count ?? 0
        historyState = TranscriptHistoryState(isLoading: true, lastLoadedDelta: nil, reachedStart: false)
        transcriptTailBytes = min(transcriptTailBytes * 4, Self.maxTailBytes)
        loadTranscriptIfNeeded()
    }

    /// Fenster-Hinweis für den Nachlade-Button („512 KB → 2 MB").
    private var tailWindowHint: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .binary
        let current = formatter.string(fromByteCount: Int64(transcriptTailBytes))
        let next = formatter.string(fromByteCount: Int64(min(transcriptTailBytes * 4, Self.maxTailBytes)))
        return "\(current) → \(next)"
    }

    /// Ended-State für Terminal-Tabs: kein Transcript, keine Summary — nur
    /// eine klare Ansage plus Neustart im selben Projektverzeichnis.
    @ViewBuilder
    private var terminalEndedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(AgentTheme.textTertiary)
            // Tab mit festem Befehl: Der Knopf führt GENAU diesen Befehl noch
            // einmal aus, deshalb steht er dabei (Opus-Review).
            if let command = session.terminalCommand, !command.isEmpty {
                Group {
                    if session.hasLaunchedInitialPrompt {
                        Text("Command ended")
                    } else {
                        Text("Command not started yet")
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AgentTheme.textSecondary)
                Text(command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AgentTheme.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else {
                Text("Shell ended")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AgentTheme.textSecondary)
            }
            Text(project.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AgentTheme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                startIfNeeded()
            } label: {
                if session.terminalCommand?.isEmpty == false, session.hasLaunchedInitialPrompt {
                    Label("Run command again", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                } else if session.terminalCommand?.isEmpty == false {
                    Label("Run command", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                } else {
                    Label("Start new shell", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgentTheme.background)
    }

    @ViewBuilder
    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading conversation…")
                .font(.system(size: 12))
                .foregroundStyle(AgentTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgentTheme.background)
    }

    /// Mitlesen neu bewerten. Mitgelesen wird nur ohne eigenen Tab-Prozess
    /// (`controller == nil`); endet das Mitlesen, kommt der letzte Stand.
    private func refreshReadAlong() {
        let writer = controller == nil
            ? AgentSessionReadAlong.liveWriter(session: session, ownProcessRunning: false) : nil
        guard writer != readAlongWriter else { return }
        let wasReading = isReadingAlong
        readAlongWriter = writer
        if wasReading, writer == nil { loadTranscriptIfNeeded() }
    }

    private func startIfNeeded() {
        guard !focusLaunchInFlight, AgentCommandBuilder.allowsTriggeredLaunch(
            controllerIsRunning: controller?.isRunning, refusesNewStarts: terminalRegistry.refusesNewStarts
        ) else { return }
        focusLaunchInFlight = true
        launchAfterCacheWarmup()
    }

    private func handleActionRequest(_ request: AgentSessionActionRequest?) {
        guard let request, request.sessionID == session.id, session.status != .archived,
              !terminalRegistry.refusesNewStarts else { return }
        switch request.kind {
        case .start:
            startIfNeeded()
        case .restart:
            guard let current = controller, current.isRunning, !focusLaunchInFlight, !showRestartConfirmation else { return }
            // Restart bricht einen laufenden Turn ab und verwirft einen Entwurf
            // im Composer — nur dann nachfragen (LR-AU-005).
            let runtime = AgentSessionStatusCoordinator.shared.statusStore.status(for: session.id)
            if ProcessEndConfirmation.restartNeedsConfirmation(
                isRunning: controller?.isRunning == true,
                runtime: runtime,
                mayHaveUnsentInput: controller?.composerDraft.mayHaveUnsentInput == true
            ) {
                restartControllerID = current.id
                showRestartConfirmation = true
            } else {
                restartTerminal()
            }
        }
    }

    /// Wärmt die beim Launch blockierenden Caches (Login-Shell-PATH via
    /// `zsh -l`, `which`-Lookup des CLI-Binaries) off-main vor. Falls eine
    /// gespeicherte Claude-Resume-ID repariert werden muss, läuft auch der
    /// dafür nötige JSONL-Scan hier — `prepareCommand()` bleibt dadurch auf
    /// dem MainActor frei von blockierendem Datei-I/O.
    /// Befund 3 (Dex): Nur Chats aus dem Rückfall der Übernahme starten auch
    /// in einer unterdrückten Grid-Pane, nacheinander mit kurzem Abstand.
    private func launchFromHandoverFallbackIfQueued() {
        guard let delay = HandoverFallbackLaunchQueue.shared.takeLaunchSlot(for: session.id) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard AgentCommandBuilder.allowsTriggeredLaunch(controllerIsRunning: controller?.isRunning,
                                                            refusesNewStarts: terminalRegistry.refusesNewStarts),
                  !focusLaunchInFlight else { return }
            focusLaunchInFlight = true
            launchAfterCacheWarmup()
        }
    }

    private func launchAfterCacheWarmup(allowsBackgroundAttach: Bool = true, useStoredSession: Bool = false) {
        // Jeder Start auf anderem Weg (Fokus-Pane, Tab, Knopf, `chats resume`)
        // verwirft den Eintrag aus dem Rückfall: Er gilt genau einmal (Vic).
        // Ein anderer Prozess schreibt gerade in diesen Chat (Mitlesen, WM8-110):
        // kein zweiter Prozess in derselben Sitzung, auf keinem Weg. Vor dem
        // Verwerfen des Rückfall-Eintrags (K2): Der Start soll später noch gehen.
        if let writer = AgentSessionReadAlong.liveWriter(session: session, ownProcessRunning: controller?.isRunning == true) {
            readAlongWriter = writer
            errorMessage = AgentSessionReadAlong.blockedStartMessage
            focusLaunchInFlight = false
            Logger.agentStore.notice(
                "read_along_start_blocked sessionID=\(session.id.uuidString, privacy: .public) pid=\(writer.pid ?? 0) scheduled=\(writer.scheduledTask != nil)")
            return
        }
        HandoverFallbackLaunchQueue.shared.forget(session.id)
        // Nach einer geglückten Abgabe nichts mehr vorbereiten (Hook-Datei).
        guard !terminalRegistry.refusesNewStarts else {
            focusLaunchInFlight = false
            return
        }
        let commandName: String? = session.isTerminal ? nil : session.provider.cliCommandName
        let launchSession = session
        let projectPath = project.path
        Task.detached(priority: .userInitiated) {
            _ = LoginShellEnvironment.shared.path
            if let commandName {
                _ = AgentCommandBuilder.commandPath(commandName)
            }

            let launchGuardResult: ClaudeGPTLaunchGuardResult
            if launchSession.provider == .claude,
               !launchSession.isTerminal,
               AppPreferences.shared.claudeGPTBackendEnabled {
                // Instanz des GPT-Kontos der Session (main → Backend-Port).
                // Ein entferntes/abgemeldetes Profil faellt auf main zurueck —
                // der Builder setzt dann auch den Header auf main; der Chat
                // soll deshalb nicht ohne GPT-Backend starten.
                var guardResult = ClaudeCodeProxyManager.shared.ensureRunning(
                    profile: launchSession.gptProfileName
                )
                if case .failure(.profileNotLoggedIn(let name)) = guardResult {
                    Logger.claudeGPTRouter.warning(
                        "launch_guard_profile_not_logged_in profile=\(name, privacy: .public) — Launch ueber main"
                    )
                    guardResult = ClaudeCodeProxyManager.shared.ensureRunning(profile: nil)
                }
                switch guardResult {
                case .success:
                    launchGuardResult = .ready
                case .failure(let error):
                    Logger.claudeGPTRouter.error(
                        "launch_guard_unavailable error=\(error.localizedDescription, privacy: .public)"
                    )
                    launchGuardResult = .unavailable
                }
            } else {
                launchGuardResult = .notNeeded
            }

            let resumeRepairPreparation: ResumeRepairPreparation
            if launchSession.confirmedExternalSessionID != nil {
                let location = await ClaudeExternalIDRecovery.originalLocation(for: launchSession, cwd: projectPath)
                resumeRepairPreparation = location == .selectedAvailable ? .noRepairNeeded : .missingConfirmed(location)
            } else if !launchSession.isAgentView,
               !launchSession.isTerminal,
               launchSession.provider == .claude,
               launchSession.hasLaunchedInitialPrompt,
               let externalID = launchSession.externalSessionID,
               !externalID.isEmpty,
               !ClaudeTranscriptReader.transcriptExists(forCwd: projectPath, sessionID: externalID) {
                // Nur einen Snapshot des persistenten Caches laden und lokal
                // erweitern. Kein Save hier: Ein paralleler globaler Scan darf
                // nicht durch einen älteren Snapshot überschrieben werden.
                var cache = AgentSessionIndexCacheStore().load()
                let indexedSessions = ClaudeSessionIndexer()
                    .indexedSessionResult(limit: 500, cache: &cache)
                    .sessions
                resumeRepairPreparation = .scanResult(indexedSessions)
            } else {
                resumeRepairPreparation = .noRepairNeeded
            }

            // Doppelstart-Sperre: Claudes Registry hier lesen, nicht beim
            // Bauen auf dem Main Thread (Dateien aller Konten + Startzeiten) —
            // und als letzten Schritt, nach dem Index-Scan: So liegt das Lesen
            // sicher im Fenster der Start-Reservierung eines anderen Chats.
            let runningRecords = launchSession.provider == .claude
                && !launchSession.isTerminal && !launchSession.isAgentView
                ? ClaudeSessionRunningGuard.liveForegroundRecords() : []
            // Codex-Sperre: Prozessliste ebenfalls hier, nicht auf dem Main Thread.
            let codexProcesses = Self.codexProcessesForLaunch(launchSession)

            await MainActor.run {
                // Der Warmup kann bei kaltem Cache Sekunden dauern: Wurde die
                // Session inzwischen gelöscht oder archiviert, darf KEIN
                // Prozess mehr starten — sonst liefe ein unsichtbarer PTY
                // weiter bzw. markLaunched() setzte eine archivierte Session
                // wieder auf .running (Verify-Befund 2026-07-13).
                guard let currentSession = store.loadWorkspace().sessions
                    .first(where: { $0.id == launchSession.id }),
                    currentSession.status != .archived else {
                    // R4-RESUME-01: abgebrochener Launch gibt den
                    // Fokus-Trigger frei — sonst bleibt die Session
                    // dauerhaft launch-verriegelt.
                    focusLaunchInFlight = false
                    return
                }
                if case .missingConfirmed(let location) = resumeRepairPreparation {
                    focusLaunchInFlight = false
                    guard currentSession.confirmedExternalSessionID == launchSession.confirmedExternalSessionID,
                          currentSession.originalExternalSessionID == launchSession.originalExternalSessionID,
                          currentSession.claudeProfileName == launchSession.claudeProfileName,
                          currentSession.projectID == launchSession.projectID, controller?.isRunning != true else { return }
                    do {
                        try store.updateSession(id: currentSession.id) { $0.shouldLaunchOnOpen = false }
                        showOriginalChoice(currentSession, location: location)
                    } catch { errorMessage = error.localizedDescription }
                    return
                }
                prepareCommand(
                    resumeRepairPreparation: resumeRepairPreparation,
                    launchGuardResult: launchGuardResult,
                    runningRecords: runningRecords,
                    codexProcesses: codexProcesses,
                    allowsBackgroundAttach: allowsBackgroundAttach,
                    // Rückweg: den gespeicherten Stand nehmen, nicht den
                    // Snapshot aus der Closure des beendeten Laufs (ein Attach
                    // an einen Daemon-Abzweig hat den Chat vorher umgebunden).
                    storedSession: useStoredSession ? currentSession : nil
                )
            }
        }
    }

    private func prepareCommand(
        resumeRepairPreparation: ResumeRepairPreparation,
        launchGuardResult: ClaudeGPTLaunchGuardResult,
        runningRecords: [ClaudeSessionRecord] = [],
        codexProcesses: [CodexProcess]? = [],
        allowsBackgroundAttach: Bool = true,
        storedSession: AgentChatSession? = nil
    ) {
        // Derselbe Chat kann in zwei Fenstern oder Workspaces offen sein, und
        // beide starten beim Erscheinen. Läuft er im Controller dieser App
        // schon, gibt die Registry ohnehin diesen zurück; bauen würde hier
        // nur die Doppelstart-Sperre auslösen („läuft schon in PID …“),
        // obwohl es der eigene Prozess ist.
        guard AgentCommandBuilder.allowsTriggeredLaunch(
            controllerIsRunning: terminalRegistry.controller(for: session.id)?.isRunning,
            refusesNewStarts: terminalRegistry.refusesNewStarts
        ) else {
            focusLaunchInFlight = false
            return
        }
        do {
            var launchSession = try repairedSessionForLaunch(
                resumeRepairPreparation: resumeRepairPreparation
            )
            if let storedSession, storedSession.id == launchSession.id {
                launchSession.externalSessionID = storedSession.externalSessionID
                launchSession.claudeProfileName = storedSession.claudeProfileName
            }
            let hasGPTModelStamp = !(launchSession.claudeBackendModel?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasGPTSubagentModel = !AppPreferences.shared.claudeGPTSubagentModel
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let launchDecision = ClaudeGPTLaunchGuard.decision(
                for: launchGuardResult,
                hasGPTModelStamp: hasGPTModelStamp,
                hasGPTSubagentModel: hasGPTSubagentModel
            )
            if !launchSession.hasLaunchedInitialPrompt, launchSession.claudeStartModel?.hasPrefix("gpt-") == true,
               !launchDecision.usesRouter {
                throw ClaudeStartModel.Problem.unavailable
            }
            if launchDecision.presentsGPTFallbackAlert {
                presentGPTBackendFallbackAlert()
            }
            // Claude-Hook-Bridge: VOR dem Command-Build die Settings-Datei
            // erzeugen und `--settings <path>` als extra-Argument liefern.
            // Codex bekommt das nicht (kein Hook-API).
            var builder = AgentCommandBuilder()
            builder.backgroundAttachAllowed = allowsBackgroundAttach
            // Fester Name nur mit Notbremse an und belegter Claude-Version (WM8-85).
            builder.nativeNameEnabled = AppPreferences.shared.isClaudeNativeNameEnabled
                && ClaudeCLIVersion.supportsNativeName(ClaudeCLIVersionProbe.shared.installedVersion())
            let localID = launchSession.id
            builder.runningSessionProcessResolver = { sessionID in
                ClaudeSessionRunningGuard.runningForegroundProcess(sessionID: sessionID, in: runningRecords, localID: localID)
            }
            builder.codexStartGuardEnabled = AppPreferences.shared.isCodexStartGuardEnabled
            builder.codexRunningConflict = { [store, terminalRegistry] sessionID, localID in
                Self.codexConflict(sessionID: sessionID, localID: localID, processes: codexProcesses,
                                   store: store, registry: terminalRegistry)
            }
            builder.launchReservation = { [store] sessionID, localID in
                ClaudeSessionLaunchReservations.shared.reserve(sessionID: sessionID, for: localID).map { holder in
                    store.loadWorkspace().sessions.first(where: { $0.id == holder })?.title
                        ?? String(holder.uuidString.prefix(8))
                }
            }
            // Der Guard friert die Lifecycle-Entscheidung fuer genau diesen
            // Launch ein. Bei Fehler baut derselbe pure Builder damit den
            // bisherigen Direktbetrieb ohne Router-Env.
            builder.gptBackendEnabledResolver = { launchDecision.usesRouter }
            // Hook-Bridge nur fuer normale interaktive Claude-Sessions —
            // Agent View ist ein Dashboard, hat keine eigene Session-ID
            // zum Tracken. Background-Chats werden bereits beim Spawn
            // (`AgentChatsView.dispatchBackgroundAgent` → `--settings
            // <path>` an `claude --bg`) mit der Bridge verheiratet — beim
            // spaeteren `claude attach` darf NICHT erneut eine Bridge
            // gestartet werden, sonst wuerden zwei DispatchSources auf
            // dieselbe Event-JSONL laufen.
            // Terminals sind ebenfalls raus: der `provider` ist dort nur
            // Schema-Platzhalter, eine Shell hat keine Claude-Hooks.
            let useHookBridge = launchSession.provider == .claude
                && !launchSession.isAgentView
                && !launchSession.isBackgroundChat
                && !launchSession.isTerminal
            var launchPreparation = AgentSessionStatusCoordinator.LaunchSettingsPreparation.none
            if useHookBridge {
                launchPreparation = onPrepareLaunchSettings(launchSession.id)
                builder.extraLaunchArguments = launchPreparation.settingsArguments
            }
            // Antigravity: eigene Settings-Datei mit Statuszeile (Paket 2).
            if launchSession.provider == .antigravity, !launchSession.isTerminal {
                builder.extraLaunchArguments = AgentSessionStatusCoordinator.shared
                    .prepareAntigravityLaunch(sessionID: launchSession.id)
            }
            let command = try builder.command(for: launchSession, project: project)
            if let reboundID = command.reboundExternalSessionID {
                // Daemon-Abzweig: Chat auf die neue ID umbinden, BEVOR der
                // Prozess startet (kein neuer Sidebar-Eintrag, Rückweg nimmt
                // diese ID).
                try store.rebindToRespawnFork(localSessionID: launchSession.id, newID: reboundID)
                Logger.claudeBinding.notice(
                    "respawn_fork_rebound localID=\(launchSession.id.uuidString, privacy: .public) from=\(launchSession.externalSessionID ?? "-", privacy: .public) to=\(reboundID, privacy: .public)"
                )
            }
            let launchedController = terminalRegistry.startController(
                sessionID: launchSession.id,
                command: command,
                onLaunched: markLaunched,
                onTerminated: { outcome in markTerminated(outcome) }
            )
            // Terminal-Tabs: Shell-Titel (OSC 0/2 — laufendes Kommando/cwd)
            // live als Tab-Titel übernehmen, solange der User nicht manuell
            // umbenannt hat. Agent-Tabs behalten den Auto-Namer als Quelle.
            if launchSession.isTerminal {
                let sessionID = launchSession.id
                launchedController.onTitleChanged = { title in
                    applyShellTitle(title, sessionID: sessionID)
                }
            }
            // Tracking nur bei aktiver Hook-Bridge — eine Settings-Datei kann
            // auch OHNE Hooks existieren (GPT-Katalog). Beim Attach-Fallback
            // (Resume-Ziel laeuft als Background-Agent) hat der Builder die
            // `--settings`-Argumente nicht angehaengt — ein Watcher auf die
            // Event-Datei wuerde nie feuern.
            if launchPreparation.hooksActive && !command.isBackgroundAttachFallback {
                onClaudeHookLaunched(launchSession.id)
            }
            originalOffer = nil
            errorMessage = nil
            codexEndable = nil
        } catch {
            if case AgentCommandError.codexSessionRunning(_, let conflict) = error,
               let process = conflict.endableProcess {
                codexEndable = CodexEndableState(sessionID: session.id, process: process, phase: .ready,
                                                 needsConfirmation: conflict.endNeedsConfirmation)
            } else {
                codexEndable = nil
            }
            if case AgentCommandError.commandNotFound(let name) = error,
               let cli = AgentChatStartGate.cli(forCommandName: name) {
                missingCLI = cli
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
            // R4-RESUME-01: Fehlerpfad (z. B. fehlendes Resume-Transcript,
            // Builder-Fehler) gibt den Launch-Trigger wieder frei — sonst
            // blockiert `focusLaunchInFlight` jeden weiteren Versuch, bis
            // irgendwann doch ein Controller erscheint.
            focusLaunchInFlight = false
        }
    }

    private func showOriginalChoice(_ chat: AgentChatSession, location: ClaudeExternalIDRecovery.OriginalLocation) {
        originalOffer = nil
        errorMessage = location.message
        if case .found(let profile) = location { originalOffer = (chat, profile) }
    }

    private func resumeOriginal(_ offered: AgentChatSession, profile: String) {
        guard !focusLaunchInFlight, controller?.isRunning != true else { return }
        originalOffer = nil
        // Seit dem Angebot kann eine Kopie hinzugekommen oder der Verlauf
        // umgezogen sein. Die Zustimmung gilt nur dem angezeigten Konto.
        Task { @MainActor in
            let location = await ClaudeExternalIDRecovery.originalLocation(for: offered, cwd: project.path)
            guard !focusLaunchInFlight, controller?.isRunning != true, !terminalRegistry.refusesNewStarts,
                  session.id == offered.id else { return }
            guard location == .found(profile) else {
                showOriginalChoice(offered, location: location)
                return
            }
            do {
                if try store.returnToOriginalConversation(offered, profile: profile) { onStateChanged() }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func presentGPTBackendFallbackAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "GPT backend unreachable")
        alert.informativeText = String(localized: "The chat starts with the default Claude model. Details in Settings > GPT Backend.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func repairedSessionForLaunch(
        resumeRepairPreparation: ResumeRepairPreparation
    ) throws -> AgentChatSession {
        // Agent View und Terminal haben keine externe Session-ID — kein
        // Repair noetig (Terminals resumen nie, jede Shell ist frisch).
        guard !session.isAgentView, !session.isTerminal else {
            return session
        }
        guard session.provider == .claude,
              session.hasLaunchedInitialPrompt,
              let externalID = session.externalSessionID,
              !externalID.isEmpty else {
            return session
        }

        // FAST PATH: Der vorgeschaltete Detached-Task hat die JSONL bereits
        // per Stat geprüft. Im 99%-Fall ist damit kein Indexer-Scan nötig.
        guard case let .scanResult(indexedSessions) = resumeRepairPreparation else {
            return session
        }

        // SLOW PATH: gespeicherte ID hat keine entsprechende JSONL — vielleicht
        // wurde sie von Claude per `/resume` umgebogen, oder das Transcript
        // wurde manuell geloescht. Der teure Scan wurde off-main vorbereitet;
        // nur die serialisierte Store-Reparatur läuft auf dem MainActor.
        let repair = try store.repairResumeStateBeforeLaunch(
            localSessionID: session.id,
            projectPath: project.path,
            indexedSessions: indexedSessions
        )

        if let repair {
            switch repair.outcome {
            case .unchanged:
                break
            case .rebound(let oldID, let newID):
                Logger.claudeBinding.notice("resume_rebound localID=\(session.id.uuidString, privacy: .public) old=\(oldID, privacy: .public) new=\(newID, privacy: .public)")
                onExternalSessionIDBound(session.id)
                onStateChanged()
            case .offerOriginal:
                // Ein Indexfund allein sagt nichts über weitere Kopien aus.
                Task { @MainActor in
                    let location = await ClaudeExternalIDRecovery.originalLocation(for: repair.session, cwd: project.path)
                    guard controller?.isRunning != true, session.id == repair.session.id else { return }
                    showOriginalChoice(repair.session, location: location)
                }
                throw AgentResumeTranscriptMissingError(externalSessionID: externalID)
            case .resetInvalid(let oldID):
                Logger.claudeBinding.notice("resume_transcript_missing localID=\(session.id.uuidString, privacy: .public) old=\(oldID, privacy: .public)")
                onStateChanged()
                // Ehrlich statt still: der Verlauf ist gerade nicht auffindbar —
                // Launch stoppen und den Zustand zeigen. Die Bindung bleibt
                // ERHALTEN (kein Reset): taucht das Transcript wieder auf
                // (transienter I/O-Fehler, externes Volume, Wiederherstellung),
                // resumed der nächste Start ganz normal.
                throw AgentResumeTranscriptMissingError(externalSessionID: oldID)
            }
        }

        // FINAL-GARANTIE (Superset-Prinzip): NIEMALS `claude --resume <id>` ohne
        // real existierendes Transkript. Der Indexer kann per mtime/size-Cache
        // eine laengst geloeschte ODER nie geschriebene ID noch als gueltig
        // melden (-> Repair-Outcome `.unchanged`) — wir vertrauen nur der echten
        // `<id>.jsonl`-Datei (Multi-Root-Suche über main + alle Profile).
        // Fehlt sie überall, wird der Launch mit klarer Meldung GESTOPPT — kein
        // „No conversation found" im Terminal, kein stiller Fresh-Start. Die
        // Bindung bleibt bewusst UNANGETASTET: negative Evidenz kann transient
        // sein, und ein gelöschter Verlauf soll als solcher sichtbar bleiben
        // statt kommentarlos durch eine leere Session ersetzt zu werden.
        let candidate = repair?.session ?? session
        if candidate.hasLaunchedInitialPrompt,
           let ext = candidate.externalSessionID, !ext.isEmpty,
           !ClaudeTranscriptReader.transcriptExists(forCwd: project.path, sessionID: ext) {
            Logger.claudeBinding.notice("resume_guard_transcript_missing localID=\(session.id.uuidString, privacy: .public) deadID=\(ext, privacy: .public)")
            try? store.updateSession(id: session.id) { updated in
                updated.shouldLaunchOnOpen = false
            }
            onStateChanged()
            throw AgentResumeTranscriptMissingError(externalSessionID: ext)
        }

        return candidate
    }

    private func restartTerminal() {
        focusLaunchInFlight = true
        terminalRegistry.terminate(sessionID: session.id)
        launchAfterCacheWarmup()
    }

    /// Übernimmt den von der Shell gemeldeten Titel (OSC 0/2) als Tab-Titel.
    /// Ein manueller User-Rename (`titleIsAutoGenerated == false`) gewinnt
    /// dauerhaft — danach schreiben wir nie wieder. `titleIsAutoGenerated`
    /// wird auf `true` gesetzt, damit der Legacy-Pfad in `canAutoRenameTitle`
    /// („Titel endet auf ‚ Chat'") für Terminals keine Rolle spielt.
    private func applyShellTitle(_ title: String, sessionID: UUID) {
        try? store.updateSession(id: sessionID) { updated in
            guard updated.isTerminal,
                  updated.titleIsAutoGenerated != false,
                  updated.title != title else { return }
            updated.title = title
            updated.titleIsAutoGenerated = true
        }
    }

    private func markLaunched() {
        // Neustart über einem beendeten Controller: die Registry hatte schon
        // vorher einen Eintrag, der Freigabe-Pfad über `controller != nil`
        // feuert dann nicht — hier freigeben, sonst sperrt der nächste
        // `resume`-Auslöser.
        focusLaunchInFlight = false
        do {
            try store.updateSession(id: session.id) { updated in
                updated.status = .running
                updated.hasLaunchedInitialPrompt = true
                updated.shouldLaunchOnOpen = false
                updated.initialPrompt = nil
            }
            // Crash-safe: der Launch-Marker entscheidet, ob die Indexer-
            // Adoption die Session nach einem App-Tod wiederfindet — nicht
            // dem 0,5-s-Debounce überlassen (Review-Befund 2026-07-13).
            store.flushNow(reason: "launch")
            // Agent View hat keine externe Session-ID — kein binding noetig.
            // Terminals ebenfalls nicht: das Binding würde sonst die zeitlich
            // nächste indizierte Claude-/Codex-Session „kapern" (gleicher
            // Platzhalter-Provider, gleiches Projekt, ±5s-Fenster).
            if !session.isAgentView && !session.skipsIndexBinding {
                bindExternalSessionIDWhenAvailable()
            }
            onSessionLaunched(session.id)
            // Erster Start: Terminal-NSView ist jetzt mit dem Window verbunden
            // → Tastaturfokus dorthin, damit der User direkt tippen kann.
            controller?.focusTerminal()
            onStateChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Übernommener Chat (Neustart ohne Chatverlust): Die Ansicht hat ihn nicht
    /// gestartet und bekam deshalb keinen Teil der Ende-Meldung. Sie hängt ihn
    /// hier an. Store und Status meldet die Registry ohnehin; `markLaunched`
    /// wird bewusst nicht nachgeholt (Review Ende-Meldung).
    private func attachToAdoptedController() {
        guard let controller, controller.isAdopted, controller.isRunning else { return }
        controller.viewTerminationHandler = { outcome in markTerminated(outcome) }
    }

    /// Store und Statuskoordinator hat die Registry beim Ende schon versorgt
    /// (`AgentChatTermination`); hier bleibt nur, was die Ansicht braucht.
    private func markTerminated(_ outcome: AgentChatTermination.Outcome) {
        defer {
            if outcome.quickFailedAttach { recoverFromFailedAttach(rawExitStatus: outcome.exitCode) }
        }
        if let errorDescription = outcome.errorDescription {
            errorMessage = errorDescription
        } else {
            onStateChanged()
        }
    }

    /// Rückweg nach einem schnell gescheiterten `claude attach`. Fragt den
    /// Roster abseits des Main Threads neu: Steht der Worker noch drin, wird
    /// nach kurzer Pause EINMAL erneut angehängt; fehlt er ganz, startet der
    /// Tab mit normalem `--resume`. Nur für offene Tabs und mit dem
    /// gespeicherten Stand der Session.
    private func recoverFromFailedAttach(rawExitStatus: Int32?) {
        let sessionID = session.id
        focusLaunchInFlight = true
        Task { @MainActor in
            guard let fresh = store.loadWorkspace().sessions.first(where: { $0.id == sessionID }),
                  fresh.status != .archived,
                  AgentAttachRecovery.isOpen(sessionID, in: AgentWindowStore.shared.state),
                  let externalID = fresh.externalSessionID, !externalID.isEmpty else {
                Logger.agentStore.notice("attach_failed_no_recovery session=\(sessionID.uuidString, privacy: .public) — Tab zu, archiviert oder ohne ID")
                focusLaunchInFlight = false
                return
            }
            let profile = fresh.claudeProfileName ?? ClaudeAccountProfiles.mainProfileName
            let listed = await Task.detached(priority: .userInitiated) {
                // Auch ein Daemon-Abzweig zählt: dann hängt der erneute Start an
                // ihn an und bindet um, statt `--resume` auf dem alten Stand.
                SupervisorRosterReader.attachTarget(
                    forSessionID: externalID,
                    configDir: ClaudeAccountProfiles().configDir(forProfile: profile)
                ) != nil
            }.value
            let step = AgentAttachRecovery.nextStep(
                workerStillListed: listed,
                reattachAlreadyTried: AgentAttachRecovery.reattachAlreadyTried(sessionID)
            )
            Logger.agentStore.notice(
                "attach_failed_recovery session=\(sessionID.uuidString, privacy: .public) status=\(rawExitStatus ?? -1, privacy: .public) step=\(String(describing: step), privacy: .public)"
            )
            switch step {
            case .reattach:
                AgentAttachRecovery.noteReattach(sessionID)
                try? await Task.sleep(for: .seconds(AgentAttachRecovery.reattachDelay))
                guard controller?.isRunning != true else { focusLaunchInFlight = false; return }
                launchAfterCacheWarmup(useStoredSession: true)
            case .resume:
                launchAfterCacheWarmup(allowsBackgroundAttach: false, useStoredSession: true)
            case .giveUp:
                focusLaunchInFlight = false
            }
        }
    }

    private func bindExternalSessionIDWhenAvailable() {
        let localSessionID = session.id
        let provider = session.provider
        let projectPath = project.path
        let store = store
        let onExternalSessionIDBound = onExternalSessionIDBound
        let onStateChanged = onStateChanged
        let terminalRegistry = terminalRegistry

        Task.detached(priority: .utility) {
            let retryDelays: [UInt64] = [
                250_000_000,
                500_000_000,
                1_000_000_000,
                2_000_000_000,
                4_000_000_000
            ]
            // Ein lokaler Cache für den gesamten Retry-Loop: Nach Versuch 1
            // liefern unveränderte JSONLs fast nur noch Cache-Treffer.
            var cache = AgentSessionIndexCacheStore().load()

            for delay in retryDelays {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }

                // Der Hook ist die schnellere und genauere Quelle. Immer den
                // frischen Store lesen; `session` ist nur ein View-Snapshot.
                let currentSession = store.loadWorkspace().sessions
                    .first(where: { $0.id == localSessionID })
                guard let currentSession,
                      currentSession.externalSessionID == nil else { return }

                if provider == .claude, !currentSession.isBackgroundChat {
                    // Exakt über Claudes Registry und die PID des Chats.
                    let launch = await MainActor.run { () -> (arguments: [String]?, pid: Int32?, startedAt: Date?, registry: Bool) in
                        let controller = terminalRegistry.controller(for: localSessionID)
                        return (controller?.command.arguments, controller?.processID, controller?.startedAt,
                                AppPreferences.shared.isClaudeRegistryStatusEnabled)
                    }
                    let registryEnabled = launch.registry
                    let records = launch.pid == nil || !registryEnabled
                        ? [] : ClaudeSessionRegistry.scan(roots: ClaudeSessionRegistry.roots())
                    switch AgentSessionStore.claudeFallbackStep(
                        launchArguments: launch.arguments, registryEnabled: registryEnabled,
                        processID: launch.pid, processStartedAt: launch.startedAt,
                        records: records, isLastAttempt: delay == retryDelays.last) {
                    case .bind(let externalID):
                        // Hat der Hook inzwischen gebunden, bindet das hier nichts mehr.
                        await MainActor.run {
                            do {
                                guard try store.bindRegistryExternalSessionID(
                                    localSessionID: localSessionID, externalSessionID: externalID) != nil else { return }
                                Logger.claudeBinding.notice(
                                    "binding_by_registry_pid localID=\(localSessionID.uuidString, privacy: .public) id=\(externalID, privacy: .public)")
                                onExternalSessionIDBound(localSessionID)
                                onStateChanged()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        return
                    case .wait:
                        continue
                    case .transcriptFallback:
                        break
                    }
                }

                let indexedSessions: [IndexedAgentSession]
                switch provider {
                case .claude:
                    indexedSessions = ClaudeSessionIndexer()
                        .indexedSessionResult(limit: 20, cache: &cache)
                        .sessions
                case .codex:
                    indexedSessions = CodexSessionIndexer()
                        .indexedSessionResult(limit: 20, cache: &cache)
                        .sessions
                case .antigravity:
                    // Wird nie gebunden (`skipsIndexBinding`); kein Index.
                    indexedSessions = []
                }

                let shouldStop = await MainActor.run {
                    // Der Hook kann während des Scans gewonnen haben. Dann
                    // weder erneut binden noch doppelte UI-Callbacks senden.
                    let freshSession = store.loadWorkspace().sessions
                        .first(where: { $0.id == localSessionID })
                    guard let freshSession,
                          freshSession.externalSessionID == nil else { return true }

                    do {
                        if try store.bindLatestIndexedSession(
                            localSessionID: localSessionID,
                            provider: provider,
                            projectPath: projectPath,
                            indexedSessions: indexedSessions
                        ) != nil {
                            onExternalSessionIDBound(localSessionID)
                            onStateChanged()
                            return true
                        }
                        return false
                    } catch {
                        errorMessage = error.localizedDescription
                        return true
                    }
                }
                if shouldStop { return }
            }
        }
    }
}

private enum ResumeRepairPreparation {
    case noRepairNeeded
    case missingConfirmed(ClaudeExternalIDRecovery.OriginalLocation)
    case scanResult([IndexedAgentSession])
}

/// Wird vom Launch-Guard geworfen, wenn für eine resumebare Session in KEINEM
/// Account-Root (main + Profile, inkl. Session-ID-Fallback) mehr eine
/// Transcript-Datei existiert. Der Launch stoppt mit dieser Meldung; die
/// Bindung der Session bleibt bewusst erhalten — Chat-Verlust darf nie
/// lautlos passieren (Vorfall 2026-07-13).
struct AgentResumeTranscriptMissingError: LocalizedError {
    let externalSessionID: String

    var errorDescription: String? {
        String(localized: "Chat history currently not found: for session \(externalSessionID) there is no transcript file under ~/.claude/projects or in any account profile (~/.claude-profiles/*/projects). If it was deleted, start a new chat for new work — this tab keeps its assignment and resumes automatically as soon as the file reappears.")
    }
}

/// Zustand der Knöpfe „Prozess beenden“ / „Sofort beenden“ im Meldungsbanner.
struct CodexEndableState: Equatable {
    enum Phase: Equatable { case ready, ending, notEnded, signalFailed }
    /// Der Chat, zu dem die Meldung gehört (die Ansicht kann inzwischen einen
    /// anderen zeigen).
    let sessionID: UUID
    let process: CodexProcessTarget
    var phase: Phase
    /// Vor dem Signal fragen (Codex im Terminal, `endNeedsConfirmation`).
    var needsConfirmation = false
}
