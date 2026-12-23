import Combine
import XCTest
@testable import WhisperM8

/// Integrationstests des Status-Koordinators: Signale rein → Status im
/// Store + Effekte (Notification/Sound) raus. Notification-Poster und
/// Sound-Player sind Spies, Preferences eine mutierbare Box.
@MainActor
final class AgentSessionStatusCoordinatorTests: XCTestCase {
    private final class NotificationPosterSpy: AgentUserNotificationPosting {
        var posted: [AgentSessionUserNotification] = []
        func post(_ notification: AgentSessionUserNotification) {
            posted.append(notification)
        }
    }

    private final class SoundSpy {
        var played: [String] = []
    }

    private final class PreferencesBox {
        var value = AgentStatusPreferences(
            hooksEnabled: true,
            stopNotificationEnabled: true,
            awaitingNotificationEnabled: true,
            stopSoundEnabled: true,
            stopSoundName: "Glass"
        )
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("status-coordinator-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeCoordinator(callouts: ChatCallouts? = nil) throws -> (
        coordinator: AgentSessionStatusCoordinator,
        sessionID: UUID,
        poster: NotificationPosterSpy,
        sounds: SoundSpy,
        preferences: PreferencesBox
    ) {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(
            provider: .claude,
            projectPath: tempDir.path,
            title: "Statusmaschine-Chat",
            initialPrompt: nil,
            claudeBackendModel: "gpt-5.5-historical-fast"
        )
        let poster = NotificationPosterSpy()
        let sounds = SoundSpy()
        let preferences = PreferencesBox()
        let coordinator = AgentSessionStatusCoordinator(
            callouts: callouts, store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: tempDir)),
            notificationPoster: poster,
            playSound: { sounds.played.append($0) },
            loadPreferences: { preferences.value },
            launchGraceSeconds: 999 // Grace-Timer soll in Tests nie feuern
        )
        coordinator.terminalExternalIDUpdater = { _, _ in }
        coordinator.gptModelsFragmentResolver = { _ in nil }
        coordinator.sharedMemoryFragmentResolver = { _, _ in nil }
        return (coordinator, session.id, poster, sounds, preferences)
    }

    private func hookEvent(
        _ name: ClaudeHookEvent.EventName,
        tool: String? = nil,
        sessionID: String? = "ext-1"
    ) -> ClaudeHookEvent {
        ClaudeHookEvent(
            hookEventName: name,
            sessionID: sessionID,
            transcriptPath: nil,
            cwd: nil,
            reason: nil,
            toolName: tool,
            rawJSON: "{}"
        )
    }

    // MARK: Kern-Bugfix

    func testFreshChatWithoutPromptNeverShowsWorking() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()

        coordinator.sessionLaunched(sessionID: sessionID)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle, "Launch = ruhiger Punkt, kein Puls")

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionStart))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle, "Bereit ohne Prompt bleibt ruhig")
        XCTAssertEqual(coordinator.lifecycleState(for: sessionID), .ready)

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working, "Erst der Prompt startet die Arbeit")
    }

    func testSessionStartBindsExternalSessionID() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        var boundIDs: [(UUID, String)] = []
        coordinator.terminalExternalIDUpdater = { boundIDs.append(($0, $1)) }

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionStart, sessionID: "ext-neu"))

        XCTAssertEqual(boundIDs.count, 1)
        XCTAssertEqual(boundIDs.first?.1, "ext-neu")
    }

    // MARK: Binding nach Background-Umwandlung (Vorfall 2026-09-30)

    private func sessionStart(_ id: String, source: String) -> ClaudeHookEvent {
        var event = hookEvent(.sessionStart, sessionID: id)
        event.source = source
        return event
    }

    /// Liest über dieselbe Datei — der Registry-Store ist pro URL derselbe.
    private func externalID(_ coordinator: AgentSessionStatusCoordinator, _ sessionID: UUID) -> String? {
        AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
            .loadWorkspace().sessions.first(where: { $0.id == sessionID })?.externalSessionID
    }

    /// Exakte Event-Folge aus Chat 06760440: resume → bg-Fork → leere
    /// Vordergrund-Session (ohne Transcript) → beide enden. Der Chat muss
    /// auf dem echten Verlauf bleiben.
    func testBackgroundConversionKeepsOriginalTranscriptBinding() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let withTranscript: Set<String> = ["ac020fd4", "08793d2e"]
        coordinator.transcriptExistsOverride = { _, id, _ in withTranscript.contains(id) }

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("ac020fd4", source: "resume"))
        XCTAssertEqual(externalID(coordinator, sessionID), "ac020fd4")
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "ac020fd4"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop, sessionID: "ac020fd4"))

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("08793d2e", source: "fork"))
        XCTAssertEqual(externalID(coordinator, sessionID), "ac020fd4", "bg-Fork übernimmt den Chat nicht")
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("8a5a7119", source: "startup"))
        XCTAssertEqual(externalID(coordinator, sessionID), "ac020fd4", "leere TUI-Session ohne Transcript übernimmt nicht")
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionEnd, sessionID: "8a5a7119"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionEnd, sessionID: "ac020fd4"))

        XCTAssertEqual(externalID(coordinator, sessionID), "ac020fd4")
    }

    /// Umgekehrte Reihenfolge (Review 2026-10-02): erst die leere Vordergrund-
    /// Session, DANN der bg-Fork — und der Fork arbeitet. Früher überschrieb
    /// der Fork den einzigen Pending-Platz und sein Stop band den Chat an den
    /// Background-Agent.
    func testForkAfterEmptyStartupNeverTakesOverBinding() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptExistsOverride = { _, id, _ in id == "ac020fd4" || id == "08793d2e" }

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("ac020fd4", source: "resume"))
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("8a5a7119", source: "startup"))
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("08793d2e", source: "fork"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "08793d2e"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop, sessionID: "08793d2e"))
        XCTAssertEqual(externalID(coordinator, sessionID), "ac020fd4", "bg-Fork bindet nie")

        // Die leere Vordergrund-Session bleibt zurückgestellt und bindet erst,
        // wenn der User dort wirklich etwas schreibt.
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "8a5a7119"))
        XCTAssertEqual(externalID(coordinator, sessionID), "8a5a7119")
    }

    /// LR-AK-020: Stop eines ignorierten bg-Forks darf den arbeitenden Vordergrund nicht auf idle setzen.
    func testIgnoredForkStopDoesNotChangeForegroundStatus() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptExistsOverride = { _, id, _ in id == "fg" || id == "bgfork" }
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("fg", source: "resume"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "fg"))
        XCTAssertEqual(coordinator.lifecycleState(for: sessionID), .working)
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("bgfork", source: "fork"))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop, sessionID: "bgfork"))
        XCTAssertEqual(coordinator.lifecycleState(for: sessionID), .working, "Fork-Stop ist nicht der Vordergrund-Stop")
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop, sessionID: "fg"))
        XCTAssertNotEqual(coordinator.lifecycleState(for: sessionID), .working)
    }

    /// LR-AK-020: Wird ein zuvor ignorierter Fork später ausdrücklich gebunden (`/resume`),
    /// müssen seine Hooks wieder wirken.
    func testIgnoredForkIDIsReleasedWhenBoundLater() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptExistsOverride = { _, id, _ in id == "fg" || id == "bgfork" }
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("fg", source: "resume"))
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("bgfork", source: "fork"))
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("bgfork", source: "resume"))
        XCTAssertEqual(externalID(coordinator, sessionID), "bgfork")
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "bgfork"))
        XCTAssertEqual(coordinator.lifecycleState(for: sessionID), .working, "gebundene ID ist kein Fork mehr")
    }

    /// `/clear`: neue ID ohne Datei wird erst mit dem ersten Prompt gebunden.
    func testPostponedBindingCommitsOnFirstTurnOfNewID() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptExistsOverride = { _, id, _ in id == "alt" }
        var updated: [String] = []
        coordinator.terminalExternalIDUpdater = { updated.append($1) }

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("alt", source: "startup"))
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("neu", source: "clear"))
        XCTAssertEqual(externalID(coordinator, sessionID), "alt")

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit, sessionID: "neu"))
        XCTAssertEqual(externalID(coordinator, sessionID), "neu")
        XCTAssertEqual(updated, ["alt", "neu"])
    }

    func testExternalIDBindingDecisionRules() {
        typealias C = AgentSessionStatusCoordinator
        func decide(_ current: String?, _ source: String?, newExists: Bool, currentExists: Bool) -> C.ExternalIDBindingDecision {
            C.externalIDBindingDecision(currentID: current, newID: "neu", source: source,
                                        newTranscriptExists: newExists, currentTranscriptExists: currentExists)
        }
        XCTAssertEqual(decide(nil, "startup", newExists: false, currentExists: false), .bind, "Erstbindung")
        XCTAssertEqual(decide(nil, "fork", newExists: false, currentExists: false), .bind, "WhisperM8-Fork (ungebunden)")
        XCTAssertEqual(C.externalIDBindingDecision(currentID: "neu", newID: "neu", source: "resume",
                                                   newTranscriptExists: true, currentTranscriptExists: true), .unchanged)
        XCTAssertEqual(decide("alt", "fork", newExists: true, currentExists: true), .ignoreFork, "bg-Fork")
        XCTAssertEqual(decide("alt", "startup", newExists: false, currentExists: false), .bind, "alte ID ohne Datei")
        XCTAssertEqual(decide("alt", "resume", newExists: true, currentExists: true), .bind, "/resume in der TUI")
        XCTAssertEqual(decide("alt", "startup", newExists: false, currentExists: true), .postpone, "leere Session")
    }

    /// Befund 13.11.2026: Läuft die bisherige ID in einem anderen Prozess, war
    /// sie nie die eigene — der SessionStart des eigenen Prozesses gewinnt sofort.
    func testExternalIDBindingDecisionReplacesIDRunningElsewhere() {
        typealias C = AgentSessionStatusCoordinator
        func decide(_ source: String?, elsewhere: Bool) -> C.ExternalIDBindingDecision {
            C.externalIDBindingDecision(currentID: "cd00c6c0", newID: "aa82d0ba", source: source,
                                        newTranscriptExists: false, currentTranscriptExists: true,
                                        currentIDRunsInOtherProcess: elsewhere)
        }
        XCTAssertEqual(decide("startup", elsewhere: true), .bind, "fremde Sitzung, eigener Start")
        XCTAssertEqual(decide("clear", elsewhere: true), .bind, "auch nach /clear nicht auf der fremden bleiben")
        XCTAssertEqual(decide("fork", elsewhere: true), .ignoreFork, "Fork bleibt Fork")
        XCTAssertEqual(decide("startup", elsewhere: false), .postpone, "sonst unverändert")
        XCTAssertEqual(C.externalIDBindingDecision(currentID: "x", newID: "x", source: "resume",
                                                   newTranscriptExists: true, currentTranscriptExists: true,
                                                   currentIDRunsInOtherProcess: true), .unchanged)
    }

    func testRunsInOtherForegroundProcess() {
        typealias C = AgentSessionStatusCoordinator
        func record(_ id: String, pid: Int32, kind: String = "interactive") -> ClaudeSessionRecord {
            ClaudeSessionRecord(profileName: "main", pid: pid, sessionID: id, kind: kind)
        }
        XCTAssertTrue(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: 200,
                                                     records: [record("CD00C6C0", pid: 100)]))
        XCTAssertFalse(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: 100,
                                                      records: [record("cd00c6c0", pid: 100)]), "eigener Prozess")
        XCTAssertFalse(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: 200,
                                                      records: [record("cd00c6c0", pid: 100, kind: "bg")]), "/background")
        XCTAssertFalse(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: 200, records: []))
        XCTAssertFalse(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: 200,
                                                      records: [record("cd00c6c0", pid: 100)],
                                                      isBeingTerminated: { $0 == 100 }), "wird gerade beendet")
        XCTAssertFalse(C.runsInOtherForegroundProcess(sessionID: "cd00c6c0", ownProcessID: nil,
                                                      records: [record("cd00c6c0", pid: 100)]),
                       "ohne eigene PID nie — der eigene Prozess ließe sich nicht ausnehmen")
    }

    private func bindBoth(_ id: String, second title: String) throws -> (UUID, AgentChatSession) {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        var other = try store.createSession(provider: .claude, projectPath: tempDir.path, title: title)
        other.externalSessionID = id
        _ = try store.upsertSession(other)
        return (other.id, other)
    }

    private func setExternalID(_ id: String, for sessionID: UUID) throws {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        var session = try XCTUnwrap(store.loadWorkspace().sessions.first(where: { $0.id == sessionID }))
        session.externalSessionID = id
        _ = try store.upsertSession(session)
    }

    /// Der Fall aus der Test-Instanz, nachgestellt: „soak question“ trägt
    /// schon die Sitzung von „soak bash“ (cd00c6c0, Transcript existiert, läuft
    /// in dessen Prozess), der eigene SessionStart (aa82d0ba, noch ohne
    /// Transcript) kommt danach. Vorher: zurückgestellt — ohne Turn (nicht
    /// angemeldet) für immer falsch.
    func testOwnSessionStartReplacesSessionRunningInAnotherChat() throws {
        let (coordinator, questionID, _, _, _) = try makeCoordinator()
        let (bashID, _) = try bindBoth("cd00c6c0", second: "soak bash")
        try setExternalID("cd00c6c0", for: questionID)
        coordinator.transcriptExistsOverride = { _, id, _ in id == "cd00c6c0" }
        coordinator.terminalProcessID = { $0 == questionID ? 200 : 100 }
        coordinator.foregroundRecordsLookup = { id in
            id == "cd00c6c0" ? [ClaudeSessionRecord(profileName: "main", pid: 100, sessionID: id, kind: "interactive")] : []
        }

        coordinator.handleHookEvent(localID: questionID, event: sessionStart("aa82d0ba", source: "startup"))

        XCTAssertEqual(externalID(coordinator, questionID), "aa82d0ba")
        XCTAssertEqual(externalID(coordinator, bashID), "cd00c6c0", "der andere Chat behält seine Sitzung")
    }

    /// Gegenprobe zum Vorfall 2026-09-30: Der echte Besitzer hat einen alten
    /// Doppel-Eintrag im Workspace (davon gibt es viele, archiviert oder
    /// geschlossen). Nach `/background` startet die TUI eine leere Session —
    /// die bleibt zurückgestellt, die bisherige ID läuft in keinem fremden Prozess.
    func testOwnerWithStaleDuplicateStillPostponesEmptySession() throws {
        let (coordinator, ownerID, _, _, _) = try makeCoordinator()
        _ = try bindBoth("ac020fd4", second: "alter Doppel-Eintrag")
        try setExternalID("ac020fd4", for: ownerID)
        coordinator.transcriptExistsOverride = { _, id, _ in id == "ac020fd4" }
        coordinator.terminalProcessID = { _ in 300 }
        coordinator.foregroundRecordsLookup = { _ in [] }

        coordinator.handleHookEvent(localID: ownerID, event: sessionStart("8a5a7119", source: "startup"))

        XCTAssertEqual(externalID(coordinator, ownerID), "ac020fd4")
    }

    /// `/background` beim echten Besitzer: Der Worker führt die alte ID weiter
    /// (`kind: bg`), der Registry-Cache kennt den eigenen Prozess noch mit der
    /// alten ID. Beides ist kein fremder Vordergrund-Prozess.
    func testBackgroundHandoffWithWorkerEntryStillPostpones() throws {
        let (coordinator, ownerID, _, _, _) = try makeCoordinator()
        try setExternalID("ac020fd4", for: ownerID)
        coordinator.transcriptExistsOverride = { _, id, _ in id == "ac020fd4" }
        coordinator.terminalProcessID = { _ in 300 }
        coordinator.foregroundRecordsLookup = { id in
            [ClaudeSessionRecord(profileName: "main", pid: 300, sessionID: id, kind: "interactive"),
             ClaudeSessionRecord(profileName: "main", pid: 900, sessionID: id, kind: "bg")]
        }

        coordinator.handleHookEvent(localID: ownerID, event: sessionStart("8a5a7119", source: "startup"))

        XCTAssertEqual(externalID(coordinator, ownerID), "ac020fd4")
    }

    /// Auflage Vic: Der eigene Vorgänger, den die App gerade beendet, ist kein
    /// fremder Prozess. Tab-Neustart: alter Prozess (PID 100) läuft nach SIGTERM
    /// noch mit der alten ID, der neue (PID 200) meldet eine neue Sitzung.
    func testPredecessorBeingTerminatedOnTabRestartIsNotForeign() throws {
        try assertPredecessorIsNotForeign(predecessor: ClaudeSessionRecord(
            profileName: "main", pid: 100, sessionID: "cd00c6c0", kind: "interactive"))
    }

    /// Kontowechsel mit Stop-and-Resume: der Vorgänger läuft im alten Konto aus.
    func testPredecessorBeingTerminatedOnAccountSwitchIsNotForeign() throws {
        try assertPredecessorIsNotForeign(predecessor: ClaudeSessionRecord(
            profileName: "altes-konto", pid: 100, sessionID: "cd00c6c0", kind: "interactive"))
    }

    private func assertPredecessorIsNotForeign(predecessor: ClaudeSessionRecord,
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        try setExternalID("cd00c6c0", for: sessionID)
        coordinator.transcriptExistsOverride = { _, id, _ in id == "cd00c6c0" }
        coordinator.terminalProcessID = { _ in 200 }
        coordinator.foregroundRecordsLookup = { $0 == "cd00c6c0" ? [predecessor] : [] }
        coordinator.isBeingTerminated = { pid, _ in pid == 100 }

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("aa82d0ba", source: "startup"))
        XCTAssertEqual(externalID(coordinator, sessionID), "cd00c6c0", "Vorgänger als fremd gezählt", file: file, line: line)

        // Gegenprobe: derselbe Eintrag ohne Beenden-Vermerk ist fremd.
        coordinator.isBeingTerminated = { _, _ in false }
        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("bb000001", source: "startup"))
        XCTAssertEqual(externalID(coordinator, sessionID), "bb000001", file: file, line: line)
    }

    /// Gegenprobe: führt der EIGENE Prozess die bisherige ID, gilt die alte Regel.
    func testOwnProcessRunningCurrentIDStillPostpones() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        try setExternalID("cd00c6c0", for: sessionID)
        coordinator.transcriptExistsOverride = { _, id, _ in id == "cd00c6c0" }
        coordinator.terminalProcessID = { _ in 100 }
        coordinator.foregroundRecordsLookup = { id in
            [ClaudeSessionRecord(profileName: "main", pid: 100, sessionID: id, kind: "interactive")]
        }

        coordinator.handleHookEvent(localID: sessionID, event: sessionStart("aa82d0ba", source: "clear"))

        XCTAssertEqual(externalID(coordinator, sessionID), "cd00c6c0")
    }

    // MARK: Rückfragen + Notifications

    func testPermissionRequestNotifiesOnceAndClearsOnPostToolUse() throws {
        let (coordinator, sessionID, poster, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .awaitingInput)
        XCTAssertEqual(poster.posted.count, 1)
        XCTAssertEqual(poster.posted.first?.kind, .inputRequested(.permission))
        XCTAssertEqual(poster.posted.first?.title, "Statusmaschine-Chat")

        // Wiederholtes PermissionRequest: kein Doppel-Post (Zustands-Dedup).
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest))
        XCTAssertEqual(poster.posted.count, 1)

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.postToolUse, tool: "Bash"))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)
    }

    func testAskUserQuestionToolNotifiesAsQuestion() throws {
        let (coordinator, sessionID, poster, _, _) = try makeCoordinator()
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "AskUserQuestion"))

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .awaitingInput)
        XCTAssertEqual(poster.posted.last?.kind, .inputRequested(.question))
    }

    // MARK: Turn-Ende: Sound + Notification, dedupliziert

    func testStopPlaysSoundAndNotifiesExactlyOnce() throws {
        let (coordinator, sessionID, poster, sounds, _) = try makeCoordinator()
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
        XCTAssertEqual(sounds.played, ["Glass"])
        XCTAssertEqual(poster.posted.map(\.kind), [.turnCompleted])

        // Decider erkennt dasselbe Turn-Ende später (ohne frisches
        // turnFinished) → kein zweiter Effekt.
        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: false)
        )
        XCTAssertEqual(sounds.played.count, 1)
        XCTAssertEqual(poster.posted.count, 1)
    }

    // MARK: Hintergrund-Befehle beim Turn-Ende (WM8-105)

    /// Das Board weckt bei „fertig“ nur ohne laufenden Hintergrund-Befehl.
    /// Dafür steht beim Übergang `working → idle` die Zahl im Journal, bei
    /// anderen Übergängen nicht; der Tracker liest beim Turn-Start an.
    private final class NoAudio: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        func speak(_ text: String) { XCTFail("Keine echte Ansage im Ablauftest") }
        func stop() {}
    }

    func testReplayedStartKeepsTheAlreadyObservedReply() throws {
        let suite = "Replay.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let center = SpeechCalloutCenter(engine: NoAudio(), dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { true }, now: Date.init, schedule: { _, _ in }))
        let calls = ChatCallouts(defaults: prefs, center: center) { _ in "Nord" }
        let (c, id, poster, sounds, _) = try makeCoordinator(callouts: calls)
        let start = Date()
        var now = start
        c.now = { now }
        c.freshTranscriptBeforeTurnEnd = { _, action in action() }
        c.statusReplyConfirmed = { _, _ in false }
        c.backgroundTaskCount = { _, _ in 0 }
        c.prefetchBackgroundTasks = { _ in }
        c.deliverQueued = { _ in }
        calls.set(.status, for: id)
        calls.wake.reserve(id, now: start)
        c.apply(.userPromptSubmitted, to: id)
        let reply = CalloutObservation.reply(text: "Soll ich fortfahren?", id: UUID(), date: start.addingTimeInterval(3))
        calls.observe(reply, in: id, now: start.addingTimeInterval(3))
        now = start.addingTimeInterval(7)
        c.apply(.turnStopped, to: id)
        XCTAssertEqual(center.pending.map(\.utterance), ["Nord: Soll ich fortfahren?"])
        XCTAssertEqual(poster.posted.count, 1)
        XCTAssertEqual(sounds.played.count, 1)
        XCTAssertEqual(c.turnStartedAt[id], start)
    }

    func testEightHoursOfStatusWithServerFiniteTaskAndUsageLimit() throws {
        for scenario in ["server", "finite", "limit", "error", "queue", "input", "peer", "write"] {
            let finite = scenario == "finite"
            let promoted = ["input", "peer", "write"].contains(scenario)
            let suite = "Wake.\(UUID())"
            let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { prefs.removePersistentDomain(forName: suite) }
            let center = SpeechCalloutCenter(engine: NoAudio(), dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false }, now: Date.init, schedule: { _, _ in }))
            let calls = ChatCallouts(defaults: prefs, center: center) { _ in "Nord" }
            let (c, id, notifications, sounds, _) = try makeCoordinator(callouts: calls)
            let start = Date()
            var now = start, wakeMinutes = [Int](), last = [Int](), deliveries = 0, taskChecks = 0
            c.now = { now }
            c.freshTranscriptBeforeTurnEnd = { _, action in action() }
            var pending = false
            var transcript = try CalloutTranscriptFixture.plugin(CalloutTranscriptFixture.wake)
            c.statusReplyConfirmed = { _, _ in CalloutWake.isStatusReply(transcript) }
            c.hasQueuedPrompts = { _ in pending }
            c.deliverQueued = { _ in
                if pending { deliveries += 1; pending = false }
            }
            c.backgroundTaskCount = { _, _ in taskChecks += 1; return 0 }
            c.prefetchBackgroundTasks = { _ in }
            calls.set(.status, for: id)
            for minute in 0...480 {
                now = start.addingTimeInterval(Double(minute * 60))
                let active = finite ? minute < 25 : (scenario == "queue" || promoted) ? minute <= 10 : true
                let s = calls.configuration(id, at: now, active: active, claim: true, limited: scenario == "limit" && minute == 9)
                if s["due"] as? Bool == true {
                    wakeMinutes.append(minute)
                    if s["last"] as? Bool == true { last.append(minute) }
                    c.apply(.userPromptSubmitted, to: id)
                    if scenario == "error" { calls.wake.fail(id) }
                    if scenario == "queue" { pending = true }
                    if scenario == "input" {
                        transcript += "\n" + CalloutTranscriptFixture.input
                        c.promoteCallout(id)
                    }
                    // Ausfall der Mod-Meldung: der Verlauf allein muss genügen.
                    if scenario == "peer" { transcript += "\n" + CalloutTranscriptFixture.peer }
                    if scenario == "write" {
                        transcript += "\n" + #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{}}]}}"#
                    }
                    c.apply(.turnStopped, to: id)
                }
                if (finite && minute == 25) || (scenario == "queue" && minute == 11 && deliveries == 1) {
                    c.apply(.userPromptSubmitted, to: id)
                    c.apply(.turnStopped, to: id)
                }
            }
            let ends = ChatsStatusJournal.readAll(fileURL: ChatsStatusJournal.sharedFileURL()).filter {
                $0.sessionID == id && $0.from == "working" && $0.to == "idle" && ($0.backgroundTasks ?? 0) == 0
            }
            let genuine = finite || scenario == "queue" || promoted ? 1 : 0
            let expected = ["server": [10, 20, 30], "finite": [10, 20], "limit": [], "error": [10], "queue": [10]]
            XCTAssertEqual(wakeMinutes, promoted ? [10] : try XCTUnwrap(expected[scenario]), scenario)
            XCTAssertEqual(last, scenario == "server" ? [30] : [])
            print("Simulation \(scenario): Chat-Turns \(wakeMinutes.count + (promoted ? 0 : genuine)), Standaufrufe \(wakeMinutes.count), Queue \(deliveries), Board-Abschlüsse \(ends.count)")
            XCTAssertEqual(ends.count, genuine)
            XCTAssertEqual(notifications.posted.count, genuine)
            XCTAssertEqual(sounds.played.count, genuine)
            XCTAssertEqual(deliveries, scenario == "queue" ? 1 : 0)
            XCTAssertFalse(pending)
            XCTAssertEqual(taskChecks, genuine)
        }
    }

    func testTurnEndJournalsOpenBackgroundTasks() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        var open = 1
        var prefetched: [UUID] = []
        var turnStarts: [Date?] = []
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        coordinator.now = { clock }
        coordinator.backgroundTaskCount = { _, start in turnStarts.append(start); return open }
        coordinator.prefetchBackgroundTasks = { prefetched.append($0) }
        coordinator.backgroundCatchUpSeconds = 3_600

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        open = 0
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))

        XCTAssertEqual(prefetched, [sessionID, sessionID], "je Turn-Start einmal anlesen")
        XCTAssertEqual(turnStarts, [clock, clock], "das Turn-Ende kennt den Turn-Start")
        let rows = ChatsStatusJournal.readAll(fileURL: ChatsStatusJournal.sharedFileURL())
            .filter { $0.sessionID == sessionID }
        let ends = rows.filter { $0.from == "working" && $0.to == "idle" }
        XCTAssertEqual(ends.map(\.backgroundTasks), [1, 0])
        XCTAssertTrue(rows.filter { $0.to == "working" }.allSatisfy { $0.backgroundTasks == nil })
    }

    /// Während des Turns liest die App im Hintergrund nach, damit das
    /// Turn-Ende auf dem Main Thread kaum etwas liest; der Takt endet mit dem Turn.
    func testWorkingChatIsReadInBackgroundUntilTurnEnds() async throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        var prefetched = 0
        coordinator.backgroundTaskCount = { _, _ in nil }
        coordinator.prefetchBackgroundTasks = { _ in prefetched += 1 }
        coordinator.backgroundCatchUpSeconds = 0.05

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThan(prefetched, 2, "Start plus Takt")
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        try await Task.sleep(nanoseconds: 150_000_000)
        let afterEnd = prefetched
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(prefetched, afterEnd, "nach dem Turn kein Nachlesen mehr")
        XCTAssertTrue(coordinator.backgroundCatchUpRunning.isEmpty)
    }

    // MARK: working-Stau nach ESC-Interrupt (QA-Befund 2026-08-17)

    func testAbortSuspicionConfirmsWhenHooksAndTranscriptStaySilent() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let frozenMTime = Date(timeIntervalSince1970: 1_000)
        coordinator.transcriptMTimeOverride = { _ in frozenMTime }
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.suspectTurnAborted(sessionID)
        coordinator.verifyAbortSuspicion(sessionID)

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle,
                       "ESC ohne jede Folge-Aktivität = Turn abgebrochen")
    }

    func testAbortSuspicionCancelledByNewHookEvent() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptMTimeOverride = { _ in Date(timeIntervalSince1970: 1_000) }
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.suspectTurnAborted(sessionID)
        // Der Turn lebt: ein Tool startet (das ESC hat z. B. nur ein
        // TUI-Menü geschlossen).
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "Bash"))
        coordinator.verifyAbortSuspicion(sessionID)

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working,
                       "Hook-Aktivität im Fenster widerlegt den Verdacht")
    }

    func testAbortSuspicionCancelledByTranscriptGrowth() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        var mtime = Date(timeIntervalSince1970: 1_000)
        coordinator.transcriptMTimeOverride = { _ in mtime }
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.suspectTurnAborted(sessionID)
        // Der Turn streamt weiter (reine Text-Antwort ohne Tools erzeugt
        // KEINE Hook-Events — nur das Transcript wächst).
        mtime = Date(timeIntervalSince1970: 1_010)
        coordinator.verifyAbortSuspicion(sessionID)

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working,
                       "Transcript-Wachstum widerlegt den Verdacht")
    }

    func testAbortSuspicionRequiresWorkingHookLiveSession() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.transcriptMTimeOverride = { _ in nil }
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)

        coordinator.suspectTurnAborted(sessionID)
        coordinator.verifyAbortSuspicion(sessionID)

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle,
                       "kein Verdacht ohne working — und keine Zustandsänderung")
    }

    func testSilentHealPredicateMatrix() {
        let old = Date(timeIntervalSinceNow: -300)
        let fresh = Date(timeIntervalSinceNow: -10)
        let now = Date()
        // Der Heilungsfall: Decider sagt idle, Zustand working, Hooks lange still.
        XCTAssertTrue(AgentSessionStatusCoordinator.shouldHealSilentHookWorking(
            decisionStatus: .idle, runtimeStatus: .working, lastHookEventAt: old, now: now))
        // Frische Hook-Events → kein Eingriff (Tool könnte gerade laufen).
        XCTAssertFalse(AgentSessionStatusCoordinator.shouldHealSilentHookWorking(
            decisionStatus: .idle, runtimeStatus: .working, lastHookEventAt: fresh, now: now))
        // Decider sieht noch Arbeit (z. B. tool_use-Continuation) → kein Eingriff.
        XCTAssertFalse(AgentSessionStatusCoordinator.shouldHealSilentHookWorking(
            decisionStatus: .working, runtimeStatus: .working, lastHookEventAt: old, now: now))
        // awaitingInput ist legitim lange still (Permission-Dialog) — NIE anfassen.
        XCTAssertFalse(AgentSessionStatusCoordinator.shouldHealSilentHookWorking(
            decisionStatus: .idle, runtimeStatus: .awaitingInput, lastHookEventAt: old, now: now))
        // Ohne jedes Hook-Event keine Aussage (nicht hook-live genug).
        XCTAssertFalse(AgentSessionStatusCoordinator.shouldHealSilentHookWorking(
            decisionStatus: .idle, runtimeStatus: .working, lastHookEventAt: nil, now: now))
    }

    func testSilentHealIntegrationLeavesFreshWorkingAlone() throws {
        // Integrationsseite: hook-live + frisches Event → die idle-Meinung
        // des Deciders wird weiterhin ignoriert (kein vorschnelles Heal).
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: false)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)
    }

    // MARK: Stand-Daten für den Tab-Switcher (statusSince, Warte-Art)

    /// Uhr-Box, damit die Tests Zeit gezielt vorstellen können.
    private final class ClockBox {
        var now = Date(timeIntervalSince1970: 1_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    func testStatusSinceNurBeiEchtemWechsel() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let clock = ClockBox()
        coordinator.now = { clock.now }
        let activity = coordinator.activityStore

        coordinator.sessionLaunched(sessionID: sessionID)
        let launchedAt = clock.now
        XCTAssertEqual(activity.statusSince(for: sessionID), launchedAt, "Erster Status = erster Wechsel")

        // SessionStart: Lifecycle ready, Status bleibt idle → kein neuer Zeitpunkt.
        clock.advance(5)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionStart))
        XCTAssertEqual(activity.statusSince(for: sessionID), launchedAt)

        clock.advance(10)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        let workingSince = clock.now
        XCTAssertEqual(activity.statusSince(for: sessionID), workingSince)

        // Jedes Tool-Event ist wieder „working" — die Dauer darf nicht neu starten.
        for _ in 0..<3 {
            clock.advance(30)
            coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "Bash"))
            coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.postToolUse, tool: "Bash"))
        }
        XCTAssertEqual(activity.statusSince(for: sessionID), workingSince)

        clock.advance(7)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest))
        XCTAssertEqual(activity.statusSince(for: sessionID), clock.now, "working → awaitingInput ist ein Wechsel")

        clock.advance(4)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        XCTAssertEqual(activity.statusSince(for: sessionID), clock.now)
        let doneAt = clock.now

        // Doppel-Stop: kein Wechsel.
        clock.advance(4)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        XCTAssertEqual(activity.statusSince(for: sessionID), doneAt)
    }

    func testStatusSinceFuerSubagentJobsUndAbraeumen() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let clock = ClockBox()
        coordinator.now = { clock.now }

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .spawning)
        let startedAt = clock.now
        clock.advance(20)
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .running)
        XCTAssertEqual(coordinator.activityStore.statusSince(for: sessionID), startedAt, "spawning und running sind beide working")

        clock.advance(20)
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .done)
        XCTAssertEqual(coordinator.activityStore.statusSince(for: sessionID), clock.now)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .takenOver)
        XCTAssertNil(coordinator.activityStore.statusSince(for: sessionID), "Kein Status → kein Zeitpunkt")
    }

    func testStatusSinceBleibtBeimWechselDerWarteArt() throws {
        // permission → question ist derselbe Status (awaitingInput): die
        // Dauer „wartet seit" darf nicht neu starten.
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let clock = ClockBox()
        coordinator.now = { clock.now }
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        clock.advance(5)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest, tool: "Bash"))
        let waitingSince = clock.now
        XCTAssertEqual(coordinator.activityStore.activity(for: sessionID)?.awaitingKind, .permission)

        clock.advance(40)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "AskUserQuestion"))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .awaitingInput)
        XCTAssertEqual(coordinator.activityStore.activity(for: sessionID)?.awaitingKind, .question)
        XCTAssertEqual(coordinator.activityStore.statusSince(for: sessionID), waitingSince)
    }

    func testUnveraenderterStatusFeuertKeinObjectWillChange() throws {
        // Jede Mutation des @Published-Dictionarys invalidiert alle
        // beobachtenden Views — ein No-op darf deshalb gar nicht schreiben.
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        var emissions = 0
        let cancellable = coordinator.statusStore.objectWillChange.sink { emissions += 1 }
        defer { cancellable.cancel() }

        // Kein Status vorhanden → Abräumen ist ein No-op.
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .takenOver)
        XCTAssertEqual(emissions, 0)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .running)
        XCTAssertEqual(emissions, 1)
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .spawning)
        XCTAssertEqual(emissions, 1, "spawning und running sind beide working")

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .takenOver)
        XCTAssertEqual(emissions, 2)
        XCTAssertNil(coordinator.statusStore.status(for: sessionID))
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .takenOver)
        XCTAssertEqual(emissions, 2)
    }

    func testWarteArtAusDemHookLandetInDerActivity() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        let store = coordinator.activityStore
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleTranscriptActivity(
            sessionID: sessionID,
            activity: AgentSessionActivity(detail: .tool(name: "Bash", argument: "git push")))

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest, tool: "Bash"))
        XCTAssertEqual(store.activity(for: sessionID)?.awaitingKind, .permission)
        XCTAssertEqual(store.activity(for: sessionID)?.line(for: .awaitingInput), "Approval: Bash git push")

        // Weiterarbeit räumt die Warte-Art ab, der Tail-Stand bleibt.
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.postToolUse, tool: "Bash"))
        XCTAssertNil(store.activity(for: sessionID)?.awaitingKind)
        XCTAssertEqual(store.activity(for: sessionID)?.detail, .tool(name: "Bash", argument: "git push"))

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "ExitPlanMode"))
        XCTAssertEqual(store.activity(for: sessionID)?.line(for: .awaitingInput), "Plan awaiting approval")

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.preToolUse, tool: "AskUserQuestion"))
        XCTAssertEqual(store.activity(for: sessionID)?.awaitingKind, .question)

        // Transcript meldet „nichts mehr" → nur die Hook-Art bleibt.
        coordinator.handleTranscriptActivity(sessionID: sessionID, activity: nil)
        XCTAssertEqual(store.activity(for: sessionID)?.line(for: .awaitingInput), "Question")

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        XCTAssertNil(store.activity(for: sessionID), "Leere Activity wird entfernt")
        // Die Stand-Zeile ist kein Status: der Runtime-Status-Store bleibt unberührt.
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
    }

    func testTranscriptActivityCannotOverrideAwaiting() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest))

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .working, turnFinished: false)
        )

        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .awaitingInput)
    }

    // MARK: Preferences-Gates

    func testDisabledNotificationsAndSoundAreRespected() throws {
        let (coordinator, sessionID, poster, sounds, preferences) = try makeCoordinator()
        preferences.value.stopNotificationEnabled = false
        preferences.value.awaitingNotificationEnabled = false
        preferences.value.stopSoundEnabled = false

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.permissionRequest))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))

        XCTAssertTrue(poster.posted.isEmpty)
        XCTAssertTrue(sounds.played.isEmpty)
        // Status läuft trotzdem korrekt weiter.
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
    }

    func testCustomStopSoundNameIsUsed() throws {
        let (coordinator, sessionID, _, sounds, preferences) = try makeCoordinator()
        preferences.value.stopSoundName = "Submarine"

        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))

        XCTAssertEqual(sounds.played, ["Submarine"])
    }

    /// Settings-Vorbereitung nach Hooks-Preference: welche Datei entsteht,
    /// welche Keys sie enthält und ob die Hook-Bridge tracken darf.
    func testPrepareLaunchSettingsMatrix() throws {
        let (coordinator, sessionID, _, _, preferences) = try makeCoordinator()

        func settingsKeys(_ path: String?) throws -> Set<String> {
            let path = try XCTUnwrap(path)
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let dict = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return Set(dict.keys)
        }

        // Hooks an → Datei mit Hook-Keys, Tracking an.
        let hooksOnly = coordinator.prepareLaunchSettings(localSessionID: sessionID)
        XCTAssertEqual(hooksOnly.settingsArguments.first, "--settings")
        XCTAssertTrue(hooksOnly.hooksActive)
        XCTAssertEqual(try settingsKeys(hooksOnly.settingsFilePath), ["hooks"])

        // Hooks aus → keine Datei, keine Args.
        preferences.value.hooksEnabled = false
        let nothing = coordinator.prepareLaunchSettings(localSessionID: sessionID)
        XCTAssertNil(nothing.settingsFilePath)
        XCTAssertTrue(nothing.settingsArguments.isEmpty)
        XCTAssertFalse(nothing.hooksActive)
    }

    func testPrepareLaunchSettingsMergesInjectedGPTCatalogIndependently() throws {
        let (coordinator, sessionID, _, _, preferences) = try makeCoordinator()
        let expectedModels = ["default", "gpt-test", "gpt-test-fast"]
        var resolvedSessionModel: String?
        coordinator.gptModelsFragmentResolver = { sessionModel in
            resolvedSessionModel = sessionModel
            return ["availableModels": expectedModels]
        }

        func settings(_ path: String?) throws -> [String: Any] {
            let path = try XCTUnwrap(path)
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        // Hooks + Backend-Fragment landen gemeinsam in einer Datei.
        let allFragments = coordinator.prepareLaunchSettings(
            localSessionID: sessionID
        )
        XCTAssertTrue(allFragments.hooksActive)
        XCTAssertEqual(resolvedSessionModel, "gpt-5.5-historical-fast")
        let allSettings = try settings(allFragments.settingsFilePath)
        XCTAssertEqual(Set(allSettings.keys), ["hooks", "availableModels"])
        XCTAssertEqual(allSettings["availableModels"] as? [String], expectedModels)

        // Ohne Hooks reicht das Backend-Fragment allein für die Datei.
        preferences.value.hooksEnabled = false
        let modelsOnly = coordinator.prepareLaunchSettings(
            localSessionID: sessionID
        )
        XCTAssertFalse(modelsOnly.hooksActive)
        let modelSettings = try settings(modelsOnly.settingsFilePath)
        XCTAssertEqual(Set(modelSettings.keys), ["availableModels"])
        XCTAssertEqual(modelSettings["availableModels"] as? [String], expectedModels)

        let fallback = coordinator.prepareLaunchSettings(
            localSessionID: sessionID,
            includeGPTModelCatalog: false
        )
        XCTAssertNil(fallback.settingsFilePath)

        // Backend aus, Hooks aus: unverändert keine Settings-Datei.
        coordinator.gptModelsFragmentResolver = { _ in nil }
        let nothing = coordinator.prepareLaunchSettings(
            localSessionID: sessionID
        )
        XCTAssertEqual(nothing.settingsArguments, [])
        XCTAssertFalse(nothing.hooksActive)
    }

    func testPrepareLaunchSettingsMergesSharedMemoryFragment() throws {
        let (coordinator, sessionID, _, _, preferences) = try makeCoordinator()
        var seenSession: UUID?
        coordinator.sharedMemoryFragmentResolver = { session, _ in
            seenSession = session.id
            return ["autoMemoryDirectory": "/Users/x/.claude/projects/-repo/memory"]
        }

        let prepared = coordinator.prepareLaunchSettings(localSessionID: sessionID)
        XCTAssertEqual(seenSession, sessionID)
        let data = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(prepared.settingsFilePath)))
        let settings = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(settings.keys), ["hooks", "autoMemoryDirectory"])
        XCTAssertEqual(settings["autoMemoryDirectory"] as? String, "/Users/x/.claude/projects/-repo/memory")

        // Auch ohne Hooks wird die Datei allein für das Memory geschrieben.
        preferences.value.hooksEnabled = false
        let memoryOnly = coordinator.prepareLaunchSettings(localSessionID: sessionID)
        XCTAssertFalse(memoryOnly.hooksActive)
        XCTAssertNotNil(memoryOnly.settingsFilePath)
    }

    func testPrepareLaunchSettingsWritesWorkerEnvironmentWithoutHooks() throws {
        let (coordinator, sessionID, _, _, preferences) = try makeCoordinator()
        preferences.value.hooksEnabled = false
        let workerEnvironment = [
            "ANTHROPIC_BASE_URL": "http://127.0.0.1:19002",
            "CLAUDE_CODE_ALWAYS_ENABLE_EFFORT": "1",
        ]

        let preparation = coordinator.prepareLaunchSettings(
            localSessionID: sessionID,
            includeGPTModelCatalog: false,
            workerEnvironment: workerEnvironment
        )
        let path = try XCTUnwrap(preparation.settingsFilePath)
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let settings = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        XCTAssertEqual(settings["env"] as? [String: String], workerEnvironment)
        XCTAssertFalse(preparation.hooksActive)
    }

    func testBackgroundSettingsWriteFailureBlocksOnlyActiveRouter() throws {
        let blockedRoot = tempDir.appendingPathComponent("not-a-directory")
        try Data("file".utf8).write(to: blockedRoot)
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("write-failure-workspace.json"))
        let session = try store.createSession(
            provider: .claude,
            projectPath: tempDir.path,
            title: "Write Failure",
            initialPrompt: nil
        )
        let preferences = PreferencesBox()
        preferences.value.hooksEnabled = false
        let coordinator = AgentSessionStatusCoordinator(
            store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: blockedRoot)),
            notificationPoster: NotificationPosterSpy(),
            playSound: { _ in },
            loadPreferences: { preferences.value },
            launchGraceSeconds: 999
        )
        coordinator.gptModelsFragmentResolver = { _ in nil }
        let routerEnvironment = ["ANTHROPIC_BASE_URL": "http://127.0.0.1:19002"]

        let failed = coordinator.prepareLaunchSettings(
            localSessionID: session.id,
            includeGPTModelCatalog: false,
            workerEnvironment: routerEnvironment
        )

        XCTAssertNil(failed.settingsFilePath)
        XCTAssertTrue(BackgroundRouterLaunchGuard.blocksSpawnAfterSettingsPreparation(
            routerEnvironment: routerEnvironment,
            settingsFilePath: failed.settingsFilePath
        ))
        XCTAssertFalse(BackgroundRouterLaunchGuard.blocksSpawnAfterSettingsPreparation(
            routerEnvironment: nil,
            settingsFilePath: failed.settingsFilePath
        ))
    }

    // MARK: Prozessende

    func testTerminationSetsFinalStatusAndIgnoresLateEvents() throws {
        let (coordinator, sessionID, poster, sounds, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))

        coordinator.sessionTerminated(sessionID: sessionID, exitCode: 1)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .errored)

        // Verspätete Events aus dem Event-File-Drain ändern nichts mehr.
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.stop))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .errored)
        XCTAssertTrue(poster.posted.isEmpty)
        XCTAssertTrue(sounds.played.isEmpty)

        // Relaunch belebt die Session.
        coordinator.sessionLaunched(sessionID: sessionID)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
    }

    // MARK: Hook-Primat (Hooks als alleinige Statusquelle)

    func testTranscriptCannotOverrideHookLiveWorking() throws {
        // Kern der Neuordnung: Sobald die Hook-Bridge Events liefert, sind
        // Transcript-Heuristiken für diese Session stumm. Vorher stufte der
        // 1,5-s-Poll (Meta-Zeilen + 30-s-mtime-Heuristik) arbeitende Chats
        // laufend fälschlich auf idle herab.
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: false)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working, "Decider-idle darf Hook-working nicht überschreiben")

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: true)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working, "Auch turnFinished-idle bleibt nur Bookkeeping, kein Status-Write")
    }

    func testTranscriptStillDrivesStatusWithoutHooks() throws {
        // Sessions ohne lebendige Hook-Bridge (Codex, extern, Hooks aus)
        // behalten den Transcript-Pfad als Statusquelle.
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .working, turnFinished: false)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: true)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
    }

    func testRelaunchResetsHookPrimacyUntilFirstEvent() throws {
        // Neue Prozessinstanz muss erst wieder beweisen, dass ihre Hooks
        // feuern — bis dahin gilt der Transcript-Fallback.
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        coordinator.sessionTerminated(sessionID: sessionID, exitCode: 0)

        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .working, turnFinished: false)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working, "Ohne Hook-Event der neuen Instanz zählt das Transkript wieder")
    }

    func testInterruptAbortsTurnEvenWhenHookLive() throws {
        // ESC-Interrupt: Der Stop-Hook feuert nicht — der Transcript-Fakt
        // `turnAborted` muss auch bei hook-live Sessions durchgreifen,
        // sonst pulsiert der abgebrochene Chat für immer als „arbeitet".
        let (coordinator, sessionID, poster, sounds, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.handleTranscriptDecision(
            sessionID: sessionID,
            decision: .init(status: .idle, turnFinished: false, turnAborted: true)
        )
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)
        XCTAssertEqual(coordinator.lifecycleState(for: sessionID), .ready)
        XCTAssertTrue(poster.posted.isEmpty, "Abbruch ist keine Fertig-Notification")
        XCTAssertTrue(sounds.played.isEmpty, "Abbruch spielt keinen Fertig-Ton")
    }

    // MARK: SessionEnd & Background-Agents

    func testSessionEndWithTerminalReasonStopsSession() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionStart))

        var end = hookEvent(.sessionEnd)
        end.reason = "prompt_input_exit"
        coordinator.handleHookEvent(localID: sessionID, event: end)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .stopped)

        // Starkes Lebenszeichen belebt wieder (falsch eingeschätzter Reason).
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.userPromptSubmit))
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)
    }

    func testSessionEndWithClearReasonKeepsSessionAlive() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()
        coordinator.sessionLaunched(sessionID: sessionID)
        coordinator.handleHookEvent(localID: sessionID, event: hookEvent(.sessionStart))

        var end = hookEvent(.sessionEnd)
        end.reason = "clear"
        coordinator.handleHookEvent(localID: sessionID, event: end)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle, "/clear beendet die Session nicht")
    }

    func testBackgroundAttachExitDoesNotStopBackgroundSession() throws {
        // Der PTY einer BG-Session ist nur ein `claude attach`-Fenster — sein
        // Exit darf den weiterlaufenden Supervisor-Job nicht als beendet
        // markieren. Das echte Ende kommt vom SessionEnd-Hook.
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("bg-workspace.json"))
        let session = try store.createSession(
            provider: .claude,
            projectPath: tempDir.path,
            title: "BG-Agent",
            initialPrompt: nil,
            kind: .backgroundChat
        )
        let coordinator = AgentSessionStatusCoordinator(
            store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: tempDir)),
            notificationPoster: NotificationPosterSpy(),
            playSound: { _ in },
            loadPreferences: { PreferencesBox().value },
            launchGraceSeconds: 999
        )
        coordinator.terminalExternalIDUpdater = { _, _ in }

        coordinator.sessionLaunched(sessionID: session.id)
        coordinator.handleHookEvent(
            localID: session.id,
            event: ClaudeHookEvent(hookEventName: .userPromptSubmit, sessionID: "ext-bg", transcriptPath: nil, cwd: nil, reason: nil, toolName: nil, rawJSON: "{}")
        )
        XCTAssertEqual(coordinator.statusStore.status(for: session.id), .working)

        // Attach-PTY geht zu — Agent arbeitet weiter.
        coordinator.sessionTerminated(sessionID: session.id, exitCode: 0)
        XCTAssertEqual(coordinator.statusStore.status(for: session.id), .working, "Attach-Exit ist kein Prozessende des BG-Agenten")

        // Das echte Ende meldet der SessionEnd-Hook.
        var end = ClaudeHookEvent(hookEventName: .sessionEnd, sessionID: "ext-bg", transcriptPath: nil, cwd: nil, reason: nil, toolName: nil, rawJSON: "{}")
        end.reason = "other"
        coordinator.handleHookEvent(localID: session.id, event: end)
        XCTAssertEqual(coordinator.statusStore.status(for: session.id), .stopped)
    }

    // MARK: Subagent-Jobs (state.json → statusStore)

    func testSubagentJobStatusMapsAllPhases() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .spawning)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .running)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .done)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .idle)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .failed)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .errored)

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .stopped)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .stopped)
    }

    func testSubagentJobTakenOverClearsStatus() throws {
        let (coordinator, sessionID, _, _, _) = try makeCoordinator()

        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .running)
        XCTAssertEqual(coordinator.statusStore.status(for: sessionID), .working)

        // Übernahme: der Job-Status verschwindet — ab jetzt schreibt nur
        // noch der normale PTY-Pfad in den Store.
        coordinator.updateSubagentJobStatus(sessionID: sessionID, state: .takenOver)
        XCTAssertNil(coordinator.statusStore.status(for: sessionID))
    }
}
