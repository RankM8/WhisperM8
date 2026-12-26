import Foundation

/// Welche `PreferenceKeys` bewusst KEINEN eigenen Schalter in den Einstellungen haben
/// (DoD „Kein `defaults write` als Bedienweg“, Launch-Readiness W6).
///
/// Regel: Jeder als Bedienung gedachte Schalter hat einen UI-Weg. Der Guard-Test
/// `PreferenceBedienwegGuardTests` prüft das gegen `AppPreferences`; alles, was hier
/// steht, ist eine begründete Ausnahme. Neue Schalter ohne UI-Weg fallen im Test auf —
/// entweder die UI ergänzen oder hier mit Begründung eintragen.
enum PreferenceBedienweg {
    struct Entry {
        let key: String
        let reason: String
    }

    /// Weitere Dateien (außer `Views/Settings/**` und `SettingsView`), die als
    /// Bedienfläche zählen, weil sie einen Schalter selbst anbieten.
    static let additionalSurfaces: [String] = [
        "WhisperM8/Views/OnboardingView.swift",
        "WhisperM8/Views/MenuBarView.swift",
        "WhisperM8/Views/SidebarAlertLevelButton.swift",
        "WhisperM8/Views/SidebarStayAwakeButton.swift",
        "WhisperM8/Views/VoiceGateMenuSection.swift",
    ]

    /// Notbremsen: schalten ein fertiges, standardmäßig aktives Verhalten ab, falls es
    /// in der Praxis Probleme macht. Bewusst nicht in der Oberfläche — ein Nutzer soll
    /// sie nicht aus Versehen kippen, der Support nennt den `defaults write`-Befehl.
    static let killSwitches: [Entry] = [
        Entry(key: "agentEventDrivenWatchEnabled", reason: "Notbremse: zurück zum reinen 1,5-s-Polling des Transcript-Watchers."),
        Entry(key: "claudeRegistryStatusEnabled", reason: "Notbremse: Claude-Status wieder aus Hooks und Transcript statt aus Claudes Registry."),
        Entry(key: "claudeNativeNameEnabled", reason: "Notbremse: Claude-Chats starten wieder ohne festen Namen (claude --name), falls eine Claude-Version die Option anders behandelt; ältere Versionen als 2.1.325 bekommen ihn ohnehin nicht."),
        Entry(key: "codexStartGuardEnabled", reason: "Notbremse: Codex-Chats setzen wieder ohne Doppelstart-Prüfung fort, falls eine künftige Codex-Version einen langlebigen Prozess mit resume <id> hält und so jedes Fortsetzen sperrt."),
        Entry(key: "claudeSharedMemoryEnabled", reason: "Notbremse: jedes Claude-Profil nutzt wieder sein eigenes Auto-Memory."),
        Entry(key: "desktopMessagingEnabled", reason: "Notbremse der direkten Nachrichten mit der Desktop-App; bedienen die Chats selbst mit whisperm8 chats desktop (Entscheidung des Users: keine Bestätigung, kein Schalter)."),
        Entry(key: "instantDeliveryEnabled", reason: "Notbremse der Sofort-Zustellung; bedienen die Chats selbst mit whisperm8 chats delivery (Entscheidung des Users: kein Schalter)."),
        Entry(key: "instantDeliveryOnly", reason: "Sofort-Zustellung nur für einen Chat, zum Ausprobieren: whisperm8 chats delivery instant --only."),
        Entry(key: "instantDeliveryKeyFile", reason: "Merker, keine Einstellung: In dieser Datei stammt der Eintrag der Tastenfolge von der App."),
        Entry(key: "accountSwitchAfterTurnEnabled", reason: "Notbremse: Kontowechsel überspringt laufende Chats wieder, statt nach dem Turn zu wechseln."),
        Entry(key: "accountBulkMoveEnabled", reason: "Notbremse: blendet den Mehrfach-Kontowechsel aus; der Einzel-Umzug bleibt."),
        Entry(key: "chatsNewProfileDefaultEnabled", reason: "Notbremse: neue Chats starten wieder im Haupt-Account statt im aktiven Profil."),
        Entry(key: "gptRouterAuthEnabled", reason: "Sicherheits-Notbremse: schaltet das lokale Router-Token des GPT-Backends ab."),
        Entry(key: "subagentJobRetentionEnabled", reason: "Notbremse: Subagent-Job-Spiegel werden nicht mehr nach der Frist aufgeräumt."),
        Entry(key: "subagentJobRetentionDays", reason: "Feinwert zur Notbremse der Subagent-Job-Aufbewahrung (Standard sieben Tage)."),
        Entry(key: "agentCrashRecoveryEnabled", reason: "Notbremse: keine automatische Wiederaufnahme der Chats nach einem Absturz."),
        Entry(key: "agentSidebarDragEnabled", reason: "Notbremse: schaltet Drag und Drop in der Sidebar ab, falls der Scroll-Hänger zurückkehrt."),
        Entry(key: "gptAccountProfilesEnabled", reason: "Notbremse: ein Proxy, ein Konto — ignoriert die GPT-Konto-Profile."),
        Entry(key: "chatGPTTranscriptionEnabled", reason: "Notbremse: blendet den Anbieter ChatGPT-Abo aus allen Pickern aus (gespeicherter Wert bleibt)."),
        Entry(key: "claudePluginEnabled", reason: "Notbremse: kein Claude-Code-Plugin, Skills wieder lose in ~/.claude/skills (die Seite CLI & Skills zeigt den Modus nur an)."),
        Entry(key: "controllerFeatureEnabled", reason: "Notbremse: nimmt die Controller-Steuerung komplett aus dem Betrieb, ohne Zugriff auf das GameController-Framework (der Schalter in den Einstellungen wirkt dann nicht)."),
        Entry(key: "controllerPaddleHIDEnabled", reason: "Notbremse: kein rohes HID für Paddles und Xbox-Knopf des Xbox-Controllers; die Paddles wirken dann als die Gesichtstasten ihres Controller-Profils."),
        Entry(key: "notchStatusFeatureEnabled", reason: "Notbremse: nimmt die Statusanzeige an der Notch komplett aus dem Betrieb (der Schalter in den Einstellungen wirkt dann nicht)."),
        Entry(key: "unifiedPillEnabled", reason: "Notbremse: trennt Diktat-Pille und Status-Pille wieder wie vor der vereinten Pille (eigene Lage unten mittig, Status-Pille mit Fensterschatten, Einstellungen an den alten Stellen)."),
        Entry(key: "agentStatusSoftPulseEnabled", reason: "Notbremse: schaltet den sanften Status-Puls ab (Render-Last)."),
    ]

