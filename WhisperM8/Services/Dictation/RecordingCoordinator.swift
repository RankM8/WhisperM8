import AppKit

struct PostProcessingRunResult {
    var finalText: String
    var renderedPrompt: String?
    var replyIntent: ReplyIntentKind?
    var visualManifest: VisualManifest?
    var fallbackStatus: TranscriptRunStatus?
    var errorMessage: String?
    var agentProvider: AgentProvider?
    var agentSessionID: String?
    var agentProjectPath: String?
    /// LR-DIK-011: der Kontext, auf dessen Grundlage der Prompt gebaut wurde (Live-Bundle,
    /// inkl. während der Transkription nachgereichter Kopien). Zustellung, Report und
    /// Cleanup müssen dasselbe Bundle verwenden wie der Prompt; `nil` = kein Post-Processing.
    var effectiveContextBundle: TranscriptContextBundle?
    /// Weg und Dauer der Nacharbeit für den Diktat-Bericht; `nil` = keine Nacharbeit.
    var postProcessing: TranscriptRunReport.PostProcessingSnapshot?
}

/// Eingefrorener Zustand eines fehlgeschlagenen Transkriptions-Laufs.
/// Hält alles fest, was ein Retry braucht, um exakt denselben Lauf
/// (gleicher Output-Mode, gleicher Kontext) erneut zu starten.
struct PendingTranscriptionRetry {
    var recording: FailedRecording
    var audioDuration: TimeInterval
    var outputMode: OutputMode
    var contextBundle: TranscriptContextBundle
    /// Ziel des ursprünglichen Laufs. `submit` setzt der Retry auf `false`:
    /// Nachträglich wird nie blind gesendet.
    var delivery: DictationDelivery = .frontApp
}

/// Der gerade laufende Transkriptions-Upload — damit die Quit-Vorbereitung
/// weiß, welche tmp-Datei sie noch retten muss.
struct InFlightTranscription {
    var audioURL: URL
    var audioDuration: TimeInterval
    var outputMode: OutputMode
    var contextBundle: TranscriptContextBundle
    var delivery: DictationDelivery = .frontApp
}

/// Seam für den Audiostopp (Tests setzen einen Spy ein, ohne AVAudioEngine).
protocol AudioRecordingStopping: AnyObject {
    func stopRecording() -> URL?
}

extension AudioRecorder: AudioRecordingStopping {}

@MainActor
final class RecordingCoordinator {
    weak var appState: AppState?
    let audioRecorder: AudioRecorder
    /// Wird für den Stop benutzt; Default = `audioRecorder`.
    var audioStopper: AudioRecordingStopping
    let overlayController: OverlayController
    let pasteService: PasteService
    let recordingTimer: RecordingTimer
    let postProcessingService: PostProcessingService
    let selectedContextService: SelectedContextService
    let visualContextCaptureService: VisualContextCaptureService
    let visualAttachmentDeliveryBuilder: VisualAttachmentDeliveryBuilder
    let reportStore: TranscriptRunReportStore

    var recordingStartTime: Date?
    private(set) var isProcessing = false {
        didSet { appState?.isDictationProcessing = isProcessing }
    }
    /// Hotkey gedrückt, Mikrofon läuft noch nicht (AirPods: Bluetooth-Profilwechsel 1–2 s).
    private(set) var isStartingRecording = false
    /// ✕ während „Mikrofon verbindet …": Der Start wird nach dem Engine-Start verworfen.
    private var startCancelledWhileConnecting = false
    /// Erst nach dieser Wartezeit zeigt die Pill „Mikrofon verbindet …" — ein
    /// schneller Start (eingebautes Mikrofon, ~130 ms) geht ohne Zwischenzustand
    /// direkt in die Aufnahme und flackert nicht.
    static let connectingOverlayDelay: Duration = .milliseconds(150)

    /// Messwerte des letzten Aufnahmestarts (`whisperm8 debug record`).
    struct StartReport {
        var startMs: Int
        var connectingShown: Bool
        var engineAttempts: Int
        var error: String?
    }
    private(set) var lastStartReport: StartReport?
    /// Schon gestoppte Datei, solange der Stop noch auf den Kontext-Capture
    /// wartet (bis 1 s). Ein Cmd+Q in diesem Fenster rettet sie darüber —
    /// der Recorder liefert dann keine URL mehr (Review W2a zu LR-DIK-001/018).
    var stoppedAudioAwaitingContext: (url: URL, duration: TimeInterval)?
    var escKeyMonitor: Any?
    var contextSourceApp: NSRunningApplication?
    var screenClipLimitTask: Task<Void, Never>?
    var clipboardScreenshotTask: Task<Void, Never>?
    var observedPasteboardChangeCount = NSPasteboard.general.changeCount
    /// P5: paralleler Kontext-Capture-Task (Selected-Text + Agent-Chat-Tail),
    /// laeuft NACH dem Aufnahmestart und reicht den Kontext nach.
    var contextCaptureTask: Task<Void, Never>?
    /// `true`, wenn der User waehrend des laufenden Captures den Kontext im
    /// Overlay geleert hat — der Merge darf dann nichts nachreichen.
    var userClearedContextDuringCapture = false
    let failedRecordingsStore: FailedRecordingsStore
    /// Zeigt die Fehlermeldung und wartet auf den Klick (Tests ersetzen es).
    var runFailureAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    /// Laufender Transkriptions-Call als cancelbarer Task. `cancelTranscription()`
    /// (Overlay-Button/ESC) cancelt ihn; URLSession bricht den Upload dann ab.
    var transcriptionTask: Task<Void, Error>?
    /// `true`, sobald die Transkriptions-Response eingetroffen ist und die
    /// Delivery läuft (Clipboard/Auto-Paste). Ein Cancel darf dann nichts
    /// mehr abbrechen — ein gesetztes Cancel-Flag würde die `Task.sleep`-
    /// Delays im PasteService kollabieren lassen und das CGEvent-Timing
    /// zerstören.
    var isDeliveringTranscription = false
    /// Letzter fehlgeschlagener Lauf — Grundlage für "Erneut versuchen".
    var pendingRetry: PendingTranscriptionRetry?
    /// Läuft gerade eine Transkription, steht hier ihre Audio-Datei (siehe
    /// `prepareForTermination`).
    var inFlightTranscription: InFlightTranscription?

