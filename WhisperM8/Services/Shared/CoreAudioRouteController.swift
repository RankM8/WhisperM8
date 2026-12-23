import AppKit
import CoreAudio
import IOKit

/// Systemzugriffe des Mikrofon-Wächters (Tests setzen einen Fake ein).
protocol AudioRouteControlling: AnyObject {
    func snapshot() async -> AudioRouteSnapshot
    /// Setzt den System-Standardeingang; `false`, wenn macOS ablehnt.
    func setDefaultInput(uid: String) async -> Bool
    func startObserving(_ onChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

/// Deckelzustand des MacBooks. Macs ohne Deckel haben den Schlüssel nicht (= offen).
enum LidState {
    static func isClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool ?? false
    }
}

extension AudioTransport {
    init(coreAudio type: UInt32) {
        switch type {
        case kAudioDeviceTransportTypeBuiltIn:
            self = .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetooth
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            self = .wired
        default:
            self = .other
        }
    }

    static func of(deviceID: AudioDeviceID) -> AudioTransport {
        AudioTransport(coreAudio: AudioProperty.read(deviceID, kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0)
    }
}

/// Kleine Lesehilfen für CoreAudio-Properties.
enum AudioProperty {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    /// Nur für einfache Werttypen (Zahlen, IDs).
    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default initial: T) -> T? {
        var address = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func objects(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var address = address(selector)
        address.mScope = scope
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return [] }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}

/// CoreAudio-Umsetzung. Alles läuft auf einer eigenen seriellen Queue: Während
/// eines Bluetooth-Profilwechsels kann coreaudiod Anfragen hinhalten, das darf
/// den Main Thread nicht treffen.
///
/// Kein Polling: Fest beobachtet werden Standard-Ein-/Ausgang und Geräteliste.
/// Dazu kommen je Schnappschuss die Rate des Bluetooth-Ausgangs, das
/// Bluetooth-Mikrofon und die Prozesse, die gerade ein Mikrofon nutzen, damit
/// das Ende eines Calls von selbst eine neue Prüfung auslöst.
final class CoreAudioRouteController: AudioRouteControlling, @unchecked Sendable {
    private struct Watch: Hashable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
    }

    private static let fixedWatches: Set<Watch> = [
        Watch(object: AudioProperty.system, selector: kAudioHardwarePropertyDefaultInputDevice),
        Watch(object: AudioProperty.system, selector: kAudioHardwarePropertyDefaultOutputDevice),
        Watch(object: AudioProperty.system, selector: kAudioHardwarePropertyDevices),
    ]

    private let queue = DispatchQueue(label: "com.whisperm8.audio-route", qos: .utility)
    private var listeners: [Watch: AudioObjectPropertyListenerBlock] = [:]
    private var onChange: (@Sendable () -> Void)?

    func snapshot() async -> AudioRouteSnapshot {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readSnapshot()) }
        }
    }

    func setDefaultInput(uid: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard var deviceID = CoreAudioVolumeController().deviceID(forUID: uid) else {
                    continuation.resume(returning: false)
                    return
                }
                var address = AudioProperty.address(kAudioHardwarePropertyDefaultInputDevice)
                let status = AudioObjectSetPropertyData(
                    AudioProperty.system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &deviceID
                )
                if status != noErr {
                    Logger.audio.error("[AudioInputGuard] Standardeingang setzen fehlgeschlagen status=\(status, privacy: .public)")
                }
                continuation.resume(returning: status == noErr)
            }
        }
    }

    func startObserving(_ onChange: @escaping @Sendable () -> Void) {
        queue.async {
            self.onChange = onChange
            self.setWatches(Self.fixedWatches)
        }
    }

    func stopObserving() {
        queue.async {
            self.onChange = nil
            self.setWatches([])
        }
    }

    // MARK: - Nur auf `queue`

    private func setWatches(_ wanted: Set<Watch>) {
        for (watch, block) in listeners where !wanted.contains(watch) {
            var address = AudioProperty.address(watch.selector)
            // Fehler sind hier normal: Das Gerät oder der Prozess ist oft schon weg.
            _ = AudioObjectRemovePropertyListenerBlock(watch.object, &address, queue, block)
            listeners[watch] = nil
        }
        for watch in wanted where listeners[watch] == nil {
            var address = AudioProperty.address(watch.selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onChange?() }
            if AudioObjectAddPropertyListenerBlock(watch.object, &address, queue, block) == noErr {
                listeners[watch] = block
            }
        }
    }

    private func readSnapshot() -> AudioRouteSnapshot {
        let inputID = AudioProperty.read(AudioProperty.system, kAudioHardwarePropertyDefaultInputDevice, default: AudioDeviceID(0))
        let outputID = AudioProperty.read(AudioProperty.system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioDeviceID(0))
        var watches = Self.fixedWatches
        var inputUID: String?
        var outputUID: String?
        var isBluetoothInputRunning = false

        let devices = AudioProperty.objects(AudioProperty.system, kAudioHardwarePropertyDevices).compactMap { id -> AudioRouteDevice? in
            guard let uid = AudioProperty.string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            let transport = AudioTransport.of(deviceID: id)
            if id == inputID {
                inputUID = uid
                if transport == .bluetooth {
                    isBluetoothInputRunning = AudioProperty.read(id, kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) == 1
                    watches.insert(Watch(object: id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere))
                }
            }
            if id == outputID {
                outputUID = uid
                if transport == .bluetooth {
                    watches.insert(Watch(object: id, selector: kAudioDevicePropertyNominalSampleRate))
                }
            }
            return AudioRouteDevice(
                uid: uid,
                name: AudioProperty.string(id, kAudioObjectPropertyName) ?? uid,
                transport: transport,
                hasInput: !AudioProperty.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty,
                sampleRate: AudioProperty.read(id, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
            )
        }

        // Kombigeräte (Ein- und Ausgang unter einer ID) melden sich auch bei
        // reiner Wiedergabe als laufend. Nur bei getrennten Geräten zählt das.
        if inputID == outputID { isBluetoothInputRunning = false }

        // Die Prozessliste kostet je Prozess eine Anfrage. Gebraucht wird sie
        // nur, wenn eine Umschaltung überhaupt in Frage kommt.
        var snapshot = AudioRouteSnapshot(
            devices: devices, defaultInputUID: inputUID, defaultOutputUID: outputUID,
            isMicrophoneInUse: isBluetoothInputRunning
        )
        if snapshot.isOutputInHeadsetMode {
            let users = AudioProperty.objects(AudioProperty.system, kAudioHardwarePropertyProcessObjectList).filter {
                AudioProperty.read($0, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) == 1
            }
            for user in users { watches.insert(Watch(object: user, selector: kAudioProcessPropertyIsRunningInput)) }
            snapshot.isMicrophoneInUse = isBluetoothInputRunning || !users.isEmpty
            snapshot.microphoneUsers = users.compactMap(Self.processName)
            snapshot.isLidClosed = LidState.isClosed()
        }
        if onChange != nil { setWatches(watches) }
        return snapshot
    }

    private static func processName(_ process: AudioObjectID) -> String? {
        if let pid = AudioProperty.read(process, kAudioProcessPropertyPID, default: pid_t(0)),
           let name = NSRunningApplication(processIdentifier: pid)?.localizedName {
            return name
        }
        return AudioProperty.string(process, kAudioProcessPropertyBundleID)
    }
}
