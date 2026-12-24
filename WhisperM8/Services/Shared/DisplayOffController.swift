import AppKit
import Foundation
import Observation
import os

/// Widerrufbare Freigabe für einen Ausschaltbefehl. Der Main Thread beschließt,
/// die Queue führt aus; dazwischen kann der Knopf ausgehen oder jemand
/// aufklappen. Jeder Widerruf entwertet alle bis dahin ausgegebenen Nummern.
final class DisplayOffPermit: Sendable {
    private let generation = OSAllocatedUnfairLock(initialState: 0)

    var ticket: Int { generation.withLock { $0 } }
    func revoke() { generation.withLock { $0 += 1 } }
    func isValid(_ ticket: Int) -> Bool { self.ticket == ticket }
}

/// Schaltet den Bildschirm aus, solange der Wach-Knopf den Mac wach hält und
/// niemand hinsieht (WM8-186): sofort beim Zuklappen ohne externen Bildschirm,
/// sonst nach 10 Minuten ohne Eingabe. Die Regeln stehen in `DisplayOffPolicy`.
///
/// Die App weckt den Bildschirm nie selbst und ändert keine Systemeinstellung.
/// Gehört dem `StayAwakeController`; der ruft `check()` in seinem 30-s-Takt auf
/// und startet in der Test-Instanz nichts davon.
///
/// Vor jedem Befehl läuft die ganze Regel ein zweites Mal mit frisch
/// abgelesenem Stand. Danach zählt nur noch die Freigabe (`DisplayOffPermit`).
@MainActor
final class DisplayOffController {
    /// Hält die App den Mac gerade wach? Setzt der `StayAwakeController`.
    var isHoldingAwake: @MainActor () -> Bool = { false }
    /// Gehört das Wachhalten noch dieser App? Gefragt auf der Queue, direkt vor
    /// dem Befehl: Nach einer Übergabe entscheidet die neue App.
    var ownsStayAwake: @Sendable () -> Bool = { true }

    private let system: StayAwakeSystem
    private let preferences: AppPreferences
    private let now: () -> Date
    private let activity: @MainActor () -> DisplayOffActivity
    /// Meldet sich einmal, sobald sich am Diktat etwas ändert.
    private let onDictationChange: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let wakeCenter: NotificationCenter
    private let appCenter: NotificationCenter
    private let displayIDs: @MainActor () -> [UInt32]?
    private var knownDisplayIDs: [UInt32]?
    /// Eigene Queue: Das Zuklappen soll nicht hinter `sudo` oder `pmset -g` warten.
    let queue = DispatchQueue(label: "com.whisperm8.display-off", qos: .utility)
    private let permit = DisplayOffPermit()

    private(set) var state: DisplayOffState
    private var lidObserver: AnyObject?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isObservingDictation = false
    private var isCommandRunning = false
    private var isStopped = false
    private var loggedKeep: String?

