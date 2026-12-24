import Foundation
import GameController
import XCTest
@testable import WhisperM8

/// Quelle ohne Hardware: Tests speisen Roh-Ereignisse über `onEvent` ein.
private final class FakeControllerSource: ControllerInputSource, @unchecked Sendable {
    var onEvent: (@Sendable (ControllerInputEvent, ControllerFamily) -> Void)?
    var onReset: (@Sendable () -> Void)?
    var onDeviceChange: (@MainActor (ControllerDeviceInfo?) -> Void)?

    var isStarted = false
    var backgroundAvailable = true
    var backgroundRequests: [Bool] = []
    var lights: [ControllerLightColor] = []
    var haptics: [ControllerHapticPattern] = []

    func start(queue: DispatchQueue) { isStarted = true }
    func stop() { isStarted = false }
    func setBackgroundMonitoring(_ enabled: Bool) -> Bool {
        backgroundRequests.append(enabled)
        return enabled && backgroundAvailable
    }
    func setLight(_ color: ControllerLightColor?) { if let color { lights.append(color) } }
    func play(_ pattern: ControllerHapticPattern) { haptics.append(pattern) }
}

@MainActor
private final class SpyPerformer: ControllerActionPerforming {
    var current = ControllerAppSnapshot(chat: ControllerChatState(status: .idle, profile: .claude))
    private(set) var performed: [ControllerAction] = []
    /// Volle Schnappschüsse; in der App liest jeder bei einem Claude- oder
    /// Codex-Chat einmal den unteren Bildschirmrand (`controllerScreenRead`).
    private(set) var snapshotCount = 0

    func snapshot() -> ControllerAppSnapshot {
        snapshotCount += 1
        return current
    }
    func perform(_ action: ControllerAction, in context: ControllerContext) {
        performed.append(action)
        // Wie die echte App: Nach vorn geholt, ist sie aktiv.
        if action == .bringAppToFront { current.appIsActive = true }
    }
}

