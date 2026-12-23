import XCTest
@testable import WhisperM8

/// Mikrofonwahl und Rückweg aus dem Headset-Profil, ohne echte Audiogeräte.
@MainActor
final class AudioInputGuardTests: XCTestCase {
    private static let airPodsIn = "08-FF-44-4F-0E-11:input"
    private static let airPodsOut = "08-FF-44-4F-0E-11:output"
    private static let builtIn = AudioInputPolicy.internalMicrophoneUID
    /// USB-Kennungen mit Bindestrich galten früher als Bluetooth.
    private static let webcam = "AppleUSBAudioEngine:HD-Pro-C920:1"

    private static func device(_ uid: String, _ transport: AudioTransport, input: Bool = true, rate: Double = 48_000) -> AudioRouteDevice {
        AudioRouteDevice(uid: uid, name: uid, transport: transport, hasInput: input, sampleRate: rate)
    }

    /// AirPods sind Ein- und Ausgang, der Ausgang läuft mit `rate`.
    private static func stuck(rate: Double = 24_000, inUse: Bool = false, lidClosed: Bool = false,
                              others: [AudioRouteDevice]? = nil) -> AudioRouteSnapshot {
        AudioRouteSnapshot(
            devices: [device(airPodsIn, .bluetooth, rate: 24_000), device(airPodsOut, .bluetooth, input: false, rate: rate)]
                + (others ?? [device("iphone", .other), device(builtIn, .builtIn), device(webcam, .wired)]),
            defaultInputUID: airPodsIn, defaultOutputUID: airPodsOut,
            isMicrophoneInUse: inUse, microphoneUsers: inUse ? ["WhatsApp"] : [], isLidClosed: lidClosed
        )
    }

    // MARK: - Mikrofonwahl

    private func dictation(_ selection: String?, lidClosed: Bool = false, devices: [AudioRouteDevice]? = nil) -> String? {
        AudioInputPolicy.dictationMicrophone(
            selection: selection, devices: (devices ?? Self.stuck().devices).filter(\.hasInput), isLidClosed: lidClosed
        )?.uid
    }

    func testAutomaticUsesTheBuiltInMicrophoneAndTheWebcamWithClosedLid() {
        XCTAssertEqual(dictation(nil), Self.builtIn)
        XCTAssertEqual(dictation(""), Self.builtIn)
        XCTAssertEqual(dictation(nil, lidClosed: true), Self.webcam)
        XCTAssertEqual(dictation(Self.builtIn, lidClosed: true), Self.webcam)
    }

    func testChosenMicrophoneWinsAndMissingOneNeverFallsBackToAirPods() {
        XCTAssertEqual(dictation(Self.webcam), Self.webcam)
        XCTAssertEqual(dictation("iphone"), "iphone")
        XCTAssertEqual(dictation("abgezogen"), Self.builtIn)
    }

    func testSystemDefaultAndBluetoothChoiceFollowTheSystem() {
        XCTAssertNil(dictation(AudioInputPolicy.systemDefaultSelection))
        XCTAssertNil(dictation(Self.airPodsIn))
    }

    func testVirtualAndPhoneMicrophonesAreNeverPickedAutomatically() {
        XCTAssertNil(dictation(nil, devices: [Self.device(Self.airPodsIn, .bluetooth), Self.device("iphone", .other)]))
    }

    // MARK: - Regel

    private func decide(_ snapshot: AudioRouteSnapshot, selection: String? = nil, dictating: Bool = false) -> AudioInputPolicy.Decision {
        AudioInputPolicy.decide(snapshot: snapshot, selection: selection, isDictating: dictating)
    }

    func testSwitchesOnlyWhenNobodyUsesAMicrophone() {
        XCTAssertEqual(decide(Self.stuck()), .switchInput(uid: Self.builtIn))
        XCTAssertEqual(decide(Self.stuck(inUse: true)), .microphoneInUse)
        XCTAssertEqual(decide(Self.stuck(), dictating: true), .dictating)
        XCTAssertEqual(decide(Self.stuck(rate: 48_000)), .healthy)
        XCTAssertEqual(decide(Self.stuck(), selection: Self.airPodsIn), .switchInput(uid: Self.builtIn),
                       "auch als Diktat-Mikrofon gewählte AirPods gehen nach dem Diktat zurück auf Stereo")
    }

    func testLidAndMissingAlternatives() {
        XCTAssertEqual(decide(Self.stuck(lidClosed: true)), .switchInput(uid: Self.webcam))
        XCTAssertEqual(decide(Self.stuck(lidClosed: true, others: [Self.device(Self.builtIn, .builtIn)])), .noOtherMicrophone)
    }

    func testInputAwayFromBluetoothIsLeftAlone() {
        var snapshot = Self.stuck()
        snapshot.defaultInputUID = Self.builtIn
        XCTAssertEqual(decide(snapshot), .inputNotBluetooth)
    }

    // MARK: - Wächter

    private final class FakeRoute: AudioRouteControlling {
        var state: AudioRouteSnapshot
        var setCalls: [String] = []
        /// Wechselt der Ausgang nach dem Umstellen zurück auf Stereo?
        var recovers = true
        var isObserving = false
        init(_ state: AudioRouteSnapshot) { self.state = state }

