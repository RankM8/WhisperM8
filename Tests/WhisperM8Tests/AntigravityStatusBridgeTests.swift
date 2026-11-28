import XCTest
@testable import WhisperM8

/// Paket 2 des Antigravity-Chats (WM8-142): Status und Bindung aus agys
/// Statuszeile. Alle Pfade liegen im Temp-Ordner; nichts unter `~/.gemini`
/// oder in den echten Daten der App.
final class AntigravityStatusBridgeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-status-tests \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Ausschnitt einer echten Statuszeile (agy 1.5.19), Adresse erfunden.
    private func sample(state: String, conversation: String = "", extra: String = "") -> String {
        #"{"agent_state":"\#(state)","conversation_id":"\#(conversation)","cwd":"/tmp/ws","#
            + #""email":"someone@example.com","account_email":"other@example.com","model":{"id":"m"},"#
            + #""quota":{"x":1}\#(extra)}"#
    }

    // MARK: Lesen und Zuordnen

    func testParseTakesOnlyTheNeededFields() throws {
        let line = try XCTUnwrap(AntigravityStatusLine.parse(Data(
            sample(state: "working", conversation: "abc", extra: #","task_count":2,"pending_input_count":1"#).utf8)))
        XCTAssertEqual(line, AntigravityStatusLine(agentState: "working", conversationID: "abc",
                                                   toolConfirmationPending: false, taskCount: 2,
                                                   pendingInputCount: 1))
        XCTAssertNil(AntigravityStatusLine.parse(Data("kaputt".utf8)))
        XCTAssertNil(try XCTUnwrap(AntigravityStatusLine.parse(Data(sample(state: "idle").utf8))).conversationID,
                     "leere conversation_id = noch keine Sitzung")
    }

    func testObservationTable() {
        func observed(_ state: String?, pending: Bool = false) -> AntigravityStatusObservation {
            AntigravityStatusLine(agentState: state, conversationID: nil, toolConfirmationPending: pending,
                                  taskCount: 0, pendingInputCount: 0).observation
        }
        XCTAssertEqual(observed("working"), .busy)
        XCTAssertEqual(observed("tool_use"), .busy)
        XCTAssertEqual(observed("tool_use", pending: true), .waitingForPermission)
        XCTAssertEqual(observed("idle", pending: true), .waitingForPermission)
        XCTAssertEqual(observed("reviewing"), .waitingForPermission)
        XCTAssertEqual(observed("idle"), .idle)
        XCTAssertEqual(observed("authenticating"), .starting)
        XCTAssertEqual(observed("initializing"), .starting)
        XCTAssertEqual(observed("error"), .unknown)
        XCTAssertEqual(observed("neu_in_agy_2"), .unknown)
        XCTAssertEqual(observed(nil), .unknown)
    }

    func testSignalsNeverShowWorkWithoutEvidence() {
        func line(_ state: String?, pending: Bool = false) -> AntigravityStatusLine {
            AntigravityStatusLine(agentState: state, conversationID: nil, toolConfirmationPending: pending,
                                  taskCount: 0, pendingInputCount: 0)
        }
        typealias C = AgentSessionStatusCoordinator
        XCTAssertEqual(C.antigravitySignal(for: line("working"), interrupted: false), .registryStatus(.busy))
        XCTAssertEqual(C.antigravitySignal(for: line("tool_use", pending: true), interrupted: false),
                       .registryStatus(.waiting(.permission)))
        XCTAssertEqual(C.antigravitySignal(for: line("idle"), interrupted: true),
                       .registryStatus(.idle(interrupted: true)))
        XCTAssertNil(C.antigravitySignal(for: line("initializing"), interrupted: false))
        XCTAssertEqual(C.antigravitySignal(for: line("anders"), interrupted: false), .turnAborted)
        XCTAssertEqual(C.antigravitySignal(for: nil, interrupted: false), .turnAborted, "unlesbar = nie Grün")
    }

    // MARK: Settings-Datei und Statuszeilen-Befehl

    func testSettingsContainOnlyTheStatusLine() throws {
        let file = tempDir.appendingPathComponent("status/x.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: AntigravitySettingsBuilder.settingsData(statusFile: file)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["statusLine"])
        let statusLine = try XCTUnwrap(object["statusLine"] as? [String: Any])
        XCTAssertEqual(statusLine["type"] as? String, "command")
        XCTAssertEqual(statusLine["stack_with_default"] as? Bool, true)
    }

    /// Der echte Befehl unter `/bin/sh`, wie agy ihn ausführt: Adresse leer,
    /// Datei 0600, nichts auf stdout (agys eigene Zeile bleibt).
    func testStatusLineCommandStripsTheAddressAndWritesPrivately() throws {
        let directory = tempDir.appendingPathComponent("agy-status", isDirectory: true)
        try AntigravityStatusBridge.ensurePrivateDirectory(directory)
        let file = directory.appendingPathComponent("chat.json")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", AntigravitySettingsBuilder.statusLineCommand(statusFile: file)]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(sample(state: "working", conversation: "c1").utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(try XCTUnwrap(output.fileHandleForReading.readToEnd() ?? Data()).isEmpty)

        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(written.contains("someone@example.com"))
        XCTAssertFalse(written.contains("other@example.com"), "jeder Schlüssel mit email im Namen")
        XCTAssertTrue(written.contains(#""email":"""#))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["chat.json"],
                       "keine Zwischendatei bleibt liegen")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let dirPermissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirPermissions, 0o700)
        XCTAssertEqual(AntigravityStatusLine.parse(Data(written.utf8))?.conversationID, "c1")
    }

    // MARK: Brücke

    @MainActor
    func testPrepareLaunchWritesPrivateFilesAndClearsOldState() throws {
        let paths = AntigravityStatusPaths(rootDirectory: tempDir)
        let bridge = AntigravityStatusBridge(paths: paths)
        let id = UUID()
        try AntigravityStatusBridge.ensurePrivateDirectory(paths.statusDirectory)
        try Data(sample(state: "working").utf8).write(to: paths.statusFileURL(localSessionID: id))

        let settingsPath = try XCTUnwrap(bridge.prepareLaunch(localSessionID: id))
        XCTAssertFalse(bridge.isTracking(id), "beobachtet erst ab dem erfolgreichen Start")

        XCTAssertEqual(settingsPath, paths.settingsFileURL(localSessionID: id).path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.statusFileURL(localSessionID: id).path),
                       "alter Zustand eines früheren Laufs ist weg")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: settingsPath)[.posixPermissions] as? Int, 0o600)
        for directory in [paths.settingsDirectory, paths.statusDirectory] {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int,
                           0o700)
        }
        bridge.stopTracking(localSessionID: id, removeFiles: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsPath))
    }

    func testReadOnlyReturnsChangedFiles() throws {
        let paths = AntigravityStatusPaths(rootDirectory: tempDir)
        try AntigravityStatusBridge.ensurePrivateDirectory(paths.statusDirectory)
        let changed = UUID(), second = UUID(), unchanged = UUID(), missing = UUID()
        try Data(sample(state: "working").utf8).write(to: paths.statusFileURL(localSessionID: changed))
        try Data(sample(state: "tool_use", extra: #","tool_confirmation_pending":true"#).utf8)
            .write(to: paths.statusFileURL(localSessionID: second))
        try Data(sample(state: "idle").utf8).write(to: paths.statusFileURL(localSessionID: unchanged))
        let seen = try FileManager.default.attributesOfItem(
            atPath: paths.statusFileURL(localSessionID: unchanged).path)[.modificationDate] as? Date

        let results = AntigravityStatusBridge.read(
            known: [changed: nil, second: nil, unchanged: seen, missing: nil], paths: paths)

        // Zwei Chats gleichzeitig: jeder bekommt genau seine Datei.
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.localSessionID, $0.line) })
        XCTAssertEqual(Set(byID.keys), [changed, second])
        XCTAssertEqual(byID[changed]??.observation, .busy)
        XCTAssertEqual(byID[second]??.observation, .waitingForPermission)
    }

    func testStaleWorkNeedsSilenceFromBothSources() {
        let now = Date(timeIntervalSince1970: 10_000)
        let limit = AntigravityStatusBridge.staleWorkingSeconds
        XCTAssertFalse(AntigravityStatusBridge.isStale(lastEventAt: now.addingTimeInterval(-limit - 1),
                                                       conversationActivity: now.addingTimeInterval(-5), now: now))
        XCTAssertFalse(AntigravityStatusBridge.isStale(lastEventAt: now.addingTimeInterval(-5),
                                                       conversationActivity: nil, now: now))
        XCTAssertTrue(AntigravityStatusBridge.isStale(lastEventAt: now.addingTimeInterval(-limit - 1),
                                                      conversationActivity: now.addingTimeInterval(-limit - 1), now: now))
        XCTAssertTrue(AntigravityStatusBridge.isStale(lastEventAt: nil, conversationActivity: nil, now: now))
    }

    // MARK: Doppelstart

    func testLockIsHeldOnlyWhileAProcessHoldsIt() throws {
        let home = tempDir.appendingPathComponent("home", isDirectory: true)
        let lock = AntigravitySessionLock.lockURL(conversationID: "c1", home: home)
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "c1", home: home), "keine Datei")
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock.path, contents: nil)
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "c1", home: home), "Datei bleibt nach dem Ende liegen")

        // Wie agy: eigene Beschreibung, exklusive Sperre (flock gilt je open()).
        let holder = open(lock.path, O_RDWR | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(holder, 0)
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(AntigravitySessionLock.isHeld(conversationID: "c1", home: home))
        flock(holder, LOCK_UN)
        close(holder)
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "c1", home: home))
    }

    // MARK: Startbefehl

    private func command(_ session: AgentChatSession, running: Bool = false, exists: Bool = true,
                         previousRunEnding: Bool = false, extra: [String] = []) throws -> AgentLaunchCommand {
        let project = AgentProject(name: "Repo", path: tempDir.path)
        var builder = AgentCommandBuilder(commandResolver: { "/x/\($0)" })
        builder.extraArgumentsResolver = { _ in extra }
        builder.antigravityConversationRunning = { _ in running }
        builder.antigravityConversationExists = { _ in exists }
        builder.antigravityPreviousRunEnding = { _ in previousRunEnding }
        builder.extraLaunchArguments = ["--settings", "/s.json"]
        var session = session
        session.projectID = project.id
        return try builder.command(for: session, project: project)
    }

    func testResumeContinuesTheBoundConversation() throws {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "conv-1",
                                       title: "A", initialPrompt: "nie wiederholt")
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command(session, extra: ["--sandbox"]).arguments,
                       ["--settings", "/s.json", "--conversation", "conv-1", "--sandbox"])
    }

    func testResumeIsRefusedWhileTheConversationRuns() {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "conv-1",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertThrowsError(try command(session, running: true)) { error in
            XCTAssertEqual(error as? AgentCommandError, .antigravitySessionRunning(title: "A"))
        }
    }

    func testRestartOfTheSameTabNamesTheEndingRun() {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "conv-1",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertThrowsError(try command(session, running: true, previousRunEnding: true)) { error in
            XCTAssertEqual(error as? AgentCommandError, .antigravityPreviousRunEnding(title: "A"))
        }
    }

    /// Hat agy die Konversation gelöscht, startet der Chat frisch statt nie wieder.
    func testDeletedConversationStartsFresh() throws {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "weg",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command(session, running: true, exists: false).arguments, ["--settings", "/s.json"])
    }

    func testFirstStartAndUnboundRestartStartFresh() throws {
        let fresh = AgentChatSession(provider: .antigravity, projectID: UUID(), title: "A", initialPrompt: "Los")
        XCTAssertEqual(try command(fresh).arguments, ["--settings", "/s.json", "--prompt-interactive", "Los"])
        var unbound = fresh
        unbound.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command(unbound, running: true).arguments, ["--settings", "/s.json"],
                       "ohne gebundene Konversation nichts zu prüfen, frischer Start")
    }
}

