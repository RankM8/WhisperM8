import SwiftUI
import KeyboardShortcuts
import LaunchAtLogin
import UserNotifications
import AVFoundation
import ApplicationServices

// `@main` liegt bewusst NICHT hier, sondern auf `WhisperM8EntryPoint`
// (CLI/CLIEntryPoint.swift): das Binary multiplext zwischen CLI- und GUI-Modus.
// `WhisperM8App.main()` wird vom Dispatcher für den GUI-Pfad aufgerufen.
struct WhisperM8App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var themeManager = ThemeManager.shared

    init() {
        // Läuft die App schon, holt der zweite Start sie nach vorn und endet hier.
        // `exit` statt `NSApp.terminate`: In `App.init` gibt es `NSApp` noch nicht,
        // der Aufruf stürzte deshalb ab. Aufzuräumen ist so früh noch nichts.
        SingleInstanceCheck.run(
            running: NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""),
            current: NSRunningApplication.current,
            activate: { $0.activate() },
            notify: WindowRequestCenter.notifyRunningInstanceToOpenAgentChats,
            quit: { exit(EXIT_SUCCESS) }
        )

        if AppInstance.isTestInstance { AppPreferences.shared.initializeRegieDefaults() }
        if RegieExample.enabled {
            do { try RegieExample.seedIfNeeded() }
            catch { Logger.debug("Regie fixture preparation failed: \(error.localizedDescription)") }
        }
        // Test-Instanz: keine globalen Hotkeys — sie liefe neben der
        // Produktiv-App und würde deren Diktat-Kürzel doppelt belegen.
        if !AppInstance.isTestInstance {
            setupHotkeys()
        }
    }

    var body: some Scene {
        // Agent-Chats-Primaerfenster: bewusst eine Single-`Window`-Scene als
        // ERSTE Scene. SwiftUI oeffnet sie beim Launch automatisch (sofern der
        // AppDelegate nicht Onboarding routet) — und eine `Window`-Scene kann
        // sich, anders als eine WindowGroup, niemals duplizieren. Das war die
        // Ursache des Doppelfenster-Bugs beim Wechsel auf Multi-Window.
        Window("Agent Chats", id: WindowRequest.agentChats.targetWindowID) {
            AgentChatsPrimaryWindowRoot()
                .preferredColorScheme(themeManager.override.preferredColorScheme)
        }
        .defaultSize(width: 1100, height: 720)
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("WhisperM8") {
                Button("Agent Chats") {
                    WindowRequestCenter.shared.request(.agentChats)
                }
                Button("Output & History") {
                    WindowRequestCenter.shared.request(.settingsOutput)
                }
                Button("Settings") {
                    WindowRequestCenter.shared.request(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        // Agent-Chats-Sekundaerfenster (abgeloeste Tabs). Als NICHT-erste
        // Scene oeffnet SwiftUI hier beim Launch KEIN Fenster automatisch —
        // ein Sekundaerfenster entsteht nur durch openWindow(id:value:) aus
        // dem Detach- bzw. Restore-Pfad.
        WindowGroup("Agent Chat Window", id: WindowRequest.agentChatWindowGroupID, for: UUID.self) { $windowID in
            AgentChatsSecondaryWindowRoot(windowID: $windowID)
                .preferredColorScheme(themeManager.override.preferredColorScheme)
        }
        .defaultSize(width: 1100, height: 720)
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuBarView()
                .environment(AppState.shared)
                .preferredColorScheme(themeManager.override.preferredColorScheme)
        } label: {
            MenuBarIcon()
                .environment(AppState.shared)
                .background(AppWindowRequestHost())
        }
        .menuBarExtraStyle(.menu)

        // Settings-/Control-Center-Window — manuell geöffnet via Menubar oder
        // Cmd+, , nicht mehr Default-Startansicht.
        Window("WhisperM8", id: "settings") {
            SettingsView()
                .environment(AppState.shared)
                .preferredColorScheme(themeManager.override.preferredColorScheme)
        }
        .defaultSize(width: 960, height: 680)
        .defaultPosition(.center)

        // Onboarding window
        Window("WhisperM8 Setup", id: "onboarding") {
            OnboardingView()
                .environment(AppState.shared)
                .preferredColorScheme(themeManager.override.preferredColorScheme)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }

    private func setupHotkeys() {
        KeyboardShortcuts.onKeyDown(for: .toggleRecording) {
            Task { @MainActor in
                // Bei offener Insel per Tastatur (⌥Tab gehalten) heißt der
                // Diktat-Hotkey dort „hin und diktieren“ (WM8-104).
                if KeyboardIslandMonitor.shared.consumeDictationHotkeyDown() { return }
                await AppState.shared.startRecording()
            }
        }

        KeyboardShortcuts.onKeyUp(for: .toggleRecording) {
            Task { @MainActor in
                if KeyboardIslandMonitor.shared.consumeDictationHotkeyUp() { return }
                await AppState.shared.stopRecording()
            }
        }

        // Schnellaktion ohne Diktat: je Modus ein eigener Kurzbefehl; ab Werk
        // nur Korrigieren mit ⇧⌘K, sofern die Taste nicht schon vergeben ist.
        QuickActionHotkeys.shared.start { modeID in
            Task { await AppState.shared.runQuickAction(modeID: modeID) }
        }
    }
}

/// Root des Primaerfensters. Loest die primaryWindowID einmalig auf — bewusst
/// OHNE Binding: die `Window`-Scene hat keinen praesentierten Wert, und genau
/// das fruehere Zurueckschreiben eines nil→UUID-Bindings einer WindowGroup
/// erzeugte das Doppelfenster.
private struct AgentChatsPrimaryWindowRoot: View {
    @State private var windowID: UUID?
    @State private var didEvaluateGate = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let windowID {
                AgentChatsView(windowID: windowID)
            } else {
                // Kein sichtbarer ProgressView, bis das Profil-Gate entschieden hat —
                // in Menüleisten-Profilen soll hier gar kein Fenster aufblitzen.
                Color.clear
                    .frame(minWidth: 1, minHeight: 1)
                    .task { resolveIfNeeded() }
            }
        }
    }

    @MainActor
    private func resolveIfNeeded() {
        guard !didEvaluateGate else { return }
        didEvaluateGate = true

        // Menüleisten-Profile (Dictation-only / Enrichment): das automatisch geöffnete
        // Primärfenster nicht anzeigen. Ein expliziter `.agentChats`-Request gibt es via
        // `allowsAgentChatsPrimaryWindow` frei (Menüleiste, Profilwechsel).
        guard WindowRequestCenter.shared.allowsAgentChatsPrimaryWindow else {
            dismiss()
            return
        }

        // Live aus dem Store (Single Source of Truth), nicht von Platte —
        // sonst koennte eine noch nicht geschriebene primaryWindowID divergieren.
        windowID = AgentWindowStore.shared.primaryWindowID
    }
}