/// Manager der Controller-Steuerung: Ein/Aus über die Schalter, Auflösen und
/// Ausführen von Gesten, Trockenlauf, Pause und Hintergrund-Zustand.
@MainActor
final class ControllerManagerTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var source: FakeControllerSource!
    private var performer: SpyPerformer!
    private var manager: ControllerManager!

    private static let device = ControllerDeviceInfo(
        name: "DualSense Wireless Controller", category: "DualSense",
        batteryLevel: nil, hasLight: true, hasHaptics: true)

    override func setUp() async throws {
        suiteName = "controller-manager-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        source = FakeControllerSource()
        performer = SpyPerformer()
        let defaults = defaults!
        manager = ControllerManager(source: source, preferences: { AppPreferences(defaults: defaults) })
        manager.performer = performer
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func enable(background: Bool = false) {
        defaults.set(true, forKey: PreferenceKeys.controllerEnabled)
        defaults.set(background, forKey: PreferenceKeys.controllerBackgroundEnabled)
        manager.applyPreferences()
    }

    /// Schickt Roh-Ereignisse durch die Kette und wartet, bis `count`
    /// Auflösungen auf dem Main Thread angekommen sind.
    private func send(_ events: [ControllerInputEvent], expecting count: Int) async -> [ControllerResolution] {
        manager.clearRecentResolutions()
        let done = expectation(description: "Gesten aufgelöst")
        var seen = 0
        manager.onResolution = { _ in
            seen += 1
            if seen == count { done.fulfill() }
        }
        events.forEach { source.onEvent?($0, .playStation) }
        await fulfillment(of: [done], timeout: 2)
        manager.onResolution = nil
        return manager.recentResolutions
    }

    // MARK: - Ein und Aus

    func testDoesNotStartWhileSwitchIsOff() {
        manager.applyPreferences()
        XCTAssertFalse(source.isStarted)
        XCTAssertFalse(manager.status.isRunning)
    }

    func testStartsAndStopsWithUserSwitch() {
        enable()
        XCTAssertTrue(source.isStarted)
        XCTAssertTrue(manager.status.isRunning)

        defaults.set(false, forKey: PreferenceKeys.controllerEnabled)
        manager.applyPreferences()
        XCTAssertFalse(source.isStarted)
        XCTAssertFalse(manager.status.isRunning)
    }

    /// Die Notbremse gewinnt gegen den Nutzer-Schalter.
    func testKillSwitchKeepsItOff() {
        defaults.set(false, forKey: PreferenceKeys.controllerFeatureEnabled)
        enable()
        XCTAssertFalse(source.isStarted)
    }

    // MARK: - Gesten

    func testPressResolvesAndExecutes() async {
        enable()
        let resolutions = await send([.button(.cross, pressed: true)], expecting: 1)
        XCTAssertEqual(resolutions.first?.action, .chatKey(.enter))
        XCTAssertEqual(resolutions.first?.executed, true)
        XCTAssertEqual(performer.performed, [.chatKey(.enter)])
        XCTAssertEqual(manager.status.lastButton, .cross)
    }

    func testDryRunResolvesWithoutExecuting() async {
        enable()
        manager.isDryRun = true
        let resolutions = await send([.button(.triangle, pressed: true)], expecting: 1)
        XCTAssertEqual(resolutions.first?.action, .chatKey(.space), "Runde 3: Dreieck = Leerzeichen")
        XCTAssertEqual(resolutions.first?.executed, false)
        XCTAssertEqual(performer.performed, [])
    }

    /// R2 löst erst ab halbem Hub aus — ein aufliegender Finger nicht.
    func testTriggerNeedsHalfTravel() async {
        enable()
        source.onEvent?(.trigger(.r2, value: 0.02), .playStation)
        let resolutions = await send([.trigger(.r2, value: 0.8)], expecting: 1)
        XCTAssertEqual(resolutions.map(\.action), [.dictationToggle])
    }

    func testPausedIgnoresEverythingButTheChord() async {
        enable()
        manager.togglePause()
        XCTAssertTrue(manager.status.isPaused)
        let resolutions = await send([.button(.cross, pressed: true)], expecting: 1)
        XCTAssertEqual(resolutions.first?.context, .paused)
        XCTAssertNil(resolutions.first?.action)
        XCTAssertEqual(performer.performed, [])
    }

    func testSystemPauseAndUserPauseAreIndependent() {
        enable()
        manager.setSystemPaused(true)
        XCTAssertTrue(manager.isPaused)
        manager.togglePause()
        manager.setSystemPaused(false)
        XCTAssertTrue(manager.isPaused, "Die Pause des Nutzers bleibt, wenn das System freigibt")
        manager.togglePause()
        XCTAssertFalse(manager.isPaused)
    }

    // MARK: - Hintergrund

    func testBackgroundStaysOffWithoutSwitch() {
        enable(background: false)
        source.onDeviceChange?(Self.device)
        XCTAssertEqual(manager.status.background, .off)
        XCTAssertEqual(source.backgroundRequests.last, false)
    }

    func testBackgroundWaitsUntilFirstEventArrives() {
        enable(background: true)
        XCTAssertTrue(source.backgroundRequests.isEmpty, "Erst nach dem ersten Verbinden setzen")
        source.onDeviceChange?(Self.device)
        XCTAssertEqual(source.backgroundRequests.last, true)
        XCTAssertEqual(manager.status.background, .waiting)
    }

    /// Das System behält den Schalter nicht (wie unter macOS 15.4).
    func testBackgroundUnavailableWhenSystemRefuses() {
        source.backgroundAvailable = false
        enable(background: true)
        source.onDeviceChange?(Self.device)
        XCTAssertEqual(manager.status.background, .unavailable)
    }

    func testBackgroundBecomesReceivedAfterInactiveEvent() async {
        enable(background: true)
        source.onDeviceChange?(Self.device)
        manager.counters.setAppActive(false)
        _ = await send([.button(.triangle, pressed: true)], expecting: 1)
        XCTAssertEqual(manager.status.background, .received)
        XCTAssertEqual(manager.counters.snapshot.counts[.triangle]?.downInactive, 1)
    }

    // MARK: - Aufwecken aus einem anderen Programm

    /// Kreis holt WhisperM8 nach vorn. Sein Loslassen (sonst „zurück“) wird
    /// verschluckt, auch wenn die App inzwischen vorne ist; die nächste
    /// Eingabe wirkt wieder.
    func testWakeSwallowsRestOfThePressUntilReleased() async {
        enable(background: true)
        performer.current.appIsActive = false
        let wake = await send([.button(.circle, pressed: true)], expecting: 1)
        XCTAssertEqual(wake.map(\.action), [.bringAppToFront])
        XCTAssertEqual(wake.first?.context, .outsideApp(backgroundEnabled: true, wakeOnInput: true))

        let after = await send([
            .button(.circle, pressed: false),
            .button(.cross, pressed: true),
        ], expecting: 1)
        XCTAssertEqual(after.map(\.gesture), [.press(.cross)], "Kreis loslassen darf nicht als Tippen ankommen")
        XCTAssertEqual(performer.performed, [.bringAppToFront, .chatKey(.enter)])
    }

    /// Drücken und Loslassen sind schon unterwegs, bevor das Aufwecken auf dem
    /// Main Thread ankommt: Das Loslassen darf trotzdem nicht als Escape im
    /// Chat landen. Die Pause geht auch während des Verwerfens.
    func testWakeDiscardsGesturesAlreadyInFlight() async {
        enable(background: true)
        performer.current.appIsActive = false
        let resolutions = await send([
            .button(.circle, pressed: true),
            .button(.circle, pressed: false),
            .button(.cross, pressed: true),
        ], expecting: 2)
        XCTAssertEqual(resolutions.map(\.gesture), [.holdPending(.circle, duration: 0.4), .press(.cross)])
        XCTAssertEqual(performer.performed, [.bringAppToFront, .chatKey(.enter)])
    }

    /// Der Stick hat geweckt und wird weiter gehalten: L1 + R1 kommt trotzdem an.
    func testChordPassesWhileDiscarding() async {
        enable(background: true)
        performer.current.appIsActive = false
        let resolutions = await send([
            .stick(.left, x: 0, y: 1),
            .button(.l1, pressed: true),
            .button(.r1, pressed: true),
        ], expecting: 2)
        XCTAssertEqual(resolutions.first?.action, .bringAppToFront)
        XCTAssertEqual(resolutions.last?.gesture, .chordPending(duration: 1))
    }

    /// Ohne den Schalter bleibt es beim alten Verhalten: nur Dreieck holt nach vorn.
    func testWakeOffKeepsOldOutsideBehavior() async {
        defaults.set(false, forKey: PreferenceKeys.controllerWakeOnInputEnabled)
        enable(background: true)
        performer.current.appIsActive = false
        let resolutions = await send([.button(.cross, pressed: true)], expecting: 1)
        XCTAssertNil(resolutions.first?.action)
        XCTAssertEqual(performer.performed, [])
    }

    // MARK: - Debug-Kanal

    /// Ein Trockenlauf führt auch nachlaufende Gesten nicht aus, und ein
    /// zweiter Lauf wartet nicht still, sondern wird abgewiesen.
    func testDebugRunIsDryUntilDrainedAndExclusive() async {
        enable()
        var secondRan: Bool?
        let ran = await manager.runDebug(dryRun: true, override: ControllerDebugOverride()) {
            manager.inject(.button(.circle, pressed: true))
            try? await Task.sleep(for: .milliseconds(500))
            secondRan = await manager.runDebug(dryRun: false, override: ControllerDebugOverride()) {}
            manager.inject(.button(.circle, pressed: false))
        }
        XCTAssertTrue(ran)
        XCTAssertEqual(secondRan, false)
        XCTAssertEqual(performer.performed, [], "nichts ausgeführt")
        XCTAssertFalse(manager.isDryRun, "danach wieder echt")
        XCTAssertFalse(manager.recentResolutions.isEmpty, "aufgelöst wurde trotzdem")
    }

    // MARK: - Rückmeldung am Gerät

    func testFeedbackRespectsSwitchesAndPause() {
        enable()
        manager.play(.rejected)
        manager.setLight(ControllerLightColor(red: 1, green: 0, blue: 0))
        XCTAssertEqual(source.haptics, [.rejected])
        XCTAssertEqual(source.lights.count, 1)

        defaults.set(false, forKey: PreferenceKeys.controllerHapticsEnabled)
        defaults.set(false, forKey: PreferenceKeys.controllerLightEnabled)
        manager.play(.rejected)
        manager.setLight(ControllerLightColor(red: 0, green: 1, blue: 0))
        XCTAssertEqual(source.haptics.count, 1)
        XCTAssertEqual(source.lights.count, 1)

        defaults.set(true, forKey: PreferenceKeys.controllerHapticsEnabled)
        manager.togglePause()
        manager.play(.rejected)
        XCTAssertEqual(source.haptics.count, 1, "In der Pause schweigt der Controller")
    }
}

