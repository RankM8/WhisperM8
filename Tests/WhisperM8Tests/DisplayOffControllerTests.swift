import AppKit
import os
import XCTest
@testable import WhisperM8

/// Ablauf rund um `DisplayOffPolicy` mit einem erfundenen System. Kein Test
/// fasst einen echten Bildschirm an.
@MainActor
final class DisplayOffControllerTests: XCTestCase {
    private var system: FakeStayAwakeSystem!
    private var preferences: AppPreferences!
    private var suiteName: String!
    private var clock = Date(timeIntervalSince1970: 100_000)
    private var activity = DisplayOffActivity()
    private var holding = true
    private var displayIDs: [UInt32]? = [1]
    private var controllerQueue: DispatchQueue?
    private var dictationObservers: [@MainActor () -> Void] = []
    private let wakeCenter = NotificationCenter()

    override func setUp() async throws {
        system = FakeStayAwakeSystem(installed: true)
        suiteName = "display-off-\(UUID().uuidString)"
        preferences = AppPreferences(defaults: UserDefaults(suiteName: suiteName)!)
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func makeController() -> DisplayOffController {
        let controller = DisplayOffController(
            system: system, preferences: preferences, now: { [unowned self] in clock },
            activity: { [unowned self] in activity },
            onDictationChange: { [unowned self] in dictationObservers.append($0) },
            wakeCenter: wakeCenter, appCenter: wakeCenter,
            displayIDs: { [unowned self] in displayIDs })
        controller.isHoldingAwake = { [unowned self] in holding }
        controller.start()
        controllerQueue = controller.queue
        return controller
    }

    /// Eine Prüfung bis nach ihrer Entscheidung. Alles davor Angestoßene ist
    /// dann auch durch: eine serielle Queue, ein Main Thread.
    private func check(_ controller: DisplayOffController, after seconds: TimeInterval = 30, idle: TimeInterval? = nil) async {
        clock += seconds
        if let idle { system.display.inputIdle = idle }
        await flush(controller)
    }

    private func flush(_ controller: DisplayOffController) async {
        await withCheckedContinuation { continuation in controller.check { continuation.resume() } }
    }

    /// Wie die echte Beobachtung meldet sich jeder Beobachter nur einmal.
    private func dictationChanged() {
        let observers = dictationObservers
        dictationObservers = []
        observers.forEach { $0() }
    }

    /// Der Befehl läuft nach der Entscheidung noch über die Queue.
    private func assertOffs(_ expected: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<250 where system.displayOffs < expected { try? await Task.sleep(for: .milliseconds(20)) }
        // Auch ein Befehl zu viel soll auffallen: alles Angestoßene abwarten.
        for _ in 0..<2 { await withCheckedContinuation { done in controllerQueue?.async { done.resume() } ?? done.resume() } }
        XCTAssertEqual(system.displayOffs, expected, message, file: file, line: line)
    }

    /// Klappt zu oder auf und wartet, bis der Controller es weiß.
    private func moveLid(closed: Bool, _ controller: DisplayOffController) async {
        system.moveLid(closed: closed)
        for _ in 0..<250 where controller.state.isLidClosed != closed { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(controller.state.isLidClosed, closed)
    }

    func testClosingTheLidTurnsOffAtOnceAndOnlyWhileHoldingAwake() async {
        let controller = makeController()
        await moveLid(closed: true, controller)
        await assertOffs(1)

        await moveLid(closed: false, controller)
        holding = false
        clock += 60
        system.display.isDisplayAwake = true
        await moveLid(closed: true, controller)
        await flush(controller)
        await assertOffs(1, "ohne Wachhalten bleibt alles bei macOS")
        XCTAssertTrue(controller.state.isLidClosed)
    }

    func testExternalDisplayKeepsClamshellModeOn() async {
        let controller = makeController()
        system.display.hasExternalDisplay = true
        await moveLid(closed: true, controller)
        await check(controller, after: 5_000, idle: 5_000)
        await assertOffs(0)
    }

    func testDisplayWakingUnderTheLidIsTurnedOffAgainWithDistance() async {
        let controller = makeController()
        await moveLid(closed: true, controller)
        await assertOffs(1)
        system.display.isDisplayAwake = true
        await check(controller, after: 30, idle: 900)
        await assertOffs(1, "nicht im Takt")
        await check(controller, after: 30)
        await assertOffs(2)
    }

    func testTestBrowserDoesNotKeepTheDisplayOn() async {
        let controller = makeController()
        system.keepers.claims = [DisplayClaim(
            name: "Capturing", processName: "chrome-headless-shell", executablePath: "", bundleIdentifier: nil, isBackgroundOnly: false)]
        await check(controller, after: 570, idle: 570)
        await assertOffs(0)
        await check(controller, after: 30, idle: 600)
        await assertOffs(1)
        await check(controller, after: 30, idle: 630)
        await assertOffs(1, "schon aus")
    }

    /// Nach dem Ende des Videos beginnen die 10 Minuten neu.
    func testVideoRestartsTheTenMinutes() async {
        let controller = makeController()
        system.keepers.claims = [DisplayClaim(
            name: "Video Wake Lock", processName: "Google Chrome", executablePath: "", bundleIdentifier: "com.google.Chrome", isBackgroundOnly: false)]
        await check(controller, after: 3_600, idle: 3_600)
        await assertOffs(0)
        system.keepers = DisplayKeepers()
        await check(controller, after: 30, idle: 3_630)
        await check(controller, after: 540, idle: 4_170)
        await assertOffs(0)
        await check(controller, after: 30, idle: 4_200)
        await assertOffs(1)
    }

    /// Ein Programm, das Mikrofon oder Video dauernd offen hält, darf den
    /// Bildschirm unter dem Deckel nicht leuchten lassen.
    func testVideoCallAndMicrophoneDoNotKeepTheClosedLidOn() async {
        let controller = makeController()
        system.keepers = DisplayKeepers(claims: [DisplayClaim(
            name: "Video Wake Lock", processName: "Google Chrome", executablePath: "", bundleIdentifier: "com.google.Chrome",
            isBackgroundOnly: false)], microphone: .inUse)
        activity.isControllerHeld = true
        await moveLid(closed: true, controller)
        await flush(controller)
        await assertOffs(1)
    }

    /// Das Diktat läuft zugeklappt zu Ende, dann geht der Bildschirm direkt
    /// aus: ohne auf den Takt zu warten, und obwohl der Hotkey eben eine
    /// Eingabe war.
    func testClosedLidWaitsForDictationAndTurnsOffRightAfter() async {
        let controller = makeController()
        activity.isDictating = true
        system.display.inputIdle = 1
        await moveLid(closed: true, controller)
        await flush(controller)
        await assertOffs(0)

        clock += 40
        dictationChanged()
        await flush(controller)
        await assertOffs(0, "die Umwandlung läuft noch")

        clock += 5
        activity.isDictating = false
        dictationChanged()
        await assertOffs(1)
    }

    /// Scheitert ein Diktat, wartet die Meldung aus einem Block der Main-Queue
    /// heraus auf einen Klick. Bis dahin kommt dort nichts mehr an, zugeklappt
    /// muss der Bildschirm trotzdem ausgehen. Dieser Test läuft selbst in so
    /// einem Block und dreht nur den Lauf eines Dialogs weiter.
    func testClosedLidTurnsOffBehindAnOpenAlert() async {
        let controller = makeController()
        runLikeAnOpenAlert { system.moveLid(closed: true) }
        XCTAssertEqual(system.displayOffs, 1)
        XCTAssertTrue(controller.state.isLidClosed)
    }

    private func runLikeAnOpenAlert(_ start: () -> Void) {
        start()
        // Ein Zeitgeber hält den Lauf am Leben, wie die Ereignisse eines Dialogs.
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let deadline = Date().addingTimeInterval(3)
        while system.displayOffs == 0, Date() < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
        }
    }

    /// Zugeklappt, während die App den Mac nicht wach hielt: Beginnt Stunden
    /// später ein Chat zu arbeiten, gilt das nicht mehr als gerade zugeklappt.
    func testClosingWithoutHoldingAwakeIsNotRemembered() async {
        let controller = makeController()
        holding = false
        await moveLid(closed: true, controller)
        await flush(controller)
        holding = true
        await check(controller, after: 7_200, idle: 1)
        await assertOffs(0)
        await check(controller, after: 60, idle: 61)
        await assertOffs(1)
    }

    /// Mit externem Bildschirm zugeklappt gearbeitet: Meldet der sich kurz ab,
    /// während jemand tippt, bleibt es ruhig.
    func testExternalDisplayDroppingOutWhileInUseChangesNothing() async {
        let controller = makeController()
        system.display.hasExternalDisplay = true
        await moveLid(closed: true, controller)
        await flush(controller)
        system.display.hasExternalDisplay = false
        await check(controller, after: 5, idle: 1)
        await assertOffs(0)
        await check(controller, after: 60, idle: 61)
        await assertOffs(1)
    }

    func testWakeNotificationGivesTenFreshMinutes() async {
        let controller = makeController()
        await check(controller, after: 3_000, idle: 3_000)
        await check(controller, after: 30, idle: 3_030)
        await assertOffs(1)
        clock += 3_600
        system.display.isDisplayAwake = true
        wakeCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        await check(controller, after: 30, idle: 6_660)
        await check(controller, after: 30, idle: 6_690)
        await assertOffs(1, "wer gerade aufweckt, sieht mehr als 30 Sekunden")
        await check(controller, after: 540, idle: 7_230)
        await assertOffs(2)
    }

    /// Prüfungen von vor einer Pause des Wachhaltens zählen nicht mehr.
    func testPauseForgetsEarlierClearChecks() async {
        let controller = makeController()
        await check(controller, after: 100, idle: 100)
        await check(controller, after: 30, idle: 130)
        holding = false
        await check(controller, after: 30, idle: 160)
        holding = true
        await check(controller, after: 3_600, idle: 3_760)
        await assertOffs(0, "eine einzelne Prüfung kann Chromes Lücke treffen")
        await check(controller, after: 30, idle: 3_790)
        await assertOffs(1)
    }

    func testSwitchInSettingsTurnsItOffCompletely() async {
        XCTAssertTrue(preferences.isStayAwakeDisplayOffEnabled, "ab Werk an")
        preferences.isStayAwakeDisplayOffEnabled = false
        let controller = makeController()
        await moveLid(closed: true, controller)
        await check(controller, after: 5_000, idle: 5_000)
        await assertOffs(0)
        XCTAssertEqual(system.statusReads, 0)
    }

    /// Solange jemand am Mac sitzt, werden Zusicherungen und Mikrofone nicht gelesen.
    func testNoExpensiveReadsWhileSomeoneIsTyping() async {
        let controller = makeController()
        await check(controller, idle: 5)
        XCTAssertEqual(system.statusReads, 1)
        XCTAssertEqual(system.keeperReads, 0)
    }

    // MARK: Änderungen, während das Ausschalten schon läuft

    /// Macht den Controller bereit zum Ausschalten, hält die n-te Ablesung an,
    /// ändert etwas und lässt sie dann mit ihrem alten Stand weiterlaufen.
    private func offs(
        lid: Bool, pausingAtRead read: Int, _ change: @MainActor (DisplayOffController) -> Void
    ) async -> Int {
        system = FakeStayAwakeSystem(installed: true)
        activity = DisplayOffActivity()
        holding = true
        preferences.isStayAwakeDisplayOffEnabled = true
        let controller = makeController()
        if lid {
            system.pause(atRead: read)
            system.moveLid(closed: true)
        } else {
            await check(controller, after: 570, idle: 570)
            clock += 30
            system.display.inputIdle = 600
            system.pause(atRead: read)
            controller.check()
        }
        for _ in 0..<250 where !system.isPaused { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(system.isPaused, "Ablesung \(read) kam nicht")
        change(controller)
        system.resume()
        await settle(controller)
        return system.displayOffs
    }

    /// Alles Angestoßene abwarten: mehrmals Queue und Main Thread.
    private func settle(_ controller: DisplayOffController) async {
        for _ in 0..<8 {
            await withCheckedContinuation { done in controller.queue.async { done.resume() } }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testWithoutAChangeTheHeldCommandStillRuns() async {
        for read in 1...2 {
            let open = await offs(lid: false, pausingAtRead: read) { _ in }
            let closed = await offs(lid: true, pausingAtRead: read) { _ in }
            XCTAssertEqual([open, closed], [1, 1], "Ablesung \(read)")
        }
    }

    private func post(_ notification: Notification.Name) { wakeCenter.post(name: notification, object: nil) }

    private func changeMonitor() {
        displayIDs = (displayIDs ?? []) + [UInt32(displayIDs?.count ?? 0) + 2]
        post(NSApplication.didChangeScreenParametersNotification)
    }

    func testAnythingThatNeedsTheScreenStopsAPlannedCommand() async {
        let changes: [(String, @MainActor (DisplayOffController) -> Void)] = [
            ("Schalter aus", { _ in self.preferences.isStayAwakeDisplayOffEnabled = false }),
            ("hält nicht mehr wach", { _ in self.holding = false }),
            ("Diktat beginnt", { _ in self.activity.isDictating = true }),
            ("Taste am Controller", { _ in self.activity.isControllerHeld = true }),
            ("Eingabe am Controller", { _ in self.activity.controllerIdle = 0 }),
            ("Bildschirm geht an", { _ in self.post(NSWorkspace.screensDidWakeNotification) }),
            ("anderer Benutzer", { _ in self.post(NSWorkspace.sessionDidResignActiveNotification) }),
            ("Monitorwechsel", { _ in self.changeMonitor() }),
            ("Mikrofon", { _ in self.system.keepers.microphone = .inUse }),
            ("zugeklappt", { _ in self.system.moveLid(closed: true); self.system.display.hasExternalDisplay = true }),
        ]
        for (name, change) in changes {
            let count = await offs(lid: false, pausingAtRead: 2, change)
            XCTAssertEqual(count, 0, name)
        }
        let recent = await offs(lid: false, pausingAtRead: 1) { _ in self.system.display.inputIdle = 120 }
        XCTAssertEqual(recent, 0, "die letzte Prüfung verlangt dieselben 10 Minuten")
    }

    /// Die Maus bewegt sich, während die zweite Prüfung noch Zusicherungen und
    /// Mikrofone abfragt: Der gelesene Leerlauf ist dann schon alt.
    func testInputDuringTheSecondCheckStopsTheCommand() async {
        let count = await offs(lid: false, pausingAtRead: 2) { _ in self.system.display.inputIdle = 0 }
        XCTAssertEqual(count, 0)
        // Zugeklappt zählt die Eingabe weiter nicht.
        let closed = await offs(lid: true, pausingAtRead: 2) { _ in self.system.display.inputIdle = 0 }
        XCTAssertEqual(closed, 1)
    }

    func testReopeningAndMonitorStopAPlannedLidCommand() async {
        let changes: [(String, @MainActor (DisplayOffController) -> Void)] = [
            ("aufgeklappt", { _ in self.system.moveLid(closed: false) }),
            ("Monitor angesteckt", { _ in
                self.system.display.hasExternalDisplay = true
                self.changeMonitor()
            }),
            ("Diktat beginnt", { _ in self.activity.isDictating = true }),
        ]
        for (name, change) in changes {
            let count = await offs(lid: true, pausingAtRead: 2, change)
            XCTAssertEqual(count, 0, name)
        }
    }

    /// Widerruf im allerletzten Moment, die Regel ist schon zweimal durch.
    func testRevokedRightBeforeTheCommand() async {
        let changes: [(String, @MainActor (DisplayOffController) -> Void)] = [
            ("Schalter aus", { _ in self.preferences.isStayAwakeDisplayOffEnabled = false }),
            ("Knopf aus", { $0.revoke() }),
            ("Beenden", { $0.stop() }),
            ("Bildschirm geht an", { _ in self.post(NSWorkspace.screensDidWakeNotification) }),
        ]
        for (name, change) in changes {
            system = FakeStayAwakeSystem(installed: true)
            preferences.isStayAwakeDisplayOffEnabled = true
            let controller = makeController()
            let reached = OSAllocatedUnfairLock(initialState: false), go = DispatchSemaphore(value: 0)
            controller.ownsStayAwake = {
                reached.withLock { $0 = true }
                _ = go.wait(timeout: .now() + 5)
                return true
            }
            system.moveLid(closed: true)
            for _ in 0..<250 where !reached.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(10)) }
            change(controller)
            go.signal()
            // Ein neuer Anlauf nach dem Aufwachen darf wieder warten, zählt hier aber nicht.
            controller.ownsStayAwake = { false }
            await settle(controller)
            XCTAssertEqual(system.displayOffs, 0, name)
            XCTAssertNil(controller.state.lastCommandAt, "verworfen ist kein Versuch")
        }
    }

    // MARK: Fehler und Abstand

    func testUnreadableDisplayListNeverTurnsOff() async {
        let controller = makeController()
        system.display.hasExternalDisplay = nil
        await moveLid(closed: true, controller)
        await check(controller, after: 900, idle: 900)
        await assertOffs(0, "Fehler ist nicht dasselbe wie „kein externer“")
        system.display.hasExternalDisplay = false
        await check(controller)
        await assertOffs(1, "beim nächsten Takt lesbar")
    }

    func testMonitorChangeWaitsUntilTheListSettles() async {
        let controller = makeController()
        system.display.hasExternalDisplay = true
        await moveLid(closed: true, controller)
        await flush(controller)
        system.display.hasExternalDisplay = false
        clock += 900
        system.display.inputIdle = 900
        changeMonitor()
        await check(controller, after: 1)
        await assertOffs(0, "gerade erst gewechselt")
        await check(controller, after: 10)
        await assertOffs(1)
    }

    /// App zugeklappt gestartet: Niemand hat gerade zugeklappt, Eingaben zählen.
    func testStartingWithAClosedLidRespectsInput() async {
        system.display.lidClosed = true
        let controller = makeController()
        await check(controller, idle: 2)
        await assertOffs(0)
        await check(controller, after: 60, idle: 62)
        await assertOffs(1)
    }

    func testFailedCommandIsRetriedWithDistance() async {
        let controller = makeController()
        system.offFails = true
        await moveLid(closed: true, controller)
        await assertOffs(1)
        XCTAssertEqual(controller.state.offsSinceLidClosed, 0, "gescheitert zählt nicht als ausgeschaltet")
        await check(controller, after: 30)
        await assertOffs(1, "nicht im Takt")
        await check(controller, after: 30)
        await assertOffs(2)
        await check(controller, after: 60)
        await assertOffs(2, "der Abstand wächst")
        system.offFails = false
        await check(controller, after: 60)
        await assertOffs(3)
        XCTAssertEqual(controller.state.offsSinceLidClosed, 1)
    }

    /// Aufgeklappt gescheitert: Die 10 Minuten beginnen nicht von vorn.
    func testFailedIdleCommandIsRetriedAfterAMinute() async {
        let controller = makeController()
        system.offFails = true
        await check(controller, after: 600, idle: 600)
        await check(controller, after: 30, idle: 630)
        await assertOffs(1)
        system.offFails = false
        await check(controller, after: 60, idle: 690)
        await assertOffs(2)
    }

    func testFlutteringLidDoesNotBypassTheDistance() async {
        let controller = makeController()
        await moveLid(closed: true, controller)
        await assertOffs(1)
        for _ in 0..<4 {
            clock += 6
            await moveLid(closed: false, controller)
            system.display.isDisplayAwake = true
            clock += 1
            await moveLid(closed: true, controller)
            await flush(controller)
        }
        await assertOffs(1, "28 s Flattern, ein Befehl")
        await check(controller, after: 60, idle: 60)
        await assertOffs(2)
    }

    /// Kurz nachgesehen und wieder zugeklappt ist kein Flattern.
    func testClosingAgainAfterAShortLookTurnsOffAtOnce() async {
        let controller = makeController()
        await moveLid(closed: true, controller)
        await assertOffs(1)
        clock += 30
        await moveLid(closed: false, controller)
        system.display.isDisplayAwake = true
        clock += 8
        await moveLid(closed: true, controller)
        await assertOffs(2)
    }

    /// macOS meldet „Bildschirm geändert“ auch, wenn nur der HDR-Spielraum
    /// schwankt. Das darf das Ausschalten nicht aufhalten.
    func testScreenMessageWithoutAnotherMonitorChangesNothing() async {
        let controller = makeController()
        await check(controller, after: 570, idle: 570)
        clock += 30
        system.display.inputIdle = 600
        post(NSApplication.didChangeScreenParametersNotification)
        await flush(controller)
        await assertOffs(1)
    }

    func testUnknownMicrophoneKeepsTheOpenDisplayOn() async {
        let controller = makeController()
        system.keepers.microphone = .unknown
        await check(controller, after: 900, idle: 900)
        await check(controller, after: 30, idle: 930)
        await assertOffs(0)
    }
}
