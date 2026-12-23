import Foundation

/// Anschlussart eines Audiogeräts, reduziert auf das, was die Mikrofonwahl braucht.
enum AudioTransport: Equatable, Sendable {
    case builtIn
    case bluetooth
    /// Kabelgebunden (USB, Thunderbolt, HDMI …): taugt als Ersatzmikrofon.
    case wired
    /// iPhone-Mikrofon, virtuelle Geräte, Unbekanntes: nur nach ausdrücklicher Wahl.
    case other
}

protocol AudioInputCandidate {
    var uid: String { get }
    var transport: AudioTransport { get }
}

/// Ein Gerät im Schnappschuss des Mikrofon-Wächters.
struct AudioRouteDevice: Equatable, Sendable, AudioInputCandidate {
    var uid: String
    var name: String
    var transport: AudioTransport
    var hasInput: Bool
    var sampleRate: Double
}

/// Stand der System-Audiowege zu einem Zeitpunkt.
struct AudioRouteSnapshot: Equatable, Sendable {
    var devices: [AudioRouteDevice]
    var defaultInputUID: String?
    var defaultOutputUID: String?
    /// Irgendein Prozess liest gerade von einem Mikrofon.
    var isMicrophoneInUse: Bool
    var microphoneUsers: [String] = []
    var isLidClosed = false

    var defaultInput: AudioRouteDevice? { devices.first { $0.uid == defaultInputUID && $0.hasInput } }
    var defaultOutput: AudioRouteDevice? { devices.first { $0.uid == defaultOutputUID } }

    /// Der Bluetooth-Ausgang läuft im Headset-Profil: 16/24 kHz statt 44,1/48 kHz.
    /// Nur die Rate des AUSGANGS zählt; das AirPods-Mikrofon steht auch im
    /// gesunden Zustand auf 24 kHz.
    var isOutputInHeadsetMode: Bool {
        guard let output = defaultOutput, output.transport == .bluetooth else { return false }
        return output.sampleRate > 0 && output.sampleRate < 32_000
    }
}

/// Reine Regeln: welches Mikrofon das Diktat nimmt und wann der System-Eingang
/// von einem hängenden Bluetooth-Headset weggeschaltet werden darf.
enum AudioInputPolicy {
    /// Gespeicherter Wert für „folge dem System-Standard“. Nichts gespeichert
    /// heißt „Automatisch“ (eingebautes Mikrofon).
    static let systemDefaultSelection = "system-default"

    static let internalMicrophoneUID = "BuiltInMicrophoneDevice"

    /// Bestes Mikrofon ohne Bluetooth: die Wahl des Nutzers, sonst das
    /// eingebaute, sonst ein kabelgebundenes. Bei geschlossenem Deckel fällt
    /// das eingebaute weg. `nil`: keins vorhanden, dann nichts ändern.
    static func preferredMicrophone<Device: AudioInputCandidate>(
        selection: String?, devices: [Device], isLidClosed: Bool
    ) -> Device? {
        let usable = devices.filter {
            $0.transport != .bluetooth && !(isLidClosed && $0.uid == internalMicrophoneUID)
        }
        if let selection, !selection.isEmpty, let chosen = usable.first(where: { $0.uid == selection }) {
            return chosen
        }
        return usable.first { $0.uid == internalMicrophoneUID }
            ?? usable.first { $0.transport == .builtIn }
            ?? usable.first { $0.transport == .wired }
    }

    /// Gerät, das das Diktat direkt öffnet. `nil` = System-Standard: bei
    /// ausdrücklicher Wahl, bei einem gewählten Bluetooth-Mikrofon (der
    /// Profilwechsel gehört macOS) und wenn es sonst kein Mikrofon gibt.
    static func dictationMicrophone<Device: AudioInputCandidate>(
        selection: String?, devices: [Device], isLidClosed: Bool
    ) -> Device? {
        if selection == systemDefaultSelection { return nil }
        if let chosen = devices.first(where: { $0.uid == selection }), chosen.transport == .bluetooth { return nil }
        return preferredMicrophone(selection: selection, devices: devices, isLidClosed: isLidClosed)
    }

    enum Decision: Equatable {
        case healthy
        /// Headset-Profil, aber der System-Eingang ist nicht der Grund.
        case inputNotBluetooth
        case dictating
        case microphoneInUse
        case noOtherMicrophone
        case switchInput(uid: String)
    }

    /// Die Regel: Solange ein Mikrofon benutzt wird (Diktat, Call), ist das
    /// Headset-Profil richtig, Bluetooth kann beides zugleich nicht in Stereo.
    /// Nutzt es niemand mehr, geht es zurück. `dictating` heißt: Das Mikrofon
    /// ist noch oder schon zu, das Diktat startet oder endet gerade.
    static func decide(snapshot: AudioRouteSnapshot, selection: String?, isDictating: Bool) -> Decision {
        guard snapshot.isOutputInHeadsetMode else { return .healthy }
        guard snapshot.defaultInput?.transport == .bluetooth else { return .inputNotBluetooth }
        if snapshot.isMicrophoneInUse { return .microphoneInUse }
        if isDictating { return .dictating }
        guard let target = preferredMicrophone(
            selection: selection, devices: snapshot.devices.filter(\.hasInput), isLidClosed: snapshot.isLidClosed
        ) else { return .noOtherMicrophone }
        return .switchInput(uid: target.uid)
    }
}
