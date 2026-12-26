import Foundation

struct AppPreferences {
    static var shared = AppPreferences()

    static let defaultMaxScreenshotsPerRecording = 20
    static let maximumScreenshotsPerRecording = 20

    private let defaults: UserDefaults

    private let preferredLanguages: [String]

    /// Einstellungen der App-Domain, auch aus der CLI: Deren `.standard` hängt
    /// am Namen, unter dem sie gestartet wurde (Symlink `~/.local/bin/whisperm8`
    /// liest die Domain „whisperm8“), und sähe Schalter der App nie (WM8-110).
    static func appDomain() -> AppPreferences {
        AppPreferences(defaults: UserDefaults(suiteName: AppInstance.defaultsDomain) ?? .standard)
    }

    init(defaults: UserDefaults = .standard, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        migrateScreenshotLimitDefaultIfNeeded()
        migrateLanguageDefaultIfNeeded()
    }

    var selectedProviderRaw: String? {
        get { defaults.string(forKey: Keys.selectedProvider) }
        nonmutating set { setOptionalString(newValue, forKey: Keys.selectedProvider) }
    }

    /// Nutzungsprofil (Dictation-only / Enrichment / Full). Default = `.full`, damit
    /// Bestandsnutzer ohne gesetztes Profil das heutige Verhalten behalten.
    var usageProfile: AppUsageProfile {
        get {
            let raw = defaults.string(forKey: Keys.usageProfile) ?? AppUsageProfile.defaultProfile.rawValue
            return AppUsageProfile(rawValue: raw) ?? .full
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Keys.usageProfile) }
    }

    var selectedModelRaw: String? {
        get { defaults.string(forKey: Keys.selectedModel) }
        nonmutating set { setOptionalString(newValue, forKey: Keys.selectedModel) }
    }

    var language: String {
        // Ohne gespeicherten Wert folgt die Diktiersprache der Systemsprache (LR-DIK-024).
        get { defaults.string(forKey: Keys.language) ?? DictationLanguage.defaultCode(preferredLanguages: preferredLanguages) }
        nonmutating set { defaults.set(newValue, forKey: Keys.language) }
    }

    var isAutoPasteEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.autoPasteEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.autoPasteEnabled) }
    }

    var isAudioDuckingEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.audioDuckingEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.audioDuckingEnabled) }
    }

    var audioDuckingFactor: Double {
        get {
            let value = defaults.double(forKey: Keys.audioDuckingFactor)
            return value > 0 ? value : 0.2
        }
        nonmutating set { defaults.set(newValue, forKey: Keys.audioDuckingFactor) }
    }

    /// Offene Lautstärke-Rückstellungen des Audio-Duckings (`AudioDuckingJournal`).
    /// Überlebt Absturz und Neustart, damit eine geduckte Lautstärke nie hängen bleibt.
    var audioDuckingPendingRestores: Data? {
        get { defaults.data(forKey: Keys.audioDuckingPendingRestores) }
        nonmutating set { defaults.set(newValue, forKey: Keys.audioDuckingPendingRestores) }
    }

    var overlayStyleRaw: String {
        get { defaults.string(forKey: Keys.overlayStyle) ?? OverlayStyle.mini.rawValue }
        nonmutating set { defaults.set(newValue, forKey: Keys.overlayStyle) }
    }

    var selectedAudioDeviceUID: String? {
        get { defaults.string(forKey: Keys.selectedAudioDeviceUID) }
        nonmutating set { setOptionalString(newValue, forKey: Keys.selectedAudioDeviceUID) }
    }

    /// Mikrofon-Wächter: holt Bluetooth-Kopfhörer aus dem hängenden Headset-Profil.
    var isAudioInputGuardEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.audioInputGuardEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.audioInputGuardEnabled) }
    }

    /// Theme-Override: `system` (default, folgt macOS), `light` oder `dark`.
    /// Wird vom `ThemeManager` und einem optionalen Settings-Picker gelesen.
    var appearanceOverride: AppearanceOverride {
        get {
            let raw = defaults.string(forKey: Keys.appearanceOverride) ?? AppearanceOverride.system.rawValue
            return AppearanceOverride(rawValue: raw) ?? .system
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Keys.appearanceOverride) }
    }

    var isDebugFileLoggingEnabled: Bool {
        get { defaults.bool(forKey: Keys.debugFileLoggingEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.debugFileLoggingEnabled) }
    }

    var defaultOutputModeID: String {
        // Fallback bewusst Fast/raw: Erstinstallationen starten ohne Codex-Login,
        // Fast liefert sofort Ergebnisse (User-Entscheidung 2026-07-06; vorher clean).
        get { Self.remappingRetiredModeID(defaults.string(forKey: Keys.defaultOutputModeID)) ?? OutputMode.rawID }
        nonmutating set { defaults.set(newValue, forKey: Keys.defaultOutputModeID) }
    }

    var lastSelectedOutputModeID: String {
        get { Self.remappingRetiredModeID(defaults.string(forKey: Keys.lastSelectedOutputModeID)) ?? defaultOutputModeID }
        nonmutating set { defaults.set(newValue, forKey: Keys.lastSelectedOutputModeID) }
    }

    /// Lese-seitiger Remap stillgelegter Modus-IDs (Chat → Prompt, 2026-07-07):
    /// der gespeicherte Wert bleibt unangetastet (Konvention: gespeicherte Prefs
    /// werden nie still mutiert), effektiv gilt der semantisch nächste lebende Modus.
    private static func remappingRetiredModeID(_ storedID: String?) -> String? {
        guard let storedID else { return nil }
        return OutputMode.retiredBuiltInModeIDs.contains(storedID) ? OutputMode.promptID : storedID
    }

    var fallbackToRawOnProcessingError: Bool {
        get { boolWithDefault(true, forKey: Keys.fallbackToRawOnProcessingError) }
        nonmutating set { defaults.set(newValue, forKey: Keys.fallbackToRawOnProcessingError) }
    }

    var showModePickerInMiniOverlay: Bool {
        get { boolWithDefault(true, forKey: Keys.showModePickerInMiniOverlay) }
        nonmutating set { defaults.set(newValue, forKey: Keys.showModePickerInMiniOverlay) }
    }

    /// ✓-Button in der Recording-Pill: beendet die Aufnahme und transkribiert
    /// (derselbe Pfad wie der Hotkey-Stop). Abschaltbar für Hotkey-Puristen.
    var showConfirmButtonInOverlay: Bool {
        get { boolWithDefault(true, forKey: Keys.showConfirmButtonInOverlay) }
        nonmutating set { defaults.set(newValue, forKey: Keys.showConfirmButtonInOverlay) }
    }

    var isSelectedContextCaptureEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.selectedContextCaptureEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.selectedContextCaptureEnabled) }
    }

    var isVisualContextCaptureEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.visualContextCaptureEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.visualContextCaptureEnabled) }
    }

    var maxScreenshotsPerRecording: Int {
        get {
            let value = defaults.integer(forKey: Keys.maxScreenshotsPerRecording)
            guard value > 0 else { return Self.defaultMaxScreenshotsPerRecording }
            return min(value, Self.maximumScreenshotsPerRecording)
        }
        nonmutating set {
            defaults.set(max(1, min(newValue, Self.maximumScreenshotsPerRecording)), forKey: Keys.maxScreenshotsPerRecording)
        }
    }

    var maxScreenRecordingDuration: TimeInterval {
        get {
            let value = defaults.double(forKey: Keys.maxScreenRecordingDuration)
            return value > 0 ? value : 30
        }
        nonmutating set { defaults.set(newValue, forKey: Keys.maxScreenRecordingDuration) }
    }

    var deleteContextFilesAfterProcessing: Bool {
        get { boolWithDefault(false, forKey: Keys.deleteContextFilesAfterProcessing) }
        nonmutating set { defaults.set(newValue, forKey: Keys.deleteContextFilesAfterProcessing) }
    }

    var codexPostProcessingModelRaw: String {
        get { defaults.string(forKey: Keys.codexPostProcessingModel) ?? CodexPostProcessingModel.defaultModel.rawValue }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexPostProcessingModel) }
    }

    /// Wie `codexPostProcessingModelRaw`, aber mit aufgelöstem "auto"-Sentinel
    /// (→ aktuelles Frontier-Modell). Für Stellen, die einen KONKRETEN Slug
    /// persistieren müssen (Agent-Session-Erzeugung): historische Chats sollen
    /// auf ihrem damaligen Modell bleiben, nur neue bekommen das aktuelle.
    /// Der rohe Getter bleibt für die Settings-UI ("auto" sichtbar).
    func resolvedCodexDefaultModelRaw() -> String {
        CodexModelSelection.resolveSlug(codexPostProcessingModelRaw)
    }

    // Die Nacharbeit behält ihre bisherigen Schlüssel. Keine Änderungen an gespeicherten Sitzungen.
    func initializeRegieDefaults() {
        for (key, value) in [(Keys.regieChatModel, codexPostProcessingModelRaw),
                             (Keys.regieChatEffort, codexReasoningEffortRaw), (Keys.regieChatTier, codexServiceTierRaw)]
            where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
    }
    var regieChatModel: String { CodexModelSelection.resolveSlug(defaults.string(forKey: Keys.regieChatModel) ?? codexPostProcessingModelRaw) }
    var regieChatEffort: String { defaults.string(forKey: Keys.regieChatEffort) ?? codexReasoningEffortRaw }
    var regieChatTier: String { defaults.string(forKey: Keys.regieChatTier) ?? codexServiceTierRaw }

    var codexReasoningEffortRaw: String {
        get { defaults.string(forKey: Keys.codexReasoningEffort) ?? CodexReasoningEffort.defaultEffort.rawValue }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexReasoningEffort) }
    }

    var codexServiceTierRaw: String {
        get { defaults.string(forKey: Keys.codexServiceTier) ?? CodexServiceTier.defaultTier.rawValue }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexServiceTier) }
    }

    var codexVisualInputModeRaw: String {
        get { defaults.string(forKey: Keys.codexVisualInputMode) ?? CodexVisualInputMode.defaultMode.rawValue }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVisualInputMode) }
    }

    var agentDefaultProjectPath: String {
        get {
            defaults.string(forKey: Keys.agentDefaultProjectPath)
                ?? AppInstance.home.path
        }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentDefaultProjectPath) }
    }

    /// Default-Provider für „Neuer Chat" in der Agent-Chats-Sidebar.
    /// Werte:
    /// - "claude" (AgentProvider.claude, Chat-Modus)
    /// - "codex" (AgentProvider.codex, Chat-Modus)
    /// - "claude-agents" (AgentProvider.claude, Agent-View-Modus via `claude agents`)
    /// Backward-kompatibel: alte Workspaces mit nur "claude"/"codex" funktionieren weiter.
    var defaultAgentProviderRaw: String {
        get { defaults.string(forKey: Keys.defaultAgentProvider) ?? "claude" }
        nonmutating set { defaults.set(newValue, forKey: Keys.defaultAgentProvider) }
    }

    /// Liefert `(provider, kind)` aus `defaultAgentProviderRaw` aufgeloest.
    /// `kind == nil` bedeutet "Default-Chat" (passt mit `AgentChatSession.kind == nil`,
    /// das via `effectiveKind` zu `.chat` resolved).
    var defaultAgentLaunchTarget: (provider: AgentProvider, kind: AgentSessionKind?) {
        switch defaultAgentProviderRaw {
        case "codex":
            return (.codex, nil)
        case "claude-agents":
            return (.claude, .agentView)
        case "claude":
            return (.claude, nil)
        default:
            return (.claude, nil)
        }
    }

    /// Aktiviert das automatische Umbenennen von neuen Chats nach dem ersten
    /// Turn-End (via `claude -p`-Subprocess). Default: an. Wenn aus: Title
    /// bleibt "Claude Chat" / "Codex Chat" bis der User selbst umbenennt.
    /// Zwei-Finger-Wischen wechselt den Tab (LR-AU-011). Default an (Feature-Erhalt),
    /// in den Agent-Chats-Einstellungen abschaltbar.
    var isTabSwipeEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.isTabSwipeEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.isTabSwipeEnabled) }
    }

    /// Der einmalige Hinweis „Chat läuft nach Tab-Schließen weiter" wurde gezeigt (LR-AU-024).
    var tabCloseRunningNoticeShown: Bool {
        get { boolWithDefault(false, forKey: Keys.tabCloseRunningNoticeShown) }
        nonmutating set { defaults.set(newValue, forKey: Keys.tabCloseRunningNoticeShown) }
    }

    var isAutoChatRenameEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.isAutoChatRenameEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.isAutoChatRenameEnabled) }
    }

    /// Aktiviert automatische Chat-Zusammenfassungen (Headless-CLI nach
    /// Session-Ende + Start-Abgleich). Default: an. Manueller Refresh in der
    /// Summary-Karte funktioniert unabhängig davon.
    /// Zusammenfassungen beim App-Start für die zuletzt offenen Tabs (bis zu 6
    /// `claude -p` auf dem Hauptkonto). Seit 11.10.2026 standardmäßig aus —
    /// erzeugt wird beim Anzeigen der Karte.
    /// `defaults write com.whisperm8.app summaryStartupReconciliationEnabled -bool YES`
    var isStartupSummaryReconciliationEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.summaryStartupReconciliationEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.summaryStartupReconciliationEnabled) }
    }

    /// Default AUS (LR-AK-010, Beschluss D1): Jede Zusammenfassung ist ein
    /// zusätzlicher Modellaufruf, der Gesprächsausschnitte an das Modell des
    /// Chats schickt und auf dessen Konto zählt. Ein einmal gespeicherter Wert
    /// (auch `true`) bleibt erhalten — nur der Default für nie gesetzte Werte ist aus.
    var isAutoSummaryEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.isAutoSummaryEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.isAutoSummaryEnabled) }
    }

    /// Steuert ob SwiftTerm Terminal-Bell-Sounds (`\a` = 0x07 von Claude/Codex
    /// bei Permission-Prompts) als macOS-System-Sound ausspielt. Default: an.
    var isTerminalBellEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.isTerminalBellEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.isTerminalBellEnabled) }
    }

    /// Frei konfigurierbare zusätzliche CLI-Argumente, die an den Codex-Aufruf
    /// vorne (vor `-C <path>`/`-m <model>`/`resume`/...) angehängt werden.
    /// Beispiel: `--ask-for-approval untrusted`. Eingabe via Whitespace-getrennt.
    var codexExtraArguments: String {
        get { defaults.string(forKey: Keys.codexExtraArguments) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexExtraArguments) }
    }

    /// Frei konfigurierbare zusätzliche CLI-Argumente für Claude-Aufrufe.
    /// Beispiel: `--dangerously-skip-permissions`. Eingabe via Whitespace-getrennt.
    var claudeExtraArguments: String {
        get { defaults.string(forKey: Keys.claudeExtraArguments) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeExtraArguments) }
    }

    /// Zusätzliche Argumente für jeden `agy`-Start (Antigravity-Chats), etwa
    /// `--mode accept-edits`. WhisperM8 selbst erzwingt keinen Modus.
    var antigravityExtraArguments: String {
        get { defaults.string(forKey: Keys.antigravityExtraArguments) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.antigravityExtraArguments) }
    }

    /// Zentraler Kill-Switch: bei `false` werden vorhandene GPT-Stempel
    /// ignoriert und Claude startet ohne Proxy-Argumente oder Proxy-Env.
    var claudeGPTBackendEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.claudeGPTBackendEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTBackendEnabled) }
    }

    var claudeGPTBackendPort: Int {
        get {
            let value = defaults.integer(forKey: Keys.claudeGPTBackendPort)
            // Ungültige Werte (Trap-Gefahr bei Port + Offset) fallen auf den Standard zurück.
            return (1_024...65_535).contains(value) ? value : 18_765
        }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTBackendPort) }
    }

    var claudeGPTRouterPort: Int {
        get {
            let value = defaults.integer(forKey: Keys.claudeGPTRouterPort)
            // Ungültige Werte (Trap-Gefahr bei Port + Offset) fallen auf den Standard zurück.
            return (1_024...65_535).contains(value) ? value : 18_766
        }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTRouterPort) }
    }

    /// Kanonisches GPT-Standardmodell (immer mit High-Effort gedacht) —
    /// Fallback fuer die /model-Picker-Option und die verwaltete
    /// Agent-Definition, wenn kein eigenes Standard-Modell konfiguriert ist.
    /// Seit 2026-09-06 keine Konstante mehr, sondern das jeweils neueste
    /// Backend-Modell laut Codex-Katalog (`ClaudeGPTModelAlias.frontierModel`).
    static var claudeGPTCanonicalModel: String { ClaudeGPTModelAlias.frontierModel() }

    var claudeGPTBackendDefaultModel: String {
        // Leer = kein GPT-Stempel: neue Claude-Chats starten mit den
        // Claude-Modellen; GPT nur, wenn hier explizit ein Modell steht.
        get { defaults.string(forKey: Keys.claudeGPTBackendDefaultModel) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTBackendDefaultModel) }
    }

    /// Belegt den einen Custom-Eintrag im Claude-Code-`/model`-Picker.
    /// Leer behaelt die automatische Ableitung aus Standard-/Canonical-Modell.
    var claudeGPTPickerModel: String {
        get { defaults.string(forKey: Keys.claudeGPTPickerModel) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTPickerModel) }
    }

    /// Aktiviert den Priority-Tier fuer GPT-Modelle ueber den `-fast`-Alias.
    /// Default bewusst aus; Fast muss wegen der hoeheren Kosten explizit aktiviert werden.
    var claudeGPTFastModeEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.claudeGPTFastModeEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTFastModeEnabled) }
    }

    /// Leer bedeutet bewusst: kein Override fuer native Claude-Subagents.
    var claudeGPTSubagentModel: String {
        get { defaults.string(forKey: Keys.claudeGPTSubagentModel) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeGPTSubagentModel) }
    }

    /// Konservatives Standardprofil aller freigegebenen GPT-Modelle. Ein
    /// erweitertes 900k-Profil ist für GPT-5.6 Sol/Terra/Luna und GPT-5.4
    /// verfügbar und bleibt Opt-in. Bei aktivem MixRouter wird der Wert als
    /// `CLAUDE_CODE_MAX_CONTEXT_TOKENS` gesetzt; der prozessweite Auto-Compact-
    /// Deckel bleibt getrennt bei 1M, damit native 1M-Modelle unberührt bleiben.
    static let claudeGPTDefaultContextWindow =
        ClaudeGPTContextProfile.standard.rawValue

    /// Persistierbare Grenzen. Werte bis 272k bleiben als historische Custom-
    /// Profile gültig; oberhalb davon ist ausschließlich das exakte 900k-Profil
    /// ein Opt-in. Der historische 372k-Opt-in (Sol-Experiment bis 2026-08-18)
    /// migriert beim Lesen auf 900k — wer das Experiment gewählt hatte, wollte
    /// das größte verifizierte Fenster. Der Key behält aus Kompatibilitätsgründen
    /// seinen historischen `claudeGPTAutoCompactWindow`-Namen.
    static let claudeGPTContextWindowRange =
        10_000...ClaudeGPTModelAlias.maximumConfigurableContextWindow

    private static let legacyExperimentalSol372K = 372_000

    static func normalizedClaudeGPTContextWindow(_ value: Int) -> Int {
        guard value > 0 else { return claudeGPTDefaultContextWindow }
        if value == ClaudeGPTContextProfile.extended900K.rawValue
            || value == legacyExperimentalSol372K {
            return ClaudeGPTContextProfile.extended900K.rawValue
        }
        return min(
            max(value, claudeGPTContextWindowRange.lowerBound),
            ClaudeGPTModelAlias.maximumKnownSharedContextWindow
        )
    }

    var claudeGPTContextWindow: Int {
        get {
            Self.normalizedClaudeGPTContextWindow(
                defaults.integer(forKey: Keys.claudeGPTAutoCompactWindow)
            )
        }
        nonmutating set {
            defaults.set(
                Self.normalizedClaudeGPTContextWindow(newValue),
                forKey: Keys.claudeGPTAutoCompactWindow
            )
        }
    }

    /// SwiftTerms Metal-GPU-Renderer — **Opt-in, Default aus**.
    ///
    /// Die Sicherheitsgründe von früher sind mit SwiftTerm 1.15 weg: der
    /// Renderer brach in einer gepackten .app beim Laden der Shader den ganzen
    /// Prozess ab (#593) und sein Buffer-Pool wuchs bei stetig wechselndem
    /// Inhalt unbegrenzt (#598). Beides behoben, der Rückfall auf die
    /// CPU-Darstellung ist ein sauberer `throw`.
    ///
    /// Trotzdem aus, aus einem anderen Grund: **das Schriftbild leidet
    /// sichtbar** (Feldtest 01.08.2026 — „low resolution"). Nicht die
    /// Auflösung, die stimmt (`scaledFontFor(font:scale:)` rastert in
    /// Retina-Größe), sondern vermutlich das auf transparentem Grund
    /// rasternde Font-Smoothing (`_fontSmoothing = true`) und die
    /// Pixel-Rundung der Glyph-Positionen (`alignToPixel`). Der Gewinn ist
    /// dagegen unbelegt — es gibt bis heute keine A/B-Messung.
    ///
    /// Etwas Sichtbares gegen etwas Unbelegtes zu tauschen ist ein schlechter
    /// Handel; Metal kommt zurück, wenn das Messgerüst (Paket A4) einen
    /// Gewinn zeigt UND die Darstellung stimmt. Einschalten zum Vergleichen:
    /// `defaults write com.whisperm8.app agentTerminalMetalEnabled -bool YES`
    /// (wirkt nach App-Neustart, der Wert wird einmal pro Prozess gelesen).
    var isAgentTerminalMetalRendererEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.agentTerminalMetalEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentTerminalMetalEnabled) }
    }

    /// Detail-Messung für Performance-Untersuchungen — **Opt-in, Default aus**.
    ///
    /// Aus heißt nicht „keine Messung": die Stufe-1-Messpunkte
    /// (`PerfBudgets`, Tier `.always`) laufen immer mit. Sie sitzen
    /// ausschließlich an seltenen Ereignissen — Klick, Fensterwechsel,
    /// Speichervorgang, gebündelter Terminal-Flush — und kosten damit unter
    /// 0,01 % CPU. Genau sie liefern im Alltag die
    /// `perf_budget_exceeded`-Warnungen.
    ///
    /// Diese Preference schaltet Stufe 2 dazu: dichtere Messpunkte und die
    /// periodische Zähler-Ausgabe für eine Baseline-Aufnahme. Gemessen
    /// (01.08.2026, M-Serie) kostet **ein** os_signpost-Intervall ~686 ns —
    /// auch ohne laufendes Instruments, denn `OSSignposter.isEnabled` ist auf
    /// macOS immer `true`. Bei ein paar hundert Ereignissen pro Sekunde ist
    /// das nichts, bei zehntausenden wären es Prozente. Deshalb die Trennung.
    ///
    /// `defaults write com.whisperm8.app agentPerfDetailEnabled -bool YES`
    /// (wirkt nach App-Neustart, wird einmal pro Prozess gelesen).
    var isAgentPerfDetailEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.agentPerfDetailEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentPerfDetailEnabled) }
    }

    /// A/B-Schalter für die Dauer-Pulse der Status-Punkte und das 30-fps-Lauflicht
    /// des Subagent-Chips (LR-AU-002). Default AUS = ruhiges Verhalten (statischer
    /// Halo bzw. Ring statt `repeatForever`, keine Bewegung); AN bringt
    /// die alte Dauerbewegung zurück, um die CPU-/WindowServer-Last zu vergleichen:
    /// `defaults write com.whisperm8.app agentStatusPulseEnabled -bool YES`
    /// (wirkt nach App-Neustart, wird einmal pro Prozess gelesen).
    var isAgentStatusPulseEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.agentStatusPulseEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentStatusPulseEnabled) }
    }

    /// Sanfter Status-Puls über Core Animation (seit 19.10.2026, Default an):
    /// läuft im Render-Server mit gedrosselter Bildrate, ohne SwiftUI-Layout
    /// pro Frame. Kill-Switch:
    /// `defaults write com.whisperm8.app agentStatusSoftPulseEnabled -bool NO`
    /// (wirkt nach Neustart).
    var isAgentStatusSoftPulseEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentStatusSoftPulseEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentStatusSoftPulseEnabled) }
    }

    /// „Advanced agent features" (LR-AU-031): Hintergrund-Agent, Claude Agent
    /// View, Sub-Agent-Bibliothek und Terminal im „+"-Menü. Default AUS für
    /// Neuinstallationen; für Bestandsnutzer setzt `AgentAdvancedFeatures
    /// .resolveAtLaunch` beim ersten Start mit diesem Stand einmalig AN. UI:
    /// Schalter in den Agent-Chats-Einstellungen (Schlüssel
    /// `agentAdvancedFeaturesEnabled`).
    var agentAdvancedFeaturesEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.agentAdvancedFeaturesEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentAdvancedFeaturesEnabled) }
    }

    /// `true`, sobald der Schalter einmal bestimmt oder vom Nutzer gesetzt wurde.
    var hasAgentAdvancedFeaturesDecision: Bool {
        defaults.object(forKey: Keys.agentAdvancedFeaturesEnabled) != nil
    }

    /// Kill-Switch für das event-getriebene Transcript-Watching (P2). Bei
    /// Problemen ohne Rebuild zurück zum reinen 1,5-s-Polling:
    /// `defaults write com.whisperm8.app agentEventDrivenWatchEnabled -bool NO`
    /// Verdichtet das Grid beim Entfernen eines Chats: die uebrigen ruecken
    /// nach, die Stufe faellt auf die kleinste passende. Aus heisst: das Loch
    /// bleibt stehen und die Stufe auch — die feste Position ueberlebt dann
    /// jedes Entfernen.
    /// `defaults write com.whisperm8.app gridAutoCompactEnabled -bool NO`
    var isGridAutoCompactEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.gridAutoCompactEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.gridAutoCompactEnabled) }
    }

    /// Claude-Chat-Status aus Claudes eigener Registry
    /// (`<config>/sessions/<pid>.json`) statt aus Hooks + Transcript-Heuristik
    /// (Plan claude-status-aus-registry.md). Aus = alter Weg: voller Hook-Satz
    /// für NEU gestartete Chats, Status aus Hooks und Transcript.
    /// `defaults write com.whisperm8.app claudeRegistryStatusEnabled -bool NO`
    var isClaudeRegistryStatusEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudeRegistryStatusEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeRegistryStatusEnabled) }
    }

    /// Fester Name je Claude-Chat (`claude --name`, WM8-85). Aus = Chats starten
    /// wieder ohne Namen, etwa wenn eine Claude-Version die Option anders
    /// behandelt. `defaults write com.whisperm8.app claudeNativeNameEnabled -bool NO`
    var isClaudeNativeNameEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudeNativeNameEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeNativeNameEnabled) }
    }

    /// Doppelstart-Sperre für Codex (`CodexSessionRunningGuard`). Aus = Codex
    /// setzt wieder ohne Prüfung fort — für den Fall, dass eine künftige
    /// Codex-Version einen langlebigen Prozess mit `resume <id>` hält und
    /// damit jedes Fortsetzen sperren würde.
    /// `defaults write com.whisperm8.app codexStartGuardEnabled -bool NO`
    var isCodexStartGuardEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.codexStartGuardEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexStartGuardEnabled) }
    }

    /// Gemeinsames Auto-Memory: Chats von Zusatzprofilen bekommen per
    /// `autoMemoryDirectory` das Memory von `main` (Plan
    /// claude-account-switch-ohne-stopp.md, Slice 1). Aus = jedes Profil nutzt
    /// wieder sein eigenes Memory, dessen Bestand unberührt geblieben ist;
    /// wirkt für NEU gestartete Sessions.
    /// `defaults write com.whisperm8.app claudeSharedMemoryEnabled -bool NO`
    var isClaudeSharedMemoryEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudeSharedMemoryEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeSharedMemoryEnabled) }
    }

    /// Labs „Antigravity-Chats“ (Plan antigravity-chat.md), ab Werk aus. An =
    /// „Neuer Antigravity-Chat“ im Plus-Menü startet Googles `agy` im Tab.
    /// Aus = kein neuer Antigravity-Chat; bestehende bleiben sichtbar und
    /// lassen sich öffnen (Entscheidung 28.11.2026).
    var isAntigravityChatsEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.antigravityChatsEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.antigravityChatsEnabled) }
    }

    /// Labs „Neustart ohne Chatverlust“ (Plan neustart-ohne-chatverlust.md),
    /// ab Werk aus. Bisher wirkt er nur auf den GPT-Router: an = Router als
    /// eigener Dienst `gpt-router` samt Proxy-Register, ab dem nächsten
    /// App-Start. Aus = Router in der App wie bisher. Den UI-Schalter bringt
    /// Paket 4 (Abgabe und Übernahme der Chats).
    /// `defaults write com.whisperm8.app restartKeepsChatsEnabled -bool YES`
    var isRestartKeepsChatsEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.restartKeepsChatsEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.restartKeepsChatsEnabled) }
    }

    /// Labs „Tickets“: Ansicht mit Board und Backlog aus dem Ticket-System im
    /// Chats-Fenster, ab Werk aus. Nur an liest die App dort; geschrieben wird
    /// ausschließlich über `whisperm8 tickets`. Schalter in Einstellungen › Tickets.
    /// `defaults write com.whisperm8.app ticketBoardEnabled -bool YES`
    var isTicketBoardEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.ticketBoardEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.ticketBoardEnabled) }
    }

    /// Ob die rechte Spalte der Agent-Chats zuletzt offen war (WM8-145):
    /// Startwert für jedes neue Fenster, auch nach einem Neustart. Setzt der
    /// Knopf in der Titelzone oder ein Klick auf eine Ticket-Marke.
    var isChatSidePanelOpen: Bool {
        get { boolWithDefault(false, forKey: Keys.chatSidePanelOpen) }
        nonmutating set { defaults.set(newValue, forKey: Keys.chatSidePanelOpen) }
    }

    /// Wohin Linear-Links gehen (WM8-132): Ticket-Board, Linear-App oder Browser,
    /// ab Werk Board. Auswahl in Einstellungen › Tickets.
    var linearLinkTarget: LinearLinkTarget {
        get { LinearLinkTarget(stored: defaults.string(forKey: Keys.linearLinkTarget)) }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Keys.linearLinkTarget) }
    }

    /// Labs „Geplante Aufgaben“ (WM8-110): wiederkehrende `claude -p`-Läufe,
    /// gestartet von der laufenden App. Ab Werk aus; aus = kein Zeitgeber, kein
    /// Start, `whisperm8 schedule` ändert nichts. Schalter in Einstellungen › Labs.
    /// `defaults write com.whisperm8.app scheduledTasksEnabled -bool YES`
    var isScheduledTasksEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.scheduledTasksEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.scheduledTasksEnabled) }
    }

    /// MCP-Server beim App-Start über alle Claude-Konten angleichen (nur
    /// ergänzen, per `claude mcp add-json -s user`). Default aus — für neue
    /// Nutzer soll nichts ungefragt in ihre Konten geschrieben werden.
    /// `defaults write com.whisperm8.app mcpAutoSyncEnabled -bool YES`
    var isMCPAutoSyncEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.mcpAutoSyncEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.mcpAutoSyncEnabled) }
    }

    /// Server, die nie über Konten verteilt werden (z. B. kontogebundene).
    var mcpSyncExcludedServers: [String] {
        get { defaults.stringArray(forKey: Keys.mcpSyncExcludedServers) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Keys.mcpSyncExcludedServers) }
    }

    /// Vorwarnung, bevor der Login eines Claude-Kontos sein festes Enddatum
    /// erreicht: Mitteilung und Markierung am Claude-Symbol der Seitenleiste.
    /// Schalter auf der Seite „Accounts“.
    var isClaudeLoginExpiryWarningEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudeLoginExpiryWarningEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeLoginExpiryWarningEnabled) }
    }

    /// Wofür schon gewarnt wurde: Profil → „<Enddatum>:<Stufe>“. Verhindert,
    /// dass dieselbe Frist bei jedem Prüflauf erneut gemeldet wird.
    var claudeLoginExpiryNotifiedMarkers: [String: String] {
        get { defaults.dictionary(forKey: Keys.claudeLoginExpiryNotifiedMarkers) as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeLoginExpiryNotifiedMarkers) }
    }

    /// `chats send` erreicht arbeitende Claude-Chats sofort (`InstantDelivery`). Ohne
    /// Schalter in der Oberfläche; Notbremse ist `whisperm8 chats delivery queue`.
    var isInstantDeliveryEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.instantDeliveryEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.instantDeliveryEnabled) }
    }

    /// Gilt sie nur für einen Chat (zum Ausprobieren)? Dessen ID; `nil` = für alle.
    /// Ein unlesbarer Wert bleibt stehen und passt auf keinen Chat.
    var instantDeliveryOnly: String? {
        get { defaults.string(forKey: Keys.instantDeliveryOnly) }
        nonmutating set { defaults.set(newValue, forKey: Keys.instantDeliveryOnly) }
    }

    /// Fingerabdruck (Pfad und Inhalt) der `keybindings.json`, in der die App ihre
    /// Tastenfolge selbst angelegt hat. Passt er nicht mehr, gehört ihr dort nichts.
    var instantDeliveryKeyFile: String? {
        get { defaults.string(forKey: Keys.instantDeliveryKeyFile) }
        nonmutating set { defaults.set(newValue, forKey: Keys.instantDeliveryKeyFile) }
    }

    /// Chats der Claude-Desktop-App und in WhisperM8 schreiben sich direkt
    /// (`DesktopInbox`). Abschalten: `whisperm8 chats desktop off`.
    var isDesktopMessagingEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.desktopMessagingEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.desktopMessagingEnabled) }
    }

    /// Kontowechsel ohne Stoppen: laufende Chats wechseln selbst — ruhende
    /// sofort (anhalten, umziehen, im Tab neu starten), arbeitende nach dem
    /// Turn (Plan claude-account-switch-ohne-stopp.md, Slice 2). Aus = laufende
    /// Chats werden beim Kontowechsel wie früher übersprungen.
    /// `defaults write com.whisperm8.app accountSwitchAfterTurnEnabled -bool NO`
    var isAccountSwitchAfterTurnEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.accountSwitchAfterTurnEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.accountSwitchAfterTurnEnabled) }
    }

    /// Merker der einmaligen Memory-Zusammenführung nach `main`
    /// (`ClaudeMemoryMigration.runOnceIfNeeded`).
    var claudeSharedMemoryMigrationDone: Bool {
        get { defaults.bool(forKey: Keys.claudeSharedMemoryMigrationDone) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeSharedMemoryMigrationDone) }
    }

    /// Jarvis-Board (`whisperm8 chats board`): Aus = Handeln-Befehle antworten
    /// mit Fehlermeldung, Lesen liefert ein leeres Board. Die CLI liest den
    /// Schalter über `JarvisBoardSettings` (feste App-Domain).
    /// `defaults write com.whisperm8.app jarvisBoardEnabled -bool NO`
    var isJarvisBoardEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.jarvisBoardEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.jarvisBoardEnabled) }
    }

    /// Jarvis-Notizen (Karte am Kachelkopf im Grid, Daten aus dem Board):
    /// Aus = keine Karten, kein Schalter; das Board selbst bleibt unberührt.
    /// `defaults write com.whisperm8.app jarvisNotesEnabled -bool NO`
    var isJarvisNotesEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.jarvisNotesEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.jarvisNotesEnabled) }
    }

    /// Tasks der Claude-Chats (TaskCreate/TaskUpdate) in der Notiz-Karte am
    /// Kachelkopf, auch ohne Jarvis: Aus = keine Tasks in Karte und Pfeil.
    /// `defaults write com.whisperm8.app agentChatTasksInNotesEnabled -bool NO`
    var isAgentChatTasksInNotesEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentChatTasksInNotesEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentChatTasksInNotesEnabled) }
    }

    /// Schalter „Notizen auf/zu“ in der Workspace-Leiste: Standard für alle
    /// Notiz-Karten, App-weit. Gelesen per `@AppStorage` in den Ansichten.
    var jarvisNotesDefaultOpen: Bool {
        get { boolWithDefault(true, forKey: Keys.jarvisNotesDefaultOpen) }
        nonmutating set { defaults.set(newValue, forKey: Keys.jarvisNotesDefaultOpen) }
    }

    /// Gesprochene Ansagen (`whisperm8 speak`, Skill `whisperm8:callout`):
    /// Aus = die App lehnt jede Ansage ab, der Stumm-Schalter verschwindet aus
    /// der Menüleiste.
    /// `defaults write com.whisperm8.app speechCalloutsEnabled -bool NO`
    var isSpeechCalloutsEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.speechCalloutsEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.speechCalloutsEnabled) }
    }

    /// Stumm-Schalter der Menüleiste: Ansagen werden angenommen, aber nicht
    /// gesprochen (die Mod meldet „stumm“).
    var isSpeechCalloutsMuted: Bool {
        get { defaults.bool(forKey: Keys.speechCalloutsMuted) }
        nonmutating set { defaults.set(newValue, forKey: Keys.speechCalloutsMuted) }
    }

    /// Stimme für Ansagen (`AVSpeechSynthesisVoice.identifier`); leer = beste
    /// installierte deutsche Stimme.
    /// `defaults write com.whisperm8.app speechCalloutVoiceIdentifier com.apple.voice.premium.de-DE.Anna`
    var speechCalloutVoiceIdentifier: String? {
        get { defaults.string(forKey: Keys.speechCalloutVoiceIdentifier).flatMap { $0.isEmpty ? nil : $0 } }
        nonmutating set { setOptionalString(newValue, forKey: Keys.speechCalloutVoiceIdentifier) }
    }

    // MARK: Controller

    /// Notbremse für die Controller-Steuerung: Aus = kein Zugriff auf das
    /// GameController-Framework, der Nutzer-Schalter wirkt nicht.
    /// `defaults write com.whisperm8.app controllerFeatureEnabled -bool NO`
    var isControllerFeatureEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerFeatureEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerFeatureEnabled) }
    }

    /// Nutzer-Schalter (Einstellungen › Controller). Standard: aus — ein
    /// Gamepad, das zum Spielen verbunden ist, soll die App nicht ungefragt
    /// steuern.
    var isControllerEnabled: Bool {
        get { defaults.bool(forKey: Keys.controllerEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerEnabled) }
    }

    /// Diktat und Zwischenablage-Verlauf auch, wenn ein anderes Programm vorne
    /// ist. Standard: aus (in fast jedem Spiel ist R2 Gas oder Schuss).
    var isControllerBackgroundEnabled: Bool {
        get { defaults.bool(forKey: Keys.controllerBackgroundEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerBackgroundEnabled) }
    }

    /// Ist ein anderes Programm vorne, holt jede Eingabe am Controller (außer
    /// R2 und Touchpad) das Agent-Chats-Fenster nach vorn. Wirkt nur mit
    /// `isControllerBackgroundEnabled`. Standard: an.
    var isControllerWakeOnInputEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerWakeOnInputEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerWakeOnInputEnabled) }
    }

    var isControllerHapticsEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerHapticsEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerHapticsEnabled) }
    }

    var isControllerLightEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerLightEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerLightEnabled) }
    }

    /// Dynamic Island per Tastatur (⌥Tab, WM8-104): unabhängig von der
    /// Controller-Steuerung. Standard: an. Aus: ⌥Tab verhält sich wie vorher.
    var isKeyboardIslandEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.keyboardIslandEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.keyboardIslandEnabled) }
    }

    /// Legende am unteren Rand des Agent-Chats-Fensters. Standard: an.
    var isControllerLegendEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerLegendEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerLegendEnabled) }
    }

    /// Notbremse für das Lesen der Paddles und des Xbox-Knopfs über rohes HID
    /// (Xbox Elite). Aus: kein `IOHIDManager`, Paddles wirken als die
    /// Gesichtstasten ihres Controller-Profils.
    /// `defaults write com.whisperm8.app controllerPaddleHIDEnabled -bool NO`
    var isControllerPaddleHIDEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.controllerPaddleHIDEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerPaddleHIDEnabled) }
    }

    /// Belegung der vier Paddles (Rohwerte von `ControllerPaddleBinding`);
    /// fehlende oder unbekannte Werte gelten als Standard des Paddles.
    var paddleBindings: ControllerPaddleBindings {
        ControllerPaddleBindings(rawValues: { defaults.string(forKey: $0.preferenceKey) })
    }

    /// Einmal-Merker: Hinweis „Controller erkannt, Steuerung ist aus“ gezeigt.
    var controllerConnectHintShown: Bool {
        get { defaults.bool(forKey: Keys.controllerConnectHintShown) }
        nonmutating set { defaults.set(newValue, forKey: Keys.controllerConnectHintShown) }
    }

    // MARK: Vereinte Pille

    /// Notbremse für die vereinte Pille (Diktat und Chat-Status in einer
    /// Pille, ohne Notch oben mittig, mit Notch an der Notch). Aus = die
    /// getrennte Diktat-Pille und Status-Pille wie vor dem 12.11.2026.
    /// `defaults write com.whisperm8.app unifiedPillEnabled -bool NO`
    var isUnifiedPillEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.unifiedPillEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.unifiedPillEnabled) }
    }

    // MARK: Notch-Status

    /// Notbremse für die Statusanzeige an der Notch: Aus = kein Fenster, keine
    /// Beobachter, der Nutzer-Schalter wirkt nicht.
    /// `defaults write com.whisperm8.app notchStatusFeatureEnabled -bool NO`
    var isNotchStatusFeatureEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.notchStatusFeatureEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusFeatureEnabled) }
    }

    /// Nutzer-Schalter (Einstellungen, Menüleiste, Hotkey). Standard: an.
    var isNotchStatusEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.notchStatusEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusEnabled) }
    }

    /// Bildschirm der Anzeige: `auto` (eingebauter mit Notch, sonst Hauptbildschirm),
    /// `builtIn` oder `main`.
    var notchStatusScreenRaw: String {
        get { defaults.string(forKey: Keys.notchStatusScreen) ?? "auto" }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusScreen) }
    }

    /// Fenster aus Bildschirmaufnahmen und Screen-Sharing ausnehmen. Standard: an.
    var isNotchStatusHiddenFromCapture: Bool {
        get { boolWithDefault(true, forKey: Keys.notchStatusHideFromCapture) }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusHideFromCapture) }
    }

    /// Frisch fertige Chats anzeigen (Zähler, Liste, kurze Verbreiterung). Standard: an.
    var isNotchStatusShowingFreshDone: Bool {
        get { boolWithDefault(true, forKey: Keys.notchStatusShowFreshDone) }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusShowFreshDone) }
    }

    /// Liste auch beim Darüberfahren aufklappen (zusätzlich zum Klick). Standard: aus.
    var isNotchStatusExpandingOnHover: Bool {
        get { defaults.bool(forKey: Keys.notchStatusExpandOnHover) }
        nonmutating set { defaults.set(newValue, forKey: Keys.notchStatusExpandOnHover) }
    }

    /// Vereinte Pille auch ohne Notch tiefschwarz statt im dunklen Glas, in
    /// allen Zuständen (`PillAppearance`). Standard: aus.
    var isPillSolidBlackEnabled: Bool {
        get { defaults.bool(forKey: Keys.pillSolidBlackEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.pillSolidBlackEnabled) }
    }

    /// Gemerkte Lage der Pille je Bildschirm ohne Notch (mit der Maus
    /// verschoben). Schlüssel ist die feste Display-UUID, nicht die Nummer
    /// des Bildschirms. Leer: überall oben mittig. Zurücksetzen über den
    /// Knopf in den Einstellungen oder einen Doppelklick auf die Pille.
    var notchPillPositions: [String: NotchPillPosition] {
        get {
            guard let data = defaults.data(forKey: Keys.notchPillPositions) else { return [:] }
            return (try? JSONDecoder().decode([String: NotchPillPosition].self, from: data)) ?? [:]
        }
        nonmutating set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Keys.notchPillPositions)
            } else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.notchPillPositions)
            }
        }
    }

    /// Claude-Code-Plugin `whisperm8` (Skills + Jarvis-Board-Mod): Die App legt
    /// es beim Start unter Application Support ab und gibt es jeder
    /// Claude-Session per `CLAUDE_CODE_PLUGIN_DIRS` mit. Aus = keine Variable,
    /// kein Ablegen, keine Migration; die Skills lassen sich dann wieder über
    /// die Settings nach `~/.claude/skills` installieren. Wirkt für NEU
    /// gestartete Sessions.
    /// `defaults write com.whisperm8.app claudePluginEnabled -bool NO`
    var isClaudePluginEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudePluginEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudePluginEnabled) }
    }

    /// Einmal-Flag: Die losen Skill-Kopien in `~/.claude/skills` wurden beim
    /// ersten Start mit Plugin weggeräumt (gesichert, nicht gelöscht). Danach
    /// nie wieder — wer einen Skill per Settings neu installiert, behält ihn.
    var claudePluginSkillMigrationDone: Bool {
        get { defaults.bool(forKey: Keys.claudePluginSkillMigrationDone) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudePluginSkillMigrationDone) }
    }

    var isAgentEventDrivenWatchEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentEventDrivenWatchEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentEventDrivenWatchEnabled) }
    }

    /// Kill-Switch fuer den Account-Default neuer Claude-Chats: an heisst,
    /// eine neue Session ohne ausdrueckliche Profilangabe uebernimmt das in
    /// den Einstellungen aktive Account-Profil. Aus stellt das alte Verhalten
    /// her (alles Neue startet im Haupt-Account). Eine AUSDRUECKLICHE Angabe
    /// (`chats new --account`) bleibt in beiden Stellungen wirksam.
    /// `defaults write com.whisperm8.app chatsNewProfileDefaultEnabled -bool NO`
    var isChatsNewProfileDefaultEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.chatsNewProfileDefaultEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.chatsNewProfileDefaultEnabled) }
    }

    /// Kill-Switch fuer den Mehrfach-Kontowechsel (Auswahl → anderer Account).
    /// Aus blendet nur die Bulk-Aktion aus; der Einzel-Umzug bleibt nutzbar.
    /// `defaults write com.whisperm8.app accountBulkMoveEnabled -bool NO`
    var isAccountBulkMoveEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.accountBulkMoveEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.accountBulkMoveEnabled) }
    }

    /// Kill-Switch fuer die ChatGPT-Konto-Profile des GPT-Backends (mehrere
    /// Konten, je eigener Proxy-Store unter `~/.gpt-profiles/<name>`). Aus
    /// stellt das alte Verhalten her: ein Proxy, ein Konto (der Default-Store),
    /// Profil-Stempel an Sessions werden beim Launch ignoriert.
    /// `defaults write com.whisperm8.app gptAccountProfilesEnabled -bool NO`
    var isGPTAccountProfilesEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.gptAccountProfilesEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.gptAccountProfilesEnabled) }
    }

    /// Kill-Switch fuer das lokale Router-Token (LR-GPT-001). An (Default):
    /// GPT-Requests an den Router brauchen das beim Chat-Start gesetzte Token.
    /// `defaults write com.whisperm8.app gptRouterAuthEnabled -bool NO`
    var isGPTRouterAuthEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.gptRouterAuthEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.gptRouterAuthEnabled) }
    }

    /// Kill-Switch für den Transkriptions-Anbieter „ChatGPT-Abo (GPT-Backend)".
    /// An (Default) heißt nur: der Anbieter ist wählbar und selbst gestartete
    /// GPT-Proxys bekommen `CCP_CODEX_TRANSCRIPTIONS_API=1` — ausgewählt ist er
    /// erst, wenn der Nutzer ihn wählt. Aus blendet ihn aus allen Pickern aus,
    /// `TranscriptionSettings.loadProvider()` liefert dann Groq (der gespeicherte
    /// Wert bleibt erhalten), Proxys starten ohne Flag und der Orphan-Guard
    /// prüft die Transkriptions-Route nicht mehr.
    /// `defaults write com.whisperm8.app chatGPTTranscriptionEnabled -bool NO`
    var isChatGPTTranscriptionEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.chatGPTTranscriptionEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.chatGPTTranscriptionEnabled) }
    }

    /// Diktat-Nacharbeit der reinen Textmodi über das GPT-Backend statt über
    /// die Codex-CLI (Einstellungen → AI-Output → Konto). Greift nur, wenn das
    /// GPT-Backend an ist; Modi mit Projektzugriff laufen immer über Codex, und
    /// jeder Fehler des Backends fällt auf die Codex-CLI zurück.
    var isDictationGPTBackendPostProcessingEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.dictationGPTBackendPostProcessing) }
        nonmutating set { defaults.set(newValue, forKey: Keys.dictationGPTBackendPostProcessing) }
    }

    /// Debug-Steuerkanal (`whisperm8 debug …`, Doku docs/features/ui-testing.md):
    /// Zustand lesen, Fenster öffnen und fotografieren, Diktat mit Audiodatei.
    /// Default AUS — ein Fenster-Foto zeigt auch Chat-Inhalte, ein Diktat
    /// schickt Audio an den Anbieter. Der Socket lässt ohnehin nur denselben
    /// Benutzer herein; der Schalter ist die zweite Hürde. Wirkt sofort.
    /// `defaults write com.whisperm8.app debugControlEnabled -bool YES`
    var isDebugControlEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.debugControlEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.debugControlEnabled) }
    }

    /// Kill-Switch für die Retention der CLI-Subagent-Spiegel. Aus heißt: die
    /// verwaisten Einträge bleiben für immer in der Sidebar stehen (der
    /// Zustand vor 2026-08-01):
    /// `defaults write com.whisperm8.app subagentJobRetentionEnabled -bool NO`
    var isSubagentJobRetentionEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.subagentJobRetentionEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.subagentJobRetentionEnabled) }
    }

    /// Kill-Switch für die Wiederaufnahme nach einem Absturz
    /// (`AgentCrashRecovery`). Aus heißt: nach einem unsauberen Ende bleiben
    /// die zuvor laufenden Chats gestoppt, bis man sie selbst anstößt:
    /// `defaults write com.whisperm8.app agentCrashRecoveryEnabled -bool NO`
    var isAgentCrashRecoveryEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentCrashRecoveryEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentCrashRecoveryEnabled) }
    }

    /// Aufbewahrungsdauer abgeschlossener Subagent-Jobs in Tagen. 0 oder
    /// negativ = Default (7). Anpassbar ohne Rebuild:
    /// `defaults write com.whisperm8.app subagentJobRetentionDays -int 30`
    var subagentJobRetentionMaxAge: TimeInterval {
        let days = defaults.integer(forKey: Keys.subagentJobRetentionDays)
        guard days > 0 else { return SubagentJobRetentionPolicy.defaultMaxAge }
        return TimeInterval(days) * 24 * 60 * 60
    }

    /// Einmalige Altlasten-Bereinigung: Vor Einführung der Retention
    /// (2026-08-01) sammelten sich Jahrgänge verwaister Subagent-Spiegel an,
    /// die auch die Frist nicht mehr rechtfertigt — der erste Lauf räumt
    /// deshalb ALLE verwaisten Einträge ab, unabhängig vom Alter. Danach
    /// gilt die normale Frist. Erneut auslösen:
    /// `defaults delete com.whisperm8.app subagentJobRetentionInitialPurgeDone`
    var hasCompletedSubagentRetentionInitialPurge: Bool {
        get { defaults.bool(forKey: Keys.subagentJobRetentionInitialPurgeDone) }
        nonmutating set { defaults.set(newValue, forKey: Keys.subagentJobRetentionInitialPurgeDone) }
    }

    // MARK: - Voice Gate (Codewort-Steuerung der Codex-Sprachsitzung)

    /// Opt-in, Default AUS. Schaltet den mithoerenden On-Device-Listener frei:
    /// `defaults write com.whisperm8.app codexVoiceGateEnabled -bool YES`
    var isCodexVoiceGateEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.codexVoiceGateEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateEnabled) }
    }

    /// Trockenlauf, Default AN. In Phase 1 existiert ohnehin kein Code, der
    /// eine Taste drueckt — das Flag ist die Absicherung fuer Phase 2:
    /// `defaults write com.whisperm8.app codexVoiceGateDryRun -bool NO`
    var isCodexVoiceGateDryRun: Bool {
        get { boolWithDefault(true, forKey: Keys.codexVoiceGateDryRun) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateDryRun) }
    }

    /// Kurzer Ton, wenn das Codewort greift. Im Trockenlauf wichtig: nur so
    /// faellt im Moment des Geschehens auf, dass es ausgeloest haette.
    var isCodexVoiceGateSoundEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.codexVoiceGateSoundEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateSoundEnabled) }
    }

    var codexVoiceGateSoundName: String {
        get { defaults.string(forKey: Keys.codexVoiceGateSoundName) ?? "Tink" }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateSoundName) }
    }

    /// Traegerwort. Leer oder nur Leerzeichen faellt auf den Default zurueck —
    /// ein leeres Vokabular wuerde entweder nie oder staendig ausloesen.
    var codexVoiceGateCarrier: String {
        get { nonEmpty(Keys.codexVoiceGateCarrier, default: VoiceGateVocabulary.default.carrier) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateCarrier) }
    }

    var codexVoiceGateMuteWord: String {
        get { nonEmpty(Keys.codexVoiceGateMuteWord, default: VoiceGateVocabulary.default.muteCommand) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateMuteWord) }
    }

    var codexVoiceGateUnmuteWord: String {
        get { nonEmpty(Keys.codexVoiceGateUnmuteWord, default: VoiceGateVocabulary.default.unmuteCommand) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateUnmuteWord) }
    }

    /// Schreibt die ERKANNTEN WÖRTER ins Log — nur zur Fehlersuche, Default aus.
    /// Ohne das ist bei „mein Codewort greift nicht" nicht unterscheidbar, ob
    /// der Erkenner etwas anderes verstanden hat oder die Regel zuschlug.
    var isCodexVoiceGateVerboseLoggingEnabled: Bool {
        get { boolWithDefault(false, forKey: Keys.codexVoiceGateVerboseLogging) }
        nonmutating set { defaults.set(newValue, forKey: Keys.codexVoiceGateVerboseLogging) }
    }

    private func nonEmpty(_ key: String, default fallback: String) -> String {
        let raw = (defaults.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? fallback : raw
    }

    /// Escape-Hatch für Drag & Drop in der Agent-Chats-Sidebar. Der Mai-2026
    /// Scroll-Haenger (`.draggable` + `LazyVStack`, gefixt in 60ca683) ist
    /// durch den nicht-lazy `VStack` behoben — falls er in anderer Form
    /// wieder auftaucht, laesst sich das Drag-Feature ohne Rebuild abschalten:
    /// `defaults write com.whisperm8.app agentSidebarDragEnabled -bool NO`
    var isAgentSidebarDragEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentSidebarDragEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentSidebarDragEnabled) }
    }

    /// Spielt einen kurzen Ton, sobald ein Agent seinen Turn beendet
    /// (`Stop`-Hook). Default an; abschaltbar in den Einstellungen oder via
    /// `defaults write com.whisperm8.app agentStopSoundEnabled -bool NO`.
    var isAgentStopSoundEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentStopSoundEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentStopSoundEnabled) }
    }

    /// Name des System-Sounds für den Agent-Fertig-Ton (Dateien aus
    /// `/System/Library/Sounds`). Default „Glass" — das bisherige, fest
    /// verdrahtete Verhalten.
    var agentStopSoundName: String {
        get { defaults.string(forKey: Keys.agentStopSoundName) ?? "Glass" }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentStopSoundName) }
    }

    /// Master-Schalter für die Claude-Code-Hook-Bridge (`--settings`-Injection).
    /// Normale Chats bekommen nur noch die Bindungs- und Lebenszyklus-Hooks,
    /// ihr Status kommt aus Claudes Registry. Aus → Launch ohne Hook-Args: keine
    /// automatische Bindung an die Claude-Session-ID, Hintergrund-Agenten ohne
    /// Live-Status, ohne Registry nur noch der Transcript-Watcher.
    var isClaudeHooksEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.claudeHooksEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.claudeHooksEnabled) }
    }

    /// macOS-Notification, wenn ein Agent seinen Turn beendet. Bewusst auch
    /// bei App im Vordergrund (willPresent zeigt Banner).
    var isAgentStopNotificationEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentStopNotificationEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentStopNotificationEnabled) }
    }

    /// macOS-Notification, wenn ein Agent auf eine User-Entscheidung wartet
    /// (Permission-Dialog, Frage, Plan-Freigabe).
    var isAgentAwaitingNotificationEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.agentAwaitingNotificationEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.agentAwaitingNotificationEnabled) }
    }

    /// Ruhe-Stufe des Glocken-Schalters in der Sidebar — überlagert Fertig-Ton,
    /// Mitteilungen, Terminal-Glocke und Voice-Callouts, ohne deren Schalter zu
    /// ändern (siehe `AgentAlertLevel`). Default `.all` = keine Überlagerung.
    var agentAlertLevel: AgentAlertLevel {
        get { defaults.string(forKey: Keys.agentAlertLevel).flatMap(AgentAlertLevel.init(rawValue:)) ?? .all }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Keys.agentAlertLevel) }
    }

    /// Stufe 1 des Wach-Knopfs: am Strom wach, solange ein Chat arbeitet
    /// (`StayAwakeController`). Stufe 2 („Immer“) wird nie gespeichert.
    var stayAwakeWhileWorking: Bool {
        get { defaults.bool(forKey: Keys.stayAwakeWhileWorking) }
        nonmutating set { defaults.set(newValue, forKey: Keys.stayAwakeWhileWorking) }
    }

    /// Solange die App den Mac wach hält, geht der Bildschirm aus, wenn ihn
    /// niemand braucht (`DisplayOffPolicy`, WM8-186). Ab Werk an.
    var isStayAwakeDisplayOffEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.stayAwakeDisplayOffEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.stayAwakeDisplayOffEnabled) }
    }

    /// Automatischer Update-Check gegen die GitHub-Releases (Start + 24 h).
    /// Kill-Switch ohne Rebuild:
    /// `defaults write com.whisperm8.app updateCheckEnabled -bool NO`
    var isUpdateCheckEnabled: Bool {
        get { boolWithDefault(true, forKey: Keys.updateCheckEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Keys.updateCheckEnabled) }
    }

    func objectExists(for key: String) -> Bool {
        defaults.object(forKey: key) != nil
    }

    func removeObject(for key: String) {
        defaults.removeObject(forKey: key)
    }

    func double(for key: String) -> Double {
        defaults.double(forKey: key)
    }

    func set(_ value: Double, for key: String) {
        defaults.set(value, forKey: key)
    }

    private func boolWithDefault(_ defaultValue: Bool, forKey key: String) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    private func setOptionalString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Bestandsnutzer hatten implizit „de" (alter Default) — das bleibt ihr Wert. Erkennbar
    /// am schon gespeicherten Anbieter; frische Installationen folgen der Systemsprache.
    /// Einmalig, damit eine spätere Änderung der Systemsprache nichts umschaltet.
    private func migrateLanguageDefaultIfNeeded() {
        guard defaults.bool(forKey: Keys.didMigrateLanguageDefault) == false else { return }
        if defaults.string(forKey: Keys.language) == nil,
           defaults.string(forKey: Keys.selectedProvider) != nil {
            defaults.set("de", forKey: Keys.language)
        }
        defaults.set(true, forKey: Keys.didMigrateLanguageDefault)
    }

    private func migrateScreenshotLimitDefaultIfNeeded() {
        guard defaults.bool(forKey: Keys.didMigrateMaxScreenshotsPerRecordingTo20) == false else {
            return
        }

        let value = defaults.integer(forKey: Keys.maxScreenshotsPerRecording)
        if value <= 0 || value == 3 {
            defaults.set(Self.defaultMaxScreenshotsPerRecording, forKey: Keys.maxScreenshotsPerRecording)
        } else if value > Self.maximumScreenshotsPerRecording {
            defaults.set(Self.maximumScreenshotsPerRecording, forKey: Keys.maxScreenshotsPerRecording)
        }
        defaults.set(true, forKey: Keys.didMigrateMaxScreenshotsPerRecordingTo20)
    }
}

