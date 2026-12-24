import IOKit.pwr_mgt
import XCTest
@testable import WhisperM8

/// Regeln für den Bildschirm, solange der Mac wach bleibt (WM8-186).
final class DisplayOffPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100_000)

    private func status(
        lid: Bool = false, external: Bool? = false, awake: Bool? = true, session: Bool = true, idle: TimeInterval = 0
    ) -> DisplayStatus {
        DisplayStatus(lidClosed: lid, hasExternalDisplay: external, isDisplayAwake: awake, isSessionActive: session, inputIdle: idle)
    }

    private func claim(
        _ name: String, process: String, path: String = "", bundle: String? = nil, background: Bool = false
    ) -> DisplayClaim {
        DisplayClaim(name: name, processName: process, executablePath: path, bundleIdentifier: bundle, isBackgroundOnly: background)
    }

    /// Zustand nach `clear` Prüfungen ohne Befund.
    private func state(clear: Int = 2, lid: Bool = false) -> DisplayOffState {
        var state = DisplayOffState(now: start)
        state.noteLid(closed: lid, reported: true, now: start)
        for _ in 0..<clear { state.noteClearCheck() }
        return state
    }

    private func decide(
        _ status: DisplayStatus, keep: DisplayKeepReason? = nil, controllerIdle: TimeInterval? = nil,
        state: DisplayOffState, after: TimeInterval
    ) -> DisplayOffDecision {
        DisplayOffPolicy.decide(
            status: status, keep: keep, controllerIdle: controllerIdle, state: state, now: start.addingTimeInterval(after))
    }

    // MARK: Deckel zu

    func testClosedLidWithoutExternalDisplayTurnsOffAtOnce() {
        let closed = state(clear: 0, lid: true)
        XCTAssertEqual(decide(status(lid: true), state: closed, after: 0), .turnOff(.lidClosed))
        XCTAssertEqual(decide(status(lid: true, awake: nil), state: closed, after: 0), .turnOff(.lidClosed),
                       "nennt macOS zugeklappt keinen Bildschirm, trotzdem einmal ausschalten")
        XCTAssertEqual(decide(status(lid: true, awake: false), state: closed, after: 0), .alreadyOff)
    }

    func testClosedLidWithExternalDisplayStaysOnForever() {
        XCTAssertEqual(
            decide(status(lid: true, external: true, idle: 9_999), state: state(lid: true), after: 9_999),
            .keep(.externalDisplay))
    }

    func testDisplayComingBackUnderTheLidIsTurnedOffWithGrowingDistance() {
        var closed = state(clear: 0, lid: true)
        var time: TimeInterval = 0
        for delay in [60.0, 120, 240, 480, 600, 600] {
            closed.noteCommand(succeeded: true, reason: .lidClosed, now: start.addingTimeInterval(time))
            XCTAssertEqual(decide(status(lid: true, idle: 900), state: closed, after: time + delay - 1), .wait)
            XCTAssertEqual(decide(status(lid: true, idle: 900), state: closed, after: time + delay), .turnOff(.lidClosed))
            XCTAssertEqual(decide(status(lid: true, awake: nil, idle: 900), state: closed, after: time + delay), .alreadyOff,
                           "kein Bildschirm genannt: nicht endlos wiederholen")
            time += delay
        }
    }

    /// Monitor kurz abgemeldet oder Bildschirmfreigabe: Der Deckel ist lange
    /// zu, und trotzdem arbeitet jemand am Mac.
    func testClosedForLongWaitsWhileSomeoneUsesTheMac() {
        var closed = state(clear: 0, lid: true)
        closed.noteLidHandled()
        XCTAssertEqual(decide(status(lid: true, idle: 3), state: closed, after: 3_600), .wait)
        XCTAssertEqual(decide(status(lid: true, idle: 60), state: closed, after: 3_600), .turnOff(.lidClosed))
    }

    func testReopeningTheLidStartsOver() {
        var state = state(clear: 0, lid: true)
        state.noteCommand(succeeded: true, reason: .lidClosed, now: start)
        state.noteLid(closed: false, reported: true, now: start.addingTimeInterval(70))
        state.noteLid(closed: true, reported: true, now: start.addingTimeInterval(80))
        XCTAssertEqual(state.offsSinceLidClosed, 0)
        XCTAssertEqual(decide(status(lid: true), state: state, after: 80), .turnOff(.lidClosed))
    }

    /// Der Takt kann den geschlossenen Deckel vor der Meldung ablesen.
    func testReportAfterReadingStillCountsAsJustClosed() {
        var state = DisplayOffState(now: start)
        state.noteLid(closed: true, reported: false, now: start)
        XCTAssertEqual(decide(status(lid: true), state: state, after: 1), .wait)
        state.noteLid(closed: true, reported: true, now: start)
        XCTAssertEqual(decide(status(lid: true), state: state, after: 1), .turnOff(.lidClosed))
    }

    func testClockSetBackDoesNotBlockForever() {
        var closed = state(clear: 0, lid: true)
        closed.noteCommand(succeeded: false, reason: .lidClosed, now: start.addingTimeInterval(3_600))
        XCTAssertEqual(decide(status(lid: true), state: closed, after: 0), .turnOff(.lidClosed))
    }

    func testMicrophoneUseCombines() {
        XCTAssertEqual(MicrophoneUse.combined([.free, .unknown, .inUse]), .inUse)
        XCTAssertEqual(MicrophoneUse.combined([.free, .unknown]), .unknown)
        XCTAssertEqual(MicrophoneUse.combined([.free]), .free)
        XCTAssertEqual(MicrophoneUse.combined([]), .free)
        XCTAssertEqual(DisplayOffPolicy.keepReason(keepers: .init(microphone: .unknown), activity: .init()), .microphoneUnknown)
    }

    // MARK: Deckel offen

    func testOpenLidTurnsOffAfterTenMinutesWithoutInput() {
        XCTAssertEqual(decide(status(idle: 599), state: state(), after: 5_000), .wait)
        XCTAssertEqual(decide(status(idle: 600), state: state(), after: 5_000), .turnOff(.idle))
        XCTAssertEqual(decide(status(external: true, idle: 600), state: state(), after: 5_000), .turnOff(.idle),
                       "offen gilt die Regel auch mit externem Bildschirm")
        XCTAssertEqual(decide(status(awake: false, idle: 600), state: state(), after: 5_000), .alreadyOff)
        XCTAssertEqual(decide(status(awake: nil, idle: 600), state: state(), after: 5_000), .wait)
    }

    func testControllerInputCountsAsInput() {
        XCTAssertEqual(decide(status(idle: 900), controllerIdle: 30, state: state(), after: 5_000), .wait)
        XCTAssertEqual(decide(status(idle: 900), controllerIdle: 700, state: state(), after: 5_000), .turnOff(.idle))
    }

    /// Aufgeklappt oder von selbst angegangen: Wer davor sitzt, hat noch nichts
    /// gedrückt. Die letzte Eingabe ist trotzdem Stunden her.
    func testWakingOrOpeningGivesTenFreshMinutes() {
        var state = state(lid: true)
        state.noteLid(closed: false, reported: true, now: start.addingTimeInterval(7_200))
        state.noteClearCheck()
        state.noteClearCheck()
        XCTAssertEqual(decide(status(idle: 7_200), state: state, after: 7_260), .wait)
        XCTAssertEqual(decide(status(idle: 7_800), state: state, after: 7_800), .turnOff(.idle))
    }

    /// Bleibt der Befehl wirkungslos, kommt der nächste erst nach 10 Minuten.
    func testNoRepeatInTheThirtySecondTick() {
        var state = state()
        state.noteCommand(succeeded: true, reason: .idle, now: start.addingTimeInterval(1_000))
        state.noteClearCheck()
        state.noteClearCheck()
        XCTAssertEqual(decide(status(idle: 1_030), state: state, after: 1_030), .wait)
        XCTAssertEqual(decide(status(idle: 1_600), state: state, after: 1_600), .turnOff(.idle))
    }

    /// Chrome gibt die Video-Zusicherung alle paar Sekunden kurz zurück.
    func testOneCheckWithoutAClaimIsNotEnough() {
        XCTAssertEqual(decide(status(idle: 900), state: state(clear: 1), after: 5_000), .wait)
    }

    func testReasonsKeepTheOpenDisplayOn() {
        for reason in [DisplayKeepReason.dictation, .controllerHeld, .microphone, .video] {
            XCTAssertEqual(decide(status(idle: 900), keep: reason, state: state(), after: 5_000), .keep(reason))
        }
    }

    /// Unter dem Deckel sieht niemand hin. Nur ein Diktat darf zu Ende laufen,
    /// weil die Sperre sonst das Einfügen verhindert.
    func testClosedLidOnlyWaitsForDictation() {
        for reason in [DisplayKeepReason.controllerHeld, .microphone, .video] {
            XCTAssertEqual(decide(status(lid: true), keep: reason, state: state(lid: true), after: 0), .turnOff(.lidClosed))
        }
        XCTAssertEqual(decide(status(lid: true), keep: .dictation, state: state(lid: true), after: 0), .keep(.dictation))
    }

    /// Scheitert die Umwandlung, bleibt ihre Fehlermeldung offen, bis jemand
    /// klickt. Das ist kein laufendes Diktat mehr.
    func testOpenErrorAlertIsNoDictation() {
        XCTAssertTrue(DisplayOffPolicy.isDictating(isRecording: true, isConverting: false, isErrorAlertOpen: true))
        XCTAssertTrue(DisplayOffPolicy.isDictating(isRecording: false, isConverting: true, isErrorAlertOpen: false))
        XCTAssertFalse(DisplayOffPolicy.isDictating(isRecording: false, isConverting: true, isErrorAlertOpen: true))
        XCTAssertFalse(DisplayOffPolicy.isDictating(isRecording: false, isConverting: false, isErrorAlertOpen: false))
    }

    func testAnotherUsersSessionIsNeverTurnedOff() {
        XCTAssertEqual(decide(status(session: false, idle: 900), state: state(), after: 5_000), .keep(.otherSession))
        XCTAssertEqual(decide(status(lid: true, session: false), state: state(lid: true), after: 0), .keep(.otherSession))
    }

    // MARK: Wer den Bildschirm braucht

    func testKeepReasonPrefersWhatTheAppKnows() {
        let video = DisplayKeepers(claims: [claim("Video Wake Lock", process: "Google Chrome")], microphone: .inUse)
        XCTAssertEqual(DisplayOffPolicy.keepReason(keepers: video, activity: .init(isDictating: true)), .dictation)
        XCTAssertEqual(DisplayOffPolicy.keepReason(keepers: video, activity: .init(isControllerHeld: true)), .controllerHeld)
        XCTAssertEqual(DisplayOffPolicy.keepReason(keepers: video, activity: .init()), .microphone)
        XCTAssertEqual(DisplayOffPolicy.keepReason(keepers: .init(claims: video.claims), activity: .init()), .video)
        XCTAssertNil(DisplayOffPolicy.keepReason(keepers: .init(), activity: .init()))
    }

    /// Namen aus `pmset -g log` vom 24.12.2026.
    func testRealProgramsKeepTheDisplayOn() {
        XCTAssertTrue(claim("Video Wake Lock", process: "Google Chrome", bundle: "com.google.Chrome").keepsDisplayOn)
        XCTAssertTrue(claim("Describe Activity Type", process: "zoom.us", bundle: "us.zoom.xos").keepsDisplayOn)
        XCTAssertTrue(claim("Ongoing A/V conference", process: "MacInCallService").keepsDisplayOn)
        XCTAssertTrue(claim("com.apple.coremedia.iq.ca.client-1", process: "QuickTime Player").keepsDisplayOn)
        XCTAssertTrue(claim("caffeinate command-line tool", process: "caffeinate").keepsDisplayOn, "im Zweifel an")
        XCTAssertTrue(DisplayClaim.unreadable.keepsDisplayOn, "nicht lesbar: im Zweifel an")
        XCTAssertTrue(claim("Unbekannt", process: "", background: true).keepsDisplayOn, "im Zweifel an")
    }

    func testTestBrowsersAndCapturesDoNot() {
        XCTAssertFalse(claim("Capturing", process: "chrome-headless-shell").keepsDisplayOn)
        XCTAssertFalse(claim("Video Wake Lock", process: "chrome-headless-shell").keepsDisplayOn)
        XCTAssertFalse(claim("Video Wake Lock", process: "Google Chrome for Testing").keepsDisplayOn)
        XCTAssertFalse(claim("Capturing", process: "Google Chrome", bundle: "com.google.Chrome").keepsDisplayOn)
        XCTAssertFalse(
            claim("Video Wake Lock", process: "Google Chrome", bundle: "com.google.Chrome", background: true).keepsDisplayOn,
            "normales Chrome mit --headless")
        XCTAssertFalse(
            claim("Playing video", process: "firefox", path: "/Users/x/Library/Caches/ms-playwright/firefox-1/firefox").keepsDisplayOn)
    }

    func testOnlySwitchedOnDisplayAssertionsCount() {
        func assertion(_ type: String, level: Int?) -> [String: Any] {
            var result: [String: Any] = [kIOPMAssertionTypeKey: type]
            if let level { result[kIOPMAssertionLevelKey] = NSNumber(value: level) }
            return result
        }
        XCTAssertTrue(LiveStayAwakeSystem.holdsDisplay(assertion("NoDisplaySleepAssertion", level: 255)))
        XCTAssertTrue(LiveStayAwakeSystem.holdsDisplay(assertion("PreventUserIdleDisplaySleep", level: 255)))
        XCTAssertTrue(LiveStayAwakeSystem.holdsDisplay(assertion("PreventUserIdleDisplaySleep", level: nil)))
        XCTAssertFalse(LiveStayAwakeSystem.holdsDisplay(assertion("PreventUserIdleDisplaySleep", level: 0)), "coreaudiod")
        XCTAssertFalse(LiveStayAwakeSystem.holdsDisplay(assertion("InternalPreventDisplaySleep", level: 255)), "powerd")
        XCTAssertFalse(LiveStayAwakeSystem.holdsDisplay(assertion("UserIsActive", level: 255)))
        XCTAssertFalse(LiveStayAwakeSystem.holdsDisplay(assertion("PreventUserIdleSystemSleep", level: 255)))
    }

    /// Teuer abgefragt wird nur, wenn die Antwort etwas ändern kann.
    func testKeepersAreOnlyReadWhenNeeded() {
        XCTAssertFalse(DisplayOffPolicy.needsKeepers(status(idle: 59)))
        XCTAssertTrue(DisplayOffPolicy.needsKeepers(status(idle: 60)))
        XCTAssertFalse(DisplayOffPolicy.needsKeepers(status(lid: true, idle: 900)), "unter dem Deckel zählen sie nicht")
        XCTAssertFalse(DisplayOffPolicy.needsKeepers(status(lid: true, external: true)))
        XCTAssertFalse(DisplayOffPolicy.needsKeepers(status(awake: false, idle: 900)))
        XCTAssertFalse(DisplayOffPolicy.needsKeepers(status(session: false, idle: 900)))
    }

    // MARK: Systemzugriff

    /// Nur die Sperre prüfen, nie die echte Funktion aufrufen: Ginge die
    /// Sperre kaputt, würde sonst der Testlauf den Bildschirm ausschalten.
    func testLiveSystemIsLockedInTests() {
        XCTAssertFalse(LiveStayAwakeSystem.mayTouchDisplays)
    }

    func testClamshellMessageMatchesTheHeader() {
        XCTAssertEqual(LidObserver.clamshellMessage, 0xE003_4100)
    }
}
