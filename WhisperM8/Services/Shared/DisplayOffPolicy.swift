import Foundation

/// Lage von Deckel, Bildschirmen und Eingabe. Billig abzulesen.
struct DisplayStatus: Equatable, Sendable {
    var lidClosed: Bool
    /// Irgendein angeschlossener Bildschirm, der nicht eingebaut ist.
    /// `nil`, wenn macOS die Liste nicht hergibt. Eine leere Liste ist `false`.
    var hasExternalDisplay: Bool?
    /// `nil`, wenn macOS gerade keinen Bildschirm nennt.
    var isDisplayAwake: Bool?
    /// Ist diese Anmeldung vorn? Nach einem schnellen Benutzerwechsel nicht.
    var isSessionActive: Bool
    /// Sekunden seit der letzten Eingabe mit Maus, Trackpad oder Tastatur.
    var inputIdle: TimeInterval
}

/// Ein Programm, das macOS bittet, den Bildschirm anzulassen.
struct DisplayClaim: Equatable, Sendable {
    /// Name der Zusicherung, etwa „Video Wake Lock“ oder „Capturing“.
    var name: String
    var processName: String
    var executablePath: String
    var bundleIdentifier: String?
    /// Läuft ohne Dock-Symbol und Fenster (`activationPolicy == .prohibited`).
    var isBackgroundOnly: Bool

    /// Chromium meldet „Capturing“ für Bildschirmfotos und Mitschnitte einer
    /// Seite, nie für ein laufendes Video.
    static let captureName = "Capturing"
    /// Steht für „nicht lesbar“: Dann könnte ein Video laufen.
    static let unreadable = DisplayClaim(
        name: "unreadable", processName: "", executablePath: "", bundleIdentifier: nil, isBackgroundOnly: false)
    static let testBrowserNames: Set<String> = ["chrome-headless-shell", "headless_shell", "Google Chrome for Testing"]
    static let testBrowserPaths = ["/ms-playwright/", "/.cache/puppeteer/"]
    /// Diese Browser haben immer ein Dock-Symbol, außer mit `--headless`.
    static let headlessCapableBundles: Set<String> = [
        "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
    ]

    var isTestBrowser: Bool {
        Self.testBrowserNames.contains(processName)
            || Self.testBrowserPaths.contains { executablePath.contains($0) }
            || (isBackgroundOnly && bundleIdentifier.map(Self.headlessCapableBundles.contains) == true)
    }

    /// Alles, was weder Test-Browser noch reiner Mitschnitt ist, zählt: Im
    /// Zweifel bleibt der Bildschirm an.
    var keepsDisplayOn: Bool { name != Self.captureName && !isTestBrowser }
}

/// Wer den Bildschirm braucht, vom System abgelesen.
struct DisplayKeepers: Equatable, Sendable {
    var claims: [DisplayClaim] = []
    var microphone = MicrophoneUse.free
}

enum MicrophoneUse: Equatable, Sendable {
    case free
    case inUse
    /// CoreAudio gab für mindestens ein Gerät keine Antwort.
    case unknown

    /// Ein sicheres „in Benutzung“ schlägt „unbekannt“, das schlägt „frei“.
    static func combined(_ uses: [MicrophoneUse]) -> MicrophoneUse {
        if uses.contains(.inUse) { return .inUse }
        return uses.contains(.unknown) ? .unknown : .free
    }
}

/// Was in WhisperM8 selbst gerade läuft.
struct DisplayOffActivity: Equatable, Sendable {
    var isDictating = false
    /// Am Controller ist eine Taste oder ein Stick gehalten (Push-to-talk).
    var isControllerHeld = false
    /// Sekunden seit der letzten Eingabe am Controller; `nil` = noch keine.
    var controllerIdle: TimeInterval?
}

enum DisplayKeepReason: String, Equatable, Sendable {
    case otherSession
    case externalDisplay
    case dictation
    case controllerHeld
    case microphone
    case microphoneUnknown
    case video
}

enum DisplayOffReason: String, Equatable, Sendable {
    case lidClosed
    case idle
}

enum DisplayOffDecision: Equatable, Sendable {
    case turnOff(DisplayOffReason)
    case keep(DisplayKeepReason)
    case alreadyOff
    case wait
}

