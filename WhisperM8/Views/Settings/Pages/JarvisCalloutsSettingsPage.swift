import AVFoundation
import SwiftUI

/// Labs-Seite für Jarvis-Board, Notiz-Karten, gesprochene Ansagen und
/// experimentelle Terminal-Optionen. Bisher nur per `defaults write` erreichbar.
struct JarvisCalloutsSettingsPage: View {
    @AppStorage(PreferenceKeys.jarvisBoardEnabled) private var boardEnabled = true
    @AppStorage(PreferenceKeys.jarvisNotesEnabled) private var notesEnabled = true
    @AppStorage(PreferenceKeys.jarvisNotesDefaultOpen) private var notesDefaultOpen = true
    @AppStorage(PreferenceKeys.agentChatTasksInNotesEnabled) private var tasksInNotesEnabled = true
    @AppStorage(PreferenceKeys.speechCalloutsEnabled) private var calloutsEnabled = true
    @AppStorage(PreferenceKeys.speechCalloutsMuted) private var calloutsMuted = false
    @AppStorage(PreferenceKeys.agentAlertLevel) private var alertLevel: AgentAlertLevel = .all
    @AppStorage(PreferenceKeys.speechCalloutVoiceIdentifier) private var voiceIdentifier = ""
    @AppStorage(PreferenceKeys.agentTerminalMetalEnabled) private var metalEnabled = false
    @AppStorage(PreferenceKeys.agentPerfDetailEnabled) private var perfDetailEnabled = false

    var installedVoices: @Sendable () -> [VoiceChoice] = {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { SystemSpeechCalloutEngine.loadVoice($0.identifier) != nil }
            .map { voice in
                let quality = voice.quality == .premium ? " · Premium" : ""
                return VoiceChoice(id: voice.identifier, name: "\(voice.name) (\(voice.language))\(quality)")
            }
            .sorted { $0.name < $1.name }
    }
    var chatSelection: CalloutChatSelection?
    @State private var voices: [VoiceChoice] = []
    @State private var loaded = false

    struct VoiceChoice: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
    }

    var body: some View {
        SettingsPageContainer(
            title: "Jarvis & Callouts",
            subtitle: "Experimental: Jarvis board, per-chat notes and spoken callouts."
        ) {
            SettingsLabsNotice("Choose when each chat speaks in its header menu or with /callout. Jarvis defaults to Always. Other chats speak on request.")

            SettingsSection("Jarvis board") {
                SettingsToggleRow(
                    title: "Enable Jarvis board",
                    subtitle: "Lets `whisperm8 chats board` keep a status board for a supervising chat. When off, board commands answer with an error.",
                    isOn: $boardEnabled
                )
                SettingsToggleRow(
                    title: "Show notes on grid tiles",
                    subtitle: "A small card on each tile of the Jarvis board: work package, what needs you, blockers.",
                    isOn: $notesEnabled
                )
                SettingsToggleRow(
                    title: "Show chat tasks in notes",
                    subtitle: "Every Claude chat with open tasks gets a note card listing them, with clickable links. Works without Jarvis.",
                    isOn: $tasksInNotesEnabled
                )
                SettingsToggleRow(
                    title: "Open notes by default",
                    subtitle: "Also available as the Notes toggle in the workspace bar (⌥⌘N).",
                    isOn: $notesDefaultOpen
                )
            }

            SettingsSection("Spoken callouts") {
                SettingsToggleRow(
                    title: "Enable spoken callouts",
                    subtitle: "A chat can read a short announcement aloud when it finishes or needs you. Never during a dictation recording. Mute from the menu bar.",
                    isOn: Binding(get: { calloutsEnabled }, set: { enabled in
                        calloutsEnabled = enabled
                        ChatCallouts.signalSoundChange()
                        if !enabled { SpeechCalloutCenter.shared.discardAll() }
                    })
                )
                SettingsToggleRow(
                    title: "Mute callouts",
                    subtitle: "Announcements are accepted but not spoken. Same switch as in the menu bar.",
                    isOn: Binding(get: { calloutsMuted }, set: { muted in
                        calloutsMuted = muted
                        SpeechCalloutCenter.shared.setMuted(muted)
                    })
                )
                if alertLevel.silencesSound {
                    SettingsRow(title: "The sidebar bell has muted callouts.",
                                subtitle: alertLevel == .off ? "Turning on sound also restores your notification settings." : nil) {
                        Button("Turn on sound") { alertLevel = .all; ChatCallouts.signalSoundChange() }
                    }
                }
                SettingsPickerRow(
                    title: "Voice",
                    subtitle: voiceHint,
                    selection: Binding(
                        get: { Self.availableSelection(voiceIdentifier, choices: voices) },
                        set: { voiceIdentifier = $0 }
                    ),
                    options: ["", SaySpeechCalloutEngine.systemVoice] + voices.map(\.id)
                ) { identifier in
                    Text(settingsLocalized: voiceName(identifier))
                }
                if voiceIdentifier == SaySpeechCalloutEngine.systemVoice {
                    SettingsRow(title: "Choose the system voice under Accessibility → Spoken Content.") {
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }

            if let chatSelection {
                PerChatCalloutSettings(model: chatSelection)
            } else {
                PerChatCalloutSettings(model: .shared)
                    .onAppear { CalloutChatSelection.shared.load() }
            }

            SettingsSection("Terminal experiments") {
                SettingsToggleRow(
                    title: "GPU terminal renderer (Metal)",
                    subtitle: "Faster in theory, but text can look softer. Takes effect after restarting WhisperM8.",
                    isOn: $metalEnabled
                )
                SettingsToggleRow(
                    title: "Detailed performance measurement",
                    subtitle: "Adds finer-grained timing to the log for performance investigations. Takes effect after restarting WhisperM8.",
                    isOn: $perfDetailEnabled
                )
            }
        }
        .task {
            let load = installedVoices
            let choices = await Task.detached(priority: .utility) { load() }.value
            guard !Task.isCancelled else { return }
            voices = choices
            loaded = true
        }
    }

    private func voiceName(_ identifier: String) -> String {
        if identifier.isEmpty { return "Automatic" }
        if identifier == SaySpeechCalloutEngine.systemVoice { return "macOS system voice" }
        return voices.first(where: { $0.id == identifier })?.name ?? identifier
    }

    static func availableSelection(_ identifier: String, choices: [VoiceChoice]) -> String {
        identifier == SaySpeechCalloutEngine.systemVoice || choices.contains { $0.id == identifier } ? identifier : ""
    }

    private var voiceHint: String? {
        if voiceIdentifier == SaySpeechCalloutEngine.systemVoice { return nil }
        if loaded && voices.isEmpty { return "The voice list is unavailable. Callouts use the macOS default voice." }
        if loaded && Self.availableSelection(voiceIdentifier, choices: voices) != voiceIdentifier {
            return "Your saved voice is unavailable. Automatic selection is active instead."
        }
        return "Automatic picks the best installed voice for the language of the announcement."
    }
}
