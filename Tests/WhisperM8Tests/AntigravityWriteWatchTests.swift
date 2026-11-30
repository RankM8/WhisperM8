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
                                                 trace: sent), .awaitingStatus)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle.addingTimeInterval(1), conversationBound: false,
                                                 database: nil, wal: nil, trace: sent), .ok)
        XCTAssertEqual(AntigravityLifeSign.check(idleAt: idle, conversationBound: true, database: nil, wal: nil,
                                                 trace: .init()), .unreadable)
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
        let line = AntigravityLifeSign.refusalLog(found, idleAt: idle, database: found.found, wal: nil, trace: later)
        XCTAssertTrue(line.hasPrefix("rule=databaseNewer found=1970-01-01T02:47:45.250"), line)
        XCTAssertTrue(line.contains("lateMs=35250 toleranceMs=3000"), line)
        XCTAssertTrue(line.contains("wal=none lastWrite=none unlinked=1970-01-01T02:47:10.000"), line)
    }

    func testRefusalNamesTheReason() {
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .conversationUnreadable)?.message,
                       AgentControlRequestHandler.antigravityUnreadableMessage)
        XCTAssertEqual(AgentControlRequestHandler.antigravitySendRefusal(verdict: .awaitingStatus)?.message,
                       AgentControlRequestHandler.antigravityAwaitingStatusMessage)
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
        coordinator.apply(.processLaunched, to: session.id)
        bridge.startTracking(localSessionID: session.id)
        addTeardownBlock { @MainActor in
            bridge.stopTracking(localSessionID: session.id, removeFiles: true)
            coordinator.antigravityWriteWatch.stop(sessionID: session.id)
            AntigravityStaleWorkingCheck.shared.stop()
        }
        return (coordinator, bridge, session.id)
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

        feedIdle(bridge, id, at: Date().addingTimeInterval(1))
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

    /// Jarvis' Lücke: Ein ganzer Zyklus (neue -wal, Dialog, Löschen) läuft,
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
        feedIdle(bridge, id, at: Date().addingTimeInterval(1))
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

    /// Review Befund 1: Das eigene Enter fällt ins Toleranzfenster; bis agy
    /// danach eine Statusmeldung schreibt, ist nichts sicher.
    func testOwnEnterWaitsForTheNextStatus() throws {
        let (coordinator, bridge, id) = try make()
        let idle = Date(timeIntervalSinceNow: -5)
        try setTime(database, idle.addingTimeInterval(-60))
        feedIdle(bridge, id, at: idle)
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        coordinator.antigravityInputSent(id)
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .awaitingStatus)
        feedIdle(bridge, id, at: Date().addingTimeInterval(1))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).lastSentAt, "durch die Statusmeldung erledigt")
    }

    /// Review Befund 2: auch ohne gebundene Konversation.
    func testOwnEnterWithoutConversation() throws {
        let (coordinator, bridge, id) = try make()
        let line = AntigravityStatusLine(agentState: "idle", conversationID: nil, toolConfirmationPending: false,
                                         taskCount: 0, pendingInputCount: 0)
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -5), line: line)])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        coordinator.antigravityInputSent(id)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    /// Review Befund 3: Die Sperre nach einer Übernahme ohne Spur erledigt
    /// sich mit der nächsten Statusmeldung, auch für den nächsten Neustart.
    func testUnknownTraceIsClearedByANewerStatus() throws {
        let (coordinator, bridge, id) = try make()
        try setTime(database, Date(timeIntervalSinceNow: -300))
        coordinator.antigravityWriteTraceAdopted(sessionID: id, conversationID: Self.conversation, trace: nil)
        XCTAssertNotNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
        feedIdle(bridge, id, at: Date().addingTimeInterval(1))
        XCTAssertNil(coordinator.antigravityWriteWatch.trace(for: id).blockedUntilStatusAfter)
    }

    /// Review Befund 5: Ordner fehlt beim ersten `watch()`; ein späteres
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

    /// Review Befund 6: Eine veraltete Lösch-Meldung bricht die neue Quelle nicht ab.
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
            antigravityAcceptsInput: { _ in false },
            antigravityRefusalMessage: { _ in AgentControlRequestHandler.antigravityWrittenMessage })
        let queued = try store.enqueue(sessionID: chat.id, prompt: "weiter", by: "whisperm8/Test")
        delivery.deliverNow(for: chat.id)
        let after = try XCTUnwrap(store.all().first { $0.id == queued.id })
        XCTAssertEqual(after.state, .pending)
        XCTAssertEqual(after.lastError, AgentControlRequestHandler.antigravityWrittenMessage)
    }
}