enum PreferenceKeys {
    static let selectedProvider = "selectedProvider"
    static let selectedModel = "selectedModel"
    static let usageProfile = "usageProfile"
    static let language = "language"
    static let didMigrateLanguageDefault = "didMigrateLanguageDefault"
    static let autoPasteEnabled = "autoPasteEnabled"
    static let audioDuckingEnabled = "audioDuckingEnabled"
    static let audioDuckingFactor = "audioDuckingFactor"
    static let audioDuckingPendingRestores = "audioDuckingPendingRestores"
    static let overlayStyle = "overlayStyle"
    static let overlayPositionX = "overlayPositionX"
    static let overlayPositionY = "overlayPositionY"
    static let selectedAudioDeviceUID = "selectedAudioDeviceUID"
    static let audioInputGuardEnabled = "audioInputGuardEnabled"
    static let debugFileLoggingEnabled = "debugFileLoggingEnabled"
    static let defaultOutputModeID = "defaultOutputModeID"
    static let lastSelectedOutputModeID = "lastSelectedOutputModeID"
    static let fallbackToRawOnProcessingError = "fallbackToRawOnProcessingError"
    static let showModePickerInMiniOverlay = "showModePickerInMiniOverlay"
    static let showConfirmButtonInOverlay = "showConfirmButtonInOverlay"
    static let selectedContextCaptureEnabled = "selectedContextCaptureEnabled"
    static let visualContextCaptureEnabled = "visualContextCaptureEnabled"
    static let maxScreenshotsPerRecording = "maxScreenshotsPerRecording"
    static let didMigrateMaxScreenshotsPerRecordingTo20 = "didMigrateMaxScreenshotsPerRecordingTo20"
    static let maxScreenRecordingDuration = "maxScreenRecordingDuration"
    static let deleteContextFilesAfterProcessing = "deleteContextFilesAfterProcessing"
    static let regieChatModel = "regieChatModel"
    static let regieChatEffort = "regieChatEffort"
    static let regieChatTier = "regieChatTier"
    static let regieTabsVisible = "regieTabsVisible"
    static let codexPostProcessingModel = "codexPostProcessingModel"
    static let codexReasoningEffort = "codexReasoningEffort"
    static let codexServiceTier = "codexServiceTier"
    static let codexVisualInputMode = "codexVisualInputMode"
    static let agentDefaultProjectPath = "agentDefaultProjectPath"
    static let defaultAgentProvider = "defaultAgentProvider"
    static let isAutoChatRenameEnabled = "isAutoChatRenameEnabled"
    static let isTabSwipeEnabled = "isTabSwipeEnabled"
    static let tabCloseRunningNoticeShown = "tabCloseRunningNoticeShown"
    static let isAutoSummaryEnabled = "isAutoSummaryEnabled"
    static let summaryStartupReconciliationEnabled = "summaryStartupReconciliationEnabled"
    static let isTerminalBellEnabled = "isTerminalBellEnabled"
    static let codexExtraArguments = "codexExtraArguments"
    static let claudeExtraArguments = "claudeExtraArguments"
    static let antigravityExtraArguments = "antigravityExtraArguments"
    static let antigravityChatsEnabled = "antigravityChatsEnabled"
    static let claudeGPTBackendEnabled = "claudeGPTBackendEnabled"
    static let agentAdvancedFeaturesEnabled = "agentAdvancedFeaturesEnabled"
    static let claudeGPTBackendPort = "claudeGPTBackendPort"
    static let claudeGPTRouterPort = "claudeGPTRouterPort"
    static let claudeGPTBackendDefaultModel = "claudeGPTBackendDefaultModel"
    static let claudeGPTPickerModel = "claudeGPTPickerModel"
    static let claudeGPTFastModeEnabled = "claudeGPTFastModeEnabled"
    static let claudeGPTSubagentModel = "claudeGPTSubagentModel"
    static let claudeGPTAutoCompactWindow = "claudeGPTAutoCompactWindow"
    static let appearanceOverride = "appearanceOverride"
    static let agentSidebarDragEnabled = "agentSidebarDragEnabled"
    static let agentTabGroupingEnabled = "agentTabGroupingEnabled"
    static let agentEventDrivenWatchEnabled = "agentEventDrivenWatchEnabled"
    static let gridAutoCompactEnabled = "gridAutoCompactEnabled"
    static let claudeRegistryStatusEnabled = "claudeRegistryStatusEnabled"
    static let codexStartGuardEnabled = "codexStartGuardEnabled"
    static let claudeNativeNameEnabled = "claudeNativeNameEnabled"
    static let claudeSharedMemoryEnabled = "claudeSharedMemoryEnabled"
    static let claudeSharedMemoryMigrationDone = "claudeSharedMemoryMigrationDone"
    static let desktopMessagingEnabled = "desktopMessagingEnabled"
    static let instantDeliveryEnabled = "instantDeliveryEnabled"
    static let instantDeliveryOnly = "instantDeliveryOnly"
    static let instantDeliveryKeyFile = "instantDeliveryKeyFile"
    static let accountSwitchAfterTurnEnabled = "accountSwitchAfterTurnEnabled"
    static let restartKeepsChatsEnabled = "restartKeepsChatsEnabled"
    static let ticketBoardEnabled = "ticketBoardEnabled"
    static let linearLinkTarget = "linearLinkTarget"
    static let chatSidePanelOpen = "chatSidePanelOpen"
    static let chatFilesPictureHeight = "chatFilesPictureHeight"
    static let scheduledTasksEnabled = "scheduledTasksEnabled"
    static let mcpAutoSyncEnabled = "mcpAutoSyncEnabled"
    static let mcpSyncExcludedServers = "mcpSyncExcludedServers"
    static let claudeLoginExpiryWarningEnabled = "claudeLoginExpiryWarningEnabled"
    static let claudeLoginExpiryNotifiedMarkers = "claudeLoginExpiryNotifiedMarkers"
    static let jarvisBoardEnabled = "jarvisBoardEnabled"
    static let jarvisNotesEnabled = "jarvisNotesEnabled"
    static let jarvisNotesDefaultOpen = "jarvisNotesDefaultOpen"
    static let agentChatTasksInNotesEnabled = "agentChatTasksInNotesEnabled"
    static let speechCalloutsEnabled = "speechCalloutsEnabled"
    static let speechCalloutsMuted = "speechCalloutsMuted"
    static let speechCalloutVoiceIdentifier = "speechCalloutVoiceIdentifier"
    static let controllerFeatureEnabled = "controllerFeatureEnabled"
    static let keyboardIslandEnabled = "keyboardIslandEnabled"
    static let controllerEnabled = "controllerEnabled"
    static let controllerBackgroundEnabled = "controllerBackgroundEnabled"
    static let controllerWakeOnInputEnabled = "controllerWakeOnInputEnabled"
    static let controllerHapticsEnabled = "controllerHapticsEnabled"
    static let controllerLightEnabled = "controllerLightEnabled"
    static let controllerLegendEnabled = "controllerLegendEnabled"
    static let controllerConnectHintShown = "controllerConnectHintShown"
    static let controllerPaddleHIDEnabled = "controllerPaddleHIDEnabled"
    static let controllerPaddleUpperLeft = "controllerPaddleUpperLeft"
    static let controllerPaddleLowerLeft = "controllerPaddleLowerLeft"
    static let controllerPaddleUpperRight = "controllerPaddleUpperRight"
    static let controllerPaddleLowerRight = "controllerPaddleLowerRight"
    static let unifiedPillEnabled = "unifiedPillEnabled"
    static let notchStatusFeatureEnabled = "notchStatusFeatureEnabled"
    static let notchStatusEnabled = "notchStatusEnabled"
    static let notchStatusScreen = "notchStatusScreen"
    static let notchStatusHideFromCapture = "notchStatusHideFromCapture"
    static let notchStatusShowFreshDone = "notchStatusShowFreshDone"
    static let notchStatusExpandOnHover = "notchStatusExpandOnHover"
    static let pillSolidBlackEnabled = "pillSolidBlackEnabled"
    static let notchPillPositions = "notchPillPositions"
    static let claudePluginEnabled = "claudePluginEnabled"
    static let claudePluginSkillMigrationDone = "claudePluginSkillMigrationDone"
    static let chatsNewProfileDefaultEnabled = "chatsNewProfileDefaultEnabled"
    static let accountBulkMoveEnabled = "accountBulkMoveEnabled"
    static let gptAccountProfilesEnabled = "gptAccountProfilesEnabled"
    static let gptRouterAuthEnabled = "gptRouterAuthEnabled"
    static let chatGPTTranscriptionEnabled = "chatGPTTranscriptionEnabled"
    static let dictationGPTBackendPostProcessing = "dictationGPTBackendPostProcessing"
    static let debugControlEnabled = "debugControlEnabled"
    static let subagentJobRetentionEnabled = "subagentJobRetentionEnabled"
    static let agentCrashRecoveryEnabled = "agentCrashRecoveryEnabled"
    static let subagentJobRetentionDays = "subagentJobRetentionDays"
    static let subagentJobRetentionInitialPurgeDone = "subagentJobRetentionInitialPurgeDone"
    static let agentTerminalMetalEnabled = "agentTerminalMetalEnabled"
    static let agentPerfDetailEnabled = "agentPerfDetailEnabled"
    static let agentStatusPulseEnabled = "agentStatusPulseEnabled"
    static let agentStatusSoftPulseEnabled = "agentStatusSoftPulseEnabled"
    static let agentStopSoundEnabled = "agentStopSoundEnabled"
    static let agentStopSoundName = "agentStopSoundName"
    static let claudeHooksEnabled = "claudeHooksEnabled"
    static let claudeCLILastKnownVersion = "claudeCLILastKnownVersion"
    static let agentStopNotificationEnabled = "agentStopNotificationEnabled"
    static let agentAwaitingNotificationEnabled = "agentAwaitingNotificationEnabled"
    static let agentAlertLevel = "agentAlertLevel"
    static let stayAwakeWhileWorking = "stayAwakeWhileWorking"
    static let stayAwakeDisplayOffEnabled = "stayAwakeDisplayOffEnabled"
    static let updateCheckEnabled = "updateCheckEnabled"
    static let codexVoiceGateEnabled = "codexVoiceGateEnabled"
    static let codexVoiceGateDryRun = "codexVoiceGateDryRun"
    static let codexVoiceGateSoundEnabled = "codexVoiceGateSoundEnabled"
    static let codexVoiceGateSoundName = "codexVoiceGateSoundName"
    static let codexVoiceGateCarrier = "codexVoiceGateCarrier"
    static let codexVoiceGateMuteWord = "codexVoiceGateMuteWord"
    static let codexVoiceGateUnmuteWord = "codexVoiceGateUnmuteWord"
    static let codexVoiceGateVerboseLogging = "codexVoiceGateVerboseLogging"
}

private typealias Keys = PreferenceKeys

extension ControllerPaddle {
    /// Einstellungs-Schlüssel der Belegung dieses Paddles.
    var preferenceKey: String {
        switch self {
        case .upperLeft: return PreferenceKeys.controllerPaddleUpperLeft
        case .lowerLeft: return PreferenceKeys.controllerPaddleLowerLeft
        case .upperRight: return PreferenceKeys.controllerPaddleUpperRight
        case .lowerRight: return PreferenceKeys.controllerPaddleLowerRight
        }
    }
}
