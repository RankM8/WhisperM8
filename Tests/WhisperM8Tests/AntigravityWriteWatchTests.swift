import XCTest
@testable import WhisperM8

/// Auflage D (Plan antigravity-chat.md, Paket 3): Lebenszeichen aus agys
/// Sitzungsdatei. agy schreibt jeden Schritt in die `-wal` und löscht sie
/// 29,7 s nach der letzten Schreibung beim Checkpoint, auch bei offenem Dialog.
final class AntigravityLifeSignTests: XCTestCase {
    private let idle = Date(timeIntervalSince1970: 10_000)

    private func allows(database: TimeInterval?, wal: TimeInterval?, bound: Bool = true,
                        trace: AntigravityWriteTrace = AntigravityWriteTrace()) -> Bool {
        AntigravityLifeSign.allows(idleAt: idle, conversationBound: bound,
                                   database: database.map { idle.addingTimeInterval($0) },
                                   wal: wal.map { idle.addingTimeInterval($0) }, trace: trace)
    }

    func testTable() {
        XCTAssertFalse(AntigravityLifeSign.allows(idleAt: nil, conversationBound: false, database: nil, wal: nil,
                                                  trace: .init()), "ohne „ruht“ nie")
        XCTAssertTrue(allows(database: nil, wal: nil, bound: false), "vor dem ersten Auftrag")
        XCTAssertFalse(allows(database: nil, wal: -1), "gebunden ohne .db")
        // -wal steht: nur sie zählt.
        XCTAssertTrue(allows(database: 30, wal: -0.3), "Turn-Ende: -wal kurz vor dem ruht")
        XCTAssertFalse(allows(database: -60, wal: 10), "neuer Schritt in der -wal")
        // -wal weg, Löschen beobachtet: .db darf sich seitdem nicht geändert haben.
        let unlinked = AntigravityWriteTrace(walUnlinkedAt: idle.addingTimeInterval(29.7))
        XCTAssertTrue(allows(database: 29.699, wal: nil, trace: unlinked), "Checkpoint nach dem Turn")
        XCTAssertFalse(allows(database: 65, wal: nil, trace: unlinked), "verpasster Zyklus: .db jünger als das Löschen")
        // Das „ruht“ ist später als das Löschen: Danach zählt nur noch das „ruht“.
        let old = AntigravityWriteTrace(walUnlinkedAt: idle.addingTimeInterval(-900))
        XCTAssertTrue(allows(database: -300, wal: nil, trace: old), "späteres Löschen verpasst, „ruht“ danach: frei")
        XCTAssertTrue(allows(database: 3, wal: nil, trace: old), "Toleranz ab dem „ruht“")
        XCTAssertFalse(allows(database: 3.1, wal: nil, trace: old))
        XCTAssertFalse(allows(database: 40, wal: nil, trace: old), "verpasster Zyklus ohne neue Meldung bleibt gesperrt")
        XCTAssertFalse(allows(database: 32.8, wal: nil, trace: unlinked), "Toleranz ab dem späteren Löschen")
        // Seit dem ruht geschrieben, auch wenn die -wal schon weg ist.
        var written = unlinked
        written.lastWriteAt = idle.addingTimeInterval(10)
        XCTAssertFalse(allows(database: 29.699, wal: nil, trace: written))
        written.lastWriteAt = idle.addingTimeInterval(-0.3)
        XCTAssertTrue(allows(database: 29.699, wal: nil, trace: written), "Schreibung vor dem ruht zählt nicht")
        // Nie ein Löschen gesehen (oder agy ohne WAL): die .db selbst.
        XCTAssertFalse(allows(database: 10, wal: nil), ".db jünger als das ruht")
        XCTAssertTrue(allows(database: -10, wal: nil), ".db älter als das ruht")
        // Übernahme ohne Spur: bis zur nächsten Statusmeldung.
        let unknown = AntigravityWriteTrace(blockedUntilStatusAfter: idle.addingTimeInterval(5))
        XCTAssertFalse(allows(database: -10, wal: nil, trace: unknown))
        XCTAssertTrue(AntigravityLifeSign.allows(idleAt: idle.addingTimeInterval(6), conversationBound: true,
                                                 database: idle, wal: nil, trace: unknown))
    }

