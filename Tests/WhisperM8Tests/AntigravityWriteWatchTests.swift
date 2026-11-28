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

    func testRefusalNamesTheReason() {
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
        manifest.antigravityWriteTrace = HandoverAntigravityWriteTrace(trace)
        let decoded = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(decoded.antigravityWriteTrace?.trace, trace)
        // Älteres Manifest ohne Feld.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
        old.removeValue(forKey: "antigravityWriteTrace")
        let legacy = try JSONDecoder().decode(HandoverManifest.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.antigravityWriteTrace)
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
    private func settle(until condition: @escaping () -> Bool, timeout: TimeInterval = 3) async {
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
        XCTAssertEqual(coordinator.antigravityInputVerdict(id), .writtenSinceReady)

        try setTime(database, Date())
        try FileManager.default.removeItem(at: wal)
        await settle { coordinator.antigravityWriteWatch.trace(for: id).walUnlinkedAt != nil }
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
        await settle { coordinator.antigravityWriteWatch.trace(for: id).lastWriteAt.map { $0 > idle.addingTimeInterval(3) } == true }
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