    // Phase-3-Test-Seams: Diktat-Abhängigkeiten als Resolver-Closures.
    // Defaults = bisherige Statics → Produktionsverhalten unverändert; Tests
    // injizieren Fakes (kein Keychain/Settings/Netzwerk im Test).
    let providerResolver: () -> TranscriptionProvider
    let modelResolver: () -> TranscriptionModel
    let apiKeyResolver: (TranscriptionProvider) async -> String?
    let apiKeyStored: (TranscriptionProvider) -> Bool
    let apiKeyRejected: (TranscriptionProvider) -> Void
    let transcriberFactory: (TranscriptionProvider, TranscriptionModel, String) -> TranscriptionServiceProtocol
    /// Wärmt beim Aufnahmestart den Anbieter vor (ChatGPT-Abo: Proxy des
    /// aktiven Profils hochfahren). Darf nicht blockieren — der Default
    /// dispatcht sofort in den Hintergrund.
    let transcriptionPrewarmer: (TranscriptionProvider) -> Void
    /// Legt das fertige Diktat in den Zwischenablage-Verlauf (Ergebnis,
    /// Roh-Transkript bei Nachbearbeitung, Modus, Ziel-App). Nur in der echten
    /// App, nie unter `swift test`.
    /// `true`, wenn der Eintrag im Zwischenablage-Verlauf gespeichert wurde.
    let dictationHistoryRecorder: @MainActor (DictationHistoryRecord) -> Bool
    /// Hinweis, wenn der Hotkey gedrückt wird, während das letzte Diktat noch
    /// transkribiert oder nachgearbeitet wird (Ton, alle 10 s auch eine
    /// Mitteilung). Vorher ging das zweite Diktat still verloren.
    let busyHotkeyNotifier: @MainActor (_ showNotice: Bool) -> Void
    /// Zeitpunkt der letzten Mitteilung zu einem verworfenen Hotkey-Druck.
    var lastBusyHotkeyNoticeAt: Date?
    /// ESC systemweit, nur während der Nacharbeit angemeldet.
    let cleanUpCancelKey: CleanUpCancelKeyGrabbing
    /// Abbruch-Merker der laufenden Nacharbeit (`cancelPostProcessing`).
    var activePostProcessingCancelToken: PostProcessingCancelToken?
    /// Schnellaktion ohne Diktat (Kurzbefehl je Modus, Menüleiste).
    lazy var quickActionRunner: QuickActionRunner = makeQuickActionRunner()
    /// Ziel der laufenden Aufnahme, gemerkt beim Start. Wird beim
    /// angenommenen Stopp eingefroren und dann wieder auf `.frontApp` gesetzt.
    var pendingDeliveryTarget: DictationDeliveryTarget = .frontApp
    /// Ziel des Laufs, der gerade transkribiert oder nachbearbeitet wird —
    /// das beim Stopp eingefrorene `pendingDeliveryTarget`. Nur zur Anzeige
    /// (Controller: Legende, Insel, Navigation in Transkription und
    /// Nacharbeit); die Zustellung nimmt weiter `DictationDelivery`.
    var inFlightDeliveryTarget: DictationDeliveryTarget = .frontApp
    /// Schreibt Diktate direkt in das Terminal eines Agent-Chats.
    let chatWriter: DictationChatWriting
    /// Board-Chat im Ticket-Modus (WM8-113): sichtbarer Chat des vorderen
    /// Fensters, und der Bezug, der vor seine nächste Nachricht gehört.
    var boardChatTarget: @MainActor () -> UUID? = { BoardChatInputs.shared.dictationTarget() }
    var boardChatReference: @MainActor (UUID) -> (prefix: String, commit: () -> Void)? = {
        BoardChatInputs.shared.referenceForDictation(to: $0)
    }
    /// Umbruch vor dem Diktat, bestimmt beim Ausliefern an den Board-Chat (WM8-124).
    var boardChatLead: @MainActor (UUID) -> String = { BoardChatInputs.shared.leadForDictation(to: $0) }
    /// Freigabe offen laut Sendeweg der CLI (`chats send`); nur für den Board-Chat.
    var boardChatApprovalPending: @MainActor (UUID) -> Bool = { BoardChatInputs.shared.approvalPending($0) }
    var boardChatShown: @MainActor (UUID) -> Bool = { BoardChatInputs.shared.isShown($0) }
    /// Bezug, eingefroren beim Start der Aufnahme: Blättert Giuliano während
    /// Transkription und Nacharbeit weiter, gilt trotzdem das Ticket, über
    /// das er gesprochen hat.
    var boardChatReferenceAtStart: (sessionID: UUID, prefix: String, commit: () -> Void)?
    /// Hinweis, wenn ein Diktat für einen Chat nur in der Zwischenablage
    /// gelandet ist (Titel, Text).
    let dictationNoticePoster: @MainActor (_ title: String, _ body: String) -> Void

