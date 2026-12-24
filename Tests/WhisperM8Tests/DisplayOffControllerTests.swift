import AppKit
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
            onDictationChange: { [unowned self] in dictationObservers.append($0) }, wakeCenter: wakeCenter)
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
            isBackgroundOnly: false)], isMicrophoneInUse: true)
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
}
