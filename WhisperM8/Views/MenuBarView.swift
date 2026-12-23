import SwiftUI
import KeyboardShortcuts
import AVFoundation
import ApplicationServices

struct CalloutMenuActions: View {
    @AppStorage(PreferenceKeys.agentAlertLevel) private var alertLevel: AgentAlertLevel = .all
    @Binding var muted: Bool
    let playing: Bool
    let skip: () -> Void
    var questions: [CalloutDialogs.Target] = []
    var focus: (UUID) -> Void = { _ in }

    var body: some View {
        Toggle("Mute Chat Callouts", isOn: $muted)
        Button("Skip", systemImage: "forward.end", action: skip)
            .disabled(!playing)
        ForEach(questions) { target in
            Button("Go to question: \(target.name)", systemImage: "questionmark.bubble") { focus(target.id) }
        }
        if alertLevel.silencesSound {
            Text("The sidebar bell has muted callouts.")
            if alertLevel == .off {
                Button("Turn on sound and notifications") { alertLevel = .all; ChatCallouts.signalSoundChange() }
            } else {
                Button("Turn on sound") { alertLevel = .all; ChatCallouts.signalSoundChange() }
            }
        }
    }
}

struct MenuBarView: View {
    @Environment(AppState.self) private var appState
    @State private var deviceManager = AudioDeviceManager.shared
    /// Geteilte Registry der laufenden Vordergrund-PTYs — liefert die Anzahl
    /// für den "Stop all"-Eintrag und triggert dessen Sichtbarkeit.
    @ObservedObject private var terminalRegistry = AgentTerminalRegistry.shared
    /// Voice Gate (Codewort-Steuerung der Codex-Sprachsitzung). Der Abschnitt
    /// erscheint nur, wenn das Feature eingeschaltet ist.
    @State private var voiceGate = VoiceGateCoordinator.shared
    @State private var speechCallouts = SpeechCalloutCenter.shared
    @AppStorage(PreferenceKeys.notchStatusEnabled) private var notchStatusEnabled = true
    @AppStorage(ClipboardPreferenceKeys.enabled) private var clipboardEnabled = true
    @AppStorage(ClipboardPreferenceKeys.paused) private var clipboardPaused = false
    @ObservedObject private var keyboardLock = KeyboardLockController.shared

    /// Zugang des gewählten Anbieters vorhanden? (Keychain-Probe ohne UI.)
    private static func hasTranscriptionCredentials() -> Bool {
        let provider = TranscriptionSettings.loadProvider()
        guard provider.requiresAPIKey, let keychainKey = provider.keychainKey else { return true }
        return KeychainManager.exists(key: keychainKey)
    }

    /// Setup-Prüfung höchstens alle paar Sekunden statt bei jedem Body-Rebuild.
    private static let setupProbe = SetupIncompleteProbeCache()