/// Schnappschuss beim Scrollen wiederverwenden (WM8-101).
@MainActor
final class ControllerManagerScrollSnapshotTests: XCTestCase {
    private var performer: SpyPerformer!
    private var manager: ControllerManager!
    private var clock: TimeInterval = 100

    override func setUp() async throws {
        performer = SpyPerformer()
        manager = ControllerManager(source: FakeControllerSource(), preferences: { AppPreferences(defaults: .standard) })
        manager.performer = performer
        manager.isDryRun = true
        manager.uptime = { [unowned self] in clock }
    }

    /// Scroll-Gesten, wie der Erkenner sie bei vollem Ausschlag liefert, mit Zeit.
    private static func fullDeflectionScroll(seconds: TimeInterval) -> [(TimeInterval, ControllerGesture)] {
        var recognizer = ControllerGestureRecognizer()
        _ = recognizer.handle(.stick(.right, x: 0, y: -1), at: 0)
        var result: [(TimeInterval, ControllerGesture)] = []
        var time = 0.0
        while let deadline = recognizer.nextDeadline, deadline < seconds {
            time = max(time, deadline)
            for gesture in recognizer.tick(at: time) { result.append((time, gesture)) }
        }
        return result
    }

    /// Für den Bildschirm (WM8-186): Eingaben am Controller zählen, gehalten
    /// auch ohne neue Geste, und nach dem Loslassen läuft die Zeit.
    func testRemembersHeldInputAndTimeSinceTheLastOne() async {
        XCTAssertNil(manager.secondsSinceInput)
        manager.inject(.stick(.right, x: 0, y: -1))
        await waitFor { self.manager.isInputHeld }
        manager.inject(.stick(.right, x: 0, y: 0))
        await waitFor { !self.manager.isInputHeld }
        clock += 90
        XCTAssertEqual(manager.secondsSinceInput, 90)
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    /// Schnappschüsse je Sekunde beim Rasen: vorher einer je Geste, jetzt
    /// höchstens vier. Die Zahlen gehen in die Meldung.
    func testScrollingReusesTheSnapshot() {
        let gestures = Self.fullDeflectionScroll(seconds: 3)
        func count(maxAge: TimeInterval) -> [Int] {
            performer = SpyPerformer()
            manager.performer = performer
            manager.scrollSnapshotMaxAge = maxAge
            var perSecond = [0, 0, 0]
            for (time, gesture) in gestures {
                clock = 100 + time
                let before = performer.snapshotCount
                _ = manager.resolve(gesture)
                perSecond[min(2, Int(time))] += performer.snapshotCount - before
            }
            return perSecond
        }
        let before = count(maxAge: 0)
        let after = count(maxAge: 0.25)
        print("WM8-101 Schnappschüsse je Sekunde (0–1, 1–2, 2–3 s): vorher \(before), nachher \(after)")
        XCTAssertGreaterThanOrEqual(before[2], 55, "vorher: einer je Geste, bei vollem Tempo rund 60")
        XCTAssertTrue(after.allSatisfy { $0 <= 4 }, "\(after)")
    }

    /// Jede andere Geste liest frisch und verwirft den gemerkten Stand: Kreis
    /// sieht nie einen alten Zustand.
    func testOtherGesturesStayFresh() {
        _ = manager.resolve(.scroll(lines: 1))
        XCTAssertEqual(performer.snapshotCount, 1)
        performer.current.chat?.status = .awaitingInput
        clock += 0.01
        let circle = manager.resolve(.tap(.circle))
        XCTAssertEqual(performer.snapshotCount, 2, "Kreis zieht frisch")
        guard case let .chat(state) = circle.context else { return XCTFail("chat erwartet") }
        XCTAssertEqual(state.status, .awaitingInput)
        clock += 0.01
        _ = manager.resolve(.scroll(lines: 1))
        XCTAssertEqual(performer.snapshotCount, 3, "nach einer anderen Geste wieder frisch")
        clock += 0.01
        _ = manager.resolve(.inLayer(.quickDraw, .scrollPage(step: 1)))
        XCTAssertEqual(performer.snapshotCount, 3, "Blättern nutzt den gemerkten")
        clock += 0.3
        _ = manager.resolve(.scroll(lines: 1))
        XCTAssertEqual(performer.snapshotCount, 4, "nach 250 ms frisch")
    }

    /// Die Pause gilt sofort, auch mit gemerktem Stand.
    func testPauseIsAlwaysFresh() {
        _ = manager.resolve(.scroll(lines: 1))
        manager.togglePause()
        clock += 0.01
        XCTAssertEqual(manager.resolve(.scroll(lines: 1)).context, .paused)
    }
}

/// Verdrahtung des GameController-Frameworks, geprüft an einem virtuellen
/// Controller: `setValue` löst die echten Handler auf der eigenen Queue aus.
final class GameControllerInputSourceTests: XCTestCase {
    func testVirtualGamepadDeliversMappedEvents() throws {
        let virtual = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(virtual.extendedGamepad)
        let source = GameControllerInputSource()
        let queue = DispatchQueue(label: "controller-source-test")

        let lock = NSLock()
        var events: [ControllerInputEvent] = []
        let received = expectation(description: "Ereignisse")
        received.expectedFulfillmentCount = 4
        source.onEvent = { event, _ in
            lock.lock(); events.append(event); lock.unlock()
            received.fulfill()
        }
        source.start(queue: queue)
        defer { source.stop() }
        // Der virtuelle Controller taucht nicht in `controllers()` auf — von Hand verdrahten.
        NotificationCenter.default.post(name: .GCControllerDidConnect, object: virtual)

        pad.buttonA.setValue(1)
        pad.rightTrigger.setValue(0.75)
        pad.dpad.up.setValue(1)
        pad.buttonOptions?.setValue(1)

        wait(for: [received], timeout: 2)
        lock.lock(); let seen = events; lock.unlock()
        XCTAssertTrue(seen.contains(.button(.cross, pressed: true)))
        XCTAssertTrue(seen.contains(.trigger(.r2, value: 0.75)))
        XCTAssertTrue(seen.contains(.button(.dpadUp, pressed: true)))
        XCTAssertTrue(seen.contains(.button(.create, pressed: true)), "Create ist die „Options“-Taste des Frameworks")
    }