    func testOwnEnterAndUnknownTraceInTheTable() {
        let sent = AntigravityWriteTrace(lastSentAt: idle)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle, conversationBound: false, database: nil, wal: nil,
                                                 trace: sent, walReadable: true, clockReliable: true), .awaitingStatus)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle.addingTimeInterval(1), conversationBound: false,
                                                 database: nil, wal: nil, trace: sent,
                                                 walReadable: true, clockReliable: true), .ok)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle, conversationBound: true, database: nil, wal: nil,
                                                 trace: .init(), walReadable: true, clockReliable: true), .unreadable)
    }

    /// Das Log nennt, welche Regel griff und was sie verglich, sonst nichts.
    func testEvidenceNamesTheRuleAndTheTimes() throws {
        func evidence(database: TimeInterval, wal: TimeInterval? = nil, _ trace: AntigravityWriteTrace = .init())
            -> AntigravityLifeSign.Evidence? {
            AntigravityLifeSign.writtenEvidence(idleAt: idle, database: idle.addingTimeInterval(database),
                                                wal: wal.map { idle.addingTimeInterval($0) }, trace: trace)
        }
        let write = AntigravityWriteTrace(lastWriteAt: idle.addingTimeInterval(10))
        XCTAssertEqual(evidence(database: -5, write),
                       .init(rule: .observedWrite, found: idle.addingTimeInterval(10), reference: idle))
        XCTAssertEqual(evidence(database: -5, wal: 10),
                       .init(rule: .walNewer, found: idle.addingTimeInterval(10), reference: idle))
        let later = AntigravityWriteTrace(walUnlinkedAt: idle.addingTimeInterval(30))
        XCTAssertEqual(evidence(database: 65, later),
                       .init(rule: .databaseNewer, found: idle.addingTimeInterval(65), reference: idle.addingTimeInterval(30)))
        let earlier = AntigravityWriteTrace(walUnlinkedAt: idle.addingTimeInterval(-30))
        XCTAssertEqual(evidence(database: 65, earlier)?.reference, idle)
        XCTAssertNil(evidence(database: 29.7, later))

        let found = try XCTUnwrap(evidence(database: 65.25, later))
        let line = AntigravityLifeSign.Refusal(evidence: found, idleAt: idle, database: found.found, wal: nil,
                                               trace: later).logLine
        XCTAssertTrue(line.hasPrefix("rule=databaseNewer found=1970-01-01T02:47:45.250"), line)
        XCTAssertTrue(line.contains("lateMs=35250 toleranceMs=3000"), line)
        XCTAssertTrue(line.contains("wal=none lastWrite=none unlinked=1970-01-01T02:47:10.000"), line)
    }

    // MARK: Lesefehler und Uhr (bleibt gesperrt)

    private func check(database: TimeInterval?, wal: TimeInterval? = nil, bound: Bool = true,
                       trace: AntigravityWriteTrace = .init(), walReadable: Bool = true,
                       clockReliable: Bool = true, now: TimeInterval = 600) -> AntigravityLifeSign.Result {
        AntigravityLifeSign.check(idleAt: idle, conversationBound: bound,
                                  database: database.map { idle.addingTimeInterval($0) },
                                  wal: wal.map { idle.addingTimeInterval($0) }, trace: trace,
                                  walReadable: walReadable, clockReliable: clockReliable,
                                  now: idle.addingTimeInterval(now))
    }

    func testUnreadableWALIsNotAMissingWAL() {
        XCTAssertEqual(check(database: -10), .ok, "fehlt: frei")
        XCTAssertEqual(check(database: -10, walReadable: false), .unreadable, "nicht lesbar: gesperrt")
    }

    func testUnsureClockIsNeverReady() {
        XCTAssertEqual(check(database: -10, clockReliable: false), .clockUnsure)
        XCTAssertEqual(check(database: nil, bound: false, clockReliable: false), .clockUnsure, "ohne Konversation")
        XCTAssertEqual(check(database: -10, now: -1), .clockUnsure, "„ruht“ in der Zukunft")
        XCTAssertEqual(check(database: nil, bound: false, now: -1), .clockUnsure)
        // Nur eine Datei- oder Spurzeit in der Zukunft, sonst wäre es frei.
        XCTAssertEqual(check(database: 2, now: 1), .clockUnsure)
        XCTAssertEqual(check(database: -10, wal: 2, now: 1), .clockUnsure)
        XCTAssertEqual(check(database: -10, trace: .init(lastWriteAt: idle.addingTimeInterval(2)), now: 1), .clockUnsure)
        let unlinked = AntigravityWriteTrace(walUnlinkedAt: idle.addingTimeInterval(700))
        XCTAssertEqual(check(database: 90, trace: unlinked), .clockUnsure, "Löschzeit in der Zukunft verdeckte den Zyklus")
        XCTAssertEqual(check(database: -10), .ok)
    }

    private typealias Clock = AntigravityClockWatch

    private func reading(_ steady: TimeInterval, off: TimeInterval = 0) -> AntigravityClockReading {
        .init(wall: idle.addingTimeInterval(steady + off), steady: steady)
    }

    private func clock(_ readings: AntigravityClockReading...) -> Clock {
        var clock = Clock(reading: reading(0), statusAt: idle)
        readings.forEach { clock.note($0) }
        return clock
    }

    /// Einmal erkannt, bleibt es gemerkt: auch wenn der Spielraum mit der Zeit
    /// wächst oder die Uhr wieder stimmt.
    func testBackwardsJumpStaysUntilTheNextStatus() {
        let halfDay: TimeInterval = 43_200
        XCTAssertFalse(Clock.fellBack(from: reading(0), to: reading(halfDay, off: -5)),
                       "ohne Merker wären 5 s nach 12 h wieder erlaubt")
        XCTAssertTrue(clock(reading(60, off: -5)).isUnsure)
        XCTAssertTrue(clock(reading(60, off: -5), reading(halfDay, off: -5)).isUnsure, "nach 12 h")
        XCTAssertTrue(clock(reading(60, off: -600), reading(300)).isUnsure, "zurück und wieder vor")
        XCTAssertTrue(clock(reading(60, off: 600), reading(120)).isUnsure, "vor und wieder zurück")
        XCTAssertTrue(clock(reading(halfDay), reading(halfDay + 60, off: -2)).isUnsure, "auch nach langer Ruhe")
        XCTAssertTrue(clock(reading(60, off: -0.9), reading(120, off: -1.8)).isUnsure, "mehrere kleine Sprünge")
        // Der höchste Messpunkt ist alt und erlaubt 5,3 s; nur der vorige findet den Sprung.
        XCTAssertFalse(Clock.fellBack(from: reading(0), to: reading(halfDay + 60, off: -3)))
        XCTAssertTrue(clock(reading(halfDay, off: -1), reading(halfDay + 60, off: -3)).isUnsure)
        // Gemeldet (fürs Log) wird nur der Wechsel, mit dem verglichenen Messpunkt.
        var once = Clock(reading: reading(0), statusAt: idle)
        XCTAssertNil(once.note(reading(60)))
        XCTAssertEqual(once.note(reading(120, off: -5)), reading(60))
        XCTAssertNil(once.note(reading(180, off: -20)))
    }

    func testNormalClockStaysReliable() {
        XCTAssertFalse(clock(reading(60), reading(86_400)).isUnsure)
        XCTAssertFalse(clock(reading(60, off: 600)).isUnsure, "nur vorgestellt: Zeiten werden später, also eher gesperrt")
        XCTAssertFalse(clock(reading(86_400, off: -5)).isUnsure, "langsames Nachstellen über einen Tag")
        XCTAssertTrue(Clock(reading: reading(0), statusAt: idle.addingTimeInterval(1)).isUnsure, "Meldung aus der Zukunft")
        XCTAssertTrue(Clock(reading: nil, statusAt: idle).isUnsure, "nicht messbar")
    }

    /// Eine Pause zwischen den beiden Uhren ist kein Uhrsprung.
    func testAPauseBetweenTheClocksIsNoJump() {
        var steps: [TimeInterval] = [0, 5, 5, 5.01]
        let taken = AntigravityClockReading.take(now: { self.idle }, steady: { steps.removeFirst() })
        XCTAssertEqual(taken?.steady, 5, "zweiter Versuch")
        var hanging: TimeInterval = 0
        XCTAssertNil(AntigravityClockReading.take(now: { self.idle }, steady: { hanging += 1; return hanging }))
    }

    func testHandoverDoesNotPassOnAnUnsureTrace() {
        let trace = AntigravityWriteTrace(walUnlinkedAt: idle)
        XCTAssertEqual(HandoverManifestFactory.handedOverTrace(trace, clockReliable: true), trace)
        XCTAssertNil(HandoverManifestFactory.handedOverTrace(trace, clockReliable: false), "Uhrsprung")
        XCTAssertNil(HandoverManifestFactory.handedOverTrace(.init(blockedUntilStatusAfter: idle), clockReliable: true))
    }

    func testRefusalNamesTheReason() {
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .clockUnsure)?.message,
                       AgentControlRequestHandler.antigravityClockMessage)
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .conversationUnreadable)?.message,
                       AgentControlRequestHandler.antigravityUnreadableMessage)
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .awaitingStatus)?.message,
                       AgentControlRequestHandler.antigravityAwaitingStatusMessage)
        let restart = AgentControlRequestHandler.antigravitySendRefusal(verdict: .awaitingStatusAfterRestart)
        XCTAssertEqual(restart?.code, .notReady)
        XCTAssertEqual(restart?.message, AgentControlRequestHandler.antigravityRestartStatusMessage)
        XCTAssertTrue(restart?.message.contains("Buchstaben tippen") == true, "nennt den Ausweg")
        XCTAssertNil(AgentControlRequestHandler.antigravitySendRefusal(verdict: .ready))
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .awaitingDecision)?.code, .approvalPending)
        let written = AgentControlRequestHandler.antigravitySendRefusal(verdict: .writtenSinceReady)
        XCTAssertEqual(written?.code, .notReady)
        XCTAssertEqual(written?.message, AgentControlRequestHandler.antigravityWrittenMessage)
        XCTAssertTrue(written?.message.contains("seit der letzten Bereit-Meldung") == true)
    }

    func testManifestRoundTrip() throws {
        let trace = AntigravityWriteTrace(lastWriteAt: Date(timeIntervalSince1970: 5),
                                          walUnlinkedAt: Date(timeIntervalSince1970: 7))
        var manifest = HandoverManifest(chatID: "x", kind: "antigravity", pid: 1, cols: 80, rows: 24,
                                        sendsInterruptOnStop: true)
        manifest.antigravityWriteTrace = HandoverAntigravityWriteTrace(trace, conversationID: "c")
        manifest.antigravityInsertUnseen = true
        let decoded = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(decoded.antigravityInsertUnseen, true)
        XCTAssertEqual(decoded.antigravityWriteTrace?.trace, trace)
        XCTAssertEqual(decoded.antigravityWriteTrace?.conversationID, "c")
        // Älteres Manifest ohne Feld.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
        old.removeValue(forKey: "antigravityWriteTrace")
        old.removeValue(forKey: "antigravityInsertUnseen")
        let legacy = try JSONDecoder().decode(HandoverManifest.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.antigravityWriteTrace)
        XCTAssertNil(legacy.antigravityInsertUnseen)
    }
}

/// Der echte Beobachter mit echten Dateien und Datei-Ereignissen.
@MainActor
final class AntigravityWriteWatchTests: XCTestCase {
    private final class PosterSpy: AgentUserNotificationPosting {
        func post(_ notification: AgentSessionUserNotification) {}
    }