/// Was sich die Regel zwischen zwei Prüfungen merkt.
struct DisplayOffState: Equatable, Sendable {
    /// Ab hier zählen die 10 Minuten frühestens: Bildschirm wieder an, Deckel
    /// auf, zuletzt gebraucht oder zuletzt ausgeschaltet.
    private(set) var quietSince: Date
    /// Letzter Befehl, ob gelungen oder nicht.
    private(set) var lastCommandAt: Date?
    /// Gescheiterte Befehle hintereinander.
    private(set) var failures = 0
    private(set) var isLidClosed = false
    private(set) var lidOpenedAt: Date?
    /// Zugeklappt, aber noch nicht darauf reagiert: Dann geht der Bildschirm
    /// aus, ohne dass die letzte Eingabe zählt.
    private(set) var isLidOffPending = false
    /// Wie oft seit dem Zuklappen wirklich ausgeschaltet wurde.
    private(set) var offsSinceLidClosed = 0
    private(set) var displaysChangedAt: Date?
    /// Prüfungen hintereinander, bei denen niemand den Bildschirm brauchte.
    private(set) var clearChecks = 0

    init(now: Date) { quietSince = now }

    /// `reported`: Das System hat das Zuklappen gemeldet. Nur abgelesen (App
    /// zugeklappt gestartet, Meldung verpasst) weiß niemand, wie lange der
    /// Deckel schon zu ist; dann zählen Eingaben.
    mutating func noteLid(closed: Bool, reported: Bool, now: Date) {
        if closed != isLidClosed {
            isLidClosed = closed
            if closed {
                // Nur kurz offen (flatternder Sensor): Der Abstand läuft weiter.
                if !DisplayOffPolicy.isWithin(DisplayOffPolicy.lidFlutter, of: lidOpenedAt, now: now) {
                    offsSinceLidClosed = 0
                    failures = 0
                }
            } else {
                lidOpenedAt = now
                isLidOffPending = false
                restartQuiet(now: now)
            }
        }
        if closed, reported, offsSinceLidClosed == 0 { isLidOffPending = true }
    }

    /// Der Bildschirm ging an, oder jemand braucht ihn.
    mutating func restartQuiet(now: Date) {
        quietSince = now
        clearChecks = 0
    }

    mutating func noteClearCheck() { clearChecks += 1 }

    /// Ein externer Bildschirm übernimmt, oder es ist schon dunkel.
    mutating func noteLidHandled() { isLidOffPending = false }

    /// Zugeklappt läuft ein Diktat: direkt danach ausschalten.
    mutating func noteLidWaitsForDictation() { isLidOffPending = isLidClosed }

    /// Es wurde eine Weile nicht geprüft: Altes sagt nichts mehr.
    mutating func noteInactive() {
        clearChecks = 0
        isLidOffPending = false
    }

    mutating func noteDisplaysChanged(now: Date) { displaysChangedAt = now }

    /// Erst nach der Rückmeldung des Befehls.
    mutating func noteCommand(succeeded: Bool, reason: DisplayOffReason, now: Date) {
        lastCommandAt = now
        guard succeeded else {
            failures += 1
            return
        }
        failures = 0
        isLidOffPending = false
        restartQuiet(now: now)
        if reason == .lidClosed { offsSinceLidClosed += 1 }
    }
}

/// Pure Regeln: wann der Bildschirm ausgeht, solange die App den Mac wach hält
/// (WM8-186).
enum DisplayOffPolicy {
    static let idleLimit: TimeInterval = 10 * 60
    /// Zwischen zwei Befehlen liegt immer mindestens so viel, auch wenn der
    /// Deckelsensor flattert.
    static let minimumGap: TimeInterval = 5
    static let retryFirst: TimeInterval = 60
    static let retryMax: TimeInterval = 10 * 60
    /// War der Deckel kürzer offen, gilt das nicht als neues Zuklappen.
    static let lidFlutter: TimeInterval = 2
    /// So lange nach einem Monitorwechsel ist die Liste der Bildschirme nicht
    /// verlässlich.
    static let displaySettle: TimeInterval = 3
    /// Chrome gibt seine Video-Zusicherung zwischendurch kurz zurück und holt
    /// sie neu. Eine einzelne Prüfung ohne Zusicherung heißt deshalb nichts.
    static let requiredClearChecks = 2
    /// Bei einer jüngeren Eingabe benutzt gerade jemand den Mac.
    static let inUseIdle: TimeInterval = 60