        func snapshot() async -> AudioRouteSnapshot { state }
        func setDefaultInput(uid: String) async -> Bool {
            setCalls.append(uid)
            state.defaultInputUID = uid
            if recovers, let index = state.devices.firstIndex(where: { $0.uid == state.defaultOutputUID }) {
                state.devices[index].sampleRate = 48_000
            }
            return true
        }
        func startObserving(_ onChange: @escaping @Sendable () -> Void) { isObserving = true }
        func stopObserving() { isObserving = false }
    }

    private final class World {
        var enabled = true
        var selection: String?
        var dictating = false
        var sleeps: [TimeInterval] = []
        /// Läuft während der Wartezeit vor dem Umschalten.
        var duringSettle: (() -> Void)?
    }

    private func makeGuard(_ route: FakeRoute, _ world: World) -> AudioInputGuard {
        AudioInputGuard(route: route, environment: .init(
            isEnabled: { world.enabled },
            dictationSelection: { world.selection },
            isDictating: { world.dictating },
            sleep: { seconds in
                world.sleeps.append(seconds)
                if seconds == AudioInputGuard.settleDelay { world.duringSettle?() }
                await Task.yield()
            }
        ))
    }

    private func drain() async {
        for _ in 0..<200 { await Task.yield() }
    }

    func testAutomaticRepairWaitsThenSwitches() async {
        let route = FakeRoute(Self.stuck()), world = World()
        makeGuardAndKeep(route, world).applySettings()
        await drain()
        XCTAssertEqual(route.setCalls, [Self.builtIn])
        XCTAssertEqual(world.sleeps.first, AudioInputGuard.settleDelay)
    }

    func testCallStartingDuringTheWaitPreventsTheSwitch() async {
        let route = FakeRoute(Self.stuck()), world = World()
        world.duringSettle = { route.state.isMicrophoneInUse = true }
        makeGuardAndKeep(route, world).applySettings()
        await drain()
        XCTAssertTrue(route.setCalls.isEmpty)
    }

    func testEndOfCallTriggersTheSwitch() async {
        let route = FakeRoute(Self.stuck(inUse: true)), world = World()
        let sut = makeGuardAndKeep(route, world)
        sut.applySettings()
        await drain()
        XCTAssertTrue(route.setCalls.isEmpty)
        route.state.isMicrophoneInUse = false
        await sut.evaluate()
        await drain()
        XCTAssertEqual(route.setCalls, [Self.builtIn])
    }

    /// Das Mikrofon ist zu, das Diktat aber noch nicht ganz beendet: Es kommt
    /// keine weitere Meldung, der Wächter muss selbst noch einmal nachsehen.
    func testDictationJustEndingIsCheckedAgain() async {
        let route = FakeRoute(Self.stuck()), world = World()
        world.dictating = true
        var waits = 0
        world.duringSettle = { waits += 1; if waits == 2 { world.dictating = false } }
        makeGuardAndKeep(route, world).applySettings()
        await drain()
        XCTAssertEqual(route.setCalls, [Self.builtIn])
        XCTAssertEqual(waits, 2)
    }

    func testDisabledGuardNeitherObservesNorSwitches() async {
        let route = FakeRoute(Self.stuck()), world = World()
        world.enabled = false
        let sut = makeGuardAndKeep(route, world)
        sut.applySettings()
        await sut.evaluate()
        await drain()
        XCTAssertFalse(route.isObserving)
        XCTAssertTrue(route.setCalls.isEmpty)
        world.enabled = true
        sut.applySettings()
        XCTAssertTrue(route.isObserving)
    }

    func testRepairNowReportsWhatHappened() async {
        let world = World()
        world.enabled = false
        func repair(_ route: FakeRoute) async -> AudioInputGuard.RepairResult? { await makeGuard(route, world).repairNow() }

        let good = await repair(FakeRoute(Self.stuck()))
        XCTAssertEqual(good, .repaired)
        let healthy = await repair(FakeRoute(Self.stuck(rate: 48_000)))
        XCTAssertEqual(healthy, .alreadyHealthy)
        let call = await repair(FakeRoute(Self.stuck(inUse: true)))
        XCTAssertEqual(call, .microphoneInUse(["WhatsApp"]))
        let stubborn = FakeRoute(Self.stuck())
        stubborn.recovers = false
        let still = await repair(stubborn)
        XCTAssertEqual(still, .stillInHeadsetMode)
        XCTAssertEqual(stubborn.setCalls.count, 1)
    }

    func testDictationWithChosenAirPodsPutsThemBackAsSystemInput() async {
        let route = FakeRoute(Self.stuck()), world = World()
        route.state.defaultInputUID = Self.builtIn
        let sut = makeGuard(route, world)
        await sut.prepareForDictation()
        world.selection = Self.webcam
        await sut.prepareForDictation()
        XCTAssertTrue(route.setCalls.isEmpty, "nur für ein gewähltes Bluetooth-Mikrofon")
        world.selection = Self.airPodsIn
        await sut.prepareForDictation()
        XCTAssertEqual(route.setCalls, [Self.airPodsIn])
    }

    /// Die Aufgaben des Wächters halten ihn nur schwach.
    private var kept: [AudioInputGuard] = []
    private func makeGuardAndKeep(_ route: FakeRoute, _ world: World) -> AudioInputGuard {
        let sut = makeGuard(route, world)
        kept.append(sut)
        return sut
    }
}