    private static let conversation = "5c4b3a29-1817-4615-9413-121110090807"
    private var tempDir: URL!
    private var home: URL { tempDir.appendingPathComponent("home", isDirectory: true) }
    private var database: URL {
        home.appendingPathComponent(".gemini/antigravity-cli/conversations/\(Self.conversation).db")
    }
    private var wal: URL { URL(fileURLWithPath: database.path + "-wal") }

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-wal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func setTime(_ url: URL, _ date: Date) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try Data("x".utf8).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// Wie agy: an die bestehende Datei anhängen (Schreibung an Ort und Stelle).
    private func append(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("y".utf8))
        try handle.close()
    }

    private func make() throws -> (AgentSessionStatusCoordinator, AntigravityStatusBridge, UUID) {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "agy",
                                              initialPrompt: nil)
        let (coordinator, bridge) = makeApp(store: store, sessionID: session.id)
        coordinator.apply(.processLaunched, to: session.id)
        bridge.startTracking(localSessionID: session.id)
        return (coordinator, bridge, session.id)
    }

    /// Eine App (Koordinator und Brücke) auf diesem Workspace; zwei davon
    /// stehen für alte und neue App bei einer Übergabe.
    private func makeApp(store: AgentSessionStore,
                         sessionID: UUID) -> (AgentSessionStatusCoordinator, AntigravityStatusBridge) {
        let coordinator = AgentSessionStatusCoordinator(
            store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: tempDir)),
            notificationPoster: PosterSpy(),
            playSound: { _ in },
            loadPreferences: {
                AgentStatusPreferences(hooksEnabled: true, stopNotificationEnabled: true,
                                       awaitingNotificationEnabled: true, stopSoundEnabled: false,
                                       stopSoundName: "Glass")
            },
            launchGraceSeconds: 999)
        coordinator.deliverQueued = { _ in }
        coordinator.antigravityHome = home
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        addTeardownBlock { @MainActor in
            bridge.stopTracking(localSessionID: sessionID, removeFiles: true)
            coordinator.antigravityWriteWatch.stop(sessionID: sessionID)
            AntigravityStaleWorkingCheck.shared.stop()
        }
        return (coordinator, bridge)
    }

    private func idleLine() -> AntigravityStatusLine {
        AntigravityStatusLine(agentState: "idle", conversationID: Self.conversation, toolConfirmationPending: false,
                              taskCount: 0, pendingInputCount: 0)
    }

    private func feedIdle(_ bridge: AntigravityStatusBridge, _ id: UUID, at date: Date) {
        bridge.apply([.init(localSessionID: id, modified: date, line: idleLine())])
    }

    /// Wartet, bis die Datei-Ereignisse verarbeitet sind (Queue → MainActor).
    private func settle(until condition: @escaping () -> Bool, timeout: TimeInterval = 10) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// A1 aus D4: Dialog 10 s nach dem ruht, die -wal des Turns wird an Ort und
    /// Stelle beschrieben, 29,7 s später gelöscht. Gesperrt, auch danach.
    func testInPlaceWriteAfterIdleLocksEvenAfterTheWALIsGone() async throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -60)
        try setTime(database, idle.addingTimeInterval(-120))
        try setTime(wal, idle.addingTimeInterval(-0.3))
        feedIdle(bridge, id, at: idle)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "Turn-Ende, -wal vor dem ruht")

        try append(wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).lastWriteAt.map { $0 > idle } == true }
        let written = try XCTUnwrap(coordinator.antigravityWriteWatch.trace(for: id).lastWriteAt,
                                    "der Beobachter hat die Schreibung gesehen")
        XCTAssertGreaterThan(written, idle.addingTimeInterval(AntigravityLifeSign.tolerance))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)

        // Checkpoint wie gemessen: .db, dann Löschen. Nach Dateizeiten allein
        // wäre das „bereit“ (.db nicht jünger als das Löschen); nur die Spur sperrt.
        try setTime(database, Date())
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
        XCTAssertNotNil(coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt, "Löschen gesehen")
        var withoutWrite = coordinator.antigravityWriteWatch.trace(for: id)
        withoutWrite.lastWriteAt = nil
        XCTAssertTrue(AntigravityLifeSign.allows(idleAt: idle, conversationBound: true, database: Date(), wal: nil,
                                                 trace: withoutWrite), "ohne Spur sähe es bereit aus")
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "die Schreibung bleibt sichtbar")

        feedIdle(bridge, id, at: Date())
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "die nächste Bereit-Meldung hebt es auf")
    }

    /// D3: Checkpoint nach dem Turn (-wal weg, .db 1 ms vor dem Löschen).
    func testCheckpointAfterTheTurnStaysReady() async throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -40)
        try setTime(database, idle.addingTimeInterval(-120))
        try setTime(wal, idle.addingTimeInterval(-0.3))
        feedIdle(bridge, id, at: idle)
        await settle { coordinator.antigravityWriteWatch.conversationID(for: id) != nil }
        try setTime(database, Date())
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
        XCTAssertNotNil(coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Neue -wal nach dem Checkpoint (Ordner-Ereignis) → gesperrt.
    func testNewWALAfterCheckpointLocks() async throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -60)
        try setTime(database, idle.addingTimeInterval(-120))
        try setTime(wal, idle.addingTimeInterval(-0.3))
        feedIdle(bridge, id, at: idle)
        try setTime(database, Date())
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))

        try Data("neu".utf8).write(to: wal)
        await settle { coordinator.antigravityWriteWatch.isWatchingWAL(id) }
        XCTAssertTrue(coordinator.antigravityWriteWatch.isWatchingWAL(id), "neue -wal über das Ordner-Ereignis geöffnet")
        XCTAssertGreaterThan(try XCTUnwrap(coordinator.antigravityWriteWatch.trace(for: id).lastWriteAt),
                             idle.addingTimeInterval(AntigravityLifeSign.tolerance))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    /// Lücke im Beobachter: Ein ganzer Zyklus (neue -wal, Dialog, Löschen) läuft,
    /// während der Beobachter nichts verarbeitet. Die .db ist danach jünger als
    /// das beobachtete Löschen → gesperrt.
    func testMissedCycleLocksThroughTheDatabase() async throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -120)
        try setTime(database, idle.addingTimeInterval(-60))
        try setTime(wal, idle.addingTimeInterval(-0.3))
        feedIdle(bridge, id, at: idle)
        let unlinkedAt = idle.addingTimeInterval(29.7)
        try setTime(database, unlinkedAt)
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        // Der Beobachter verpasst einen ganzen Zyklus (neue -wal, Dialog,
        // Löschen): übrig bleibt nur die neue .db-Zeit vom Checkpoint, frühestens
        // 29,7 s nach der neuen Schreibung (im Test in die Zukunft gelegt).
        try setTime(database, Date().addingTimeInterval(30))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)
    }

    /// Mit echten Dateien: Der Beobachter sieht nur das erste Löschen; vom
    /// zweiten Zyklus bleibt nur die neue Zeit der `.db`. Ohne neue Meldung
    /// gesperrt (mit Grund im Log), nach einem späteren „ruht“ frei.
    func testMissedUnlinkIsReleasedByALaterIdle() async throws {
        let (coordinator, bridge, id) = try make()
        var logged: [String] = []
        coordinator.logAntigravityWritten = { _, line in logged.append(line) }
        let idle = Date(timeIntervalSinceNow: -600)
        try setTime(database, idle.addingTimeInterval(-60))
        try setTime(wal, idle.addingTimeInterval(-0.3))
        feedIdle(bridge, id, at: idle)
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
        let unlinked = try XCTUnwrap(coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        XCTAssertEqual(logged, [])

        // Zweiter Zyklus, ohne dass der Beobachter etwas davon sieht: übrig
        // bleibt die neue Zeit der .db (im Test in die Zukunft gelegt).
        let checkpoint = unlinked.addingTimeInterval(60)
        try setTime(database, checkpoint)
        XCTAssertEqual(coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt, unlinked)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)
        XCTAssertEqual(logged.count, 1)
        // Merker gesetzt statt gewartet: unabhängig von der Last.
        coordinator.antigravityLoggedRefusal[id]?.at = .now.advanced(by: .seconds(60))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)
        XCTAssertEqual(logged.count, 1, "dieselbe Zeile binnen einer Sekunde nur einmal")
        coordinator.antigravityLoggedRefusal[id]?.at = .now.advanced(by: .seconds(-2))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)
        XCTAssertEqual(logged.count, 2, "danach wieder")
        XCTAssertTrue(logged[0].hasPrefix("rule=databaseNewer"), logged[0])
        XCTAssertFalse(logged[0].contains(Self.conversation), "keine Konversations-ID")

        // Anstöße der App ohne Absender schreiben nichts ins Log.
        coordinator.antigravityLoggedRefusal = [:]
        XCTAssertEqual(coordinator.antigravityInputVerdict(id, logsRefusal: false), .writtenSinceReady)
        coordinator.handleAntigravityStatus(sessionID: id, line: idleLine())
        XCTAssertEqual(logged.count, 2)

        // Ein „ruht“ nach dem Checkpoint gibt frei, obwohl das gesehene
        // Löschen älter ist. Die Spur und die .db-Zeit sind hier gesetzt, weil
        // `lastEventAt` nie in der Zukunft liegt.
        feedIdle(bridge, id, at: Date())
        try setTime(database, Date(timeIntervalSinceNow: -1))
        coordinator.antigravityWriteTraceAdopted(
            sessionID: id, conversationID: Self.conversation,
            trace: AntigravityWriteTrace(lastWriteAt: idle, walUnlinkedAt: idle.addingTimeInterval(-60)))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "altes Löschen, späteres „ruht“")
        XCTAssertEqual(logged.count, 2)
    }

    /// Der Checkpoint fällt genau zwischen die beiden Lesungen. In der
    /// umgekehrten Reihenfolge sähe die Prüfung die alte `.db` ohne `-wal`
    /// und gäbe frei.
    func testCheckpointBetweenTheTwoReadsStaysLocked() throws {
        let idle = Date(timeIntervalSinceNow: -600)
        var reads: [String] = []
        func read() throws -> AntigravityStatusBridge.ConversationFiles {
            try setTime(database, idle.addingTimeInterval(-100))
            try setTime(wal, idle.addingTimeInterval(60))
            reads = []
            return AntigravityStatusBridge.conversationFiles(conversationID: Self.conversation, home: home) { path in
                let time = AntigravityStatusBridge.fileTime(path)
                reads.append(path)
                if reads.count == 1 {
                    try? self.setTime(self.database, idle.addingTimeInterval(90))
                    try? FileManager.default.removeItem(at: self.wal)
                }
                return time
            }
        }
        let files = try read()
        XCTAssertEqual(reads, [wal.path, database.path, wal.path], "erst die -wal, dann .db, dann noch einmal")
        let result = AntigravityLifeSign.check(idleAt: idle, conversationBound: true, database: files.database,
                                               wal: files.wal, trace: .init(), walReadable: files.walReadable,
                                               clockReliable: true)
        // Die -wal ist bei der dritten Lesung weg: schon deshalb nicht lesbar.
        XCTAssertEqual(result, .unreadable, "frei trotz Schreibung nach dem „ruht“")
        // Ohne diese Erkennung sperrte die Reihenfolge allein: Die zuerst gelesene
        // -wal ist jünger als das „ruht“.
        let byOrder = AntigravityLifeSign.check(idleAt: idle, conversationBound: true, database: files.database,
                                                wal: files.wal, trace: .init(), walReadable: true,
                                                clockReliable: true)
        guard case .written = byOrder else { return XCTFail("frei trotz Schreibung nach dem „ruht“: \(byOrder)") }
    }

    /// agy legt die -wal erst nach der ersten Lesung an.
    func testWALCreatedBetweenTheReadsIsSeen() throws {
        try setTime(database, Date(timeIntervalSinceNow: -100))
        let created = Date(timeIntervalSince1970: 1_000_000)
        var reads = 0
        let files = AntigravityStatusBridge.conversationFiles(conversationID: Self.conversation, home: home) { path in
            let time = AntigravityStatusBridge.fileTime(path)
            reads += 1
            if reads == 1 { try? self.setTime(self.wal, created) }
            return time
        }
        XCTAssertEqual(files.wal, created)
    }

    /// Nur „gibt es nicht“ heißt fehlt. Ein anderer Lesefehler sperrt, auch
    /// wenn die `.db` alt ist.
    func testOnlyENOENTCountsAsMissing() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -60)
        try setTime(database, idle.addingTimeInterval(-10))
        feedIdle(bridge, id, at: idle)
        XCTAssertEqual(AntigravityStatusBridge.fileTime(wal.path), .missing)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        // Ein Pfad durch eine Datei hindurch (ENOTDIR): ein Fehler, aber kein ENOENT.
        XCTAssertEqual(AntigravityStatusBridge.fileTime(database.path + "/x"), .unreadable)
        // Über den echten Weg: Koordinator, Brücke, Regel.
        bridge.readFileTime = { $0.hasSuffix("-wal") ? .unreadable : AntigravityStatusBridge.fileTime($0) }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .conversationUnreadable)
    }

    /// Nur im Workspace gemerkte ID: Ein Lesefehler an der `.db` heißt nicht,
    /// dass agy frisch gestartet ist.
    func testUnreadableDatabaseKeepsTheStoredConversation() throws {
        let (coordinator, bridge, id) = try make()
        _ = try coordinator.store.bindAntigravityConversation(localSessionID: id, conversationID: Self.conversation)
        var line = idleLine()
        line.conversationID = nil
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -60), line: line)])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "Datei fehlt: agy startete frisch")
        bridge.readFileTime = { _ in .unreadable }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .conversationUnreadable)
    }

    /// Uhr zurückgestellt: gesperrt bis zur nächsten Meldung, auch wenn die
    /// Uhr das „ruht“ wieder einholt.
    func testClockSetBackLocksUntilTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        // Die Uhr geht beim „ruht“ 60 s vor.
        bridge.now = { Date().addingTimeInterval(60) }
        try setTime(database, Date(timeIntervalSinceNow: -60))
        feedIdle(bridge, id, at: Date().addingTimeInterval(60))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        // Zurückgestellt: „ruht“ liegt in der Zukunft.
        bridge.now = { Date() }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        // Kleiner Rücksprung, „ruht“ liegt nicht in der Zukunft: Nur die
        // stetige Uhr findet ihn.
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: -20))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "die nächste Meldung hebt es auf")
        bridge.now = { Date().addingTimeInterval(-5) }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        bridge.now = { Date() }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure, "wieder vor: bleibt gemerkt")
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: -20))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Die Meldung des Systems ist ein Messpunkt, auch ohne Prüfung dazwischen.
    func testClockChangeNoticeIsAMeasuringPoint() async throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -60))
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: -20))
        var readings = 0
        bridge.now = { readings += 1; return Date().addingTimeInterval(-5) }
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        await settle { readings > 0 }
        XCTAssertGreaterThan(readings, 0)
        bridge.now = { Date() }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
    }

    func testStatusFromTheFutureLocksUntilTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -10))
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: 3600))
        XCTAssertLessThanOrEqual(try XCTUnwrap(bridge.lastEventDate(for: id)), Date(), "gekürzt sähe es frei aus")
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        feedIdle(bridge, id, at: Date())
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Die Uhr ging beim Löschen vor. Als späterer Zeitpunkt verdeckte diese
    /// Löschzeit nach der nächsten Meldung einen verpassten Zyklus.
    func testFutureUnlinkTimeIsDroppedWithTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -120)
        try setTime(database, idle.addingTimeInterval(-10))
        feedIdle(bridge, id, at: idle)
        let watch = coordinator.antigravityWriteWatch
        watch.noteUnlink(sessionID: id, conversationID: Self.conversation, modified: idle.addingTimeInterval(-10),
                         unlinkedAt: Date(timeIntervalSinceNow: 600), source: nil)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        feedIdle(bridge, id, at: idle.addingTimeInterval(1))
        XCTAssertNil(watch.trace(for: id).walUnlinkedAt)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        try setTime(database, idle.addingTimeInterval(60))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady, "verpasster Zyklus bleibt sichtbar")
        // Eine Löschzeit in der Vergangenheit bleibt.
        let past = Date(timeIntervalSinceNow: -30)
        watch.noteUnlink(sessionID: id, conversationID: Self.conversation, modified: idle.addingTimeInterval(-10),
                         unlinkedAt: past, source: nil)
        feedIdle(bridge, id, at: idle.addingTimeInterval(2))
        XCTAssertEqual(watch.trace(for: id).walUnlinkedAt, past)
    }

    /// agy ohne WAL (oder nie ein Löschen gesehen): die .db selbst.
    func testWithoutWALTheDatabaseCounts() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -60)
        try setTime(database, idle.addingTimeInterval(-10))
        feedIdle(bridge, id, at: idle)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        try setTime(database, idle.addingTimeInterval(10))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    func testAdoptionWithTraceDecidesWithTheSameRule() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -120)
        let unlinked = idle.addingTimeInterval(29.7)
        try setTime(database, unlinked.addingTimeInterval(-0.001))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation,
                                                 trace: AntigravityWriteTrace(walUnlinkedAt: unlinked))
        feedIdle(bridge, id, at: idle)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), ".db seit dem Löschen unverändert, keine -wal")
        try setTime(database, Date())
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "Änderung in der Lücke")
    }

    func testAdoptionWithoutTraceWaitsForTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -120)
        try setTime(database, idle.addingTimeInterval(-10))
        feedIdle(bridge, id, at: idle)
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
        feedIdle(bridge, id, at: Date())
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// `/clear`: neue ID, neue Spur.
    func testNewConversationStartsANewTrace() {
        let watch = AntigravityWriteWatch(home: { [home] in home })
        let id = UUID()
        watch.watch(sessionID: id, conversationID: Self.conversation)
        watch.noteWrite(sessionID: id, conversationID: Self.conversation, modified: Date())
        XCTAssertNotNil(watch.trace(for: id).lastWriteAt)
        watch.watch(sessionID: id, conversationID: "6d5c4b3a-2918-4716-8514-131211100908")
        XCTAssertNil(watch.trace(for: id).lastWriteAt)
        watch.stop(sessionID: id)
        XCTAssertNil(watch.conversationID(for: id))
    }

    /// Das eigene Enter fällt ins Toleranzfenster; bis agy
    /// danach eine Statusmeldung schreibt, ist nichts sicher.
    func testOwnEnterWaitsForTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -5)
        try setTime(database, idle.addingTimeInterval(-60))
        feedIdle(bridge, id, at: idle)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        coordinator.antigravityInputSent(id)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatus)
        feedIdle(bridge, id, at: Date())
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).lastSentAt, "durch die Statusmeldung erledigt")
    }

    /// Das eigene Enter sperrt auch ohne gebundene Konversation.
    func testOwnEnterWithoutConversation() throws {
        let (coordinator, bridge, id) = try make()
        let line = AntigravityStatusLine(agentState: "idle", conversationID: nil, toolConfirmationPending: false,
                                         taskCount: 0, pendingInputCount: 0)
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -5), line: line)])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        coordinator.antigravityInputSent(id)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    /// Die Sperre nach einer Übernahme ohne Spur erledigt
    /// sich mit der nächsten Statusmeldung, auch für den nächsten Neustart.
    func testUnknownTraceIsClearedByANewerStatus() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        XCTAssertNotNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
        feedIdle(bridge, id, at: Date())
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
    }

    // MARK: Übernahme ohne Spur, alle Wege

    private func idleLine(conversation: String?) -> AntigravityStatusLine {
        AntigravityStatusLine(agentState: "idle", conversationID: conversation, toolConfirmationPending: false,
                              taskCount: 0, pendingInputCount: 0)
    }

    /// Statusdatei wie vom Skript, mit dieser Änderungszeit.
    private func writeStatus(_ url: URL, conversation: String?, at date: Date) throws {
        var object: [String: Any] = ["agent_state": "idle", "tool_confirmation_pending": false,
                                     "task_count": 0, "pending_input_count": 0]
        if let conversation { object["conversation_id"] = conversation }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// Wie in der neuen App nach einer Übergabe: Die Statusdatei der alten App
    /// liegt schon, wenn die Beobachtung beginnt (Merkpunkt). `oldStatusAt` ist
    /// ihre Zeit, wie die Brücke sie liest.
    private func makeAdopted(statusAt: Date, conversation: String?) throws
        -> (coordinator: AgentSessionStatusCoordinator, bridge: AntigravityStatusBridge, id: UUID, oldStatusAt: Date) {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "agy",
                                              initialPrompt: nil)
        let (coordinator, bridge) = makeApp(store: store, sessionID: session.id)
        let statusFile = bridge.paths.statusFileURL(localSessionID: session.id)
        try writeStatus(statusFile, conversation: conversation, at: statusAt)
        let oldStatusAt = try XCTUnwrap(AntigravityStatusBridge.statusFileModified(statusFile))
        coordinator.apply(.processLaunched, to: session.id)
        bridge.startTracking(localSessionID: session.id)
        return (coordinator, bridge, session.id, oldStatusAt)
    }

    /// Ohne Konversation und ohne Spur (hier ein Manifest ohne das Feld, wie
    /// von einer älteren App): gesperrt, bis agy nach der Übernahme meldet.
    func testAdoptionWithoutConversationOrTraceWaitsForAStatusAfterIt() throws {
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -60),
                                                                     conversation: nil)
        let manifest = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(
            HandoverManifest(chatID: id.uuidString, kind: "antigravity", pid: 1, cols: 80, rows: 24,
                             sendsInterruptOnStop: true)))
        coordinator.antigravityWriteTraceAdopted(
            sessionID: id, conversationID: manifest.antigravityWriteTrace?.conversationID,
            trace: manifest.antigravityWriteTrace?.trace)
        bridge.apply([.init(localSessionID: id, modified: oldStatusAt, line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart, "alte Statusdatei")
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "Meldung nach der Übernahme")
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
    }

    /// Ohne Konversation, mit Spur: Das Enter der alten App sperrt weiter.
    func testAdoptionWithoutConversationKeepsTheHandedOverEnter() throws {
        let (coordinator, bridge, id) = try make()
        let sent = Date(timeIntervalSinceNow: -30)
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil,
                                                 trace: AntigravityWriteTrace(lastSentAt: sent))
        bridge.apply([.init(localSessionID: id, modified: sent.addingTimeInterval(-60),
                            line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatus)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Die Statuszeile nennt nach der Übernahme eine andere Konversation: neue
    /// Spur, die Sperre bleibt bis zu einer Meldung nach der Übernahme.
    func testAnotherReportedConversationKeepsTheAdoptionLock() throws {
        let next = "6d5c4b3a-2918-4716-8514-131211100908"
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -60),
                                                                     conversation: next)
        try setTime(database, Date(timeIntervalSinceNow: -300))
        try setTime(database.deletingLastPathComponent().appendingPathComponent("\(next).db"),
                    Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: oldStatusAt, line: idleLine(conversation: next))])
        XCTAssertEqual(coordinator.antigravityWriteWatch.conversationID(for: id), next, "neue Spur")
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: next))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Ablauf über die Übergabe: „ruht“ ohne Konversation, Enter der App, die
    /// Statuszeile fällt aus, die Uhr springt zurück, Neustart. Die neue App
    /// liest die alte Statusdatei und stellt nichts zu, bis agy meldet; eine
    /// zweite Übergabe davor gibt ebenfalls keine Spur weiter.
    func testUnsureClockAtHandoverKeepsTheChatLocked() async throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "agy",
                                              initialPrompt: nil)
        let id = session.id
        let (old, oldBridge) = makeApp(store: store, sessionID: id)
        old.apply(.processLaunched, to: id)
        oldBridge.startTracking(localSessionID: id, fresh: true)
        let statusFile = oldBridge.paths.statusFileURL(localSessionID: id)
        let idleAt = Date(timeIntervalSinceNow: -360)
        try writeStatus(statusFile, conversation: nil, at: idleAt)
        oldBridge.requestScan()
        await settle { oldBridge.lastEventDate(for: id).map { $0 < idleAt.addingTimeInterval(1) } == true }
        XCTAssertTrue(old.antigravityAcceptsInput(id), "ruht, keine Konversation")
        old.antigravityInputSent(id, at: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(old.antigravityInputVerdict(id), .awaitingStatus, "Enter, danach keine Meldung")
        oldBridge.now = { Date().addingTimeInterval(-5) }
        XCTAssertFalse(oldBridge.clockIsReliable(for: id), "Uhr 5 s zurück")

        // Abgabe wie `HandoverManifestFactory.manifest`.
        var manifest = HandoverManifest(chatID: id.uuidString, kind: "antigravity", pid: 1, cols: 80, rows: 24,
                                        sendsInterruptOnStop: true)
        if let trace = HandoverManifestFactory.handedOverTrace(old.antigravityWriteWatch.trace(for: id),
                                                               clockReliable: oldBridge.clockIsReliable(for: id)) {
            manifest.antigravityWriteTrace = HandoverAntigravityWriteTrace(
                trace, conversationID: old.antigravityWriteWatch.conversationID(for: id))
        }
        XCTAssertNil(manifest.antigravityWriteTrace, "keine Spur, auch kein Enter")
        oldBridge.stopTracking(localSessionID: id, removeFiles: false)
        old.antigravityWriteWatch.stop(sessionID: id)

        // Übernahme wie `HandoverTakeService+Live`.
        let handed = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))
        let (new, newBridge) = makeApp(store: store, sessionID: id)
        new.sessionAdopted(sessionID: id, handedOverStatus: .idle)
        new.antigravityWriteTraceAdopted(
            sessionID: id, conversationID: handed.antigravityWriteTrace?.conversationID ?? session.externalSessionID,
            trace: handed.antigravityWriteTrace?.trace)
        await settle { newBridge.lastLine(for: id) != nil }
        XCTAssertEqual(newBridge.lastEventDate(for: id).map { $0 < idleAt.addingTimeInterval(1) }, true,
                       "alte Statusdatei gelesen")
        XCTAssertEqual(new.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        XCTAssertNil(HandoverManifestFactory.handedOverTrace(new.antigravityWriteWatch.trace(for: id),
                                                             clockReliable: newBridge.clockIsReliable(for: id)),
                     "zweite Übergabe vor jeder Meldung: wieder keine Spur")

        try writeStatus(statusFile, conversation: nil, at: Date())
        newBridge.requestScan()
        await settle { new.antigravityAcceptsInput(id) }
        XCTAssertTrue(new.antigravityAcceptsInput(id), "agy meldet nach der Übernahme")
    }

    /// Die Uhr ging zurück: Die Statusdatei, die bei der Übernahme liegt, ist
    /// jünger als „jetzt“. Als erster Stand gelesen, hebt sie die Sperre nicht
    /// auf, auch wenn die Uhr sie bis zum Lesen eingeholt hat.
    func testStatusFileLyingAtAdoptionNeverCountsAsNew() throws {
        let adoptedAt = Date()
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: adoptedAt.addingTimeInterval(1),
                                                                     conversation: Self.conversation)
        // Die stetige Uhr steht: Eine Pause im Testlauf sähe sonst wie ein Uhrsprung aus.
        bridge.steady = { 0 }
        try setTime(database, Date(timeIntervalSinceNow: -300))
        bridge.now = { adoptedAt }
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        bridge.now = { adoptedAt.addingTimeInterval(2) }
        feedIdle(bridge, id, at: oldStatusAt)
        XCTAssertTrue(bridge.clockIsReliable(for: id), "die Uhr fällt hier nicht auf")
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        feedIdle(bridge, id, at: oldStatusAt.addingTimeInterval(0.5))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Die Uhr ging beim Schreiben der alten Statusdatei vor: Sie liegt bei der
    /// Übernahme in der Zukunft. Eine echte neue Meldung ist „älter“ als sie
    /// und gibt trotzdem frei, weil ihre Dateizeit eine andere ist.
    func testNewStatusReleasesEvenIfOlderThanTheFileAtAdoption() throws {
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: 600),
                                                                     conversation: Self.conversation)
        try setTime(database, Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        XCTAssertEqual(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter, oldStatusAt,
                       "Sperrzeit aus der Datei")
        feedIdle(bridge, id, at: oldStatusAt)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        let now = Date()
        feedIdle(bridge, id, at: now)
        XCTAssertLessThan(now, oldStatusAt)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "andere Dateizeit: nach der Übernahme geschrieben")
    }

    /// Lag bei der Übernahme keine Statusdatei, ist jede gelesene neu.
    func testWithoutStatusFileAtAdoptionTheFirstStatusReleases() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        XCTAssertEqual(bridge.statusIsNewSinceAdoption(id), false, "noch nichts gelesen")
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(bridge.statusIsNewSinceAdoption(id), true)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Eine Meldung in der Lücke der Übergabe (nach der Abgabe, vor der
    /// Übernahme) gilt noch nicht; die nächste gibt frei. Mit Konversation.
    func testStatusDuringTheHandoverGapDoesNotRelease() throws {
        let (coordinator, bridge, id, gap) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -0.5),
                                                             conversation: Self.conversation)
        try setTime(database, Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        feedIdle(bridge, id, at: gap)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        feedIdle(bridge, id, at: Date())
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Dasselbe ohne Konversation.
    func testStatusDuringTheHandoverGapWithoutConversationDoesNotRelease() throws {
        let (coordinator, bridge, id, gap) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -0.5),
                                                             conversation: nil)
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: gap, line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Ein frischer Start (neuer Prozess im selben Tab) räumt die Sperre der
    /// Übernahme weg; die erste Meldung gibt frei.
    func testFreshStartClearsTheAdoptionLock() throws {
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -60),
                                                                     conversation: nil)
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: oldStatusAt, line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        coordinator.antigravityTrackingStarted(sessionID: id, graceSeconds: nil, fresh: true)
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
        XCTAssertNil(bridge.statusIsNewSinceAdoption(id), "kein Merkpunkt nach frischem Start")
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -1),
                            line: idleLine(conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Ließ sich die Statusdatei beim Start der Beobachtung nicht lesen, gibt
    /// es keinen Merkpunkt: Dann entscheidet die Zeit (später als die Übernahme).
    func testUnreadableStatusFileAtAdoptionFallsBackToTime() throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "agy",
                                              initialPrompt: nil)
        let id = session.id
        let (coordinator, bridge) = makeApp(store: store, sessionID: id)
        try writeStatus(bridge.paths.statusFileURL(localSessionID: id), conversation: nil,
                        at: Date(timeIntervalSinceNow: -60))
        // Ordner ohne Rechte: Die Zeit der Datei ist nicht lesbar, aber sie fehlt nicht.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: bridge.paths.statusDirectory.path)
        coordinator.apply(.processLaunched, to: id)
        bridge.startTracking(localSessionID: id)   // setzt die Rechte des Ordners wieder auf 0700
        XCTAssertNotNil(AntigravityStatusBridge.statusFileModified(bridge.paths.statusFileURL(localSessionID: id)),
                        "Ordner wieder lesbar")
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -60),
                            line: idleLine(conversation: nil))])
        XCTAssertNil(bridge.statusIsNewSinceAdoption(id), "kein Merkpunkt")
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart, "älter als die Übernahme")
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "später als die Übernahme")
    }

    /// Fällt die Sperre der Übernahme, stößt die Meldung die Warteschlange an,
    /// auch wenn agy dann nicht ruht: Dort verschwindet die Pille sofort.
    func testReleasedAdoptionLockNudgesTheQueue() throws {
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -60),
                                                                     conversation: nil)
        var nudged = 0
        coordinator.deliverQueued = { _ in nudged += 1 }
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: oldStatusAt, line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatusAfterRestart)
        // Der Wechsel nach „bereit“ stößt schon selbst an; gezählt wird ab hier.
        let before = nudged
        let working = AntigravityStatusLine(agentState: "working", conversationID: nil, toolConfirmationPending: false,
                                            taskCount: 0, pendingInputCount: 0)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: working)])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .notReady)
        XCTAssertEqual(nudged, before + 1, "Sperre gefallen, agy arbeitet")
        bridge.apply([.init(localSessionID: id, modified: Date().addingTimeInterval(0.01), line: working)])
        XCTAssertEqual(nudged, before + 1, "nur beim Fallen der Sperre")
    }

    /// Diktat, Cmd+V und Ablage nennen nach dem Neustart den Ausweg.
    func testDictationNamesTheWayOutAfterARestart() throws {
        let (coordinator, bridge, id, oldStatusAt) = try makeAdopted(statusAt: Date(timeIntervalSinceNow: -60),
                                                                     conversation: nil)
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: nil, trace: nil)
        bridge.apply([.init(localSessionID: id, modified: oldStatusAt, line: idleLine(conversation: nil))])
        XCTAssertEqual(coordinator.antigravityDictationBlock(id), .fieldNotFree(.awaitingStatusAfterRestart))
        XCTAssertNotEqual(AntigravityFieldProblem.awaitingStatusAfterRestart.message,
                          AntigravityFieldProblem.exitHint.message)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: idleLine(conversation: nil))])
        XCTAssertNil(coordinator.antigravityDictationBlock(id))
    }

    /// Schmalste Stufe der Pille: nur Gründe mit Ausweg, mit der Handlung vorn.
    func testTinyPillTextStartsWithTheWayOut() {
        for reason in [QueueHoldNotices.Reason.exitHint, .awaitingStatusAfterRestart] {
            for count in [1, 3] {
                let notice = QueueHoldNotices.Notice(count: count, reason: reason, fieldReadable: false)
                let tiny = QueueHoldNotices.tinyText(for: notice)
                XCTAssertEqual(tiny?.hasPrefix("\(count) · "), true, "\(reason)")
                XCTAssertLessThan(tiny?.count ?? 99, QueueHoldNotices.shortText(for: notice).count)
                XCTAssertTrue(tiny?.contains("letter") == true, "\(reason)")
                // Der Grund bleibt mit in der Pille, nicht nur im Tooltip.
                XCTAssertTrue(tiny?.contains(reason == .exitHint ? "Ctrl+C" : "restart") == true, "\(reason)")
                if reason == .awaitingStatusAfterRestart {
                    XCTAssertTrue(tiny?.contains("empty field") == true, "Bedingung bleibt sichtbar")
                }
            }
        }
        for reason in [QueueHoldNotices.Reason.textInField, .viewOpen, .fieldNotFree, .insertUnseen] {
            XCTAssertNil(QueueHoldNotices.tinyText(for: .init(count: 1, reason: reason)))
        }
    }

    /// Nach der Übernahme ohne Meldung zeigt die Warteschlange eine Pille mit
    /// Ausweg; bei den anderen Gründen keine.
    func testQueueShowsTheWayOutAfterARestart() throws {
        let store = AgentPromptQueueStore(fileURL: tempDir.appendingPathComponent("queue.json"))
        let notices = QueueHoldNotices()
        let chat = AgentChatSession(provider: .antigravity, projectID: UUID(), title: "agy")
        var verdict = AntigravityInputVerdict.awaitingStatusAfterRestart
        var evaluations = 0
        var logged: [Bool] = []
        let delivery = AgentPromptQueueDelivery(
            store: store, settleDelay: 0, notices: notices, sessionLookup: { $0 == chat.id ? chat : nil },
            antigravityRefusal: { _, logs in
                evaluations += 1
                logged.append(logs)
                return AgentPromptQueueDelivery.antigravityRefusal(verdict: verdict)
            })
        _ = try store.enqueue(sessionID: chat.id, prompt: "weiter", by: "whisperm8/Test")
        delivery.deliverNow(for: chat.id)
        XCTAssertEqual(evaluations, 1, "ein Urteil je Versuch")
        XCTAssertEqual(notices.notices[chat.id]?.reason, .awaitingStatusAfterRestart)
        XCTAssertEqual(notices.notices[chat.id]?.count, 1)
        XCTAssertEqual(store.all().first?.lastError, AgentControlRequestHandler.antigravityRestartStatusMessage)
        // Die Pille liest das Urteil neu: Sperrt danach ein anderer Grund
        // (oder endet agy), verschwindet sie, ohne Zustellversuch.
        verdict = .writtenSinceReady
        delivery.refreshAntigravityRefusalHold(chat.id)
        XCTAssertNil(notices.notices[chat.id], "anderer Grund: keine Pille mehr")
        XCTAssertEqual(evaluations, 2)
        XCTAssertEqual(logged, [true, false], "nur der Zustellversuch darf ins Log")
        XCTAssertEqual(store.all().first?.lastError, AgentControlRequestHandler.antigravityRestartStatusMessage,
                       "kein Zustellversuch: der Auftrag ist unverändert")
        verdict = .awaitingStatusAfterRestart
        delivery.refreshAntigravityRefusalHold(chat.id)
        XCTAssertEqual(notices.notices[chat.id]?.reason, .awaitingStatusAfterRestart)
        verdict = .awaitingStatus
        delivery.deliverNow(for: chat.id)
        XCTAssertNil(notices.notices[chat.id], "nach eigenem Enter keine Pille")
    }

    /// Welches Urteil eine Pille bekommt und welcher Text im Auftrag steht.
    func testQueueRefusalForEachVerdict() {
        XCTAssertNil(AgentPromptQueueDelivery.antigravityRefusal(verdict: .ready))
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityRefusal(verdict: .awaitingStatusAfterRestart),
                       .init(message: AgentControlRequestHandler.antigravityRestartStatusMessage,
                             hold: .awaitingStatusAfterRestart))
        let others: [AntigravityInputVerdict] = [.notReady, .awaitingDecision, .writtenSinceReady,
                                                 .conversationUnreadable, .clockUnsure, .awaitingStatus]
        for verdict in others {
            let refusal = AgentPromptQueueDelivery.antigravityRefusal(verdict: verdict)
            XCTAssertNil(refusal?.hold, "\(verdict)")
            XCTAssertEqual(refusal?.message, AgentControlRequestHandler.antigravitySendRefusal(verdict: verdict)?.message)
        }
    }

    /// Ablehnungen wegen der Uhr stehen mit Art im Log, je Art höchstens
    /// einmal je Sekunde und nur bei Prüfungen mit Absender.
    func testClockRefusalsAreLoggedWithTheirKind() throws {
        let (coordinator, bridge, id) = try make()
        var logged: [String] = []
        bridge.logClockRefusal = { _, line in logged.append(line) }
        // Gesteuerte Uhr der Drosselung: Eine Pause im Testlauf ändert nichts.
        var moment = ContinuousClock.now
        bridge.instant = { moment }
        let idle = Date(timeIntervalSinceNow: -120)
        try setTime(database, idle.addingTimeInterval(-10))
        feedIdle(bridge, id, at: idle)
        coordinator.antigravityWriteWatch.noteUnlink(
            sessionID: id, conversationID: Self.conversation, modified: idle.addingTimeInterval(-10),
            unlinkedAt: Date(timeIntervalSinceNow: 600), source: nil)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(logged.count, 1)
        let ahead = Int(try XCTUnwrap(logged.first?.split(separator: "=").last))
        XCTAssertTrue(logged[0].hasPrefix("kind=future aheadMs="), logged[0])
        XCTAssertTrue((598_000...600_000).contains(ahead ?? 0), logged[0])
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id, logsRefusal: false), .clockUnsure)
        XCTAssertEqual(logged.count, 1, "gedrosselt, Anstöße ohne Absender schreiben nichts")

        var steady: TimeInterval = 0
        bridge.steady = { steady += 1; return steady }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(logged.last, "kind=unmeasurable")
        bridge.steady = { AntigravityClockReading.steadySeconds() }
        bridge.now = { Date().addingTimeInterval(-5) }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(logged.last, "kind=sinceStatus")
        XCTAssertEqual(logged.count, 3)
        // Wieder nicht messbar binnen einer Sekunde: gedrosselt, auch nach einer anderen Art.
        steady = 0
        bridge.steady = { steady += 1; return steady }
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(logged.count, 3, "je Art gedrosselt")
        moment = moment.advanced(by: .seconds(2))
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .clockUnsure)
        XCTAssertEqual(logged.count, 4, "nach einer Sekunde wieder")
        XCTAssertEqual(logged.last, "kind=unmeasurable")
    }

    /// Die -wal ist bei der ersten Lesung da und bei der dritten weg: Der
    /// Checkpoint lag dazwischen; diese eine Prüfung gilt als nicht lesbar.
    func testWALGoneBetweenTheReadsIsUnreadableOnce() throws {
        let idle = Date(timeIntervalSinceNow: -60)
        try setTime(database, idle.addingTimeInterval(-100))
        try setTime(wal, idle.addingTimeInterval(-1))
        var reads = 0
        let files = AntigravityStatusBridge.conversationFiles(conversationID: Self.conversation, home: home) { path in
            let time = AntigravityStatusBridge.fileTime(path)
            reads += 1
            if reads == 2 { try? FileManager.default.removeItem(at: self.wal) }
            return time
        }
        XCTAssertFalse(files.walReadable)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle, conversationBound: true, database: files.database,
                                                 wal: files.wal, trace: .init(), walReadable: files.walReadable,
                                                 clockReliable: true), .unreadable)
        let next = AntigravityStatusBridge.conversationFiles(conversationID: Self.conversation, home: home)
        XCTAssertTrue(next.walReadable, "die nächste Prüfung liest neu")
        XCTAssertNil(next.wal)
    }

    /// Ordner fehlt beim ersten `watch()`; ein späteres
    /// `watch()` mit derselben ID setzt neu an.
    func testMissingDirectoryIsRetried() throws {
        let emptyHome = tempDir.appendingPathComponent("leer", isDirectory: true)
        let watch = AntigravityWriteWatch(home: { emptyHome })
        let id = UUID()
        defer { watch.stop(sessionID: id) }
        watch.watch(sessionID: id, conversationID: Self.conversation)
        XCTAssertFalse(watch.isWatchingWAL(id))
        let directory = emptyHome.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: directory.appendingPathComponent("\(Self.conversation).db-wal"))
        watch.watch(sessionID: id, conversationID: Self.conversation)
        XCTAssertTrue(watch.isWatchingWAL(id))
    }

    /// Eine veraltete Lösch-Meldung bricht die neue Quelle nicht ab.
    func testStaleUnlinkDoesNotCancelTheNewSource() throws {
        try setTime(wal, Date(timeIntervalSinceNow: -10))
        let watch = AntigravityWriteWatch(home: { [home] in home })
        let id = UUID()
        defer { watch.stop(sessionID: id) }
        watch.watch(sessionID: id, conversationID: Self.conversation)
        XCTAssertTrue(watch.isWatchingWAL(id))
        let foreign = NSObject()
        watch.noteUnlink(sessionID: id, conversationID: Self.conversation, modified: Date(timeIntervalSinceNow: -10),
                         unlinkedAt: Date(), source: ObjectIdentifier(foreign))
        XCTAssertTrue(watch.isWatchingWAL(id))
        XCTAssertNil(watch.trace(for: id).walUnlinkedAt)
    }

    /// `/clear` über den echten Status-Weg: neue ID, neue Spur.
    func testClearSwitchesTheWatchedConversation() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -60))
        feedIdle(bridge, id, at: Date(timeIntervalSinceNow: -30))
        XCTAssertEqual(coordinator.antigravityWriteWatch.conversationID(for: id), Self.conversation)
        let next = "6d5c4b3a-2918-4716-8514-131211100908"
        try setTime(database.deletingLastPathComponent().appendingPathComponent("\(next).db"),
                    Date(timeIntervalSinceNow: -2))
        let line = AntigravityStatusLine(agentState: "idle", conversationID: next, toolConfirmationPending: false,
                                         taskCount: 0, pendingInputCount: 0)
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -1), line: line)])
        XCTAssertEqual(coordinator.antigravityWriteWatch.conversationID(for: id), next)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Nachzug 2: Die -wal ist beim Öffnen schon gelöscht → als Löschen
    /// verbucht, keine Quelle an einem toten Inode.
    func testOpenedAfterUnlinkCountsAsUnlink() throws {
        let watch = AntigravityWriteWatch(home: { [home] in home })
        let id = UUID()
        defer { watch.stop(sessionID: id) }
        watch.watch(sessionID: id, conversationID: Self.conversation)   // keine -wal: nichts offen
        XCTAssertFalse(watch.isWatchingWAL(id))
        let unlinked = Date(timeIntervalSinceNow: -1)
        XCTAssertFalse(watch.noteOpened(sessionID: id, conversationID: Self.conversation,
                                        modified: Date(timeIntervalSinceNow: -2), changed: unlinked, links: 0))
        XCTAssertEqual(watch.trace(for: id).walUnlinkedAt, unlinked)
        XCTAssertTrue(watch.noteOpened(sessionID: id, conversationID: Self.conversation,
                                       modified: Date(), changed: Date(), links: 1))
    }

    /// Nachzug 2: Ereignis ohne lesbaren Status → Schreibung und Löschen jetzt
    /// (eher Sperre), Quelle freigegeben.
    func testEventWithoutStatusLocksAndReleasesTheSource() throws {
        try setTime(wal, Date(timeIntervalSinceNow: -10))
        let watch = AntigravityWriteWatch(home: { [home] in home })
        let id = UUID()
        defer { watch.stop(sessionID: id) }
        watch.watch(sessionID: id, conversationID: Self.conversation)
        XCTAssertTrue(watch.isWatchingWAL(id))
        try FileManager.default.removeItem(at: wal)   // damit das Neuansetzen nichts findet
        let now = Date()
        watch.noteEventWithoutStatus(sessionID: id, conversationID: Self.conversation, source: nil, now: now)
        XCTAssertFalse(watch.isWatchingWAL(id))
        XCTAssertEqual(watch.trace(for: id).walUnlinkedAt, now)
        XCTAssertEqual(watch.trace(for: id).lastWriteAt, now)
    }

    /// Nachzug 1: „arbeitet“ mit Schreibung nach der letzten Statusmeldung
    /// (Statuszeile mitten im Turn ausgefallen, Dialog offen) → kein Diktat.
    func testDictationIntoBusyAgyStopsAfterAWriteWithoutStatus() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -60))
        let busy = AntigravityStatusLine(agentState: "working", conversationID: Self.conversation,
                                         toolConfirmationPending: false, taskCount: 0, pendingInputCount: 0)
        let statusAt = Date(timeIntervalSinceNow: -20)
        bridge.apply([.init(localSessionID: id, modified: statusAt, line: busy)])
        XCTAssertEqual(coordinator.lifecycleState(for: id), .working)
        coordinator.antigravityWriteWatch.noteWrite(sessionID: id, conversationID: Self.conversation,
                                                    modified: statusAt.addingTimeInterval(1))
        XCTAssertEqual(coordinator.antigravityDictationBlock(id), .stillWorking, "arbeitet: nie Text, auch ohne Enter")
        coordinator.antigravityWriteWatch.noteWrite(sessionID: id, conversationID: Self.conversation,
                                                    modified: statusAt.addingTimeInterval(10))
        XCTAssertEqual(coordinator.antigravityDictationBlock(id), .stillWorking, "Schreibung ohne folgende Meldung")
        let decision = DictationDeliveryRouter.decide(
            delivery: DictationDelivery(target: .agentChat(sessionID: id)), text: "hallo",
            chatState: { coordinator.antigravityDictationBlock($0) ?? .ready })
        XCTAssertEqual(decision, .clipboardOnly(.chatStillWorking), "Zwischenablage, Hinweis „arbeitet noch“")
        let board = DictationDeliveryRouter.decide(
            delivery: DictationDelivery(target: .boardChat(sessionID: id)), text: "hallo",
            chatState: { coordinator.antigravityDictationBlock($0) ?? .ready })
        XCTAssertEqual(board, .clipboardOnly(.chatStillWorking))
    }

    /// Die Warteschlange nennt den Grund im Auftrag.
    func testQueueStoresTheReason() throws {
        let url = tempDir.appendingPathComponent("queue.json")
        let store = AgentPromptQueueStore(fileURL: url)
        let chat = AgentChatSession(provider: .antigravity, projectID: UUID(), title: "agy")
        let delivery = AgentPromptQueueDelivery(
            store: store, settleDelay: 0, sessionLookup: { $0 == chat.id ? chat : nil },
            antigravityRefusal: { _, _ in AgentPromptQueueDelivery.antigravityRefusal(verdict: .writtenSinceReady) })
        let queued = try store.enqueue(sessionID: chat.id, prompt: "weiter", by: "whisperm8/Test")
        delivery.deliverNow(for: chat.id)
        let after = try XCTUnwrap(store.all().first { $0.id == queued.id })
        XCTAssertEqual(after.state, .pending)
        XCTAssertEqual(after.lastError, AgentControlRequestHandler.antigravityWrittenMessage)
    }
}