    /// Zugeklappt wieder angegangen oder Befehl gescheitert: 1, 2, 4, 8, dann
    /// alle 10 Minuten.
    static func retryDelay(after count: Int) -> TimeInterval {
        guard count > 0 else { return 0 }
        return min(retryMax, retryFirst * pow(2, Double(min(count, 10) - 1)))
    }

    /// Liegt `date` weniger als `span` zurück? Eine zurückgestellte Uhr sperrt
    /// damit nichts auf Dauer.
    static func isWithin(_ span: TimeInterval, of date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return (0..<span).contains(now.timeIntervalSince(date))
    }

    /// Lohnt es sich, Zusicherungen und Mikrofon abzufragen?
    static func needsKeepers(_ status: DisplayStatus) -> Bool {
        // Unter dem Deckel ändert die Antwort nichts.
        status.isSessionActive && status.isDisplayAwake != false && !status.lidClosed
            && status.inputIdle >= inUseIdle
    }

    static func keepReason(keepers: DisplayKeepers, activity: DisplayOffActivity) -> DisplayKeepReason? {
        if activity.isDictating { return .dictation }
        if activity.isControllerHeld { return .controllerHeld }
        if keepers.microphone == .inUse { return .microphone }
        if keepers.claims.contains(where: \.keepsDisplayOn) { return .video }
        if keepers.microphone == .unknown { return .microphoneUnknown }
        return nil
    }

    /// Scheitert die Umwandlung, wartet ihre Fehlermeldung auf einen Klick.
    /// Zugeklappt könnte das Stunden dauern, deshalb zählt sie nicht mehr.
    static func isDictating(isRecording: Bool, isConverting: Bool, isErrorAlertOpen: Bool) -> Bool {
        isRecording || (isConverting && !isErrorAlertOpen)
    }

    static func decide(
        status: DisplayStatus,
        keep: DisplayKeepReason?,
        controllerIdle: TimeInterval?,
        state: DisplayOffState,
        now: Date
    ) -> DisplayOffDecision {
        guard status.isSessionActive else { return .keep(.otherSession) }
        // Liste nicht lesbar oder gerade im Umbau: nächster Takt.
        guard let hasExternalDisplay = status.hasExternalDisplay else { return .wait }
        if isWithin(displaySettle, of: state.displaysChangedAt, now: now) { return .wait }
        if status.lidClosed, hasExternalDisplay { return .keep(.externalDisplay) }
        if status.isDisplayAwake == false { return .alreadyOff }
        // Unter dem Deckel sieht niemand hin, Video und Call laufen auch dunkel
        // weiter. Ein Diktat bräche die Sperre beim Einfügen ab.
        if let keep, !status.lidClosed || keep == .dictation { return .keep(keep) }
        let gap = max(minimumGap, retryDelay(after: state.failures))
        if isWithin(gap, of: state.lastCommandAt, now: now) { return .wait }

        if status.lidClosed {
            // Direkt nach dem Zuklappen oder Diktat zählt die letzte Eingabe
            // nicht. Danach schon: Wer per Bildschirmfreigabe arbeitet oder
            // gerade seinen Monitor aufweckt, soll nicht vor einem gesperrten
            // Mac sitzen.
            if state.isLidOffPending { return .turnOff(.lidClosed) }
            guard status.inputIdle >= inUseIdle else { return .wait }
            if state.offsSinceLidClosed > 0, status.isDisplayAwake == nil { return .alreadyOff }
            let distance = retryDelay(after: state.offsSinceLidClosed)
            return isWithin(distance, of: state.lastCommandAt, now: now) ? .wait : .turnOff(.lidClosed)
        }

        guard status.isDisplayAwake == true, state.clearChecks >= requiredClearChecks else { return .wait }
        let idle = min(status.inputIdle, controllerIdle ?? .infinity, now.timeIntervalSince(state.quietSince))
        return idle >= idleLimit ? .turnOff(.idle) : .wait
    }
}
