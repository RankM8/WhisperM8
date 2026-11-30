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
            + #""email":"someone@example.com","account_email":"other@example.com","userEmail":"u@example.com","#
            + #""Email":"e@example.com","owner":"fremd@example.com","model":{"id":"m"},"#
            + #""label":"Foo \u003cfoo@bar.com\u003e","msg":"he said \"mail me at a@b.com\"","#
            + #""quota":{"x":1}\#(extra)}"#
    }

    // MARK: Lesen und Zuordnen

    func testParseTakesOnlyTheNeededFields() throws {
        let line = try XCTUnwrap(AntigravityStatusLine.parse(Data(
            sample(state: "working", conversation: "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b", extra: #","task_count":2,"pending_input_count":1"#).utf8)))
        XCTAssertEqual(line, AntigravityStatusLine(agentState: "working", conversationID: "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b",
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
        XCTAssertEqual(observed("reviewing"), .waitingForPlanReview, "gemessen: Plan-Artefakt wartet auf Durchsicht")
        XCTAssertEqual(observed("idle"), .idle)
        XCTAssertEqual(observed("authenticating"), .starting)
        XCTAssertEqual(observed("initializing"), .starting)
        XCTAssertEqual(observed("error"), .unknown)
        XCTAssertEqual(observed("neu_in_agy_2"), .unknown)
        XCTAssertEqual(observed(nil), .unknown)
    }

    func testInvalidConfirmationFieldIsUnknown() throws {
        for raw in [#"{"agent_state":"idle","tool_confirmation_pending":1}"#,
                    #"{"agent_state":"idle","tool_confirmation_pending":"yes"}"#,
                    #"{"agent_state":"idle","tool_confirmation_pending":null}"#] {
            XCTAssertEqual(try XCTUnwrap(AntigravityStatusLine.parse(Data(raw.utf8))).observation, .unknown, raw)
        }
        XCTAssertEqual(try XCTUnwrap(AntigravityStatusLine.parse(
            Data(#"{"agent_state":"idle","tool_confirmation_pending":false}"#.utf8))).observation, .idle)
    }

    func testIdleWithPendingInputOrTasksIsNotSafe() {
        func line(pending: Int, tasks: Int) -> AntigravityStatusLine {
            AntigravityStatusLine(agentState: "idle", conversationID: nil, toolConfirmationPending: false,
                                  taskCount: tasks, pendingInputCount: pending)
        }
        typealias C = AgentSessionStatusCoordinator
        XCTAssertTrue(C.antigravityAcceptsInput(line: line(pending: 0, tasks: 0), lifecycle: .ready))
        XCTAssertFalse(C.antigravityAcceptsInput(line: line(pending: 1, tasks: 0), lifecycle: .ready))
        XCTAssertFalse(C.antigravityAcceptsInput(line: line(pending: 0, tasks: 1), lifecycle: .turnDone))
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
        // Wie der echte Pfad („Application Support“), dazu ein Apostroph.
        let directory = tempDir.appendingPathComponent("Application Support/it's agy-status", isDirectory: true)
        try AntigravityStatusBridge.ensurePrivateDirectory(directory)
        let file = directory.appendingPathComponent("chat.json")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", AntigravitySettingsBuilder.statusLineCommand(statusFile: file)]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(sample(state: "working", conversation: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d").utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(try XCTUnwrap(output.fileHandleForReading.readToEnd() ?? Data()).isEmpty)

        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(written.contains("someone@example.com"))
        XCTAssertFalse(written.contains("other@example.com"), "jeder Schlüssel mit email im Namen")
        XCTAssertFalse(written.contains("@"), "userEmail, Email und eine Adresse unter fremdem Schlüssel")
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(written.utf8)), "bleibt gültiges JSON")
        XCTAssertTrue(written.contains(#""email":"""#))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["chat.json"],
                       "keine Zwischendatei bleibt liegen")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let dirPermissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirPermissions, 0o700)
        XCTAssertEqual(AntigravityStatusLine.parse(Data(written.utf8))?.conversationID, "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d")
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

    // MARK: Konversations-ID (Auflage B)

    private let badIDs = ["../x", "", "-0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6", "0b1e6f3a 2c4d 4e5f 8a9b 1c2d3e4f5a6b",
                          String(repeating: "a", count: 300), "../../etc/passwd", "conv-1",
                          "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b/../../x"]

    func testOnlyUUIDsAreConversationIDs() {
        for bad in badIDs {
            XCTAssertNil(AntigravityConversationID.validated(bad), bad)
            XCTAssertNil(AntigravitySessionLock.lockURL(conversationID: bad, home: tempDir), bad)
            XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: bad, home: tempDir), bad)
            XCTAssertFalse(AntigravitySessionLock.conversationExists(conversationID: bad, home: tempDir), bad)
            XCTAssertNil(AntigravityStatusBridge.conversationActivity(conversationID: bad, home: tempDir), bad)
            let raw = #"{"agent_state":"working","conversation_id":"\#(bad)"}"#
            XCTAssertNil(AntigravityStatusLine.parse(Data(raw.utf8))?.conversationID, bad)
        }
        XCTAssertEqual(AntigravityConversationID.validated("0B1E6F3A-2C4D-4E5F-8A9B-1C2D3E4F5A6B"),
                       "0B1E6F3A-2C4D-4E5F-8A9B-1C2D3E4F5A6B", "unverändert, wie agy sie meldet")
    }

    func testBadIDsNeverReachTheStartCommand() throws {
        for bad in badIDs {
            var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: bad, title: "A")
            session.hasLaunchedInitialPrompt = true
            XCTAssertEqual(try command(session).arguments, ["--settings", "/s.json"], bad)
        }
    }

    // MARK: Aufräumen (Auflagen A, E, F)

    /// App-Ende ohne Übergabe: Dateien erst NACH Ctrl+C und Wartezeit löschen.
    func testAppQuitRemovesAgyFilesAfterTheWait() {
        var steps: [String] = []
        AgentTerminalRegistry.appQuitSequence(
            sendsInterrupt: true,
            interruptAll: { steps.append("ctrl-c") },
            wait: { steps.append("wait \($0)") },
            captureAll: { steps.append("snapshot") },
            removeAntigravityFiles: { steps.append("remove") })
        XCTAssertEqual(steps, ["ctrl-c", "wait 80000", "ctrl-c", "wait 180000", "snapshot", "remove"])
        steps = []
        AgentTerminalRegistry.appQuitSequence(
            sendsInterrupt: false, interruptAll: { steps.append("ctrl-c") }, wait: { _ in steps.append("wait") },
            captureAll: { steps.append("snapshot") }, removeAntigravityFiles: { steps.append("remove") })
        XCTAssertEqual(steps, ["snapshot", "remove"])
    }

    /// Ein-Stunden-Bereinigung: beobachtete und frische Dateien bleiben,
    /// alte unbeobachtete gehen.
    @MainActor
    func testAbandonedFilesAreRemovedAfterAnHour() throws {
        let paths = AntigravityStatusPaths(rootDirectory: tempDir)
        let bridge = AntigravityStatusBridge(paths: paths)
        try AntigravityStatusBridge.ensurePrivateDirectory(paths.statusDirectory)
        try AntigravityStatusBridge.ensurePrivateDirectory(paths.settingsDirectory)
        let old = Date().addingTimeInterval(-AntigravityStatusBridge.abandonedFileSeconds - 60)
        let watched = UUID(), fresh = UUID(), abandoned = UUID()
        for id in [watched, fresh, abandoned] {
            for url in [paths.statusFileURL(localSessionID: id), paths.settingsFileURL(localSessionID: id)] {
                try Data("{}".utf8).write(to: url)
                if id != fresh {
                    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
                }
            }
        }
        let tempFile = paths.statusDirectory.appendingPathComponent(".agy-status.AbCdEf")
        try Data().write(to: tempFile)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: tempFile.path)
        bridge.startTracking(localSessionID: watched)
        defer { bridge.stopTracking(localSessionID: watched, removeFiles: true) }

        _ = bridge.prepareLaunch(localSessionID: UUID())

        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        XCTAssertTrue(exists(paths.statusFileURL(localSessionID: watched)))
        XCTAssertTrue(exists(paths.settingsFileURL(localSessionID: watched)))
        XCTAssertTrue(exists(paths.statusFileURL(localSessionID: fresh)))
        XCTAssertFalse(exists(paths.statusFileURL(localSessionID: abandoned)))
        XCTAssertFalse(exists(paths.settingsFileURL(localSessionID: abandoned)))
        XCTAssertFalse(exists(tempFile), "alte Zwischendatei")
    }

    /// Nach dem App-Start: alles Unbeobachtete geht, außer gerade Geschriebenem.
    @MainActor
    func testStartupCleanupRemovesEverythingUntracked() throws {
        let paths = AntigravityStatusPaths(rootDirectory: tempDir)
        let bridge = AntigravityStatusBridge(paths: paths)
        try AntigravityStatusBridge.ensurePrivateDirectory(paths.statusDirectory)
        let minuteAgo = Date().addingTimeInterval(-60)
        let watched = UUID(), leftover = UUID(), justWritten = UUID()
        for id in [watched, leftover, justWritten] {
            let url = paths.statusFileURL(localSessionID: id)
            try Data("{}".utf8).write(to: url)
            if id != justWritten {
                try FileManager.default.setAttributes([.modificationDate: minuteAgo], ofItemAtPath: url.path)
            }
        }
        let tempFile = paths.statusDirectory.appendingPathComponent(".agy-status.XyZ123")
        try Data().write(to: tempFile)
        try FileManager.default.setAttributes([.modificationDate: minuteAgo], ofItemAtPath: tempFile.path)
        bridge.startTracking(localSessionID: watched)
        defer { bridge.stopTracking(localSessionID: watched, removeFiles: true) }

        bridge.removeUntrackedFiles()

        let exists = { (id: UUID) in FileManager.default.fileExists(atPath: paths.statusFileURL(localSessionID: id).path) }
        XCTAssertTrue(exists(watched))
        XCTAssertTrue(exists(justWritten))
        XCTAssertFalse(exists(leftover), "Rest vom letzten Lauf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempFile.path))
    }

    // MARK: Doppelstart

    func testLockIsHeldOnlyWhileAProcessHoldsIt() throws {
        let home = tempDir.appendingPathComponent("home", isDirectory: true)
        let lock = try XCTUnwrap(AntigravitySessionLock.lockURL(conversationID: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d", home: home))
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d", home: home), "keine Datei")
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock.path, contents: nil)
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d", home: home), "Datei bleibt nach dem Ende liegen")

        // Wie agy: eigene Beschreibung, exklusive Sperre (flock gilt je open()).
        let holder = open(lock.path, O_RDWR | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(holder, 0)
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(AntigravitySessionLock.isHeld(conversationID: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d", home: home))
        flock(holder, LOCK_UN)
        close(holder)
        XCTAssertFalse(AntigravitySessionLock.isHeld(conversationID: "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d", home: home))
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
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b",
                                       title: "A", initialPrompt: "nie wiederholt")
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command(session, extra: ["--sandbox"]).arguments,
                       ["--settings", "/s.json", "--conversation", "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b", "--sandbox"])
    }

    func testResumeIsRefusedWhileTheConversationRuns() {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertThrowsError(try command(session, running: true)) { error in
            XCTAssertEqual(error as? AgentCommandError, .antigravitySessionRunning(title: "A"))
        }
    }

    func testRestartOfTheSameTabNamesTheEndingRun() {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertThrowsError(try command(session, running: true, previousRunEnding: true)) { error in
            XCTAssertEqual(error as? AgentCommandError, .antigravityPreviousRunEnding(title: "A"))
        }
    }

    /// Hat agy die Konversation gelöscht, startet der Chat frisch statt nie wieder.
    func testDeletedConversationStartsFresh() throws {
        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), externalSessionID: "5d6e7f80-1a2b-4c3d-8e4f-5a6b7c8d9e0f",
                                       title: "A")
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command(session, running: true, exists: false).arguments, ["--settings", "/s.json"])
    }

    func testFirstStartAndUnboundRestartStartFresh() throws {
        let fresh = AgentChatSession(provider: .antigravity, projectID: UUID(), title: "A", initialPrompt: "Los")
        XCTAssertEqual(try command(fresh).arguments, ["--settings", "/s.json", "--prompt-interactive=Los"])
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
    private var queueKicks: [UUID] = []

    override func setUpWithError() throws {
        queueKicks = []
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
        coordinator.deliverQueued = { [weak self] in self?.queueKicks.append($0) }
        // Eigener Heimatordner mit agys Sitzungsdatei der Test-Konversation
        // (eine gebundene Konversation ohne Datei gilt nie als bereit).
        coordinator.antigravityHome = home
        try writeConversation(modified: Date(timeIntervalSinceNow: -600))
        // Start ohne die echte Brücke (die schriebe in die Daten der App).
        coordinator.apply(.processLaunched, to: session.id)
        return (coordinator, store, session.id, poster)
    }

    private static let conversation = "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b"
    private var home: URL { tempDir.appendingPathComponent("home", isDirectory: true) }
    private var conversationFile: URL {
        home.appendingPathComponent(".gemini/antigravity-cli/conversations/\(Self.conversation).db")
    }

    /// agys Sitzungsdatei mit einer bestimmten Änderungszeit.
    private func writeConversation(modified: Date) throws {
        try FileManager.default.createDirectory(at: conversationFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: conversationFile.path) {
            try Data("x".utf8).write(to: conversationFile)
        }
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: conversationFile.path)
    }

    /// Echte Statusdatei mit einer bestimmten Änderungszeit, über den echten
    /// Lesepfad der Brücke übernommen.
    private func feedFromFile(_ bridge: AntigravityStatusBridge, id: UUID, json: String, modified: Date) throws {
        let url = bridge.paths.statusFileURL(localSessionID: id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        bridge.apply(AntigravityStatusBridge.read(known: [id: nil], paths: bridge.paths))
    }

    private func line(_ state: String, conversation: String? = AntigravityStatusCoordinatorTests.conversation, pending: Bool = false) -> AntigravityStatusLine {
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
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID, "0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b",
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
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: "11111111-1111-4111-8111-111111111111"))
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: "22222222-2222-4222-8222-222222222222"))
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID, "22222222-2222-4222-8222-222222222222")
    }

    /// Paket 3: Getippt wird nur bei sicher „ruht“ aus der Statuszeile dieses Laufs.
    func testAcceptsInputOnlyAfterAFreshIdleLine() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        func feed(_ line: AntigravityStatusLine?) {
            bridge.apply([.init(localSessionID: id, modified: Date(), line: line)])
        }
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "nicht beobachtet")
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        coordinator.apply(.launchGraceExpired, to: id)
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "„bereit“ nur aus der Frist, ohne Lebenszeichen")

        feed(line("idle"))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        feed(line("working"))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
        feed(line("tool_use", pending: true))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "offene Freigabe")
        feed(line("reviewing"))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "Plan wartet auf Durchsicht")
        feed(line("idle"))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        feed(line("neu_in_agy_2"))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "unbekannt")
        feed(nil)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "unlesbar")
        feed(line("idle"))
        coordinator.apply(.processTerminated(exitCode: 0), to: id)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "beendet")
    }

    /// Befund 3: Ruht agy wieder sicher (auch ohne Turn-Ende, etwa nach einer
    /// abgelehnten Freigabe), wird die Warteschlange angestoßen.
    func testQueueIsKickedWhenAgyRestsAgain() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("tool_use", pending: true))])
        XCTAssertTrue(queueKicks.isEmpty)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle"))])
        XCTAssertEqual(queueKicks, [id])
    }

    /// Befund 5: Ein neuer Prozess übernimmt nie das „ruht“ eines früheren Laufs.
    func testFreshLaunchForgetsTheOldLine() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle"))])
        coordinator.sessionLaunched(sessionID: id)
        coordinator.apply(.launchGraceExpired, to: id)
        XCTAssertNil(bridge.lastLine(for: id))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
        AntigravityStaleWorkingCheck.shared.stop()
    }

    // MARK: Lebenszeichen mit echten Dateizeiten (Auflagen B, C, G)

    /// Übernahme nach einem Neustart: Die Statusdatei ist alt (Statuszeile
    /// ausgefallen), agys Sitzungsdatei jünger. Zählt die Lesezeit statt der
    /// Dateizeit, sähe das alte „ruht“ frisch aus.
    func testAdoptedStaleIdleWithNewerConversationIsNotReady() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id, fresh: false)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        let statusTime = Date(timeIntervalSinceNow: -120)
        try feedFromFile(bridge, id: id, json: #"{"agent_state":"idle","conversation_id":"\#(Self.conversation)"}"#,
                         modified: statusTime)
        XCTAssertEqual(bridge.lastEventDate(for: id), statusTime, "Dateizeit, nicht Lesezeit")

        try writeConversation(modified: Date(timeIntervalSinceNow: -10))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "agy schrieb nach dem letzten „ruht“ weiter")
        XCTAssertNotNil(coordinator.antigravityDictationBlock(id), "auch kein Diktat")

        try writeConversation(modified: statusTime.addingTimeInterval(-60))
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "Sitzungsdatei älter als das „ruht“")
    }

    func testBoundConversationWithoutFileIsNotReady() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle"))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        try FileManager.default.removeItem(at: conversationFile)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "gebunden, aber Datei fehlt")
    }

    func testNoConversationYetNeedsNoFile() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        try FileManager.default.removeItem(at: conversationFile)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle", conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id), "vor dem ersten Auftrag gibt es keine Sitzungsdatei")
    }

    /// Befund 1: Konversation gelöscht, agy startete frisch; im Workspace
    /// steht noch die alte ID. Bis zum ersten Auftrag meldet die Zeile keine ID.
    func testStaleWorkspaceIDWithoutFileDoesNotLock() throws {
        let (coordinator, store, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        _ = try store.bindAntigravityConversation(localSessionID: id, conversationID: Self.conversation)
        try FileManager.default.removeItem(at: conversationFile)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle", conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
    }

    /// Ist die Datei der Workspace-ID noch da, zählt ihr Lebenszeichen.
    func testWorkspaceIDWithFileStillChecksActivity() throws {
        let (coordinator, store, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        _ = try store.bindAntigravityConversation(localSessionID: id, conversationID: Self.conversation)
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("idle", conversation: nil))])
        XCTAssertTrue(coordinator.antigravityAcceptsInput(id))
        try writeConversation(modified: Date(timeIntervalSinceNow: 30))
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    /// Befund 7: agy meldet eine ID in neuem Format → nie bereit.
    func testInvalidReportedConversationIsNotReady() throws {
        let parsed = try XCTUnwrap(AntigravityStatusLine.parse(
            Data(#"{"agent_state":"idle","conversation_id":"conv_123"}"#.utf8)))
        XCTAssertTrue(parsed.conversationIDInvalid)
        XCTAssertNil(parsed.conversationID)
        for raw in [#"{"agent_state":"idle","conversation_id":""}"#, #"{"agent_state":"idle"}"#,
                    #"{"agent_state":"idle","conversation_id":null}"#] {
            XCTAssertFalse(try XCTUnwrap(AntigravityStatusLine.parse(Data(raw.utf8))).conversationIDInvalid, raw)
        }
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(), line: parsed)])
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id))
    }

    /// Befund 8: Eine Statusdatei mit Zeit in der Zukunft verlängert nichts.
    func testFutureFileTimeIsCapped() throws {
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        let id = UUID()
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: 3600), line: line("idle"))])
        XCTAssertLessThanOrEqual(try XCTUnwrap(bridge.lastEventDate(for: id)), Date())
    }

    /// „Arbeitet“ sperrt Diktate, mit und ohne frisches Lebenszeichen.
    func testBusyBlocksDictationWithAndWithoutRecentActivity() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(timeIntervalSinceNow: -120), line: line("working"))])
        XCTAssertEqual(coordinator.lifecycleState(for: id), .working)
        XCTAssertEqual(coordinator.antigravityDictationBlock(id), .stillWorking)
        try writeConversation(modified: Date(timeIntervalSinceNow: -5))
        XCTAssertEqual(coordinator.antigravityDictationBlock(id), .stillWorking,
                       "auch mit frischem Lebenszeichen: eine offene Frage sähe genauso aus")
    }

    /// Statusmeldung → Sperre → Ziel des Diktats (Chat und Board-Chat) und
    /// Cmd+V der App. Empfänger und Terminal sind vorgegeben; wie die App den
    /// Empfänger findet, prüft `PasteServiceTests`.
    func testDictationOnlyWhenSafelyIdle() async throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        func feed(_ line: AntigravityStatusLine?) {
            bridge.apply([.init(localSessionID: id, modified: Date(), line: line)])
        }
        func decisions() -> (chat: DictationDeliveryDecision, board: DictationDeliveryDecision) {
            let state: (UUID) -> DictationChatState = { coordinator.antigravityDictationBlock($0) ?? .ready }
            return (DictationDeliveryRouter.decide(delivery: DictationDelivery(target: .agentChat(sessionID: id), submit: true),
                                                   text: "hallo", chatState: state),
                    DictationDeliveryRouter.decide(delivery: DictationDelivery(target: .boardChat(sessionID: id)),
                                                   text: "hallo", chatState: state))
        }
        func assertClipboard(_ why: String, _ reason: DictationClipboardReason = .chatInputUncertain) {
            let (chat, board) = decisions()
            XCTAssertEqual(chat, .clipboardOnly(reason), "Chat-Diktat bei \(why)")
            XCTAssertEqual(board, .clipboardOnly(reason), "Board-Diktat bei \(why)")
        }

        assertClipboard("ohne Meldung")
        feed(line("idle"))
        XCTAssertEqual(decisions().chat, .writeToChat(sessionID: id, submit: true))
        XCTAssertEqual(decisions().board, .writeToChat(sessionID: id, submit: false))

        // Cmd+V der App (Diktat, Schnellaktion, Zwischenablage-Verlauf).
        let terminal = NSView(), inner = NSView()
        terminal.addSubview(inner)
        func pastes() async -> Int {
            var posts = 0, marked = 0
            var environment = PasteServiceEnvironment(
                hasAccessibilityPermission: { true }, isFrontmost: { _ in true }, activate: { _ in },
                postPasteKeyEvent: { posts += 1; XCTAssertEqual(marked, posts, "Marke vor jedem Cmd+V"); return true },
                pasteboard: NSPasteboard(name: .init("wm8-agy-\(UUID().uuidString)")))
            environment.willPostPaste = { _ in marked += 1 }
            environment.antigravityBlock = { _ in
                AntigravityPasteGuard.block(
                    responders: [inner],
                    terminals: [.init(view: terminal, sessionID: id, profile: .antigravityChat)],
                    chatBlock: { coordinator.antigravityDictationBlock($0) })
            }
            _ = await PasteService(environment: environment).pastePayloadToActiveApp(
                .textOnly("hallo"), previousApp: .current, onMissingPermission: {}, onMissingTarget: {})
            return posts
        }
        var posted = await pastes()
        XCTAssertEqual(posted, 1, "ruht: Text geht hinein wie bisher")

        // Offene Frage (agy 1.5.20): tool_use ohne tool_confirmation_pending.
        for state in ["tool_use", "working"] {
            feed(line(state))
            XCTAssertEqual(coordinator.lifecycleState(for: id), .working)
            XCTAssertEqual(decisions().chat, .clipboardOnly(.chatStillWorking), state)
            XCTAssertEqual(decisions().board, .clipboardOnly(.chatStillWorking), state)
            posted = await pastes()
            XCTAssertEqual(posted, 0, "\(state): kein Cmd+V")
        }
        coordinator.apply(.turnAborted, to: id)  // Sicherheitsnetz: Punkt ruht, Zeile sagt „arbeitet“
        assertClipboard("Sicherheitsnetz")

        feed(line("tool_use", pending: true))
        assertClipboard("offener Freigabe", .decisionPending)
        feed(line("reviewing"))
        assertClipboard("Plan-Durchsicht", .decisionPending)
        feed(line("neu_in_agy_2"))
        assertClipboard("unbekanntem Zustand")
        feed(nil)
        assertClipboard("unlesbarer Statusdatei")

        feed(line("idle"))
        try writeConversation(modified: Date(timeIntervalSinceNow: 30))  // agy schrieb weiter, Zeile still
        assertClipboard("ausgefallener Statuszeile")
    }

    func testDictationBlockTable() {
        typealias C = AgentSessionStatusCoordinator
        func block(_ accepts: Bool, _ observation: AntigravityStatusObservation?,
                   _ lifecycle: AgentSessionLifecycleState? = .ready) -> DictationChatState? {
            C.antigravityDictationBlock(acceptsInput: accepts, observation: observation, lifecycle: lifecycle)
        }
        XCTAssertNil(block(true, .idle))
        XCTAssertEqual(block(false, .busy, .working), .stillWorking, "working und tool_use, auch eine offene Frage")
        XCTAssertEqual(block(false, .busy), .inputUncertain, "nach dem Sicherheitsnetz")
        XCTAssertEqual(block(false, .idle), .inputUncertain, "„ruht“, aber nicht sicher")
        XCTAssertEqual(block(false, .unknown, .working), .inputUncertain)
        XCTAssertEqual(block(false, .waitingForPermission), .awaitingInput)
        XCTAssertEqual(block(false, .waitingForPlanReview), .awaitingInput)
        XCTAssertEqual(block(false, nil, .launching), .inputUncertain)
        XCTAssertEqual(block(false, .starting, .launching), .inputUncertain, "kann der Vertrauens-Dialog sein")
    }

    /// Für agy rät kein Hinweis zu ⌘V: Dahinter kann ein Dialog stehen.
    func testNoHintForAntigravitySuggestsPasting() {
        let all: [AntigravityStatusObservation?] = [nil, .starting, .busy, .waitingForPermission,
                                                     .waitingForPlanReview, .idle, .unknown]
        for observation in all {
            for lifecycle in [AgentSessionLifecycleState.launching, .ready, .working] {
                let state = AgentSessionStatusCoordinator.antigravityDictationBlock(
                    acceptsInput: false, observation: observation, lifecycle: lifecycle)
                let hint = state.map { RecordingCoordinator.clipboardOnlyPillHint(for: $0.clipboardReason) }
                XCTAssertEqual(hint?.contains("⌘V"), false, "\(String(describing: observation)), \(lifecycle)")
            }
        }
    }

    func testAcceptsInputIsFalseAfterTheSafetyNet() throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.onUpdate = { coordinator.handleAntigravityStatus(sessionID: $0, line: $1) }
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        bridge.apply([.init(localSessionID: id, modified: Date(), line: line("working"))])
        coordinator.apply(.turnAborted, to: id)  // wie das Sicherheitsnetz
        XCTAssertEqual(coordinator.statusStore.status(for: id), .idle)
        XCTAssertFalse(coordinator.antigravityAcceptsInput(id), "Punkt ruht, die Statuszeile sagt aber nicht „idle“")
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
    func testStaleWorkIsEnded() async throws {
        let (coordinator, _, id, _) = try make()
        let bridge = AntigravityStatusBridge(paths: AntigravityStatusPaths(rootDirectory: tempDir))
        coordinator.antigravityBridge = bridge
        bridge.startTracking(localSessionID: id)
        defer { bridge.stopTracking(localSessionID: id, removeFiles: true) }
        coordinator.handleAntigravityStatus(sessionID: id, line: line("working", conversation: UUID().uuidString.lowercased()))
        coordinator.checkStaleAntigravityWork(now: Date())
        // Das Datum der Sitzungsdatei liest die Prüfung abseits des Main Threads.
        for _ in 0..<250 where coordinator.statusStore.status(for: id) != .idle {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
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
        try store.bindAntigravityConversation(localSessionID: a.id, conversationID: "33333333-3333-4333-8333-333333333333")
        try store.bindAntigravityConversation(localSessionID: b.id, conversationID: "33333333-3333-4333-8333-333333333333")
        let sessions = store.loadWorkspace().sessions
        XCTAssertNil(sessions.first { $0.id == a.id }?.externalSessionID)
        XCTAssertEqual(sessions.first { $0.id == b.id }?.externalSessionID, "33333333-3333-4333-8333-333333333333")
        XCTAssertNil(try store.bindAntigravityConversation(localSessionID: b.id, conversationID: "33333333-3333-4333-8333-333333333333"),
                     "ohne Änderung kein Schreiben")
    }

    /// Auflage E: Steht der Chat nicht mehr im Workspace, wenn sein Prozess
    /// endet, wird trotzdem aufgeräumt.
    func testCleanupWorksAfterTheChatLeftTheWorkspace() throws {
        let (coordinator, store, id, _) = try make()
        let paths = AntigravityStatusPaths(rootDirectory: tempDir)
        let bridge = AntigravityStatusBridge(paths: paths)
        coordinator.antigravityBridge = bridge
        _ = try XCTUnwrap(bridge.prepareLaunch(localSessionID: id))
        bridge.startTracking(localSessionID: id)
        try Data("{}".utf8).write(to: paths.statusFileURL(localSessionID: id))
        try store.deleteSession(id: id)

        coordinator.antigravityStoppedByApp(sessionID: id)

        XCTAssertFalse(bridge.isTracking(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.statusFileURL(localSessionID: id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.settingsFileURL(localSessionID: id).path))
        AntigravityStaleWorkingCheck.shared.stop()
    }

    func testInvalidIDIsNeverBound() throws {
        let (_, store, id, _) = try make()
        XCTAssertNil(try store.bindAntigravityConversation(localSessionID: id, conversationID: "../x"))
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == id }?.externalSessionID)
    }

    func testOtherProvidersAreNeverBoundThisWay() throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("w2.json"))
        let claude = try store.createSession(provider: .claude, projectPath: tempDir.path, title: "c",
                                             initialPrompt: nil)
        XCTAssertNil(try store.bindAntigravityConversation(localSessionID: claude.id, conversationID: "44444444-4444-4444-8444-444444444444"))
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == claude.id }?.externalSessionID)
    }

    /// Vom Rohinhalt der Datei (mit Adresse und Kontingent) bis in den Workspace.
    func testStatusFileContentNeverReachesTheWorkspace() throws {
        let (coordinator, _, id, _) = try make()
        let raw = #"{"agent_state":"working","conversation_id":"0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b","email":"someone@example.com","#
            + #""quota":{"remaining":3},"plan_tier":"pro"}"#
        coordinator.handleAntigravityStatus(sessionID: id, line: AntigravityStatusLine.parse(Data(raw.utf8)))
        let workspace = try String(contentsOf: tempDir.appendingPathComponent("workspace.json"), encoding: .utf8)
        XCTAssertFalse(workspace.contains("example.com"))
        XCTAssertFalse(workspace.contains("quota"))
        XCTAssertFalse(workspace.contains("plan_tier"))
        XCTAssertTrue(workspace.contains("0b1e6f3a-2c4d-4e5f-8a9b-1c2d3e4f5a6b"))
    }
}