    var body: some View {
        Group {
            if appState.isRecording {
                HStack {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)
                    Text("Recording...")
                }
            } else if appState.isTranscribing {
                HStack {
                    ProgressView()
                        .scaleEffect(0.5)
                        .frame(width: 16, height: 16)
                    Text("Transcribing...")
                }
            } else {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Ready")
                }
            }
        }

        if let lastTranscription = appState.lastTranscription {
            Divider()
            Text("Last transcription:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(lastTranscription.prefix(100) + (lastTranscription.count > 100 ? "..." : ""))
                .font(.caption)
                .lineLimit(3)
        }

        if let error = appState.lastError {
            Divider()
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        // Gesicherte Aufnahme (Fehler, ESC-Abbruch, beendete App): später
        // erneut transkribieren — erscheint nur, wenn eine vorliegt.
        if appState.hasPreservedRecording {
            Divider()
            Button("Re-transcribe last recording") {
                Task { await appState.retryLastPreservedRecording() }
            }
            .disabled(appState.isRecording || appState.isTranscribing)
        }

        // Unvollständiges Setup (Rechte erteilt, aber Hotkey/Key fehlt): Wizard nicht
        // erzwingen, aber sichtbar fortsetzbar machen (LR-ONB-005).
        if let reason = Self.setupProbe.reason(compute: {
            let autoPaste = AppPreferences.shared.isAutoPasteEnabled
            return SetupIncompleteReason.evaluate(
                micGranted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                accessibilityGranted: !autoPaste || AXIsProcessTrusted(),
                hotkeySet: KeyboardShortcuts.getShortcut(for: .toggleRecording) != nil,
                hasCredentials: Self.hasTranscriptionCredentials(),
                requiresAccessibility: autoPaste
            )
        }) {
            Divider()
            Text(reason.message)
                .font(.caption)
                .foregroundStyle(.orange)
            Button("Continue Setup…") {
                WindowRequestCenter.shared.request(.onboarding)
            }
        }

        Divider()

        if let shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording) {
            Text("Hotkey: \(shortcut.description)")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("No hotkey configured")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        // Schnellaktion ohne Diktat auf der Markierung der vorderen App. Das
        // Menü aktiviert WhisperM8 nicht, die App mit der Markierung bleibt vorn.
        if appState.usageProfileAllowsPostProcessing {
            Divider()
            Button {
                Task {
                    // Menü erst zugehen lassen, sonst trifft der Cmd+C-Rückfall es.
                    try? await Task.sleep(for: .milliseconds(150))
                    await appState.runQuickAction(modeID: OutputMode.correctID)
                }
            } label: {
                if let shortcut = KeyboardShortcuts.getShortcut(for: QuickActionShortcuts.name(for: OutputMode.correctID)) {
                    Text("Correct Selection (\(shortcut.description))")
                } else {
                    Text("Correct Selection")
                }
            }
            .disabled(appState.isRecording || appState.isTranscribing || appState.isPostProcessing)
        }

        Divider()

        // Input Device Picker (inline, not nested Menu)
        Picker(selection: Binding(
            get: { deviceManager.selectedDeviceUID ?? "" },
            set: { deviceManager.selectedDeviceUID = $0.isEmpty ? nil : $0 }
        ), label: Label("Input Device", systemImage: "mic")) {
            Text("System Default").tag("")
            if !deviceManager.availableDevices.isEmpty {
                Divider()
                ForEach(deviceManager.availableDevices) { device in
                    Text(device.name).tag(device.uid)
                }
            }
        }
        .onAppear {
            deviceManager.refreshDevices()
        }

        if voiceGate.isEnabled {
            Divider()
            VoiceGateMenuSection(gate: voiceGate)
        }

        // Ansagen der Agent-Chats (`whisperm8 speak`); weg bei Kill-Switch.
        if speechCallouts.isEnabled {
            Divider()
            CalloutMenuActions(
                muted: Binding(get: { speechCallouts.isMuted }, set: { speechCallouts.setMuted($0) }),
                playing: speechCallouts.current != nil,
                skip: { speechCallouts.skipCurrent() },
                questions: ChatCallouts.shared.dialogs.targets,
                focus: { id in
                    guard ChatCallouts.shared.dialogs.isOpen(id) else { return }
                    WindowRequestCenter.shared.requestSessionFocus(sessionID: id)
                }
            )
        }

        // Statusanzeige an der Notch; weg bei Kill-Switch.
        if AppPreferences.shared.isNotchStatusFeatureEnabled {
            Divider()
            if AppPreferences.shared.isUnifiedPillEnabled {
                Toggle("Chat Status in the Pill", isOn: $notchStatusEnabled)
            } else {
                Toggle("Chat Status at the Notch", isOn: $notchStatusEnabled)
            }
        }
        // Zwischenablage-Verlauf (Maccy-Ersatz); erscheint nur bei eingeschaltetem Schalter.
        if clipboardEnabled {
            Divider()
            Button("Clipboard History...") {
                ClipboardHistoryController.shared.showPanel()
            }
            Toggle("Pause clipboard history", isOn: $clipboardPaused)
        }

        Divider()

        // Tastatur zum Reinigen sperren; entsperrt wird per Maus im Panel.
        if keyboardLock.isLocked {
            Button("Unlock Keyboard") {
                keyboardLock.unlock(reason: .user)
            }
        } else {
            Button("Lock Keyboard for Cleaning") {
                if keyboardLock.lock() == .missingPermission {
                    // Der Systemdialog kommt nur beim ersten Mal (oder gar nicht,
                    // wenn WhisperM8 deaktiviert in der Liste steht). Die
                    // Einstellungen zu öffnen, ist die sichtbare Rückmeldung,
                    // dass die Tastatur NICHT gesperrt ist — wie in den Einstellungen.
                    PermissionService.requestAccessibilityPermission()
                    PermissionService.openAccessibilityPrivacySettings()
                }
            }
        }

        Divider()

        Button("Open WhisperM8...") {
            WindowRequestCenter.shared.request(.settings)
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Output & History...") {
            WindowRequestCenter.shared.request(.settingsOutput)
        }

        Button("Agent Chats...") {
            WindowRequestCenter.shared.request(.agentChats)
        }

        let runningCount = terminalRegistry.runningControllers.count
        if runningCount > 0 {
            Divider()
            Button(runningCount == 1 ? "Stop 1 running chat" : "Stop \(runningCount) running chats") {
                appState.stopAllForegroundSessions()
            }
        }

        Divider()

        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