    init(
        appState: AppState,
        // `nil` = echter PasteService (MainActor-Init geht nicht als Default-Wert).
        pasteService: PasteService? = nil,
        postProcessingService: PostProcessingService = PostProcessingService(),
        selectedContextService: SelectedContextService = SelectedContextService(),
        visualContextCaptureService: VisualContextCaptureService? = nil,
        reportStore: TranscriptRunReportStore = TranscriptRunReportStore(),
        failedRecordingsStore: FailedRecordingsStore = FailedRecordingsStore(),
        providerResolver: @escaping () -> TranscriptionProvider = {
            TranscriptionSettings.migrateIfNeeded()
            return TranscriptionSettings.loadProvider()
        },
        modelResolver: @escaping () -> TranscriptionModel = { TranscriptionSettings.loadModel() },
        // Liest abseits des Main Threads: Nach einem neuen Build zeigt macOS
        // beim ersten Zugriff einen Schlüsselbund-Dialog, der sonst die ganze
        // App anhält. Der Wert bleibt danach für den App-Lauf im Speicher.
        apiKeyResolver: @escaping (TranscriptionProvider) async -> String? = { provider in
            guard let keychainKey = provider.keychainKey else { return nil }
            return await KeychainManager.loadOffMain(key: keychainKey)
        },
        // Liegt ein Schlüssel im Schlüsselbund, auch wenn er nicht lesbar war?
        // Prüft nur die Attribute, ohne Dialog.
        apiKeyStored: @escaping (TranscriptionProvider) -> Bool = { provider in
            // Unter `swift test` nie den echten Schlüsselbund befragen.
            guard AppInstance.isAppBundleProcess else { return false }
            return provider.keychainKey.map { KeychainManager.exists(key: $0) } ?? false
        },
        // Lehnt der Anbieter den Schlüssel ab (401), nächstes Mal neu lesen.
        apiKeyRejected: @escaping (TranscriptionProvider) -> Void = { provider in
            provider.keychainKey.map { KeychainManager.forgetCached(key: $0) }
        },
        transcriberFactory: @escaping (TranscriptionProvider, TranscriptionModel, String) -> TranscriptionServiceProtocol = { provider, model, apiKey in
            provider.createService(apiKey: apiKey, model: model)
        },
        transcriptionPrewarmer: @escaping (TranscriptionProvider) -> Void = { provider in
            ChatGPTTranscriptionWarmup.prewarmIfNeeded(provider: provider)
        },
        dictationHistoryRecorder: @escaping @MainActor (DictationHistoryRecord) -> Bool = { record in
            guard AppInstance.isAppBundleProcess else { return false }
            return ClipboardHistoryController.shared.recordDictation(
                text: record.text, original: record.original,
                modeName: record.mode.name, targetApp: record.targetApp,
                fromQuickAction: record.isQuickAction
            )
        },
        busyHotkeyNotifier: @escaping @MainActor (_ showNotice: Bool) -> Void = { showNotice in
            guard AppInstance.isAppBundleProcess else { return }
            RecordingCoordinator.playBusySignal(showNotice: showNotice)
        },
        // Unter `swift test` nie einen echten Carbon-Hotkey anmelden.
        cleanUpCancelKey: CleanUpCancelKeyGrabbing? = nil,
        // `nil` = echte Terminal-Registry; Tests reichen einen Spy ein.
        chatWriter: DictationChatWriting? = nil,
        dictationNoticePoster: @escaping @MainActor (_ title: String, _ body: String) -> Void = { title, body in
            guard AppInstance.isAppBundleProcess else { return }
            DictationNotice.post(title: title, body: body)
        }
    ) {
        self.appState = appState
        let recorder = AudioRecorder()
        self.audioRecorder = recorder
        self.audioStopper = recorder
        self.overlayController = OverlayController()
        self.pasteService = pasteService ?? PasteService()
        self.recordingTimer = RecordingTimer()
        self.postProcessingService = postProcessingService
        self.selectedContextService = selectedContextService
        self.visualContextCaptureService = visualContextCaptureService ?? VisualContextCaptureService()
        self.visualAttachmentDeliveryBuilder = VisualAttachmentDeliveryBuilder()
        self.reportStore = reportStore
        self.failedRecordingsStore = failedRecordingsStore
        self.providerResolver = providerResolver
        self.modelResolver = modelResolver
        self.apiKeyResolver = apiKeyResolver
        self.apiKeyStored = apiKeyStored
        self.apiKeyRejected = apiKeyRejected
        self.transcriberFactory = transcriberFactory
        self.transcriptionPrewarmer = transcriptionPrewarmer
        self.dictationHistoryRecorder = dictationHistoryRecorder
        self.busyHotkeyNotifier = busyHotkeyNotifier
        self.cleanUpCancelKey = cleanUpCancelKey
            ?? (AppInstance.isAppBundleProcess ? GlobalEscapeHotKey.shared : InactiveCleanUpCancelKey())
        self.chatWriter = chatWriter ?? LiveDictationChatWriter()
        self.dictationNoticePoster = dictationNoticePoster

        // Recorder beendet die Aufnahme von selbst (Gerät weg, Schreibfehler):
        // Teilaufnahme sichern und sichtbar beenden (LR-DIK-004/006/026).
        self.audioRecorder.onInterruption = { [weak self] interruption in
            Task { @MainActor in self?.handleRecorderInterruption(interruption) }
        }
        refreshPreservedRecordingFlag()
    }

