import AppKit
import Foundation
import Observation

/// Schaltet den Bildschirm aus, solange der Wach-Knopf den Mac wach hält und
/// niemand hinsieht (WM8-186): sofort beim Zuklappen ohne externen Bildschirm,
/// sonst nach 10 Minuten ohne Eingabe. Die Regeln stehen in `DisplayOffPolicy`.
///
/// Die App weckt den Bildschirm nie selbst und ändert keine Systemeinstellung.
/// Gehört dem `StayAwakeController`; der ruft `check()` in seinem 30-s-Takt auf
/// und startet in der Test-Instanz nichts davon.
@MainActor
final class DisplayOffController {
    /// Hält die App den Mac gerade wach? Setzt der `StayAwakeController`.
    var isHoldingAwake: @MainActor () -> Bool = { false }

    private let system: StayAwakeSystem
    private let preferences: AppPreferences
    private let now: () -> Date
    private let activity: @MainActor () -> DisplayOffActivity
    /// Meldet sich einmal, sobald sich am Diktat etwas ändert.
    private let onDictationChange: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var isObservingDictation = false
    private let wakeCenter: NotificationCenter
    /// Eigene Queue: Das Zuklappen soll nicht hinter `sudo` oder `pmset -g` warten.
    let queue = DispatchQueue(label: "com.whisperm8.display-off", qos: .utility)

    private(set) var state: DisplayOffState
    private var lidObserver: AnyObject?
    private var wakeObserver: NSObjectProtocol?
    /// Zählt Deckelwechsel. Eine Ablesung von davor darf nichts mehr
    /// ausschalten, sonst ginge der Bildschirm beim Aufklappen aus.
    private var lidGeneration = 0
    private var loggedKeep: String?

    init(
        system: StayAwakeSystem,
        preferences: AppPreferences,
        now: @escaping () -> Date,
        activity: @escaping @MainActor () -> DisplayOffActivity,
        onDictationChange: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
            = DisplayOffActivity.onLiveDictationChange,
        wakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.system = system
        self.preferences = preferences
        self.now = now
        self.activity = activity
        self.onDictationChange = onDictationChange
        self.wakeCenter = wakeCenter
        state = DisplayOffState(now: now())
    }

    deinit {
        if let wakeObserver { wakeCenter.removeObserver(wakeObserver) }
    }

    func start() {
        guard lidObserver == nil, wakeObserver == nil else { return }
        state.restartQuiet(now: now())
        lidObserver = system.observeLid { [weak self] closed in
            Task { @MainActor [weak self] in self?.lidChanged(closed: closed) }
        }
        // Geht der Bildschirm an, sitzt vielleicht jemand davor, ohne schon
        // etwas gedrückt zu haben (Aufklappen, Touch ID): Die 10 Minuten
        // beginnen dann neu.
        wakeObserver = wakeCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.state.restartQuiet(now: self.now())
            }
        }
    }

    private func lidChanged(closed: Bool) {
        // Dieselbe Meldung kommt auch, wenn sich nur ändert, ob das Zuklappen
        // schlafen legt.
        guard closed != state.isLidClosed else { return }
        lidGeneration += 1
        state.noteLid(closed: closed, now: now())
        if closed { check() }
    }

    private var isActive: Bool { isHoldingAwake() && preferences.isStayAwakeDisplayOffEnabled }

    /// Liest die Lage ab und schaltet aus, wenn die Regel es sagt.
    /// `completion` kommt nach der Entscheidung (Tests warten darauf).
    func check(completion: (@MainActor () -> Void)? = nil) {
        guard isActive else {
            state.forgetClearChecks()
            completion?()
            return
        }
        let system = self.system
        let generation = lidGeneration
        queue.async { [weak self] in
            let status = system.displayStatus()
            let keepers = DisplayOffPolicy.needsKeepers(status) ? system.displayKeepers() : nil
            Task { @MainActor [weak self] in
                self?.apply(status: status, keepers: keepers, generation: generation)
                completion?()
            }
        }
    }

    private func apply(status: DisplayStatus, keepers: DisplayKeepers?, generation: Int) {
        guard isActive, generation == lidGeneration else { return }
        let now = self.now()
        // Falls eine Meldung ausblieb oder die App zugeklappt gestartet ist.
        state.noteLid(closed: status.lidClosed, now: now)
        let activity = self.activity()
        let keep = DisplayOffPolicy.keepReason(keepers: keepers ?? DisplayKeepers(), activity: activity)
        if keep != nil {
            state.restartQuiet(now: now)
        } else if keepers != nil {
            state.noteClearCheck()
        }
        let decision = DisplayOffPolicy.decide(
            status: status, keep: keep, controllerIdle: activity.controllerIdle, state: state, now: now)
        logKeep(decision, keepers: keepers)
        if status.lidClosed {
            switch decision {
            case .keep(.dictation):
                state.noteLidWaitsForDictation()
                checkWhenDictationChanges()
            case .keep(.externalDisplay), .alreadyOff:
                state.noteLidHandled()
            default: break
            }
        }
        guard case .turnOff(let reason) = decision else { return }
        state.noteTurnedOff(now: now)
        let count = state.offsSinceLidClosed
        let system = self.system
        queue.async {
            guard DisplayOffPolicy.stillHolds(reason, status: system.displayStatus()) else {
                Logger.stayAwake.info("display_off_skipped reason=\(reason.rawValue, privacy: .public)")
                return
            }
            let ok = system.turnDisplaysOff()
            Logger.stayAwake.info("display_off reason=\(reason.rawValue, privacy: .public) ok=\(ok, privacy: .public) lid_count=\(count, privacy: .public)")
        }
    }

    /// Zugeklappt nicht auf den 30-s-Takt warten, sondern auf das Diktat.
    /// Läuft es dann noch, meldet sich die nächste Prüfung wieder an.
    private func checkWhenDictationChanges() {
        guard !isObservingDictation else { return }
        isObservingDictation = true
        onDictationChange { [weak self] in
            self?.isObservingDictation = false
            self?.check()
        }
    }

    /// Nur bei einem Wechsel, damit das Log sagt, warum der Bildschirm anblieb.
    private func logKeep(_ decision: DisplayOffDecision, keepers: DisplayKeepers?) {
        var text: String?
        if case .keep(let reason) = decision {
            text = reason.rawValue
            if reason == .video, let claim = keepers?.claims.first(where: \.keepsDisplayOn) {
                text = "\(reason.rawValue) process=\(claim.processName)"
            }
        }
        guard text != loggedKeep else { return }
        loggedKeep = text
        if let text { Logger.stayAwake.info("display_kept_on reason=\(text, privacy: .public)") }
    }
}

extension DisplayOffActivity {
    @MainActor
    static func live() -> DisplayOffActivity {
        let app = AppState.shared
        let controller = ControllerManager.shared
        return DisplayOffActivity(
            isDictating: DisplayOffPolicy.isDictating(
                isRecording: app.isRecording || app.isStartingRecording || app.isScreenClipRecording,
                isConverting: app.recordingPhase != .idle || app.isDictationProcessing,
                isAlertOpen: NSApp?.modalWindow != nil),
            isControllerHeld: controller.isInputHeld,
            controllerIdle: controller.secondsSinceInput)
    }

    @MainActor
    static func onLiveDictationChange(_ action: @escaping @MainActor () -> Void) {
        withObservationTracking {
            let app = AppState.shared
            _ = (app.recordingPhase, app.isScreenClipRecording, app.isDictationProcessing)
        } onChange: {
            // Kommt vor der Änderung; erst danach nachsehen.
            DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
        }
    }
}