    /// Review-Befund 5: Nach `stop` hängt an keinem Eingang mehr ein Handler —
    /// auch nicht an Steuerkreuz, Triggern und Sticks.
    func testStopRemovesEveryHandler() throws {
        let virtual = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(virtual.extendedGamepad)
        let source = GameControllerInputSource()
        source.start(queue: DispatchQueue(label: "controller-source-stop-test"))
        NotificationCenter.default.post(name: .GCControllerDidConnect, object: virtual)
        XCTAssertNotNil(pad.dpad.up.pressedChangedHandler)
        XCTAssertNotNil(pad.leftTrigger.valueChangedHandler)

        source.stop()
        for button in [pad.buttonA, pad.buttonB, pad.dpad.up, pad.dpad.down, pad.dpad.left, pad.dpad.right,
                       pad.leftShoulder, pad.rightShoulder] {
            XCTAssertNil(button.pressedChangedHandler)
        }
        XCTAssertNil(pad.buttonOptions?.pressedChangedHandler)
        XCTAssertNil(pad.leftTrigger.valueChangedHandler)
        XCTAssertNil(pad.rightTrigger.valueChangedHandler)
        XCTAssertNil(pad.leftThumbstick.valueChangedHandler)
        XCTAssertNil(pad.rightThumbstick.valueChangedHandler)
        XCTAssertNil(pad.dpad.valueChangedHandler)
    }

    func testHapticPatternsAreShortAndNeverEmpty() {
        for pattern in ControllerHapticPattern.allCases {
            let events = GameControllerInputSource.events(for: pattern)
            XCTAssertFalse(events.isEmpty)
            let end = events.map { $0.relativeTime + $0.duration }.max() ?? 0
            XCTAssertLessThan(end, 0.4, "\(pattern) dauert zu lang")
        }
    }
}
