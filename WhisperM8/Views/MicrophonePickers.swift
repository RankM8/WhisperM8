import SwiftUI

/// Mikrofonwahl in der Menüleiste: Diktat-Mikrofon, System-Mikrofon und
/// „Audio reparieren“.
struct MicrophoneMenuSection: View {
    let isDictating: Bool

    @State private var deviceManager = AudioDeviceManager.shared
    @State private var inputGuard = AudioInputGuard.shared
    @AppStorage(PreferenceKeys.selectedAudioDeviceUID) private var dictationUID = ""

    var body: some View {
        Picker(selection: $dictationUID) {
            ForEach(DictationMicrophoneOption.all(devices: deviceManager.availableDevices, selection: dictationUID), id: \.self) { uid in
                Text(DictationMicrophoneOption.title(uid, manager: deviceManager)).tag(uid)
            }
        } label: {
            Label("Dictation Microphone", systemImage: "mic")
        }
        .onAppear { deviceManager.refreshDevices() }

        // Zeigt immer den echten Stand: Die Auswahl springt erst um, wenn
        // macOS den Wechsel gemeldet hat.
        Picker(selection: Binding(
            get: { deviceManager.systemMicrophoneUID },
            set: { uid in Task { await inputGuard.selectSystemMicrophone(uid: uid) } }
        )) {
            ForEach(deviceManager.availableDevices) { device in
                Text(verbatim: device.name).tag(device.uid)
            }
        } label: {
            Label("System Microphone", systemImage: "macbook")
        }

        Button("Repair Audio") { Self.repair(inputGuard) }
            .disabled(isDictating || inputGuard.isRepairing)
    }

    /// Ergebnis als Mitteilung: Das Menü ist dann schon zu.
    static func repair(_ inputGuard: AudioInputGuard) {
        Task { @MainActor in
            guard let result = await inputGuard.repairNow() else { return }
            DictationNotice.post(title: String(localized: "Repair Audio"), body: result.message)
        }
    }
}

/// Einträge der Diktat-Mikrofonwahl (Menüleiste und Einstellungen).
enum DictationMicrophoneOption {
    /// Leer = Automatisch. Ein gewähltes, gerade fehlendes Gerät bleibt sichtbar.
    static func all(devices: [AudioDevice], selection: String) -> [String] {
        var result = ["", AudioInputPolicy.systemDefaultSelection] + devices.map(\.uid)
        if !result.contains(selection) { result.append(selection) }
        return result
    }

    static func title(_ uid: String, manager: AudioDeviceManager) -> String {
        if uid.isEmpty {
            guard let device = manager.automaticDevice else { return String(localized: "Automatic") }
            return String(localized: "Automatic (\(device.name))")
        }
        if uid == AudioInputPolicy.systemDefaultSelection { return String(localized: "Same as system") }
        return manager.availableDevices.first { $0.uid == uid }?.name ?? String(localized: "Missing device")
    }
}
