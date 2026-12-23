import KeyboardShortcuts
import SwiftUI

struct RecordingSettingsPage: View {
    @AppStorage("showConfirmButtonInOverlay") private var showConfirmButtonInOverlay = true
    @AppStorage("audioDuckingEnabled") private var audioDuckingEnabled = true
    @AppStorage("audioDuckingFactor") private var audioDuckingFactor = 0.2
    @AppStorage("overlayStyle") private var overlayStyleRaw = OverlayStyle.mini.rawValue
    @AppStorage("showModePickerInMiniOverlay") private var showModePickerInMiniOverlay = true
    @AppStorage("autoPasteEnabled") private var autoPasteEnabled = true

    @State private var deviceManager = AudioDeviceManager.shared
    @State private var inputGuard = AudioInputGuard.shared
    @AppStorage(PreferenceKeys.selectedAudioDeviceUID) private var selectedDeviceUID = ""
    @AppStorage(PreferenceKeys.audioInputGuardEnabled) private var audioInputGuardEnabled = false

    var body: some View {
        SettingsPageContainer(
            title: "Recording",
            subtitle: "Everything that happens while you record — hotkey, microphone, ducking, overlay, delivery."
        ) {
            SettingsSection("Hotkey") {
                SettingsKeyRecorderRow(
                    title: "Recording Hotkey",
                    subtitle: "Hold to talk, or tap to toggle recording on/off. Short taps under 0.3 s are ignored to prevent accidental stops.",
                    name: .toggleRecording
                )

                SettingsToggleRow(
                    title: "Show confirm button (✓) in overlay",
                    subtitle: "The ✓ button stops the recording and starts transcription — same as the hotkey.",
                    isOn: $showConfirmButtonInOverlay
                )
            }

            SettingsSection("Microphone") {
                SettingsPickerRow(
                    title: "Dictation Microphone",
                    subtitle: "WhisperM8 always records with this microphone, whatever the system uses. Automatic takes the built-in one, or a wired one when the lid is closed. AirPods switch to headset mode while they record.",
                    selection: $selectedDeviceUID,
                    options: DictationMicrophoneOption.all(devices: deviceManager.availableDevices, selection: selectedDeviceUID)
                ) { uid in
                    Text(verbatim: DictationMicrophoneOption.title(uid, manager: deviceManager))
                }

                SettingsToggleRow(
                    title: "Bring Bluetooth headphones back to stereo",
                    subtitle: "When no app uses a microphone anymore but the headphones stay in headset mode, WhisperM8 switches the system microphone to one without Bluetooth.",
                    isOn: $audioInputGuardEnabled
                )

                SettingsButtonRow(
                    title: "Repair Audio",
                    subtitle: "Does the same right away. Also in the menu bar."
                ) {
                    Button("Repair Now") { MicrophoneMenuSection.repair(inputGuard) }
                        .buttonStyle(SettingsButtonStyle.standard)
                        .disabled(inputGuard.isRepairing)
                }
            }

            SettingsSection("Audio Ducking") {
                SettingsToggleRow(
                    title: "Reduce system volume while recording",
                    isOn: $audioDuckingEnabled
                )

                if audioDuckingEnabled {
                    SettingsSliderRow(
                        title: "Target volume",
                        subtitle: String(localized: "System volume will be set to \(Int(audioDuckingFactor * 100))% during recording."),
                        value: $audioDuckingFactor,
                        in: 0.05...0.3,
                        step: 0.05
                    )
                }
            }

            if AppPreferences.shared.isUnifiedPillEnabled {
                // Vereinte Pille: Stil und Modus-Chip wirken nur beim Diktat,
                // Lage und Aufnahme-Schutz stehen unter General.
                SettingsSection("Recording Overlay") {
                    SettingsPickerRow(
                        title: "Overlay UI",
                        subtitle: "Applies while you dictate. Full keeps the drag handle, screenshot and screen clip open; Mini shows them on hover. At rest the pill is always small.",
                        selection: $overlayStyleRaw,
                        options: OverlayStyle.allCases.map(\.rawValue)
                    ) { rawValue in
                        Text(settingsLocalized: OverlayStyle(rawValue: rawValue)?.displayName ?? rawValue.capitalized)
                    }

                    SettingsToggleRow(
                        title: "Always show the output mode while dictating",
                        subtitle: "Off: the mode chip only appears on hover. With a controller it is always shown.",
                        isOn: $showModePickerInMiniOverlay
                    )

                    PillSettingsLinkRow(
                        subtitle: "Position, hiding from screenshots and the chat status live in General, section Pill and Notch."
                    )
                }
            } else {
                SettingsSection("Recording Overlay") {
                    SettingsPickerRow(
                        title: "Overlay UI",
                        selection: $overlayStyleRaw,
                        options: OverlayStyle.allCases.map(\.rawValue)
                    ) { rawValue in
                        Text(settingsLocalized: OverlayStyle(rawValue: rawValue)?.displayName ?? rawValue.capitalized)
                    }

                    SettingsToggleRow(
                        title: "Show mode picker in Mini overlay",
                        subtitle: "Single source now — this is the only toggle for the Mini overlay mode picker.",
                        isOn: $showModePickerInMiniOverlay
                    )

                    SettingsButtonRow(
                        title: "Overlay position",
                        subtitle: "You can also drag the overlay; double-click resets it."
                    ) {
                        Button("Reset Position") {
                            OverlayPositionStore.clearPosition()
                        }
                        .buttonStyle(SettingsButtonStyle.standard)
                    }
                }
            }

            SettingsSection("Delivery") {
                SettingsToggleRow(
                    title: "Auto-paste after transcription",
                    subtitle: "Pastes the result into the frontmost app; needs Accessibility and falls back to clipboard.",
                    isOn: $autoPasteEnabled
                )
            }
        }
        .onAppear {
            deviceManager.refreshDevices()
        }
    }
}