/// Root eines Sekundaerfensters (abgeloester Tab). Bekommt seine ID als
/// praesentierten WindowGroup-Wert. Kommt ausnahmsweise kein Wert an (etwa ein
/// leeres Auto-Fenster), schliesst es sich selbst, statt das Primaerfenster zu
/// duplizieren.
private struct AgentChatsSecondaryWindowRoot: View {
    @Binding var windowID: UUID?
    @State private var resolvedWindowID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let resolvedWindowID {
                AgentChatsView(windowID: resolvedWindowID)
            } else {
                ProgressView()
                    .frame(minWidth: 640, minHeight: 420)
                    .task { resolveIfNeeded() }
            }
        }
    }

    @MainActor
    private func resolveIfNeeded() {
        guard resolvedWindowID == nil else { return }
        // Nur Fenster aufbauen, die der Store wirklich kennt. Ein Sekundaer-
        // fenster ohne ID oder ohne Store-Eintrag ist ein verwaistes Restore-
        // Artefakt (oder ein leeres Auto-Fenster) → sofort schliessen, statt
        // ein Geister-/Duplikat-Fenster zu rendern.
        guard let id = windowID, AgentWindowStore.shared.hasWindow(id) else {
            dismiss()
            return
        }
        resolvedWindowID = id
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    /// Hält die SIGTERM-DispatchSource am Leben (Installation in
    /// `applicationDidFinishLaunching`, Begründung dort).
    private var sigtermSource: DispatchSourceSignal?
    /// Beenden per SIGTERM (`make dev`): ohne Cmd+Q-Dialog.
    private var terminatingViaSignal = false

    /// Onboarding nötig, wenn eine der zwei essenziellen System-Permissions
    /// (Mikrofon + Accessibility) fehlt. Bewusst permission-basiert statt Flag —
    /// siehe Kommentar in `applicationDidFinishLaunching`.
    private var needsOnboarding: Bool {
        let micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let accessibilityGranted = AXIsProcessTrusted()
        return !micGranted || !accessibilityGranted
    }

    /// Aktivierungs-Policy so früh wie möglich setzen (vor dem ersten Fenster), damit
    /// Menüleisten-Profile ohne Dock-Icon-Flackern starten. Während des Onboardings und
    /// im Voll-Profil bleibt es eine reguläre Dock-App.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Onboarding immer als reguläre App (fokussierbares Setup-Fenster). Sonst richtet
        // sich die Policy nach dem Profil: Voll = Dock-App, sonst reine Menüleisten-App.
        let wantsDock = needsOnboarding || AppPreferences.shared.usageProfile.wantsAgentChats
        // Test-Instanz ohne Dock-Icon und mit geparkten Fenstern (`AppInstance`).
        NSApp.setActivationPolicy(wantsDock && !AppInstance.isTestInstance ? .regular : .accessory)
        TestInstanceWindowParking.installIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SIGTERM (z. B. `make dev` / `pkill`) in einen regulären AppKit-Quit
        // umleiten: Das Default-Verhalten beendet den Prozess wortlos — OHNE
        // applicationShouldTerminate/willTerminate und damit ohne die
        // Terminate-Flushes der debounced Stores (AgentWorkspaceStore,
        // AgentWindowStore). Frisch angelegte Chats und Tab-State gingen so
        // beim Dev-Neustart verloren. Leerer Handler + DispatchSource statt
        // SIG_IGN: ein ignoriertes Signal erbten alle Chat-Kinder über
        // forkpty+execve (Terminal-Tabs reagierten nicht mehr auf `kill`),
        // ein abgefangenes setzt execve auf Default zurück (SigpipeGuard).
        SigpipeGuard.installNoOpHandler(for: SIGTERM)
        let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm.setEventHandler { [weak self] in
            // `make dev`/`make kill`: nie der Cmd+Q-Dialog (D4).
            self?.terminatingViaSignal = true
            NSApp.terminate(nil)
        }
        sigterm.resume()
        // Tastaturlayout für synthetische Cmd+C/Cmd+V auf dem Main Thread
        // vorlesen — der Kontext-Capture fragt es aus einem Task ab.
        KeyboardLayoutCache.shared.startObserving()
        sigtermSource = sigterm

        // Lautstärke nachholen, die eine abgebrochene Aufnahme (Absturz,
        // `make kill`) geduckt zurückgelassen hat. Leeres Journal: ein Lesezugriff.
        AudioDuckingManager.shared.recoverPendingRestores()
        if AppInstance.isAppBundleProcess { SayChildRecovery(defaults: .standard).recover() }

        // Claude-Code-Plugin `whisperm8` ablegen, bevor der erste Chat
        // startet (Crash-Recovery, Tabs): jede Claude-Session bekommt es per
        // `CLAUDE_CODE_PLUGIN_DIRS`. Synchron und klein (eine Handvoll
        // Dateien, nur bei neuem Stand geschrieben).
        ClaudePluginBootstrap.run()

        // „Advanced agent features" (LR-AU-031): beim ersten Start mit diesem
        // Stand für Bestandsnutzer an, für Neuinstallationen aus.
        AgentAdvancedFeatures.resolveAtLaunch()

        // Agent-Notifications: Delegate VOR der Permission-Anfrage setzen,
        // damit Banner auch im Vordergrund erscheinen und Klicks zum
        // richtigen Chat routen (siehe UNUserNotificationCenterDelegate unten).
        UNUserNotificationCenter.current().delegate = self
        requestNotificationPermission()

        // Update-Check gegen GitHub Releases (verzögert + alle 24 h). Zeigt
        // nur ein Footer-Badge mit dem brew-Befehl — kein Selbst-Update.
        Task { @MainActor in
            AppUpdateChecker.shared.scheduleAutomaticChecks()
        }

        // Metals Shader-Cache vorwärmen, damit der erste Chat nicht die
        // einmalige Shader-Übersetzung auf dem Main Thread bezahlt (Messung und
        // Begründung in `TerminalMetalWarmup`). Läuft nur bei aktivem Metal —
        // das ist Opt-in, siehe AppPreferences.
        TerminalMetalWarmup.warmUpIfNeeded()

        // Statusanzeige an der Notch (Standard an): hängt nur einen
        // Preference-Beobachter ein, solange sie nicht eingeschaltet ist.
        NotchStatusController.shared.start()

        // Stillstands-Wächter: meldet, wenn der Main Thread nicht mehr
        // reagiert — unabhängig davon, wer ihn blockiert. Kostet zehn
        // Timer-Ticks pro Sekunde und läuft deshalb immer mit.
        MainThreadStallMonitor.shared.start()
        // Kontoprofile im Speicher: Menüs und Seitenleiste lesen nur ihn,
        // neu gelesen wird abseits des Main Threads (WM8-101).
        AccountProfileStore.shared.start()
        // Einmalig: Terminal-Snapshots wegräumen — seit der Verlaufsansicht
        // liest sie niemand mehr, geschrieben werden sie auch nicht mehr.
        LegacyDataCleanup.removeObsoleteTerminalSnapshots()
        // Ebenso einmalig: Zustell-Tokens des ausgebauten Send-Guards.
        LegacyDataCleanup.removeObsoleteSendTokens()
        // Ereignis-Zähler für die dichten Pfade — no-op, solange
        // `agentPerfDetailEnabled` aus ist (Default).
        PerformanceCounters.shared.startIfEnabled()

        // Claude-Code-Theme einmalig synchron mit unserem aufgelösten
        // Color-Scheme — falls der User WhisperM8 nach einem manuellen
        // `/theme dark` in Claude öffnet, ziehen wir das passend nach.
        Task { @MainActor in
            ThemeManager.shared.performInitialClaudeThemeSync()
        }

        // Einmalig: Auto-Memory der Zusatzprofile nach main zusammenführen —
        // seit dem gemeinsamen Memory lesen alle Konten dort (mit Backup,
        // ohne zu überschreiben; die Profil-Ordner bleiben stehen).
        Task.detached(priority: .background) {
            ClaudeMemoryMigration.runOnceIfNeeded()
            // Geteilte Einträge (agents, output-styles, …) in allen Profilen
            // als Link — inhaltsgleiche Kopien werden ersetzt, Abweichendes bleibt.
            ClaudeAccountProfiles.healSharedItemsAtLaunch()
            // Tastenfolge der Sofort-Zustellung in Claudes keybindings.json.
            InstantDelivery.syncKey()
            // MCP-Server über alle Konten angleichen — nur bei eingeschaltetem
            // Auto-Angleich (Konten-Seite), nur ergänzen.
            await ClaudeMCPSync.runAtLaunchIfEnabled()
        }

        // CLI-Symlink (~/.local/bin/whisperm8) idempotent anlegen, damit
        // `whisperm8 transcribe …` aus Claude Code / Terminal sofort verfügbar
        // ist und denselben Keychain-Eintrag wie die App nutzt.
        Task.detached(priority: .background) {
            CLISymlinkInstaller.installIfNeeded()
        }

        // Neustart ohne Chatverlust: Chats vom Aufbewahrer zurückholen, bevor
        // Wiederaufnahme, Aufräumen, Statusscan und Control-Server sie sehen
        // (übernommene Chats gelten dann schon als laufend, ihre Tokens gelten).
        // Ohne Marker „übergeben“ und ohne Aufbewahrer: ein Socket-Versuch.
        // Vor dem Prewarm, damit kein Kindprozess die empfangenen Leitungen erbt.
        let handoverTake = MainActor.assumeIsolated { HandoverTakeService.live().takeAtLaunch() }

        // Prewarm: Login-Shell-PATH (`zsh -l`, bei schwerer .zshrc bis zu
        // Sekunden) und die `which claude/codex`-Lookups einmalig off-main
        // auflösen. Beide Helfer cachen prozessweit (NSLock-geschützt) —
        // ohne Prewarm zahlt der ERSTE Chat-Start diese Spawns synchron auf
        // dem Main Thread und die App friert sichtbar ein.
        Task.detached(priority: .utility) {
            _ = LoginShellEnvironment.shared.path
            _ = AgentCommandBuilder.commandPath("claude")
            _ = AgentCommandBuilder.commandPath("codex")
        }

        // Sessions-Scan automatisch: einmal direkt beim Launch, danach bei
        // jeder Foreground-Reaktivierung (mit 30 s Cooldown). Der ScanCoordinator
        // installiert seinen eigenen `didBecomeActive`-Observer.
        AgentScanCoordinator.shared.installLifecycleHooks()
        AgentScanCoordinator.shared.requestScan(reason: .launch)
        // Control-Socket-Server für `whisperm8 chats send/open/new/…`. Off-main
        // (die Server-eigene Utility-Queue bindet den Socket); der Handler
        // hoppt selbst auf den MainActor. Kill-Switch:
        // `defaults write com.whisperm8.app agentControlServerEnabled -bool NO`.
        AgentControlServer.shared.start(handler: AgentControlRequestHandler())
        // Zwischenablage-Verlauf (Maccy-Ersatz): wirkt nur bei eingeschaltetem
        // Schalter, sonst weder Monitor noch Hotkey.
        MainActor.assumeIsolated {
            // Kopfzeile „Markierung korrigieren“ und „Korrigieren & einfügen“
            // laufen über dieselbe Schnellaktion wie ⇧⌘K.
            ClipboardHistoryController.shared.quickActions = .init(
                isAvailable: { AppState.shared.usageProfileAllowsPostProcessing },
                run: { modeID, input in await AppState.shared.runQuickAction(modeID: modeID, input: input) },
                shortcutLabel: { KeyboardShortcuts.getShortcut(for: QuickActionShortcuts.name(for: OutputMode.correctID))?.description }
            )
            if !RegieExample.enabled { ClipboardHistoryController.shared.start() }
            // Mikrofon-Wächter (Standard aus). Nie in der Test-Instanz: Der
            // System-Eingang gilt für den ganzen Mac.
            if !AppInstance.isTestInstance, !RegieExample.enabled { AudioInputGuard.shared.start() }
            // Controller-Steuerung (Standard aus): startet nur, wenn sie in
            // den Einstellungen eingeschaltet ist.
            ControllerRuntime.shared.start()
            // Statistik: Zeit, Chats, Diktate, Protokolle, Limits, Git.
            StatisticsCollectors.start()
            // Login-Fristen der Claude-Konten: liest einmal jetzt und danach
            // stündlich den Keychain (ein kurzer `security`-Aufruf je Konto).
            ClaudeLoginExpiryStore.shared.start()
            // Geplante Aufgaben (Labs, ab Werk aus): Zeitgeber auf den nächsten
            // Termin, Verpasstes nachholen, laufende Läufe wiedererkennen.
            ScheduledTaskRuntime.shared.startIfEnabled()
            // Zwischenordner eines Logins, den ein Absturz offen ließ: jetzt
            // gehört kein laufender Login mehr dazu.
            Task.detached(priority: .utility) {
                ClaudeLoginRenewer().removeStaleStaging(olderThan: 0)
            }
        }
        // Folgeauftrags-Warteschlange: Was beim letzten Beenden mitten in der
        // Zustellung stand, ist von unbekanntem Ausgang — als `unknown`
        // markieren statt blind erneut zu senden (höchstens-einmal-Garantie).
        // Zusätzlich alte abgeschlossene Einträge aufräumen.
        AgentPromptQueueStore.shared.reconcileOnLaunch()
        // Nach einem Absturz die damals laufenden Chats wieder hochfahren
        // (Resume beim Anzeigen des Tabs); Details in AgentCrashRecovery.
        let resumingSessionIDs = MainActor.assumeIsolated {
            AgentCrashRecoveryCoordinator.start(previousRun: handoverTake.previous,
                                                handledByHandover: handoverTake.handled)
        } + handoverTake.adopted + handoverTake.fallback
        // Retention: verwaiste Hook-Files und alte Event-Dateien raeumen. Wird
        // nicht im UI-Thread blockierend, schreibt nur Logs. Hintergrund-Agenten
        // laufen ueber den App-Neustart weiter, ihre Event-Dateien bleiben;
        // ebenso die der Chats, die gleich fortgesetzt werden (deshalb erst
        // nach der Absturz-Wiederaufnahme). Chats, die parallel schon starten,
        // schuetzt `ClaudeHookFileClaims`.
        Task.detached(priority: .background) {
            AgentSessionRetentionService().pruneAtLaunch(
                workspace: AgentSessionStore().loadWorkspace(),
                resumingSessionIDs: Set(resumingSessionIDs))
        }
        // P2: FSEvents auf ~/.claude/projects + ~/.codex/sessions — extern
        // gestartete Sessions tauchen damit nach Sekunden auf statt erst beim
        // nächsten Foreground-Scan.
        AgentDirectoryEventMonitor.shared.start()
        // Claude-Chat-Status aus Claudes eigener Registry
        // (`<config>/sessions/<pid>.json`, Plan claude-status-aus-registry.md)
        // statt aus Hooks + Transcript-Heuristik. Kill-Switch:
        // `defaults write com.whisperm8.app claudeRegistryStatusEnabled -bool NO`.
        MainActor.assumeIsolated {
            guard AppPreferences.shared.isClaudeRegistryStatusEnabled else { return }
            let source = ClaudeRegistryStatusSource.shared
            let coordinator = AgentSessionStatusCoordinator.shared
            source.onRecord = { coordinator.handleRegistryRecord($0) }
            source.onReconcile = { coordinator.reconcileForkBindings($0) }
            source.onRemoved = { coordinator.handleRegistryRecordRemoved($0) }
            source.start()
        }
        // Subagent-Jobs (whisperm8-CLI-Supervisor): FSEvents auf agent-jobs/
        // + Launch/Foreground-Sync — spiegelt Jobs als .subagentJob-Sessions
        // in den Workspace und pflegt Status/Zähler/Unread.
        AgentJobWorkspaceSync.shared.start()
        // Voice Gate (Phase 1, Trockenlauf): On-Device-Codewort-Erkennung für
        // die Codex-Sprachsitzung. Opt-in, Default aus; startet den Listener
        // nur, solange eine Codex-Voice-Session plausibel läuft. Kill-Switch:
        // `defaults write com.whisperm8.app codexVoiceGateEnabled -bool NO`.
        VoiceGateCoordinator.shared.start()
        // T4: Summary-Abgleich für die beim letzten Lauf offenen Tabs
        // (gedeckelt + seriell; Digest-Guard überspringt Unverändertes).
        AgentSessionSummarizer.shared.runStartupReconciliation(
            openTabIDs: AgentWindowStore.shared.openTabIDsAtLaunch
        )
        // GPT-Backend: aktivierter Toggle heißt betriebsbereit — Proxy und
        // Router direkt beim App-Start hochfahren statt erst beim ersten
        // Chat-Launch. Detached, damit der Launch-Pfad nicht auf `which`/
        // Healthcheck wartet; Fehler zeigt die Settings-Seite beim Öffnen.
        if AppPreferences.shared.claudeGPTBackendEnabled {
            Task.detached(priority: .utility) {
                // Veralteten Waisen-Proxy vom letzten App-Lauf (SIGTERM ohne
                // willTerminate) räumen, bevor ensureRunning ihn weiterbenutzt.
                // Mit aktiver ChatGPT-Abo-Transkription zusätzlich eine Waise
                // ohne Transkriptions-Route (vor dem Flag gestartet) ersetzen.
                // Nie in der Test-Instanz: deren Waisen-Suche träfe den Proxy der Produktiv-App.
                if !AppInstance.isTestInstance {
                    ClaudeCodeProxyOrphanGuard.replaceIfOutdated(
                        port: AppPreferences.shared.claudeGPTBackendPort,
                        resolvedBinaryPath: ClaudeCodeProxyManager.shared.resolvedBinaryPath(),
                        requireTranscriptionRoute: AppPreferences.shared.isChatGPTTranscriptionEnabled,
                        // Leer, solange der Labs-Schalter aus ist (kein Register).
                        protectedPIDs: ClaudeCodeProxyManager.shared.adoptedProxyPIDs()
                    )
                }
                _ = ClaudeCodeProxyManager.shared.ensureRunning(
                    port: AppPreferences.shared.claudeGPTBackendPort
                )
                // Neuestes Upstream-Release holen (wirkt ab dem nächsten
                // Proxy-Start) — so kommen neue Codex-Modelle ohne App-Update.
                await ClaudeCodeProxyManager.autoUpdateManagedBinary()
            }
        }
        // Codex-Modellkatalog beobachten: ein neues Modell (z. B. gpt-6-astra)
        // soll ohne App-Neustart in der verwalteten `gpt`-Agent-Definition
        // landen. Der Router liest den Katalog ohnehin pro Request;
        // nur die Definition wurde bisher erst beim nächsten Backend-Start
        // nachgezogen. Läuft unabhängig vom Toggle — der Sync ist idempotent.
        CodexModelCatalogWatcher.shared.start()

        // Routing: Onboarding nur, wenn die zwei essenziellen System-Permissions
        // (Mikrofon + Accessibility) noch nicht erteilt sind. Ohne diese ist die
        // App funktional kaputt — alles andere kann der User aus den Settings
        // heraus konfigurieren. Den alten `onboardingCompleted`-Flag-Pfad haben
        // wir bewusst aufgegeben, weil er nur durch den "Done"-Button gesetzt
        // wurde und beim Schließen des Wizards stehen blieb → Auto-Onboarding
        // beim nächsten Launch, auch wenn das Setup faktisch abgeschlossen war.
        if needsOnboarding && !RegieExample.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                WindowRequestCenter.shared.request(.onboarding)
            }
        }
        // Start bis zum ersten Agent-Chats-Fenster (WM8-101): nach jedem
        // Start stand die App rund eine Sekunde, ohne dass es ein Messpunkt sah.
        LaunchMeasurement.didFinishLaunching()
    }

    /// Re-Activate (Klick auf Dock-Icon, wenn die App schon läuft). Nur wenn
    /// KEIN sichtbares Fenster mehr offen ist, oeffnen wir das Primaerfenster
    /// neu. Sind bereits Fenster da (`flag == true`), bringt AppKit die App
    /// selbst nach vorn — ein zusaetzliches openWindow wuerde sonst ein
    /// Duplikat des Primaerfensters erzeugen.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Nur im Voll-Profil das Agent-Chats-Primärfenster auf Reopen neu öffnen.
        // Menüleisten-Profile haben ohnehin kein Dock-Icon; Agent Chats bleibt dort ein
        // bewusster, manueller Aufruf über die Menüleiste.
        if !flag && AppPreferences.shared.usageProfile.wantsAgentChats {
            WindowRequestCenter.shared.request(.agentChats)
        }
        return true
    }

    /// Halten der App am Leben, wenn der User das letzte Window schließt —
    /// die Menubar-Funktionen (Hotkey-Recording, Output-Modes) sollen weiter
    /// funktionieren, auch ohne offenes Hauptfenster.
    /// `kAEQuitReason` des Quit-Events (Abmelden, Neustart, Ausschalten).
    static func currentQuitReason() -> OSType? {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEQuitApplication,
              let reason = event.attributeDescriptor(forKeyword: kAEQuitReason) else { return nil }
        return reason.typeCodeValue
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    /// Quit-Erkennung fuers Fenster-Close-Tracking: Beim Terminate raeumt
    /// AppKit alle Fenster ab — ob deren `willClose` dabei feuert, ist
    /// versionsabhaengig undokumentiert. Das Suspend-Flag wird hier gesetzt,
    /// weil `applicationShouldTerminate` der FRUEHESTE Terminate-Hook ist
    /// (vor jedem Fenster-Teardown): Quit-Closes duerfen die Sekundaerfenster
    /// nicht aus dem Store werfen, sonst waere der Launch-Restore nach jedem
    /// Neustart leer. Nie zurueckgenommen — der Prozess endet.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Neustart mit Übergabe: Die Chats liegen beim Aufbewahrer, der Marker
        // steht schon auf „übergeben“. Kein Dialog; nur Chats, deren Abgabe
        // scheiterte, laufen noch und enden wie heute (Ctrl+C, Fortsetzen).
        if MainActor.assumeIsolated({ HandoverRestartService.shared.isTerminatingAfterHandover }) {
            MainActor.assumeIsolated {
                AgentWindowStore.shared.suspendCloseTracking()
                AgentTerminalRegistry.shared.captureAllSnapshotsForAppQuit()
                AppState.shared.prepareDictationForTermination()
            }
            return .terminateNow
        }
        // Cmd+Q/Menü bei arbeitenden oder wartenden Chats: nachfragen (D4,
        // LR-AU-006). Nie bei SIGTERM (`make dev`) und nie beim Abmelden/
        // Ausschalten — dort werden die laufenden Chats still zum Fortsetzen
        // vorgemerkt.
        let running = MainActor.assumeIsolated { AgentTerminalRegistry.shared.activeSessionIDs }
        let busy = MainActor.assumeIsolated {
            QuitConfirmation.busySessionIDs(
                running: running,
                status: { AgentSessionStatusCoordinator.shared.statusStore.status(for: $0) })
        }
        if QuitConfirmation.isSystemQuit(Self.currentQuitReason()) {
            AgentCrashRecoveryMarker.shared.keepForResume(runningSessionIDs: running)
        } else if !terminatingViaSignal, !busy.isEmpty {
            switch MainActor.assumeIsolated({ QuitConfirmation.ask(busyCount: busy.count) }) {
            case .cancel:
                return .terminateCancel
            case .quitAndResume:
                // Während des Dialogs können Chats gestartet oder beendet
                // worden sein — mit dem Stand nach dem Dialog vormerken.
                let runningNow = MainActor.assumeIsolated { AgentTerminalRegistry.shared.activeSessionIDs }
                AgentCrashRecoveryMarker.shared.keepForResume(runningSessionIDs: runningNow)
            case .quit:
                AgentCrashRecoveryMarker.shared.endRunCleanly()
            }
        } else if terminatingViaSignal,
                  MainActor.assumeIsolated({ HandoverRestartService.shared.resumesOnSignalQuit() }) {
            // `make dev` mit Schalter, aber ohne Übergabe (abgelehnt oder
            // gescheitert): heutiger Weg plus Fortsetzen.
            AgentCrashRecoveryMarker.shared.keepForResume(runningSessionIDs: running)
        } else {
            // Sauberes Ende (Cmd+Q ohne Arbeit, SIGTERM von `make dev`):
            // Absturz-Marker weg, BEVOR die PTYs beim Quit sterben — der
            // nächste Start fährt dann nichts automatisch hoch.
            AgentCrashRecoveryMarker.shared.endRunCleanly()
        }
        MainActor.assumeIsolated {
            AgentWindowStore.shared.suspendCloseTracking()
            // Terminal-Staende der noch laufenden Chats einfrieren, solange
            // die Terminal-Views noch leben — nach diesem Hook baut AppKit
            // die Fenster ab und die PTY-Kinder sterben ohne Capture.
            AgentTerminalRegistry.shared.captureAllSnapshotsForAppQuit()
            // Laufende Aufnahme/Upload retten (LR-DIK-001): synchron und ohne
            // Warten auf Netzwerk — Quit bleibt sofort (kein terminateLater).
            AppState.shared.prepareDictationForTermination()
        }
        return .terminateNow
    }

    /// Sicherheitsnetz: Falls die App waehrend einer aktiven Ducking-Session
    /// beendet wird (Cmd+Q oder System-Shutdown), Volume sofort zurueckstellen.
    /// Was danach noch geduckt ist, holt das Journal beim naechsten Start nach.
    func applicationWillTerminate(_ notification: Notification) {
        AudioDuckingManager.shared.endCaptureImmediate()
        // Letzten (debounced) Fenster-/Tab-State noch festschreiben.
        MainActor.assumeIsolated {
            SpeechCalloutCenter.shared.shutdown()
            AgentWindowStore.shared.flush()
            ClipboardHistoryController.shared.shutdown()
            StatisticsCollectors.shutdown()
            // Einen offenen Claude-Login nicht ohne die App weiterlaufen lassen.
            ClaudeLoginRenewalSession.stopActive()
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error = error {
                Logger.transcription.error("Notification permission error: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Agent-Notifications (Stop-/Rückfrage-Banner + Klick-Routing)

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Banner auch zeigen, wenn WhisperM8 im Vordergrund ist — bewusst so
    /// gewollt: der User arbeitet oft in einem anderen Chat/Fenster derselben
    /// App, während ein Agent fertig wird.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    /// Klick auf die Notification → zugehörigen Chat fokussieren (richtiges
    /// Fenster + Tab, siehe `WindowRequestCenter.requestSessionFocus`).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let route = ScheduledTaskNotifications.route(userInfo: userInfo, actionIdentifier: response.actionIdentifier) {
            // Fehlschlag einer geplanten Aufgabe: Detail oder Chat des Laufs.
            Task { @MainActor in ScheduledTaskNotifications.open(route) }
        } else if let raw = userInfo[UNAgentUserNotificationPoster.localSessionIDUserInfoKey] as? String,
           let sessionID = UUID(uuidString: raw) {
            Task { @MainActor in
                WindowRequestCenter.shared.requestSessionFocus(sessionID: sessionID)
            }
        } else if let raw = userInfo[ClaudeLoginExpiryStore.windowRequestUserInfoKey] as? String,
                  let request = WindowRequest(rawValue: raw) {
            // Vorwarnung zum Login-Ende: Klick öffnet die Konten-Seite.
            Task { @MainActor in
                WindowRequestCenter.shared.request(request)
            }
        }
        completionHandler()
    }
}

// MARK: - Menu Bar Icon

struct MenuBarIcon: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.isRecording {
            // Recording: show red dot
            Image(systemName: "record.circle.fill")
                .foregroundStyle(.red)
        } else if appState.isTranscribing {
            // Transcribing: show spinner
            Image(systemName: "ellipsis.circle")
        } else {
            // Ready: show logo as template (auto white/black based on theme)
            if let imageURL = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
               let image = NSImage(contentsOf: imageURL) {
                Image(nsImage: makeTemplate(image))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "mic")
            }
        }
    }

    private func makeTemplate(_ image: NSImage) -> NSImage {
        image.isTemplate = true
        return image
    }
}

// MARK: - KeyboardShortcuts Extension

extension KeyboardShortcuts.Name {
    static let toggleRecording = Self("toggleRecording")
}