    /// Zustand, den die App selbst führt (Migrations-Merker, Fensterposition, zuletzt
    /// Gewähltes) — kein Schalter, den ein Nutzer bedient.
    static let internalState: [Entry] = [
        Entry(key: "didMigrateLanguageDefault", reason: "Migrations-Merker, einmalig gesetzt."),
        Entry(key: "didMigrateMaxScreenshotsPerRecordingTo20", reason: "Migrations-Merker, einmalig gesetzt."),
        Entry(key: "claudeSharedMemoryMigrationDone", reason: "Einmal-Merker der Memory-Zusammenführung."),
        Entry(key: "claudePluginSkillMigrationDone", reason: "Einmal-Merker der Skill-Migration ins Plugin."),
        Entry(key: "subagentJobRetentionInitialPurgeDone", reason: "Einmal-Merker der Alt-Last-Bereinigung."),
        Entry(key: "controllerConnectHintShown", reason: "Merker, dass der Hinweis „Controller erkannt“ einmal gezeigt wurde."),
        Entry(key: "tabCloseRunningNoticeShown", reason: "Merker, dass der Hinweis beim Schließen laufender Tabs gezeigt wurde."),
        Entry(key: "overlayPositionX", reason: "Letzte Position des Aufnahme-Overlays, wird durch Ziehen gesetzt."),
        Entry(key: "overlayPositionY", reason: "Letzte Position des Aufnahme-Overlays, wird durch Ziehen gesetzt."),
        Entry(key: "chatSidePanelOpen", reason: "Ob die rechte Spalte der Agent-Chats zuletzt offen war; setzt der Knopf in der Titelzone und der Klick auf eine Ticket-Marke."),
        Entry(key: "chatFilesPictureHeight", reason: "Größe der Bilder im Reiter „Dateien“; setzt der Regler über den Bildern."),
        Entry(key: "lastSelectedOutputModeID", reason: "Zuletzt gewählter Modus; die Auswahl selbst läuft über Overlay und Menü."),
        Entry(key: "claudeGPTRouterPort", reason: "Interner Port des Mix-Routers, abgeleitet vom Backend-Port; kein Nutzerwert."),
        Entry(key: "statisticsUsdEurRate", reason: "EZB-Kurs für den API-Gegenwert, einmal am Tag im Hintergrund abgerufen."),
        Entry(key: "statisticsUsdEurRateDate", reason: "Datum des letzten Kursabrufs der Statistik."),
        Entry(key: "claudeGPTBackendDefaultModel", reason: "Veraltet: das Modell bestimmt Claude Code per /model, nicht die App."),
        Entry(key: "summaryStartupReconciliationEnabled", reason: "Auto-Zusammenfassungen beim Start; Default aus, die Karte erzeugt sie beim Anzeigen."),
        Entry(key: "audioDuckingPendingRestores", reason: "Offene Lautstärke-Rückstellungen des Audio-Duckings, damit nach Absturz oder getrenntem Gerät nichts leise bleibt."),
        Entry(key: "claudeCLILastKnownVersion", reason: "Zuletzt erkannte Claude-Version samt Binary, damit Chats direkt beim App-Start den passenden Hook-Satz bekommen."),
        Entry(key: "claudeLoginExpiryNotifiedMarkers", reason: "Merker, für welche Login-Fristen schon gewarnt wurde."),
    ]

    /// Der UI-Weg existiert, läuft aber über einen Manager oder eine Ansicht außerhalb der
    /// geprüften Dateien.
    static let indirectUI: [Entry] = [
        Entry(key: "appearanceOverride", reason: "Theme-Auswahl auf der Seite General über ThemeManager."),
        Entry(key: "agentTabGroupingEnabled", reason: "Wird im Tab-Menü der Agent-Chats-Ansicht umgeschaltet."),
        Entry(key: "statisticsSubscriptions", reason: "Abo-Liste auf der Seite Statistik, gespeichert über StatisticsSettings.setSubscriptions."),
    ]

    /// Mess- und Entwicklerwerkzeuge: für Untersuchungen und A/B-Vergleiche, kein Bedienweg.
    static let measurementTools: [Entry] = [
        Entry(key: "agentStatusPulseEnabled", reason: "A/B-Schalter für die alte Dauerbewegung der Status-Punkte, nur für Lastmessungen."),
        Entry(key: "debugControlEnabled", reason: "Aktiviert den Debug-Control-Socket für Entwickler und QA (`whisperm8 debug`)."),
    ]
}
