import Foundation
import Observation

/// Holt Bluetooth-Kopfhörer aus dem hängenden Headset-Profil (dumpf, mono):
/// Er stellt den System-Eingang auf ein Mikrofon ohne Bluetooth, danach wechselt
/// macOS zurück auf Stereo. Automatisch nur mit eingeschaltetem Wächter, auf
/// Knopfdruck über „Audio reparieren“. Nie, solange jemand ein Mikrofon nutzt.
/// Doku: docs/features/dictation/recording/mikrofon-waechter.md
@MainActor
@Observable
final class AudioInputGuard {
    enum RepairResult: Equatable {
        case repaired
        case alreadyHealthy
        case inputNotBluetooth
        case dictating
        case microphoneInUse([String])
        case noOtherMicrophone
        /// Eingang umgestellt, der Ausgang blieb trotzdem im Headset-Profil.
        case stillInHeadsetMode
        case failed
    }

    struct Environment {
        var isEnabled: @MainActor () -> Bool
        var dictationSelection: @MainActor () -> String?
        var isDictating: @MainActor () -> Bool
        var sleep: @MainActor (TimeInterval) async -> Void

        static let live = Environment(
            isEnabled: { AppPreferences.shared.isAudioInputGuardEnabled },
            dictationSelection: { AppPreferences.shared.selectedAudioDeviceUID },
            isDictating: { AppState.shared.isRecording || AppState.shared.isStartingRecording },
            sleep: { try? await Task.sleep(for: .seconds($0)) }
        )
    }

    static let shared = AudioInputGuard()

    /// So lange muss der Hänger ununterbrochen bestehen, bevor umgeschaltet wird.
    static let settleDelay: TimeInterval = 5
    /// macOS braucht nach dem Umstellen ein paar Sekunden bis Stereo.
    static let verifyInterval: TimeInterval = 0.5
    static let verifyAttempts = 16

    private(set) var isRepairing = false

    @ObservationIgnored private let route: AudioRouteControlling
    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var isEvaluating = false
    @ObservationIgnored private var needsEvaluation = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?

    init(route: AudioRouteControlling = CoreAudioRouteController(), environment: Environment = .live) {
        self.route = route
        self.environment = environment
    }

    // MARK: - Lebenszyklus

    func start() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        applySettings()
    }

    func applySettings() {
        let isEnabled = environment.isEnabled()
        guard isEnabled != isObserving else { return }
        isObserving = isEnabled
        if isEnabled {
            route.startObserving { [weak self] in
                Task { @MainActor in await self?.evaluate() }
            }
            Task { await evaluate() }
        } else {
            route.stopObserving()
            cancelSettle()
        }
    }

    // MARK: - Auswahl durch den Nutzer

    /// Mikrofon des Systems, für alle Apps.
    func selectSystemMicrophone(uid: String) async {
        _ = await route.setDefaultInput(uid: uid)
    }

    /// Vor dem Diktat: Ein als Diktat-Mikrofon gewähltes Bluetooth-Gerät lässt
    /// sich nur über den System-Eingang aufnehmen. Der kann inzwischen auf
    /// einem anderen Mikrofon stehen, weil der Wächter zurückgestellt hat.
    func prepareForDictation() async {
        guard let selection = environment.dictationSelection(), !selection.isEmpty,
              selection != AudioInputPolicy.systemDefaultSelection else { return }
        let snapshot = await route.snapshot()
        guard snapshot.defaultInputUID != selection,
              snapshot.devices.contains(where: { $0.uid == selection && $0.transport == .bluetooth }) else { return }
        _ = await route.setDefaultInput(uid: selection)
    }

    // MARK: - Automatik

    func evaluate() async {
        guard isObserving else { return }
        guard !isEvaluating, !isRepairing else {
            needsEvaluation = true
            return
        }
        isEvaluating = true
        repeat {
            needsEvaluation = false
            let snapshot = await route.snapshot()
            switch decide(snapshot) {
            // `dictating` meldet sich nicht von selbst zurück, deshalb auch dort
            // warten und dann neu entscheiden.
            case .switchInput, .dictating: scheduleSettle()
            default: cancelSettle()
            }
        } while needsEvaluation && isObserving
        isEvaluating = false
    }

    private func decide(_ snapshot: AudioRouteSnapshot) -> AudioInputPolicy.Decision {
        AudioInputPolicy.decide(
            snapshot: snapshot, selection: environment.dictationSelection(), isDictating: environment.isDictating()
        )
    }

    private func scheduleSettle() {
        guard settleTask == nil else { return }
        settleTask = Task { [weak self] in
            await self?.environment.sleep(Self.settleDelay)
            guard !Task.isCancelled, let self else { return }
            self.settleTask = nil
            guard self.isObserving, !self.isRepairing else { return }
            let result = await self.repair()
            Logger.audio.info("[AudioInputGuard] Automatik: \(String(describing: result), privacy: .public)")
            if result == .dictating { await self.evaluate() }
        }
    }

    private func cancelSettle() {
        settleTask?.cancel()
        settleTask = nil
    }

    // MARK: - Reparieren

    /// „Audio reparieren“: sofort, auch bei ausgeschaltetem Wächter.
    /// `nil`, wenn schon eine Reparatur läuft.
    func repairNow() async -> RepairResult? {
        guard !isRepairing else { return nil }
        cancelSettle()
        let result = await repair()
        Logger.audio.info("[AudioInputGuard] Manuell: \(String(describing: result), privacy: .public)")
        return result
    }

    private func repair() async -> RepairResult {
        isRepairing = true
        defer {
            isRepairing = false
            if needsEvaluation { Task { await evaluate() } }
        }
        // Alles direkt vor dem Umschalten neu lesen: In der Wartezeit kann ein
        // Call begonnen haben.
        let snapshot = await route.snapshot()
        switch decide(snapshot) {
        case .healthy: return .alreadyHealthy
        case .inputNotBluetooth: return .inputNotBluetooth
        case .dictating: return .dictating
        case .microphoneInUse: return .microphoneInUse(snapshot.microphoneUsers)
        case .noOtherMicrophone: return .noOtherMicrophone
        case .switchInput(let uid):
            guard await route.setDefaultInput(uid: uid) else { return .failed }
            for _ in 0..<Self.verifyAttempts {
                await environment.sleep(Self.verifyInterval)
                if await !route.snapshot().isOutputInHeadsetMode { return .repaired }
            }
            return .stillInHeadsetMode
        }
    }
}

extension AudioInputGuard.RepairResult {
    /// Text der Mitteilung nach „Audio reparieren“.
    var message: String {
        switch self {
        case .repaired:
            return String(localized: "Your headphones are back in stereo.")
        case .alreadyHealthy:
            return String(localized: "Nothing to repair: the output is not in headset mode.")
        case .inputNotBluetooth:
            return String(localized: "The system microphone is already not a Bluetooth device. Another app is probably keeping the headset mode on.")
        case .dictating:
            return String(localized: "Not while you are dictating. Try again afterwards.")
        case .microphoneInUse(let apps) where !apps.isEmpty:
            return String(localized: "Nothing changed: \(apps.joined(separator: ", ")) is using a microphone.")
        case .microphoneInUse:
            return String(localized: "Nothing changed: an app is using a microphone.")
        case .noOtherMicrophone:
            return String(localized: "Nothing changed: there is no other microphone to switch to.")
        case .stillInHeadsetMode:
            return String(localized: "The system microphone was switched, but the output is still in headset mode.")
        case .failed:
            return String(localized: "macOS did not accept the new system microphone.")
        }
    }
}