    /// Pur: Nur ein Diktat ins vordere Programm wird umgelenkt, und nur bei
    /// einem Agent-Chats-Fenster vorn, das einen Board-Chat zeigt. Ein
    /// ausdrückliches Ziel (Controller, Insel) bleibt.
    nonisolated static func boardChatTarget(
        _ target: DictationDeliveryTarget, hasKeyAgentWindow: Bool, boardChat: UUID?
    ) -> DictationDeliveryTarget {
        guard target == .frontApp, hasKeyAgentWindow, let boardChat else { return target }
        return .boardChat(sessionID: boardChat)
    }

    /// `captureContext: false` nur für `debug record`: kein Cmd+C an die
    /// Vordergrund-App, keine Screenshots.
    /// `target`: wohin das Diktat am Ende geht; der Hotkey bleibt bei `.frontApp`.
    func startRecording(captureContext: Bool = true, target: DictationDeliveryTarget = .frontApp) async {
        guard let appState, !appState.isRecording, !appState.isTranscribing, !isProcessing,
              !quickActionRunner.isRunning else {
            signalBusyHotkeyPressIfNeeded()
            return
        }
        // Erst nach dem Guard: Ein abgewiesener Start darf das Ziel eines
        // laufenden Diktats nicht überschreiben.
        pendingDeliveryTarget = target
        // Budget 400 ms für Hotkey → Aufnahme läuft. Beim allerersten Start
        // (Mikrofon-Permission-Dialog) reisst das Budget bewusst — genau das
        // macht die Violation-Logzeile sichtbar.
        let startToken = PerfBudgets.recordingStart.begin()
        defer { PerfBudgets.recordingStart.end(startToken) }

        let hotkeyAt = Date()
        isProcessing = true
        lastStartReport = nil
        // Eine laufende Ansage (`whisperm8 speak`) bricht ab und kommt nach
        // der Aufnahme von vorn — das Mikrofon nähme sie sonst mit auf.
        SpeechCalloutCenter.shared.holdForRecording()
        recordingTimer.stop()
        overlayController.hide()
        contextSourceApp = NSWorkspace.shared.frontmostApplication

        // Auto-Inject des Agent-Chat-Refs nur, wenn WhisperM8 selbst frontmost war
        // beim Recording-Start UND das Key-Fenster ein Agent-Chats-Fenster
        // ist — Settings/Onboarding dürfen den letzten Chat nicht als
        // Diktatkontext erben (Review-Finding). Wenn der User in Cursor/
        // VS Code/Browser arbeitet, ist der Chat-Kontext bewusst irrelevant.
        let activeAgentChat: AgentChatContextRef?
        if contextSourceApp?.bundleIdentifier == Bundle.main.bundleIdentifier {
            // Synchron: Der Coordinator läuft schon auf dem MainActor — ein
            // `await MainActor.run` ließe hier anstehende Main-Arbeit vor den
            // Mikrofonstart.
            let keyAgentWindow = AgentWindowStore.shared.keyAgentChatWindowID
            activeAgentChat = keyAgentWindow != nil ? appState.activeAgentChat : nil
            // Ticket-Modus mit sichtbarem Board-Chat: Das Diktat geht dorthin,
            // gleich wo der Tastaturfokus steht, mit den Regeln des Chat-Wegs
            // (kein Enter, nichts in offene Fragen oder Freigaben).
            pendingDeliveryTarget = Self.boardChatTarget(
                pendingDeliveryTarget, hasKeyAgentWindow: keyAgentWindow != nil, boardChat: boardChatTarget())
        } else {
            activeAgentChat = nil
        }
        // Bezug jetzt festhalten, nicht erst beim Ausliefern.
        boardChatReferenceAtStart = nil
        if case .boardChat(let boardChat) = pendingDeliveryTarget, let reference = boardChatReference(boardChat) {
            boardChatReferenceAtStart = (boardChat, reference.prefix, reference.commit)
        }

        // Sofortige Rückmeldung: Ohne sichtbare Pill während des Bluetooth-
        // Profilwechsels wirkte der erste Druck verloren, und man drückte ein
        // zweites Mal (20.10.2026).
        isStartingRecording = true
        startCancelledWhileConnecting = false
        let connectingIndicator = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.connectingOverlayDelay)
            guard let self, !Task.isCancelled, self.isStartingRecording,
                  !self.startCancelledWhileConnecting else { return }
            self.presentOverlay(appState: appState)
            // Anzeige neutral: AppState trägt bis zum Engine-Start noch Timer,
            // Modus und Kontext des vorigen Diktats; `update` übernimmt danach.
            let overlay = self.overlayController
            overlay.isConnecting = true
            overlay.clockModel.update(duration: 0)
            overlay.levelModel.level = 0
            overlay.selectedOutputMode = OutputMode.defaultMode()
            overlay.selectedContext = .empty
            overlay.contextBundle = .empty
        }

        do {
            // P5: Aufnahme SOFORT starten. Selected-Text-Capture (~240 ms
            // Clipboard-Sleeps im Fallback) und Agent-Chat-Tail (JSONL-Read)
            // laufen danach als paralleler Task und werden nachgereicht —
            // vorher lagen sie komplett VOR dem Recorder-Start und haben die
            // ersten Silben des Diktats gekostet.
            //
            // Pre-Switch-Capture: Volume MUSS gelesen werden BEVOR der AVAudioEngine
            // startet, sonst hat macOS bei Bluetooth-Devices bereits den A2DP→HFP-
            // Profile-Switch angestossen und wir merken uns einen falschen "Original"-Wert.
            // Routing-Listener im Manager faengt den Switch auf das HFP-Profil
            // (eigene DeviceID auf manchen Macs) automatisch ab und duckt es ebenfalls.
            try await PerfBudgets.engineStart.withInterval {
                if AudioDeviceManager.shared.isBluetoothSelected {
                    await AudioInputGuard.shared.prepareForDictation()
                }
                AudioDuckingManager.shared.beginCapture()
                try await audioRecorder.startRecording()
                // Bluetooth-Mikro: jetzt steht meist das Headset-Profil, das
                // wartende Ducken greift sofort statt erst beim nächsten Tick.
                AudioDuckingManager.shared.recorderDidStart()
            }
        } catch {
            connectingIndicator.cancel()
            isStartingRecording = false
            Logger.transcription.info(
                "recording_start_failed error=\(error.localizedDescription, privacy: .public)"
            )
            lastStartReport = StartReport(
                startMs: Int(Date().timeIntervalSince(hotkeyAt) * 1000),
                connectingShown: overlayController.isConnecting,
                engineAttempts: audioRecorder.lastStartAttempts,
                error: error.localizedDescription
            )
            appState.lastError = error.localizedDescription
            // Mit Settle-Window: Ein schon angestoßener Profilwechsel der
            // AirPods kommt erst ~2 s später zurück (Vorfall 25.10.2026).
            AudioDuckingManager.shared.endCapture()
            overlayController.hide()
            // Hörbar statt still: der Druck kam an, das Mikrofon nicht.
            if !startCancelledWhileConnecting { NSSound.beep() }
            pendingDeliveryTarget = .frontApp
            isProcessing = false
            return
        }
        connectingIndicator.cancel()
        isStartingRecording = false
        let isConnectingOverlayVisible = overlayController.isConnecting
        lastStartReport = StartReport(
            startMs: Int(Date().timeIntervalSince(hotkeyAt) * 1000),
            connectingShown: isConnectingOverlayVisible,
            engineAttempts: audioRecorder.lastStartAttempts,
            error: nil
        )

        if startCancelledWhileConnecting {
            if let audioURL = audioRecorder.stopRecording() {
                try? FileManager.default.removeItem(at: audioURL)
            }
            AudioDuckingManager.shared.endCapture()
            overlayController.hide()
            pendingDeliveryTarget = .frontApp
            isProcessing = false
            Logger.paste.info("Recording cancelled while microphone was connecting")
            return
        }

        Logger.transcription.info(
            "recording_start_latency ms=\(Int(Date().timeIntervalSince(hotkeyAt) * 1000), privacy: .public)"
        )

        recordingStartTime = Date()
        appState.isRecording = true
        appState.recordingDuration = 0
        appState.audioLevel = 0
        appState.lastError = nil
        appState.isPostProcessing = false
        appState.postProcessingStatusText = nil
        appState.selectedOutputMode = OutputMode.defaultMode()
        appState.selectedContext = .empty
        appState.lastSelectedContext = nil
        // Start-Bundle enthaelt nur das synchron Verfuegbare (sourceApp +
        // Agent-Chat-Ref); selectedText und Tail reicht der Capture-Task nach.
        appState.contextBundle = TranscriptContextBundle.from(
            selectedContext: .empty,
            sourceApp: contextSourceApp,
            agentChat: activeAgentChat
        )
        appState.lastContextBundle = nil
        appState.isScreenClipRecording = false
        userClearedContextDuringCapture = false
        isProcessing = false

        if isConnectingOverlayVisible {
            // Pill steht schon („Mikrofon verbindet …") — nur in die Aufnahme kippen.
            overlayController.isConnecting = false
            overlayController.update(appState: appState)
        } else {
            presentOverlay(appState: appState)
        }
        setupEscKeyMonitor()
        startDurationTimer()

        if captureContext {
            startContextCapture(
                appState: appState,
                sourceApp: contextSourceApp,
                agentChat: activeAgentChat
            )
        }

        // Aufnahme läuft — Budget hier schließen (`end` ist idempotent), der
        // Prewarm gehört nicht in den Hotkey→Aufnahme-Pfad. Er dispatcht
        // sofort in den Hintergrund und blockiert nicht.
        PerfBudgets.recordingStart.end(startToken)
        transcriptionPrewarmer(providerResolver())
    }

    /// Zeigt das Recording-Overlay mit dem vollständigen Callback-Wiring.
    /// Geteilt zwischen `startRecording()` und `retryPendingTranscription()`.
    /// ✕ schließt die Pill in jedem Zustand: Gibt es nichts mehr abzubrechen,
    /// blendet sie aus, statt als totes Fenster stehen zu bleiben.
    func presentOverlay(appState: AppState) {
        overlayController.show(
            appState: appState,
            onCancel: { [weak self] in
                guard let self, !self.cancelRecording() else { return }
                self.overlayController.hide()
            },
            onCancelTranscription: { [weak self] in
                guard let self, !self.cancelTranscription() else { return }
                self.overlayController.hide()
            },
            onCancelPostProcessing: { [weak self] in
                guard let self, !self.cancelPostProcessing() else { return }
                self.overlayController.hide()
            },
            onStopAndTranscribe: { [weak self] in
                // Exakt der Hotkey-Stop-Pfad — inklusive Tap-Schutz und
                // Guards in stopRecording() selbst.
                guard let self else { return }
                Task { await self.stopRecording() }
            },
            onOutputModeChange: { [weak appState] mode in
                appState?.setOutputMode(mode)
            },
            onAddScreenshot: { [weak self] in
                self?.addContextScreenshot()
            },
            onCaptureScreenshot: { [weak self] in
                self?.captureInteractiveScreenshot()
            },
            onToggleScreenClip: { [weak self] in
                self?.toggleScreenClip()
            },
            onClearContext: { [weak self] in
                self?.clearContextBundle()
            },
            onContextAction: { [weak self] action in
                guard let self else { return }
                switch action {
                case .removeAgentChat:
                    self.removeAgentChatFromContext()
                case .removeSelectedText:
                    self.removeSelectedTextFromContext()
                case .removeAttachment(let id):
                    self.removeAttachmentFromContext(id: id)
                }
            }
        )
    }

    /// `submit`: nach dem Schreiben in einen Chat auch senden. Zählt nur beim
    /// angenommenen Stopp; ins vordere Programm geht nie ein Return.
    func stopRecording(submit: Bool = false) async {
        guard let appState, appState.isRecording, !appState.isTranscribing, !isProcessing else {
            if let appState {
                Logger.debug("stopRecording guard failed: isRecording=\(appState.isRecording), isTranscribing=\(appState.isTranscribing), isProcessing=\(isProcessing)")
            }
            return
        }

        // Misst Entry → Start der Transkription (Budget 300 ms). Explizites
        // End vor runCancelableTranscription; das Safety-defer fängt die
        // Early-Return-Pfade (zu kurze Aufnahme, fehlende Audio-Datei) —
        // `end` ist idempotent.
        let stopToken = PerfBudgets.recordingStop.begin()
        defer { PerfBudgets.recordingStop.end(stopToken) }

        if let recordingStartTime {
            let elapsed = Date().timeIntervalSince(recordingStartTime)
            if elapsed < 0.3 {
                // WICHTIG, nicht "verbessern": Der Hotkey ist KeyDown=Start /
                // KeyUp=Stop verdrahtet. Ein kurzer TAP feuert Start und
                // ~100 ms spaeter diesen Stop — der fruehe Stop MUSS ignoriert
                // werden (Aufnahme laeuft weiter), sonst ist Tap-Diktieren
                // unmoeglich: Genau das hat der "Doppel-Tap verwerfen"-Ansatz
                // (cancelRecording hier) am 10.06. kaputt gemacht — Overlay
                // erschien kurz und verschwand sofort wieder. Tap-Semantik:
                // Tap startet, naechster Tap (KeyUp nach >0,3 s) stoppt.
                Logger.debug(" Stop within \(elapsed)s ignored (tap-to-toggle)")
                return
            }
        }

        isProcessing = true
        // LR-DIK-018: Audio und Dauer schließen SOFORT beim akzeptierten Stop.
        // Clip-Finalisierung und Kontext-Capture (bis 1 s) laufen danach —
        // vorher nahm die Aufnahme während dieser Wartezeit weiter auf und das
        // 300-ms-Budget bis zum Transkriptionsstart riss.
        let audioDuration = appState.recordingDuration
        recordingTimer.stop()
        // ESC-Monitor bleibt bewusst aktiv: Er bricht jetzt auch die
        // Transcribing-Phase ab (siehe `setupEscKeyMonitor`). Entfernt wird
        // er erst, wenn der Transkriptions-Task durch ist.
        let audioURL = audioStopper.stopRecording()
        recordingStartTime = nil
        stoppedAudioAwaitingContext = audioURL.map { ($0, audioDuration) }

        if appState.isScreenClipRecording {
            await stopScreenClipAndAttach()
        } else if visualContextCaptureService.hasClipInFlight {
            // LR-DIK-010: ein noch startender Clip würde sonst nach dem Stop unbeaufsichtigt weiterlaufen.
            await visualContextCaptureService.cancelActiveClip()
        }
        // VOR dem finalen Clipboard-Sweep auf den Capture-Task warten —
        // sonst importiert der Sweep dessen Cmd+C-/Restore-Pasteboard-Bumps
        // als User-Kontext (und kurze Diktate verloeren ihren Kontext).
        // `appState.isRecording` bleibt dafür bis hierher true: der Merge
        // des Captures verlangt es.
        await waitForContextCapture(timeout: 1.0)
        stoppedAudioAwaitingContext = nil
        // Abbruch (Cancel/ESC) in diesem kurzen Fenster: `cancelRecording()`
        // hat den Rest abgeräumt, die schon gestoppte Datei verwerfen wir hier.
        guard appState.isRecording else {
            if let audioURL { try? FileManager.default.removeItem(at: audioURL) }
            isProcessing = false
            return
        }
        observeClipboardChange()
        // Der Monitor läuft bewusst WEITER: was der User während
        // Transcribing/Improving kopiert, landet noch im Live-Bundle
        // (processTranscriptIfNeeded liest das Live-Bundle). Gestoppt wird
        // am Ende der Pipeline unten.

        let frozenOutputMode = appState.selectedOutputMode
        let frozenContextBundle = appState.contextBundle
        let frozenDelivery = DictationDelivery.atStop(target: pendingDeliveryTarget, submit: submit)
        inFlightDeliveryTarget = frozenDelivery.target
        // Ab hier gehört das Ziel diesem Lauf; das nächste Diktat beginnt wieder beim vorderen Programm.
        pendingDeliveryTarget = .frontApp
        Logger.debug(" Stopping recording. Duration: \(String(format: "%.1f", audioDuration))s")
        // Letzte Wahrheit vor dem Transcription-Call: was geht jetzt wirklich
        // raus? Inkludiert User-Edits aus dem Overlay (z. B. Pill entfernt).
        Logger.transcription.info(
            "recording_context_committed agentChatPresent=\(frozenContextBundle.agentChat != nil, privacy: .public) provider=\(frozenContextBundle.agentChat?.provider.rawValue ?? "none", privacy: .public) project=\(frozenContextBundle.agentChat?.projectName ?? "none", privacy: .public) hasChatTitle=\(frozenContextBundle.agentChat?.title != nil, privacy: .public) externalID=\(frozenContextBundle.agentChat?.externalSessionID ?? "none", privacy: .public) tailChars=\(frozenContextBundle.agentChatTail?.count ?? 0, privacy: .public) selectedTextChars=\(frozenContextBundle.selectedText.text.count, privacy: .public) attachments=\(frozenContextBundle.attachmentCount, privacy: .public)"
        )

        appState.isRecording = false
        appState.audioLevel = 0

        Logger.debug("[RecordingCoordinator] Calling AudioDuckingManager.endCapture()")
        AudioDuckingManager.shared.endCapture()

        guard let audioURL else {
            Logger.debug(" ERROR: No audio URL returned from recorder")
            removeEscKeyMonitor()
            stopClipboardScreenshotMonitor()
            overlayController.hide()
            isProcessing = false
            showErrorAlert(title: "Recording Error", message: "No audio file was created.")
            return
        }

        logAudioFileAttributes(audioURL)

        appState.isTranscribing = true
        appState.lastOutputMode = frozenOutputMode
        overlayController.update(appState: appState)

        PerfBudgets.recordingStop.end(stopToken)
        await runCancelableTranscription(
            audioURL: audioURL,
            audioDuration: audioDuration,
            outputMode: frozenOutputMode,
            contextBundle: frozenContextBundle,
            delivery: frozenDelivery
        )
        removeEscKeyMonitor()
        stopClipboardScreenshotMonitor()

        appState.isTranscribing = false
        appState.isPostProcessing = false
        appState.postProcessingStatusText = nil
        appState.selectedContext = .empty
        appState.contextBundle = .empty
        appState.isScreenClipRecording = false
        isProcessing = false
        Logger.debug(" stopRecording completed")
    }

    /// Bricht das laufende Codex-Post-Processing ab. Aufgerufen vom Cancel-Button im Overlay,
    /// wenn `isPostProcessing == true`. Der `performCodexRun`-Pfad erkennt das Cancel-Flag,
    /// terminiert den Codex-Prozess und der Coordinator fällt kontrolliert auf Raw zurück.
    /// Gibt `false` zurück, wenn keine Nacharbeit lief.
    @discardableResult
    func cancelPostProcessing() -> Bool {
        guard let appState, appState.isPostProcessing else { return false }
        // Beide Wege: ein laufender Codex-Prozess oder eine Anfrage an das GPT-Backend.
        // Erst der Merker: er greift auch, wenn gerade kein Lauf angemeldet
        // ist (Vorbereitung, Wechsel vom Backend zur Codex-CLI).
        activePostProcessingCancelToken?.cancel()
        _ = CodexProcessRegistry.shared.cancel()
        _ = GPTBackendRunRegistry.shared.cancel(owner: .dictation)
        appState.postProcessingStatusText = String(localized: "Cancelled…")
        return true
    }

    /// Bricht den laufenden Transkriptions-Upload ab (Overlay-Button oder ESC
    /// während "Transcribing…"). Die Aufnahme geht dabei nicht verloren —
    /// der Abbruch-Pfad sichert sie in den FailedRecordings-Ordner.
    /// Sobald die Response da ist (`isDeliveringTranscription`), ist der
    /// Abbruch ein No-Op: Die Delivery darf nicht mehr gestört werden.
    /// Gibt `false` zurück, wenn kein Upload mehr abzubrechen war.
    @discardableResult
    func cancelTranscription() -> Bool {
        guard let appState, appState.isTranscribing, !isDeliveringTranscription,
              let transcriptionTask else { return false }
        Logger.transcription.info("Cancelling in-flight transcription")
        transcriptionTask.cancel()
        return true
    }

    /// Führt `transcribeAndDeliver` als cancelbaren Task aus und übersetzt das
    /// Ergebnis in Erfolgs-/Fehler-/Abbruch-Pfade. Die Aufnahme wird bei JEDEM
    /// Misserfolg aufbewahrt — gelöscht wird sie nur im Erfolgsfall (durch
    /// `transcribeAndDeliver` selbst) oder später durch die Aufräum-Policy
    /// des Stores.
    private func runCancelableTranscription(
        audioURL: URL,
        audioDuration: TimeInterval,
        outputMode: OutputMode,
        contextBundle: TranscriptContextBundle,
        delivery: DictationDelivery = .frontApp
    ) async {
        isDeliveringTranscription = false
        inFlightTranscription = InFlightTranscription(
            audioURL: audioURL,
            audioDuration: audioDuration,
            outputMode: outputMode,
            contextBundle: contextBundle,
            delivery: delivery
        )
        let task = Task {
            try await self.transcribeAndDeliver(
                audioURL: audioURL,
                audioDuration: audioDuration,
                outputMode: outputMode,
                contextBundle: contextBundle,
                delivery: delivery
            )
        }
        transcriptionTask = task

        let result = await task.result
        // Task-Slot VOR den Fehler-Handlern freigeben: Solange der modale
        // Fehler-Alert offen ist, darf der ESC-Monitor ESC nicht mehr
        // schlucken (sein Guard prüft `transcriptionTask != nil`).
        transcriptionTask = nil
        inFlightTranscription = nil

        switch result {
        case .success:
            // Erfolg: War das ein Retry aus dem Store, den Sidecar mit
            // abräumen (die Audio-Datei hat transcribeAndDeliver bereits
            // gelöscht).
            if let pending = pendingRetry, pending.recording.audioURL == audioURL {
                failedRecordingsStore.remove(pending.recording)
                pendingRetry = nil
                refreshPreservedRecordingFlag()
            }
        case .failure(is CancellationError):
            handleTranscriptionCancelled(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery)
        case .failure(let urlError as URLError) where urlError.code == .cancelled:
            handleTranscriptionCancelled(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery)
        case .failure(let urlError as URLError):
            handleTranscriptionFailure(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery, message: networkErrorMessage(for: urlError), logPrefix: "URL ERROR: \(urlError.code.rawValue)")
        case .failure(let chatGPTError as ChatGPTTranscriptionError):
            handleTranscriptionFailure(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery, message: chatGPTError.errorDescription ?? "Unknown error", logPrefix: "CHATGPT TRANSCRIPTION ERROR")
        case .failure(let transcriptionError as TranscriptionError):
            handleTranscriptionFailure(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery, message: transcriptionError.errorDescription ?? "Unknown error", logPrefix: "TRANSCRIPTION ERROR")
        case .failure(let error):
            handleTranscriptionFailure(audioURL: audioURL, audioDuration: audioDuration, outputMode: outputMode, contextBundle: contextBundle, delivery: delivery, message: error.localizedDescription, logPrefix: "UNKNOWN ERROR: \(type(of: error))")
        }
    }

    /// Startet den letzten fehlgeschlagenen Lauf erneut — mit derselben
    /// gesicherten Aufnahme, demselben Output-Mode und demselben
    /// Kontext-Bundle. Ausgelöst vom "Erneut versuchen"-Button des
    /// Fehler-Alerts.
    func retryPendingTranscription() async {
        guard let appState, let pending = pendingRetry else { return }
        guard !appState.isRecording, !appState.isTranscribing, !isProcessing,
              !quickActionRunner.isRunning else { return }

        isProcessing = true
        appState.lastError = nil
        appState.isTranscribing = true
        appState.lastOutputMode = pending.outputMode
        presentOverlay(appState: appState)
        overlayController.update(appState: appState)
        setupEscKeyMonitor()

        // Gleiches Ziel wie beim ersten Versuch, aber nie nachträglich senden:
        // Der Chat kann inzwischen weitergearbeitet haben.
        var delivery = pending.delivery
        delivery.submit = false

        await runCancelableTranscription(
            audioURL: pending.recording.audioURL,
            audioDuration: pending.audioDuration,
            outputMode: pending.outputMode,
            contextBundle: pending.contextBundle,
            delivery: delivery
        )
        removeEscKeyMonitor()

        appState.isTranscribing = false
        appState.isPostProcessing = false
        appState.postProcessingStatusText = nil
        isProcessing = false
    }

    /// Gibt `false` zurück, wenn weder eine Aufnahme lief noch das Mikrofon verband.
    @discardableResult
    func cancelRecording() -> Bool {
        if isStartingRecording {
            startCancelledWhileConnecting = true
            overlayController.hide()
            return true
        }
        guard let appState, appState.isRecording else { return false }

        recordingTimer.stop()
        removeEscKeyMonitor()
        stopClipboardScreenshotMonitor()
        screenClipLimitTask?.cancel()
        screenClipLimitTask = nil
        contextCaptureTask?.cancel()
        contextCaptureTask = nil

        let audioURL = audioRecorder.stopRecording()
        if let audioURL {
            try? FileManager.default.removeItem(at: audioURL)
        }

        appState.isRecording = false
        appState.audioLevel = 0
        appState.isPostProcessing = false
        appState.postProcessingStatusText = nil
        appState.selectedContext = .empty
        appState.contextBundle = .empty
        appState.isScreenClipRecording = false
        recordingStartTime = nil
        pendingDeliveryTarget = .frontApp

        Task {
            await visualContextCaptureService.cancelActiveClip()
        }
        AudioDuckingManager.shared.endCapture()
        overlayController.hide()

        Logger.paste.info("Recording cancelled by user")
        return true
    }

    var hasAccessibilityPermission: Bool {
        PermissionService.hasAccessibilityPermission
    }

    func requestAccessibilityPermission() {
        PermissionService.requestAccessibilityPermission()
    }

}

/// Was ein fertiges Diktat an den Zwischenablage-Verlauf gibt.
struct DictationHistoryRecord {
    var text: String
    /// Roh-Transkript, nur wenn der Modus nachbearbeitet.
    var original: String?
    var mode: OutputMode
    var targetApp: NSRunningApplication?
    /// Ergebnis einer Schnellaktion (⇧⌘K, Zwischenablage-Fenster), kein
    /// Diktat. `original` ist dann der Text vor der Nacharbeit.
    var isQuickAction = false

    /// Rein: welches Roh-Transkript mitgeht. Ohne Nachbearbeitung ist das
    /// Ergebnis das Transkript selbst.
    static func make(finalText: String, rawText: String, mode: OutputMode, targetApp: NSRunningApplication?) -> DictationHistoryRecord {
        DictationHistoryRecord(
            text: finalText,
            original: mode.usesPostProcessing ? rawText : nil,
            mode: mode,
            targetApp: targetApp
        )
    }
}