    init(
        system: StayAwakeSystem,
        preferences: AppPreferences,
        now: @escaping () -> Date,
        activity: @escaping @MainActor () -> DisplayOffActivity,
        onDictationChange: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
            = DisplayOffActivity.onLiveDictationChange,
        wakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        appCenter: NotificationCenter = .default,
        displayIDs: @escaping @MainActor () -> [UInt32]? = { LiveStayAwakeSystem.onlineDisplays() }
    ) {
        self.system = system
        self.preferences = preferences
        self.now = now
        self.activity = activity
        self.onDictationChange = onDictationChange
        self.wakeCenter = wakeCenter
        self.appCenter = appCenter
        self.displayIDs = displayIDs
        state = DisplayOffState(now: now())
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    // MARK: - Ein und Aus

    func start() {
        guard !isStopped, observers.isEmpty else { return }
        state.restartQuiet(now: now())
        knownDisplayIDs = displayIDs()
        lidObserver = system.observeLid { [weak self] closed in
            Self.onMain { self?.lidChanged(closed: closed) }
        }
        // Geht der Bildschirm an, sitzt vielleicht jemand davor, ohne schon
        // etwas gedrückt zu haben (Aufklappen, Touch ID): Die 10 Minuten
        // beginnen dann neu.
        observe(wakeCenter, NSWorkspace.screensDidWakeNotification) { $0.someoneMayLook() }
        observe(wakeCenter, NSWorkspace.sessionDidBecomeActiveNotification) { $0.someoneMayLook() }
        observe(wakeCenter, NSWorkspace.sessionDidResignActiveNotification) { $0.revoke() }
        observe(appCenter, NSApplication.didChangeScreenParametersNotification) { $0.displaysChanged() }
    }

    /// Beim Beenden: Danach schaltet diese App nichts mehr aus.
    func stop() {
        isStopped = true
        permit.revoke()
        lidObserver = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    /// Entwertet einen schon beschlossenen Befehl.
    func revoke() { permit.revoke() }

    private var isActive: Bool {
        !isStopped && isHoldingAwake() && preferences.isStayAwakeDisplayOffEnabled
    }

    // MARK: - Ereignisse

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (DisplayOffController) -> Void
    ) {
        // Ohne Queue: AppKit meldet auf dem Main Thread, auch hinter einem Dialog.
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            guard Thread.isMainThread else {
                Self.onMain { if let self { body(self) } }
                return
            }
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        observers.append((center, token))
    }

    private func lidChanged(closed: Bool) {
        guard !isStopped else { return }
        permit.revoke()
        state.noteLid(closed: closed, reported: true, now: now())
        if closed { check() }
    }

    private func someoneMayLook() {
        permit.revoke()
        state.restartQuiet(now: now())
        if state.isLidOffPending { check() }
    }

    private func displaysChanged() {
        // Dieselbe Meldung kommt auch, wenn nur der HDR-Spielraum schwankt.
        let ids = displayIDs()
        guard ids == nil || ids != knownDisplayIDs else { return }
        knownDisplayIDs = ids
        permit.revoke()
        state.noteDisplaysChanged(now: now())
        guard state.isLidOffPending else { return }
        // Gerade zugeklappt: nicht bis zum nächsten Takt warten.
        queue.asyncAfter(deadline: .now() + DisplayOffPolicy.displaySettle + 0.2) { [weak self] in
            Self.onMain { self?.check() }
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

    /// Auf den Main Thread, auch hinter einem offenen Dialog. `runModal()` aus
    /// einem Task heraus hält die Main-Queue an, `Task { @MainActor }` käme erst
    /// nach dem Klick an.
    private nonisolated static func onMain(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated { action() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    // MARK: - Prüfen und ausschalten

    /// Liest die Lage ab und schaltet aus, wenn die Regel es zweimal sagt.
    /// `completion` kommt, wenn nichts mehr aussteht (Tests warten darauf).
    func check(completion: (@MainActor () -> Void)? = nil) {
        guard isActive else {
            state.noteInactive()
            completion?()
            return
        }
        let ticket = permit.ticket
        evaluate(ticket: ticket, isConfirmation: false) { [weak self] reason in
            guard let self, reason != nil, !self.isCommandRunning else {
                completion?()
                return
            }
            // Dieselbe Regel noch einmal mit frischem Stand: Das Ablesen kann
            // gedauert haben.
            self.evaluate(ticket: ticket, isConfirmation: true) { [weak self] reason in
                guard let self, let reason, !self.isCommandRunning else {
                    completion?()
                    return
                }
                self.turnOff(reason, ticket: ticket, completion: completion)
            }
        }
    }

    private func evaluate(
        ticket: Int, isConfirmation: Bool, then: @escaping @MainActor (DisplayOffReason?) -> Void
    ) {
        let system = self.system
        queue.async { [weak self] in
            let status = system.displayStatus()
            let keepers = DisplayOffPolicy.needsKeepers(status) ? system.displayKeepers() : nil
            Self.onMain {
                then(self?.decide(status: status, keepers: keepers, ticket: ticket, isConfirmation: isConfirmation))
            }
        }
    }

    private func decide(
        status: DisplayStatus, keepers: DisplayKeepers?, ticket: Int, isConfirmation: Bool
    ) -> DisplayOffReason? {
        guard isActive, permit.isValid(ticket) else { return nil }
        let now = self.now()
        // Falls eine Meldung ausblieb oder die App zugeklappt gestartet ist.
        state.noteLid(closed: status.lidClosed, reported: false, now: now)
        let activity = self.activity()
        let keep = DisplayOffPolicy.keepReason(keepers: keepers ?? DisplayKeepers(), activity: activity)
        if keep != nil {
            state.restartQuiet(now: now)
        } else if keepers != nil, !isConfirmation {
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
        guard case .turnOff(let reason) = decision else { return nil }
        return reason
    }

    private func turnOff(_ reason: DisplayOffReason, ticket: Int, completion: (@MainActor () -> Void)?) {
        isCommandRunning = true
        let (system, permit, ownsStayAwake) = (self.system, self.permit, self.ownsStayAwake)
        // Nur ein Lesen aus `UserDefaults`, das ist von jedem Thread erlaubt.
        nonisolated(unsafe) let preferences = self.preferences
        queue.async { [weak self] in
            // `nil` = verworfen, zählt nicht als Versuch. Ganz zuletzt die
            // Eingabe: Während der Abfragen davor kann jemand die Maus bewegt
            // haben. Zugeklappt zählt sie hier nicht.
            var succeeded: Bool?
            if ownsStayAwake(), preferences.isStayAwakeDisplayOffEnabled, permit.isValid(ticket),
               reason == .lidClosed || system.inputIdle() >= DisplayOffPolicy.idleLimit {
                succeeded = system.turnDisplaysOff()
            }
            Self.onMain {
                if let self {
                    self.isCommandRunning = false
                    if let succeeded { self.state.noteCommand(succeeded: succeeded, reason: reason, now: self.now()) }
                    let result = succeeded.map { $0 ? "ok" : "failed" } ?? "revoked"
                    Logger.stayAwake.info("display_off reason=\(reason.rawValue, privacy: .public) result=\(result, privacy: .public) lid_count=\(self.state.offsSinceLidClosed, privacy: .public)")
                }
                completion?()
            }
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
        let controller = ControllerManager.shared
        return DisplayOffActivity(
            isDictating: isDictating(AppState.shared),
            isControllerHeld: controller.isInputHeld,
            controllerIdle: controller.secondsSinceInput)
    }

    @MainActor
    static func isDictating(_ app: AppState) -> Bool {
        DisplayOffPolicy.isDictating(
            isRecording: app.isRecording || app.isStartingRecording || app.isScreenClipRecording,
            isConverting: app.recordingPhase != .idle || app.isDictationProcessing,
            isErrorAlertOpen: app.isDictationErrorAlertOpen)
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