/// Ende-zu-Ende im Koordinator: Statuszeile → Punkt, Meldungen, Bindung.
@MainActor
final class AntigravityStatusCoordinatorTests: XCTestCase {
    private final class PosterSpy: AgentUserNotificationPosting {
        var posted: [AgentSessionUserNotification] = []
        func post(_ notification: AgentSessionUserNotification) { posted.append(notification) }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-coordinator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func make() throws -> (AgentSessionStatusCoordinator, AgentSessionStore, UUID, PosterSpy) {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "agy",
                                              initialPrompt: nil)
        let poster = PosterSpy()
        let coordinator = AgentSessionStatusCoordinator(
            store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: tempDir)),
            notificationPoster: poster,
            playSound: { _ in },
            loadPreferences: {
                AgentStatusPreferences(hooksEnabled: true, stopNotificationEnabled: true,
                                       awaitingNotificationEnabled: true, stopSoundEnabled: false,
                                       stopSoundName: "Glass")
            },
            launchGraceSeconds: 999)
        coordinator.interruptConfirmationOverride = { _ in true }
        // Start ohne die echte Brücke (die schriebe in die Daten der App).
        coordinator.apply(.processLaunched, to: session.id)
        return (coordinator, store, session.id, poster)
    }

    private func line(_ state: String, conversation: String? = "conv-1", pending: Bool = false) -> AntigravityStatusLine {
        AntigravityStatusLine(agentState: state, conversationID: conversation, toolConfirmationPending: pending,
                              taskCount: 0, pendingInputCount: 0)
    }

    func testTurnFromStatusLine() throws {
        let (coordinator, store, id, poster) = try make()
        coordinator.handleAntigravityStatus(sessionID: id, line: line("idle", conversation: nil))
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle)
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID)

        coordinator.handleAntigravityStatus(sessionID: id, line: line("working"))
        XCTAssertEqual(coordinator.statusStore.status(for: id), .working)
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID, "conv-1",
                       "Konversation aus dem eigenen Tab gebunden")

        coordinator.handleAntigravityStatus(sessionID: id, line: line("tool_use", pending: true))
        XCTAssertEqual(coordinator.statusStore.status(for: id), .awaitingInput)
        XCTAssertEqual(coordinator.lifecycleState(for: id), .awaitingInput(.permission))

        coordinator.handleAntigravityStatus(sessionID: id, line: line("working"))
        coordinator.handleAntigravityStatus(sessionID: id, line: line("idle"))
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle)
        XCTAssertEqual(poster.posted.count, 2, "eine Rückfrage-, eine Fertig-Meldung")
    }

    func testUnreadableOrUnknownStateIsNeverGreen() throws {
        let (coordinator, _, id, _) = try make()
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working"))
        coordinator.handleAntigravityStatus(sessionID: id, line: nil)
        XCTAssertNotEqual(coordinator.statusStore.status(for: id), .working)
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working"))
        coordinator.handleAntigravityStatus(sessionID: id, line: line("neu_in_agy_2"))
        XCTAssertNotEqual(coordinator.statusStore.status(for: id), .working)
    }

    func testNewConversationAfterClearIsBound() throws {
        let (coordinator, store, id, _) = try make()
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: "erste"))
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: "zweite"))
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID, "zweite")
    }

    /// Esc (Controller, Tastatur oder CLI) vor dem „ruht“: kein „fertig“.
    func testEscapeBeforeIdleIsNoCompletion() throws {
        let (coordinator, _, id, poster) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working"))
        coordinator.suspectTurnAborted(id)
        coordinator.handleAntigravityStatus(sessionID: id, line: line("idle"))
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle)
        XCTAssertTrue(poster.posted.isEmpty, "Abbruch ist kein Turn-Ende")
    }

    /// Start über den echten Weg: Brücke beobachtet, kein Transcript-Watch.
    func testLaunchStartsTrackingOnTheInjectedBridge() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        coordinator.sessionLaunched(sessionID: id)
        XCTAssertTrue(bridge.isTracking(id))
        XCTAssertEqual(coordinator.lifecycleState(for: id), .launching)
        coordinator.antigravityStoppedByApp(sessionID: id)
        XCTAssertFalse(bridge.isTracking(id))
        XCTAssertEqual(coordinator.lifecycleState(for: id), .stopped)
        AntigravityStaleWorkingCheck.shared.stop()
    }

    /// Sicherheitsnetz: zehn Minuten ohne jedes Lebenszeichen → nicht mehr grün.
    func testStaleWorkIsEnded() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: "nicht-vorhanden-\(UUID())"))
        coordinator.checkStaleAntigravityWork(now: Date())
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle,
                       "ohne Lebenszeichen der Brücke (kein Lesen im Test) und ohne Sitzungsdatei")
        AntigravityStaleWorkingCheck.shared.stop()
    }

    /// Wählt ein Tab per agys `/resume` die Konversation eines anderen Chats,
    /// verliert der andere sie: nie zwei Chats auf einer Konversation.
    func testBindingTakesTheConversationAwayFromAnotherChat() throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("w3.json"))
        let a = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "a", initialPrompt: nil)
        let b = try store.createSession(provider: .antigravity, projectPath: tempDir.path, title: "b", initialPrompt: nil)
        try store.bindAntigravityConversation(localSessionID: a.id, conversationID: "X")
        try store.bindAntigravityConversation(localSessionID: b.id, conversationID: "X")
        let sessions = store.loadWorkspace().sessions
        XCTAssertNil(sessions.first { $0.id == a.id }?.externalSessionID)
        XCTAssertEqual(sessions.first { $0.id == b.id }?.externalSessionID, "X")
        XCTAssertNil(try store.bindAntigravityConversation(localSessionID: b.id, conversationID: "X"),
                     "ohne Änderung kein Schreiben")
    }

    func testOtherProvidersAreNeverBoundThisWay() throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("w2.json"))
        let claude = try store.createSession(provider: .claude, projectPath: tempDir.path, title: "c",
                                             initialPrompt: nil)
        XCTAssertNil(try store.bindAntigravityConversation(localSessionID: claude.id, conversationID: "x"))
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == claude.id }?.externalSessionID)
    }

    /// Vom Rohinhalt der Datei (mit Adresse und Kontingent) bis in den Workspace.
    func testStatusFileContentNeverReachesTheWorkspace() throws {
        let (coordinator, _, id, _) = try make()
        let raw = #"{"agent_state":"working","conversation_id":"conv-1","email":"someone@example.com","#
            + #""quota":{"remaining":3},"plan_tier":"pro"}"#
        coordinator.handleAntigravityStatus(sessionID: id, line: AntigravityStatusLine.parse(Data(raw.utf8)))
        let workspace = try String(contentsOf: tempDir.appendingPathComponent("workspace.json"), encoding: .utf8)
        XCTAssertFalse(workspace.contains("example.com"))
        XCTAssertFalse(workspace.contains("quota"))
        XCTAssertFalse(workspace.contains("plan_tier"))
        XCTAssertTrue(workspace.contains("conv-1"))
    }
}
