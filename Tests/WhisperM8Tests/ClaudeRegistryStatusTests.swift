import XCTest
@testable import WhisperM8

/// Claudes Registry als Statusquelle (Plan claude-status-aus-registry.md,
/// S2–S4): Reducer, Coordinator-Gating, Quelle, CLI-Vorrang, Hook-Satz.
@MainActor
final class ClaudeRegistryStatusTests: XCTestCase {
    // MARK: Reducer

    private func reduce(_ state: AgentSessionLifecycleState, _ observation: ClaudeRegistryObservation)
        -> AgentSessionStateMachine.Transition {
        AgentSessionStateMachine.reduce(state: state, signal: .registryStatus(observation))
    }

    func testReducerTransitions() {
        XCTAssertEqual(reduce(.ready, .busy), .init(state: .working))
        XCTAssertEqual(reduce(.working, .idle(interrupted: false)),
                       .init(state: .turnDone, effects: [.turnCompleted]))
        // Abbruch: kein „fertig“, keine Queue-Zustellung.
        XCTAssertEqual(reduce(.working, .idle(interrupted: true)), .init(state: .ready))
        // Erste Sicht nach App-Start erzeugt kein Turn-Ende.
        XCTAssertEqual(reduce(.created, .idle(interrupted: false)), .init(state: .ready))
        XCTAssertEqual(reduce(.launching, .idle(interrupted: false)), .init(state: .ready))
        XCTAssertEqual(reduce(.turnDone, .idle(interrupted: false)), .init(state: .turnDone))
        // Dialog weggeklickt → bereit, kein Turn-Ende.
        XCTAssertEqual(reduce(.awaitingInput(.question), .idle(interrupted: false)), .init(state: .ready))
    }

    func testReducerWaitingFiresOnceAndRefinesSilently() {
        XCTAssertEqual(reduce(.working, .waiting(.permission)),
                       .init(state: .awaitingInput(.permission), effects: [.inputRequested(.permission)]))
        XCTAssertEqual(reduce(.awaitingInput(.permission), .waiting(.permission)),
                       .init(state: .awaitingInput(.permission)))
        XCTAssertEqual(reduce(.awaitingInput(.permission), .waiting(.planApproval)),
                       .init(state: .awaitingInput(.planApproval)))
    }

    func testReducerRevivesStoppedSessionOnLiveRecord() {
        XCTAssertEqual(reduce(.stopped, .busy), .init(state: .working))
        XCTAssertEqual(reduce(.errored, .idle(interrupted: false)), .init(state: .ready))
    }

    func testAwaitingKindFromWaitingForAndDetail() {
        typealias C = AgentSessionStatusCoordinator
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "input needed", detail: .question("Rot?")), .question)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "permission prompt",
                                              detail: .tool(name: "ExitPlanMode", argument: nil)), .planApproval)
        // LR-AK-036: das letzte Tool kann laengst abgeschlossen sein — `input needed` gewinnt.
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "input needed",
                                              detail: .tool(name: "Bash", argument: "ls")), .question)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "permission prompt",
                                              detail: .tool(name: "Bash", argument: "ls")), .permission)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "input needed", detail: nil), .question)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "permission prompt", detail: .reply("ok")), .permission)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: nil, detail: nil), .permission)
        // WM8-66: Ein altes Frage-Detail im Tail macht eine neue Freigabe nie zur Frage.
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: "permission prompt", detail: .question("Rot?")), .permission)
        XCTAssertEqual(C.registryAwaitingKind(waitingFor: nil, detail: .question("Rot?")), .question)
    }

    // MARK: Coordinator

    private final class PosterSpy: AgentUserNotificationPosting {
        var posted: [AgentSessionUserNotification] = []
        func post(_ notification: AgentSessionUserNotification) { posted.append(notification) }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("registry-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private struct Fixture {
        var coordinator: AgentSessionStatusCoordinator
        var store: AgentSessionStore
        var sessionID: UUID
        var poster: PosterSpy
        var sounds: [String] { soundBox.played }
        var soundBox: SoundBox
        var registryEnabled: FlagBox
    }

    final class SoundBox { var played: [String] = [] }
    final class FlagBox { var value = true }

    private func makeFixture(background: Bool = false) throws -> Fixture {
        let store = AgentSessionStore(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let session = try store.createSession(
            provider: .claude, projectPath: tempDir.path, title: "Registry-Chat", initialPrompt: nil)
        try store.updateSession(id: session.id) { session in
            session.externalSessionID = "ext-1"
            if background { session.kind = .backgroundChat }
        }
        let poster = PosterSpy()
        let sounds = SoundBox()
        let flag = FlagBox()
        let coordinator = AgentSessionStatusCoordinator(
            store: store,
            hookBridge: ClaudeHookBridge(paths: ClaudeHookPaths(rootDirectory: tempDir)),
            notificationPoster: poster,
            playSound: { sounds.played.append($0) },
            loadPreferences: {
                AgentStatusPreferences(hooksEnabled: true, stopNotificationEnabled: true,
                                       awaitingNotificationEnabled: true, stopSoundEnabled: true,
                                       stopSoundName: "Glass")
            },
            launchGraceSeconds: 999)
        coordinator.terminalExternalIDUpdater = { _, _ in }
        coordinator.gptModelsFragmentResolver = { _ in nil }
        coordinator.sharedMemoryFragmentResolver = { _, _ in nil }
        coordinator.isRegistryStatusEnabled = { flag.value }
        coordinator.registryRecordLookup = { _ in nil }
        coordinator.foregroundIdentity = { _, _ in (Date(timeIntervalSince1970: 1_791_886_337), "ai2") }
        coordinator.deliverQueued = { _ in }
        coordinator.registryAwaitingNotificationDelay = 0
        coordinator.claudeVersionProvider = { ClaudeCLIVersion(components: [2, 1, 303]) }
        coordinator.hasRunningTerminal = { _ in true }
        // Turn-Ende ohne Warten auf einen Poll (der Watcher liest hier kein Verlauf).
        coordinator.freshTranscriptBeforeTurnEnd = { _, done in done() }
        return Fixture(coordinator: coordinator, store: store, sessionID: session.id,
                       poster: poster, soundBox: sounds, registryEnabled: flag)
    }

    private func record(
        _ status: String, waitingFor: String? = nil, sessionID: String = "ext-1",
        pid: Int32 = 4711, kind: String = "interactive",
        updatedAt: Date = Date(timeIntervalSince1970: 1_792_000_000)
    ) -> ClaudeSessionRecord {
        ClaudeSessionRecord(
            profileName: "ai2", pid: pid, sessionID: sessionID, cwd: nil, kind: kind,
            name: "repo-ab", rawStatus: status, status: ClaudeRegistryStatus(rawValue: status),
            waitingFor: waitingFor, statusUpdatedAt: updatedAt,
            messagingSocketPath: "/tmp/cc-socks/4711.sock",
            procStart: "Tue Oct 13 10:12:17 2026", version: "2.1.302")
    }

    private func hook(_ name: ClaudeHookEvent.EventName, tool: String? = nil) -> ClaudeHookEvent {
        ClaudeHookEvent(hookEventName: name, sessionID: "ext-1", transcriptPath: nil, cwd: nil,
                        reason: nil, toolName: tool, rawJSON: "{}")
    }

    func testRegistryTurnEndAtUsageLimitHasNoSoundOrNotification() throws {
        // WM8-69, Review H2: Am Limit meldet die Registry ein gewöhnliches
        // Turn-Ende; Ton und Meldung entfallen, wenn der Verlauf das Limit zeigt.
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        f.coordinator.handleRegistryRecord(record("busy"))
        try f.store.setUsageLimit(AgentUsageLimit(resetsAt: Date().addingTimeInterval(3600), kind: "five_hour",
                                                  since: nil), for: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertEqual(f.sounds, [])
        XCTAssertTrue(f.poster.posted.isEmpty)
    }

    func testLimitEndingViaTheTranscriptDeliversToSiblingChats() throws {
        // Vic, Auflage 2: Macht Claude im Chat mit der Limit-Zeile von selbst
        // weiter, endet das Limit über den Verlauf; die anderen Chats des Kontos,
        // die es mit aufgehalten hat, bekommen ihr Vorgemerktes.
        let f = try makeFixture()
        let sibling = try f.store.createSession(provider: .claude, projectPath: tempDir.path, title: "Geschwister",
                                                initialPrompt: nil)
        for id in [f.sessionID, sibling.id] {
            try f.store.updateSession(id: id) { $0.claudeProfileName = "RankM8" }
        }
        var delivered: [UUID] = []
        f.coordinator.deliverQueued = { delivered.append($0) }
        try f.store.setUsageLimit(AgentUsageLimit(resetsAt: Date().addingTimeInterval(3600), kind: "five_hour",
                                                  since: nil, account: "RankM8"), for: f.sessionID)
        f.coordinator.handleUsageLimit(sessionID: f.sessionID, limit: nil)
        XCTAssertEqual(delivered, [sibling.id])
        XCTAssertNil(f.store.loadWorkspace().sessions.first(where: { $0.id == f.sessionID })?.usageLimit)
    }

    func testStoredExpiredUsageLimitEndsAfterRestart() throws {
        // Jarvis B: Nach einem Neustart wird der Timer ausdrücklich geplant;
        // ein schon abgelaufenes Limit endet sofort.
        let f = try makeFixture()
        try f.store.setUsageLimit(AgentUsageLimit(resetsAt: Date().addingTimeInterval(-3600), kind: "five_hour",
                                                  since: nil), for: f.sessionID)
        f.coordinator.scheduleStoredUsageLimitEnds()
        let cleared = expectation(description: "Limit aufgehoben")
        Task { @MainActor in
            for _ in 0..<50 {
                if f.store.loadWorkspace().sessions.first(where: { $0.id == f.sessionID })?.usageLimit == nil {
                    cleared.fulfill(); return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        wait(for: [cleared], timeout: 3)
    }

    func testRegistryDrivesStatusAndTurnEndEffects() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertTrue(f.poster.posted.isEmpty, "erste Sicht ist kein Turn-Ende")

        f.coordinator.handleRegistryRecord(record("busy"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
        f.coordinator.handleRegistryRecord(record("shell"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertEqual(f.sounds, ["Glass"])
        XCTAssertEqual(f.poster.posted.count, 1)
    }

    /// Neustart ohne Chatverlust: Ein übernommener Chat bleibt bis zum ersten
    /// echten Signal im Startzustand (WM8-97, Anzeige wie „ruht“); der erste
    /// Registry-Eintrag ist kein Turn-Ende.
    func testAdoptedChatWaitsForEvidenceAndReportsNoTurnEndOnFirstSight() throws {
        let f = try makeFixture()
        f.coordinator.sessionAdopted(sessionID: f.sessionID)
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle, "Anzeige wie „ruht“")
        XCTAssertEqual(f.coordinator.lifecycleState(for: f.sessionID), .launching, "noch ohne Beleg")
        f.coordinator.handleRegistryRecord(record("busy"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
        XCTAssertTrue(f.poster.posted.isEmpty, "mitten im Turn übernommen: keine Meldung")
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertEqual(f.poster.posted.count, 1, "das echte Turn-Ende nach der Übernahme meldet einmal")
    }

    /// Bindungs-Befund, Punkt c: Eine zurückgestellte ID übersteht die
    /// Übergabe über das Manifest und wird in der neuen App mit dem ersten
    /// echten Turn gebunden, wie vorher.
    func testPendingBindingSurvivesHandoverAndBindsOnFirstTurn() throws {
        let f = try makeFixture()
        f.registryEnabled.value = true
        f.coordinator.sessionAdopted(sessionID: f.sessionID)
        XCTAssertEqual(f.coordinator.pendingBinding(for: f.sessionID),
                       .init(pendingExternalID: nil, forkExternalIDs: []))

        // Neue App: Zustand aus dem Manifest, dann meldet Claude die neue ID busy.
        f.coordinator.restorePendingBinding(.init(pendingExternalID: "ext-2", forkExternalIDs: ["fork-1"]),
                                            for: f.sessionID)
        XCTAssertEqual(f.coordinator.pendingBinding(for: f.sessionID),
                       .init(pendingExternalID: "ext-2", forkExternalIDs: ["fork-1"]))
        f.coordinator.handleRegistryRecord(record("busy", sessionID: "ext-2"))
        XCTAssertEqual(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }?.externalSessionID, "ext-2",
                       "zurückgestellte ID beim ersten Turn gebunden")
        XCTAssertNil(f.coordinator.pendingBinding(for: f.sessionID).pendingExternalID)
        XCTAssertEqual(f.coordinator.pendingBinding(for: f.sessionID).forkExternalIDs, ["fork-1"])
    }

    /// Bindungs-Befund, Punkt d: Nach der Übernahme gilt der Registry-Eintrag
    /// des eigenen Prozesses. Läuft die gespeicherte ID in einem fremden
    /// Prozess (Altlast), wird sofort umgebunden.
    func testAdoptedChatIsRebindWhenStoredIDRunsElsewhere() throws {
        let f = try makeFixture()
        f.registryEnabled.value = true
        f.coordinator.terminalProcessID = { _ in 4711 }
        f.coordinator.foregroundRecordsLookup = { id in
            id == "ext-1" ? [self.record("busy", sessionID: "ext-1", pid: 999)] : []
        }
        f.coordinator.sessionAdopted(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle", sessionID: "ext-9", pid: 4711))
        XCTAssertEqual(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }?.externalSessionID, "ext-9")
    }

    /// Ohne fremden Prozess ist die neue ID wie nach `/clear` zurückgestellt
    /// und bindet erst mit dem ersten echten Turn.
    func testAdoptedChatPostponesNewIDUntilFirstTurn() throws {
        let f = try makeFixture()
        f.registryEnabled.value = true
        f.coordinator.terminalProcessID = { _ in 4711 }
        f.coordinator.foregroundRecordsLookup = { _ in [] }
        f.coordinator.sessionAdopted(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle", sessionID: "ext-9", pid: 4711))
        XCTAssertEqual(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }?.externalSessionID, "ext-1")
        XCTAssertEqual(f.coordinator.pendingBinding(for: f.sessionID).pendingExternalID, "ext-9")
        f.coordinator.handleRegistryRecord(record("busy", sessionID: "ext-9", pid: 4711))
        XCTAssertEqual(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }?.externalSessionID, "ext-9")
    }

    /// Nicht übernommene Chats bleiben beim bisherigen Weg.
    func testNotAdoptedChatIsNotReconciled() throws {
        let f = try makeFixture()
        f.registryEnabled.value = true
        f.coordinator.terminalProcessID = { _ in 4711 }
        f.coordinator.foregroundRecordsLookup = { _ in [self.record("busy", sessionID: "ext-1", pid: 999)] }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle", sessionID: "ext-9", pid: 4711))
        XCTAssertEqual(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }?.externalSessionID, "ext-1")
    }

    func testHandoverManifestCarriesPendingBinding() throws {
        var manifest = HandoverManifest(chatID: UUID().uuidString, kind: "claude", pid: 1, cols: 80, rows: 24,
                                        sendsInterruptOnStop: true)
        manifest.pendingExternalSessionID = "ext-2"
        manifest.forkExternalSessionIDs = ["fork-1"]
        let wire = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(wire.pendingExternalSessionID, "ext-2")
        XCTAssertEqual(wire.forkExternalSessionIDs, ["fork-1"])
        // Ein Manifest ohne die Felder (älterer Stand) bleibt lesbar.
        let old = #"{"chatID":"a","kind":"claude","pid":1,"cols":80,"rows":24,"sendsInterruptOnStop":true}"#
        XCTAssertNil(try JSONDecoder().decode(HandoverManifest.self, from: Data(old.utf8)).pendingExternalSessionID)
    }

    // MARK: Zuordnung über die PID (Folgepunkt f zum Bindungs-Befund 13.11.2026)

    /// Zwei Chats tragen nach einer Fehlbindung dieselbe ID. Der Eintrag gehört
    /// dem, dessen Prozess ihn schreibt — früher bekam ihn der erste Treffer.
    func testRecordGoesToTheChatWhoseProcessWritesIt() throws {
        let f = try makeFixture()
        let second = try f.store.createSession(
            provider: .claude, projectPath: tempDir.path, title: "zweiter Chat", initialPrompt: nil)
        try f.store.updateSession(id: second.id) { $0.externalSessionID = "ext-1" }
        f.coordinator.terminalProcessID = { $0 == second.id ? 200 : 100 }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.sessionLaunched(sessionID: second.id)

        f.coordinator.handleRegistryRecord(record("busy", pid: 200))

        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(second.id))
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertEqual(f.coordinator.statusStore.status(for: second.id), .working)
        XCTAssertNotEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)

        // Beide live: Das Ende eines Prozesses trifft nur seinen Chat.
        f.coordinator.handleRegistryRecord(record("idle", pid: 100))
        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(f.sessionID))
        f.coordinator.handleRegistryRecordRemoved(record("busy", pid: 200))
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(second.id))
        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(f.sessionID), "der andere bleibt live")
    }

    /// Echter Workspace-Fall: Der erste Chat mit der ID ist ein Doppel-Eintrag
    /// ohne Terminal, der zweite läuft. Früher landete der Eintrag beim ersten
    /// und wurde verworfen — der laufende Chat bekam nie Registry-Status.
    func testDuplicateWithoutTerminalDoesNotSwallowTheRecord() throws {
        let f = try makeFixture()
        let running = try f.store.createSession(
            provider: .claude, projectPath: tempDir.path, title: "läuft", initialPrompt: nil)
        try f.store.updateSession(id: running.id) { $0.externalSessionID = "ext-1" }
        f.coordinator.hasRunningTerminal = { $0 == running.id }
        f.coordinator.terminalProcessID = { $0 == running.id ? 200 : nil }
        f.coordinator.sessionLaunched(sessionID: running.id)

        f.coordinator.handleRegistryRecord(record("busy", pid: 200))
        XCTAssertEqual(f.coordinator.statusStore.status(for: running.id), .working)

        // Ein Eintrag eines fremden Prozesses landet beim Doppel und wird verworfen.
        f.coordinator.handleRegistryRecord(record("idle", pid: 999))
        XCTAssertEqual(f.coordinator.statusStore.status(for: running.id), .working)
    }

    /// Tab-Neustart mit Doppel: Das Ende des alten Prozesses setzt den Chat nicht zurück.
    func testEndOfOldProcessWithDuplicateKeepsChatLive() throws {
        let f = try makeFixture()
        let twin = try f.store.createSession(
            provider: .claude, projectPath: tempDir.path, title: "Doppel", initialPrompt: nil)
        try f.store.updateSession(id: twin.id) { $0.externalSessionID = "ext-1" }
        var pid: Int32 = 100
        f.coordinator.hasRunningTerminal = { $0 == f.sessionID }
        f.coordinator.terminalProcessID = { $0 == f.sessionID ? pid : nil }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle", pid: 100))
        pid = 200 // neuer Prozess nach dem Neustart
        f.coordinator.handleRegistryRecord(record("busy", pid: 200))

        f.coordinator.handleRegistryRecordRemoved(record("idle", pid: 100))

        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
    }

    func testSameSessionIDIgnoresCaseOnlyForLetters() {
        typealias C = AgentSessionStatusCoordinator
        XCTAssertTrue(C.sameSessionID("1f353dce-783f", "1f353dce-783f"))
        XCTAssertTrue(C.sameSessionID("1F353DCE-783F", "1f353dce-783f"))
        XCTAssertFalse(C.sameSessionID("1f353dce-783f", "1f353dce-783e"))
        XCTAssertFalse(C.sameSessionID("abc", "abcd"))
        XCTAssertFalse(C.sameSessionID("a-b", "a\rb"), "0x2D und 0x0D unterscheiden sich nur im Bit 0x20")
        XCTAssertFalse(C.sameSessionID("@", "`"), "kein Buchstabe")
        XCTAssertTrue(C.sameSessionID("", ""))
    }

    func testRegistryOwnerFallsBackToFirstChatWithTheID() {
        typealias C = AgentSessionStatusCoordinator
        let project = UUID()
        let first = AgentChatSession(provider: .claude, projectID: project, externalSessionID: "ext-1", title: "a")
        let second = AgentChatSession(provider: .claude, projectID: project, externalSessionID: "ext-1", title: "b")
        let background = AgentChatSession(provider: .claude, projectID: project, externalSessionID: "ext-1",
                                          title: "bg", kind: .backgroundChat)
        let sessions = [background, first, second]
        XCTAssertEqual(C.registryOwner(of: record("idle", pid: 200), sessions: sessions,
                                       processID: { $0 == second.id ? 200 : nil }), second.id)
        XCTAssertEqual(C.registryOwner(of: record("idle", pid: 999), sessions: sessions,
                                       processID: { _ in nil }), first.id, "ohne bekannte PIDs wie bisher")
        XCTAssertNil(C.registryOwner(of: record("idle", pid: 999), sessions: sessions,
                                     processID: { $0 == first.id ? 100 : 200 }),
                     "beide laufen mit anderer PID: der Prozess gehört keinem")
        XCTAssertEqual(C.registryOwner(of: record("idle", pid: 999), sessions: [first],
                                       processID: { _ in 1 }), first.id, "ein Kandidat: unverändert")
        XCTAssertNil(C.registryOwner(of: record("idle", sessionID: "fremd"), sessions: sessions, processID: { _ in nil }))

        // Groß/Klein nur, wenn exakt nichts passt.
        let upper = AgentChatSession(provider: .claude, projectID: project, externalSessionID: "EXT-1", title: "gross")
        XCTAssertEqual(C.registryOwner(of: record("idle", pid: 999), sessions: [upper], processID: { _ in nil }), upper.id)
        XCTAssertEqual(C.registryOwner(of: record("idle", pid: 999), sessions: [upper, first], processID: { _ in 1 }),
                       first.id, "exakter Treffer geht vor, auch mit fremder PID")
    }

    func testHooksAndTranscriptNoLongerDriveRegistryLiveSession() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        // Stop-Hook würde früher „fertig“ melden — jetzt zählt nur Claude.
        f.coordinator.handleHookEvent(localID: f.sessionID, event: hook(.stop))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
        XCTAssertTrue(f.poster.posted.isEmpty)
        f.coordinator.handleTranscriptDecision(
            sessionID: f.sessionID,
            decision: .init(status: .idle, turnFinished: false, turnAborted: true))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
    }

    func testInterruptMarkSuppressesTurnCompleted() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.suspectTurnAborted(f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertTrue(f.poster.posted.isEmpty)
        XCTAssertTrue(f.sounds.isEmpty)
        // Der Merker ist verbraucht: der nächste Turn meldet wieder „fertig“.
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.poster.posted.count, 1)
    }

    /// LR-AK-034: ESC kurz vor dem echten Turn-Ende — ohne Abbruch-Marker im
    /// Transcript ist das „idle“ ein normales Fertig (Meldung, Queue).
    func testUnconfirmedInterruptMarkDoesNotSwallowTurnEnd() throws {
        let f = try makeFixture()
        f.coordinator.interruptConfirmationOverride = { _ in false }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.suspectTurnAborted(f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.poster.posted.count, 1, "echtes Turn-Ende wird gemeldet")
    }

    func testTranscriptTailInterruptDetection() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try #"{"type":"assistant","message":{}}"# .appending("\n")
            .appending(#"{"type":"user","message":{"content":"[Request interrupted by user]"}}"#).appending("\n")
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentSessionStatusCoordinator.transcriptTailShowsInterrupt(url: url), true)
        try #"{"type":"user","message":{"content":"[Request interrupted by user]"}}"# .appending("\n")
            .appending(#"{"type":"assistant","message":{}}"#).appending("\n")
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentSessionStatusCoordinator.transcriptTailShowsInterrupt(url: url), false)
    }

    func testNewTurnClearsStaleInterruptMark() throws {
        let f = try makeFixture()
        let clock = Date(timeIntervalSince1970: 1_792_000_000)
        f.coordinator.now = { clock }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        f.coordinator.suspectTurnAborted(f.sessionID) // ESC im Leerlauf
        f.coordinator.handleRegistryRecord(record("busy", updatedAt: clock.addingTimeInterval(3)))
        f.coordinator.handleRegistryRecord(record("idle", updatedAt: clock.addingTimeInterval(9)))
        XCTAssertEqual(f.poster.posted.count, 1)
    }

    func testInterruptRightAfterSendSurvivesLateBusyEvent() throws {
        // Prompt geschickt, sofort ESC — Claudes busy-Eintrag (geschrieben vor
        // dem ESC) kommt erst danach an und darf den Merker nicht löschen.
        let f = try makeFixture()
        let clock = Date(timeIntervalSince1970: 1_792_000_000)
        f.coordinator.now = { clock }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle", updatedAt: clock.addingTimeInterval(-10)))
        f.coordinator.suspectTurnAborted(f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy", updatedAt: clock.addingTimeInterval(-0.5)))
        f.coordinator.handleRegistryRecord(record("idle", updatedAt: clock.addingTimeInterval(0.5)))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .idle)
        XCTAssertTrue(f.poster.posted.isEmpty, "Abbruch ist kein „fertig“")
        XCTAssertTrue(f.sounds.isEmpty)
    }

    func testWaitingUsesTranscriptDetailForKind() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.handleRegistryRecord(record("waiting", waitingFor: "permission prompt"))
        XCTAssertEqual(f.coordinator.lifecycleState(for: f.sessionID), .awaitingInput(.permission))
        // Tail kommt nach der Registry → Art wird nachgezogen.
        f.coordinator.handleTranscriptActivity(
            sessionID: f.sessionID, activity: AgentSessionActivity(detail: .tool(name: "ExitPlanMode", argument: nil)))
        XCTAssertEqual(f.coordinator.lifecycleState(for: f.sessionID), .awaitingInput(.planApproval))
        XCTAssertEqual(f.poster.posted.count, 1, "Rückfrage-Meldung nur einmal")
    }

    func testInputRequestedNotificationWaitsForTailAndUsesRefinedKind() async throws {
        let f = try makeFixture()
        f.coordinator.registryAwaitingNotificationDelay = 0.05
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.handleRegistryRecord(record("waiting", waitingFor: "permission prompt"))
        XCTAssertTrue(f.poster.posted.isEmpty, "Meldung wartet auf den Transcript-Tail")
        f.coordinator.handleTranscriptActivity(
            sessionID: f.sessionID, activity: AgentSessionActivity(detail: .tool(name: "ExitPlanMode", argument: nil)))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(f.poster.posted.count, 1)
        XCTAssertEqual(f.poster.posted.first?.kind, .inputRequested(.planApproval))
    }

    func testPermissionToolNameComesFromTail() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleTranscriptActivity(
            sessionID: f.sessionID, activity: AgentSessionActivity(detail: .tool(name: "Bash", argument: "rm x")))
        f.coordinator.handleRegistryRecord(record("waiting", waitingFor: "permission prompt"))
        XCTAssertEqual(f.coordinator.lifecycleState(for: f.sessionID), .awaitingInput(.permission))
        XCTAssertEqual(f.coordinator.activityStore.activity(for: f.sessionID)?.awaitingToolName, "Bash")
    }

    func testKillSwitchOffIgnoresRegistry() throws {
        let off = try makeFixture()
        off.registryEnabled.value = false
        off.coordinator.handleRegistryRecord(record("busy"))
        XCTAssertFalse(off.coordinator.registryLiveSessions.contains(off.sessionID))
    }

    func testBackgroundAndUnknownSessionsAreIgnored() throws {
        let bg = try makeFixture(background: true)
        bg.coordinator.handleRegistryRecord(record("busy"))
        XCTAssertFalse(bg.coordinator.registryLiveSessions.contains(bg.sessionID))
        bg.coordinator.handleRegistryRecord(record("busy", sessionID: "fremd"))
        XCTAssertTrue(bg.coordinator.registryLiveSessions.isEmpty)
    }

    func testTerminationEndsRegistryLiveAndIgnoresLateEvents() throws {
        let f = try makeFixture()
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.sessionTerminated(sessionID: f.sessionID, exitCode: 0)
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(f.sessionID))
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .stopped)
    }

    func testRemovedRecordFallsBackToOldPath() throws {
        let f = try makeFixture()
        f.coordinator.handleRegistryRecord(record("idle"))
        f.coordinator.handleRegistryRecordRemoved(record("idle"))
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(f.sessionID))
    }

    func testEndOfOldProcessKeepsResumedChatRegistryLive() throws {
        let f = try makeFixture()
        f.coordinator.handleRegistryRecord(record("idle", pid: 4711))
        f.coordinator.handleRegistryRecord(record("busy", pid: 4712)) // Resume, neuer Prozess
        f.coordinator.handleRegistryRecordRemoved(record("idle", pid: 4711))
        XCTAssertTrue(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
    }

    func testClearBindsNewSessionIDOnFirstRegistryTurn() throws {
        // `/clear`: gleicher Prozess, neue Session-ID ohne Transcript — die
        // Bindung wird zurückgestellt; kein Turn-Hook mehr, der sie auflöst.
        let f = try makeFixture()
        f.coordinator.transcriptExistsOverride = { _, ext, _ in ext == "ext-1" }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("idle"))
        var clear = hook(.sessionStart)
        clear.sessionID = "ext-2"
        clear.source = "clear"
        f.coordinator.handleHookEvent(localID: f.sessionID, event: clear)
        f.coordinator.handleRegistryRecord(record("idle", sessionID: "ext-2"))
        XCTAssertEqual(try currentExternalID(f), "ext-1", "ohne Turn bleibt die alte ID")

        f.coordinator.handleRegistryRecord(record("busy", sessionID: "ext-2"))
        XCTAssertEqual(try currentExternalID(f), "ext-2")
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .working)
        f.coordinator.handleRegistryRecord(record("idle", sessionID: "ext-2"))
        XCTAssertEqual(f.poster.posted.count, 1, "Turn-Ende nach /clear meldet „fertig“")
    }

    private func currentExternalID(_ f: Fixture) throws -> String? {
        try XCTUnwrap(f.store.loadWorkspace().sessions.first { $0.id == f.sessionID }).externalSessionID
    }

    func testRecordWithoutOwnTerminalIsIgnored() throws {
        // Dieselbe Session läuft in einem fremden Terminal (`claude --resume`).
        let f = try makeFixture()
        f.coordinator.hasRunningTerminal = { _ in false }
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.handleRegistryRecord(record("idle"))
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertTrue(f.poster.posted.isEmpty)
        XCTAssertTrue(f.sounds.isEmpty)
    }

    func testBackgroundRecordNeverRevivesStoppedChat() throws {
        // `/background`: Die Session läuft beim Supervisor mit derselben ID
        // weiter, der PTY-Chat ist beendet.
        let f = try makeFixture()
        var clock = Date(timeIntervalSince1970: 1_792_000_000)
        f.coordinator.now = { clock }
        f.coordinator.sessionLaunched(sessionID: f.sessionID)
        f.coordinator.handleRegistryRecord(record("busy"))
        f.coordinator.sessionTerminated(sessionID: f.sessionID, exitCode: 0)
        clock = clock.addingTimeInterval(30)
        f.coordinator.handleRegistryRecord(record("busy", pid: 5000, kind: "bg"))
        f.coordinator.handleRegistryRecord(record("idle", pid: 5000, kind: "bg"))
        XCTAssertEqual(f.coordinator.statusStore.status(for: f.sessionID), .stopped)
        XCTAssertFalse(f.coordinator.registryLiveSessions.contains(f.sessionID))
        XCTAssertTrue(f.poster.posted.isEmpty)
    }

    // MARK: S4 — Hook-Satz

    func testReducedHookSetKeepsBindingOnly() throws {
        let settings = ClaudeHookSettingsBuilder.makeSettings(
            eventFilePath: "/tmp/events.jsonl",
            eventNames: ClaudeHookSettingsBuilder.registryModeEventNames)
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: Any])
        // TaskCreated/TaskCompleted: selten, nur für den Ordner der Task-Liste.
        XCTAssertEqual(Set(hooks.keys), ["SessionStart", "SessionEnd", "TaskCreated", "TaskCompleted"])
        XCTAssertTrue(AgentSessionStatusCoordinator.usesReducedHooks(registryEnabled: true, isBackground: false))
        XCTAssertFalse(AgentSessionStatusCoordinator.usesReducedHooks(registryEnabled: true, isBackground: true))
        XCTAssertFalse(AgentSessionStatusCoordinator.usesReducedHooks(registryEnabled: false, isBackground: false))
    }

    func testPrepareLaunchWritesReducedHooksAndSessionStartIsNotHookLive() throws {
        let f = try makeFixture()
        let prep = f.coordinator.prepareLaunchSettings(localSessionID: f.sessionID)
        let path = try XCTUnwrap(prep.settingsFilePath)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        XCTAssertNil(hooks["PreToolUse"])
        XCTAssertNil(hooks["Stop"])
        XCTAssertNil(hooks["UserPromptSubmit"], "kein Prompt-Hook mehr im reduzierten Satz")
        XCTAssertNotNil(hooks["SessionStart"])
        XCTAssertTrue(f.coordinator.reducedHookSessions.contains(f.sessionID))

        // Kill-Switch aus → voller Satz.
        f.registryEnabled.value = false
        let full = f.coordinator.prepareLaunchSettings(localSessionID: f.sessionID)
        let fullJSON = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(full.settingsFilePath)))) as? [String: Any])
        XCTAssertNotNil((fullJSON["hooks"] as? [String: Any])?["PreToolUse"])
        XCTAssertFalse(f.coordinator.reducedHookSessions.contains(f.sessionID))
    }

    func testOldOrUnknownClaudeVersionGetsFullHookSet() throws {
        for version in [ClaudeCLIVersion(components: [2, 1, 250]), nil] {
            let f = try makeFixture()
            f.coordinator.claudeVersionProvider = { version }
            let prep = f.coordinator.prepareLaunchSettings(localSessionID: f.sessionID)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(
                with: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(prep.settingsFilePath)))) as? [String: Any])
            let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
            XCTAssertNotNil(hooks["PreToolUse"], "ohne Registry-Version voller Satz")
            XCTAssertNotNil(hooks["PermissionRequest"])
            XCTAssertFalse(f.coordinator.reducedHookSessions.contains(f.sessionID))
        }
    }

    func testClaudeVersionParsingAndGate() {
        XCTAssertEqual(ClaudeCLIVersion(parsing: "2.1.303 (Claude Code)")?.components, [2, 1, 303])
        XCTAssertNil(ClaudeCLIVersion(parsing: "kaputt"))
        XCTAssertTrue(ClaudeCLIVersion.supportsRegistry(ClaudeCLIVersion(parsing: "2.1.302")))
        XCTAssertTrue(ClaudeCLIVersion.supportsRegistry(ClaudeCLIVersion(parsing: "2.2.0")))
        XCTAssertTrue(ClaudeCLIVersion.supportsRegistry(ClaudeCLIVersion(parsing: "3.0")))
        XCTAssertFalse(ClaudeCLIVersion.supportsRegistry(ClaudeCLIVersion(parsing: "2.1.301")))
        XCTAssertFalse(ClaudeCLIVersion.supportsRegistry(nil))
    }

    // MARK: Quelle

    func testSourceDiffsScansAndReportsRemovals() {
        let source = ClaudeRegistryStatusSource(rootsProvider: { [] }, isAlive: { _, _ in true })
        var changed: [String] = []
        var removed: [String] = []
        source.onRecord = { changed.append("\($0.sessionID):\($0.rawStatus ?? "-")") }
        source.onRemoved = { removed.append($0.sessionID) }
        source.apply(scanned: [record("busy")])
        source.apply(scanned: [record("busy")])
        XCTAssertEqual(changed, ["ext-1:busy"], "unveränderter Eintrag meldet nichts")
        source.apply(pid: 4711, record: record("idle"))
        XCTAssertEqual(changed.last, "ext-1:idle")
        source.apply(scanned: [], startedAt: Date().addingTimeInterval(60))
        XCTAssertEqual(removed, ["ext-1"])
        XCTAssertNil(source.record(forExternalSessionID: "ext-1"))
    }

    func testOlderScanNeverOverridesNewerFileEvent() {
        let source = ClaudeRegistryStatusSource(rootsProvider: { [] }, isAlive: { _, _ in true })
        var clock = Date(timeIntervalSince1970: 1000)
        source.now = { clock }
        var removed: [String] = []
        source.onRemoved = { removed.append($0.sessionID) }
        let scanStart = clock
        clock = clock.addingTimeInterval(1)
        source.apply(pid: 4711, record: record("busy"))   // Ereignis nach Scan-Beginn
        source.apply(scanned: [], startedAt: scanStart)     // Scan sah die Datei noch nicht
        XCTAssertTrue(removed.isEmpty)
        source.apply(scanned: [record("idle")], startedAt: scanStart)
        XCTAssertEqual(source.recordsByPID[4711]?.status, .busy, "älterer Scan überschreibt nicht")
        // Ein späterer Scan darf wieder entfernen.
        source.apply(scanned: [], startedAt: clock.addingTimeInterval(1))
        XCTAssertEqual(removed, ["ext-1"])
    }

    func testScanBeforeDeletionNeverRevivesEndedProcess() {
        // Scan liest die Datei, Claude beendet sich und löscht sie, das
        // Lösch-Ereignis kommt vor dem Scan-Ergebnis an.
        let source = ClaudeRegistryStatusSource(rootsProvider: { [] }, isAlive: { _, _ in true })
        var clock = Date(timeIntervalSince1970: 1000)
        source.now = { clock }
        var changed = 0
        var removed = 0
        source.onRecord = { _ in changed += 1 }
        source.onRemoved = { _ in removed += 1 }
        source.apply(pid: 4711, record: record("busy"))
        clock = clock.addingTimeInterval(1)
        let scanStart = clock
        clock = clock.addingTimeInterval(1)
        source.apply(pid: 4711, record: nil)
        source.apply(scanned: [record("idle")], startedAt: scanStart)
        XCTAssertNil(source.recordsByPID[4711], "toter Eintrag kommt nicht zurück")
        XCTAssertEqual(changed, 1)
        XCTAssertEqual(removed, 1)
        // Ein Scan nach dem Löschen sieht die Wahrheit; der Grabstein ist weg.
        source.apply(scanned: [], startedAt: clock.addingTimeInterval(1))
        XCTAssertEqual(removed, 1)
        source.apply(scanned: [record("busy")], startedAt: clock.addingTimeInterval(2))
        XCTAssertEqual(source.recordsByPID[4711]?.status, .busy, "neuer Prozess mit gleicher PID")
    }

    func testRescanWatchesSessionsFolderCreatedLater() async throws {
        let root = ClaudeSessionRegistry.Root(
            profileName: "neu", url: tempDir.appendingPathComponent("neu/sessions", isDirectory: true))
        let source = ClaudeRegistryStatusSource(rootsProvider: { [root] }, isAlive: { _, _ in true })
        await source.rescan()
        XCTAssertTrue(source.watchedPaths.isEmpty)
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        await source.rescan()
        XCTAssertEqual(source.watchedPaths, [root.url.path])
        source.stop()
    }

    func testReadChangeSeparatesUnreadableFromRemoved() throws {
        let file = tempDir.appendingPathComponent("4711.json")
        XCTAssertEqual(ClaudeRegistryStatusSource.readChange(fileURL: file, profileName: "ai2", isAlive: { _, _ in true }),
                       .removed)
        try Data("{\"pid\": 47".utf8).write(to: file) // gerade beschrieben
        XCTAssertEqual(ClaudeRegistryStatusSource.readChange(fileURL: file, profileName: "ai2", isAlive: { _, _ in true }),
                       .unreadable)
        try Data("{\"pid\": 4711, \"sessionId\": \"ext-1\", \"status\": \"idle\"}".utf8).write(to: file)
        XCTAssertEqual(ClaudeRegistryStatusSource.readChange(fileURL: file, profileName: "ai2", isAlive: { _, _ in false }),
                       .removed)
        if case .record(let parsed) = ClaudeRegistryStatusSource.readChange(
            fileURL: file, profileName: "ai2", isAlive: { _, _ in true }) {
            XCTAssertEqual(parsed.status, .idle)
        } else {
            XCTFail("lebender Eintrag erwartet")
        }
    }

    func testScanCostStaysWithinBudget() throws {
        let dir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        for index in 0..<20 {
            let json = "{\"pid\": \(pid), \"sessionId\": \"s\(index)\", \"status\": \"busy\", \"procStart\": \"Sat Oct 17 10:12:17 2026\", \"cwd\": \"/x\", \"name\": \"x-\(index)\"}"
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(100 + index).json"))
        }
        // Wanduhr-Messung: Unter Last (parallele Suiten, Builds) kippte ein
        // einzelner Durchlauf. Das Budget gilt für den besten von mehreren
        // Durchläufen — der misst die Arbeit, nicht die Wartezeit auf eine CPU.
        var bestPerFileMs = Double.infinity
        for _ in 0..<7 {
            let started = Date()
            let records = ClaudeSessionRegistry.scan(roots: [.init(profileName: "main", url: dir)],
                                                     isAlive: ClaudeSessionRegistry.isProcessAlive)
            bestPerFileMs = min(bestPerFileMs, Date().timeIntervalSince(started) * 1000 / 20)
            XCTAssertEqual(records.count, 0, "Startzeit passt nicht → kein lebender Eintrag")
        }
        XCTAssertLessThan(bestPerFileMs, 1, "Budget: < 1 ms pro Datei inkl. sysctl (bester von 7 Durchläufen)")
    }

    // MARK: CLI

    func testProbeOverlayPrefersRegistry() {
        let estimate = ChatsRuntimeInfo(status: .idle, source: "transcriptEstimate", since: nil, revision: 42,
                                        transcriptPath: "/x.jsonl", transcriptSizeBytes: 42, availability: .available)
        let overlaid = ChatsStatusProbe.overlayRegistry(estimate, record: record("busy"))
        XCTAssertEqual(overlaid.status, .working)
        XCTAssertEqual(overlaid.source, "claudeRegistry")
        XCTAssertEqual(overlaid.revision, 42)
        XCTAssertEqual(ChatsStatusProbe.overlayRegistry(estimate, record: nil), estimate)
        XCTAssertEqual(ChatsStatusProbe.overlayRegistry(estimate, record: record("dreaming")), estimate)
        XCTAssertEqual(ChatsStatusProbe.overlayRegistry(estimate, record: record("busy", kind: "bg")), estimate,
                       "bg-Eintrag gehört nicht zum Chat")
    }

    func testRegistryCacheRefreshesAfterMaxAge() {
        var builds = 0
        let cache = ChatsRegistryCache(maxAge: 1) { builds += 1; return [:] }
        let start = Date()
        _ = cache.index(now: start)
        _ = cache.index(now: start.addingTimeInterval(0.5))
        XCTAssertEqual(builds, 1)
        _ = cache.index(now: start.addingTimeInterval(1.5))
        XCTAssertEqual(builds, 2)
    }

    func testEventDirectoryResolvesThroughSymlinkedConfigDir() throws {
        // LR-AK-038: FSEvents meldet den aufgeloesten Pfad, die Roots tragen den Symlink-Pfad.
        let real = tempDir.appendingPathComponent("real-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = tempDir.appendingPathComponent("link-sessions")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let roots = [ClaudeSessionRegistry.Root(profileName: "ai2", url: link)]
        let map = ClaudeRegistryStatusSource.directoryProfileMap(for: roots)
        let eventDir = ClaudeRegistryStatusSource.canonicalPath(real.path)
        XCTAssertNotEqual(eventDir, link.path)
        XCTAssertEqual(ClaudeRegistryStatusSource.profile(forEventDirectory: eventDir, in: map), "ai2")
        XCTAssertEqual(ClaudeRegistryStatusSource.profile(forEventDirectory: link.path, in: map), "ai2")
        XCTAssertNil(ClaudeRegistryStatusSource.profile(forEventDirectory: "/nowhere", in: map))
    }

    // MARK: - ClaudeCLIVersionProbe (LR-AK-035)

    func testVersionProbeNeverBlocksAndRefreshesInBackground() {
        var pending: [@Sendable () -> Void] = []
        var runs = 0
        var clock = Date()
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, ttl: 600, failureTTL: 30,
            versionRunner: { runs += 1; return ClaudeCLIVersion(components: [2, 1, 310]) },
            dispatch: { pending.append($0) },
            now: { clock })
        // Cache-Miss: sofort nil, Messung nur eingereiht (nicht synchron gelaufen).
        XCTAssertNil(probe.installedVersion())
        XCTAssertEqual(runs, 0)
        XCTAssertNil(probe.installedVersion(), "zweiter Abruf startet keine zweite Messung")
        pending.removeFirst()()
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(probe.installedVersion()?.components, [2, 1, 310])
        // Abgelaufen: alter Wert sofort, Erneuerung im Hintergrund.
        clock = clock.addingTimeInterval(601)
        XCTAssertEqual(probe.installedVersion()?.components, [2, 1, 310])
        XCTAssertEqual(pending.count, 1)
    }

    func testVersionProbeCachesFailureOnlyBriefly() {
        var pending: [@Sendable () -> Void] = []
        var clock = Date()
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, ttl: 600, failureTTL: 30,
            versionRunner: { nil }, dispatch: { pending.append($0) }, now: { clock })
        _ = probe.installedVersion()
        pending.removeFirst()()
        XCTAssertNil(probe.installedVersion())
        XCTAssertTrue(pending.isEmpty, "nil innerhalb von 30 s wird nicht neu gemessen")
        clock = clock.addingTimeInterval(31)
        _ = probe.installedVersion()
        XCTAssertEqual(pending.count, 1, "nach 30 s wird das nil-Ergebnis erneuert")
    }

    /// Startrennen (Hook-Analyse 05.11.2026): Chats, die beim App-Start wieder
    /// aufgehen, bekamen ohne bekannte Version den vollen Hook-Satz.
    /// Gemerkter Wert für `/bin/claude` mit Fingerabdruck `fp1`.
    private func remembered(_ components: [Int], fingerprint: String = "fp1") -> String {
        ClaudeCLIVersionProbe.Remembered(
            version: ClaudeCLIVersion(components: components), binaryPath: "/bin/claude",
            fingerprint: fingerprint).encoded
    }

    func testVersionProbeUsesRememberedVersionBeforeFirstProbe() {
        var pending: [@Sendable () -> Void] = []
        var saved: [String] = []
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, ttl: 600, failureTTL: 30,
            versionRunner: { ClaudeCLIVersion(components: [2, 1, 320]) },
            dispatch: { pending.append($0) },
            store: .init(load: { self.remembered([2, 1, 318]) }, save: { saved.append($0) }),
            binaryPath: { "/bin/claude" }, fingerprint: { _ in "fp1" })
        XCTAssertEqual(probe.installedVersion()?.components, [2, 1, 318], "gemerkte Version gilt sofort")
        XCTAssertTrue(ClaudeCLIVersion.supportsRegistry(probe.installedVersion()))
        XCTAssertEqual(pending.count, 1, "der echte Abruf läuft trotzdem gleich an")
        pending.removeFirst()()
        XCTAssertEqual(probe.installedVersion()?.components, [2, 1, 320])
        XCTAssertEqual(saved, [remembered([2, 1, 320])], "eine gelesene Version wird samt Binary gemerkt")
    }

    /// Review H4: Downgrade oder Austausch der Binary — der gemerkte Wert
    /// gehört zu einer anderen Datei und gilt nicht.
    func testRememberedVersionIsIgnoredWhenTheBinaryChanged() {
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, versionRunner: { nil }, dispatch: { _ in },
            store: .init(load: { self.remembered([2, 1, 318]) }, save: { _ in }),
            binaryPath: { "/bin/claude" }, fingerprint: { _ in "fp2" })
        XCTAssertNil(probe.installedVersion(), "voller Hook-Satz bis zum echten Abruf")
    }

    func testLegacyRememberedVersionWithoutBinaryIsIgnored() {
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, versionRunner: { nil }, dispatch: { _ in },
            store: .init(load: { "2.1.318" }, save: { _ in }),
            binaryPath: { "/bin/claude" }, fingerprint: { _ in "fp1" })
        XCTAssertNil(probe.installedVersion())
    }

    func testBinaryFingerprintFollowsSymlinkAndChangesWithTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claude-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let v1 = dir.appendingPathComponent("2.1.318")
        let v2 = dir.appendingPathComponent("2.1.200")
        try Data("neu".utf8).write(to: v1)
        try Data("alt!".utf8).write(to: v2)
        let link = dir.appendingPathComponent("claude")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: v1)

        let before = try XCTUnwrap(ClaudeCLIVersionProbe.binaryFingerprint(path: link.path))
        XCTAssertEqual(ClaudeCLIVersionProbe.binaryFingerprint(path: link.path), before, "stabil")
        XCTAssertTrue(before.hasPrefix(v1.resolvingSymlinksInPath().path))
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: v2)   // Downgrade
        XCTAssertNotEqual(ClaudeCLIVersionProbe.binaryFingerprint(path: link.path), before)
        XCTAssertNil(ClaudeCLIVersionProbe.binaryFingerprint(path: dir.appendingPathComponent("fehlt").path))
    }

    func testRememberedEncodingRoundTrip() {
        let value = ClaudeCLIVersionProbe.Remembered(
            version: ClaudeCLIVersion(components: [2, 1, 318]), binaryPath: "/a b/claude", fingerprint: "/x|1.5|42")
        XCTAssertEqual(ClaudeCLIVersionProbe.Remembered(encoded: value.encoded), value)
        XCTAssertNil(ClaudeCLIVersionProbe.Remembered(encoded: "2.1.318"))
    }

    func testFailedProbeKeepsKnownVersionAndRetriesSoon() {
        var pending: [@Sendable () -> Void] = []
        var saved: [String] = []
        var clock = Date()
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, ttl: 600, failureTTL: 30,
            versionRunner: { nil }, dispatch: { pending.append($0) }, now: { clock },
            store: .init(load: { self.remembered([2, 1, 318]) }, save: { saved.append($0) }),
            binaryPath: { "/bin/claude" }, fingerprint: { _ in "fp1" })
        _ = probe.installedVersion()
        pending.removeFirst()()
        XCTAssertEqual(probe.installedVersion()?.components, [2, 1, 318],
                       "ein Fehlschlag fällt nicht auf den vollen Hook-Satz zurück")
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(saved.isEmpty, "ein Fehlschlag schreibt nichts")
        clock = clock.addingTimeInterval(31)
        _ = probe.installedVersion()
        XCTAssertEqual(pending.count, 1, "nach der kurzen Frist wird erneut gemessen")
    }

    func testUnreadableRememberedVersionIsIgnored() {
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: true, versionRunner: { nil }, dispatch: { _ in },
            store: .init(load: { "kaputt" }, save: { _ in }))
        XCTAssertNil(probe.installedVersion())
    }

    func testVersionStringRoundTrip() {
        let version = ClaudeCLIVersion(components: [2, 1, 318])
        XCTAssertEqual(version.string, "2.1.318")
        XCTAssertEqual(ClaudeCLIVersion(parsing: version.string), version)
    }

    /// Tests und CLI-Prozesse laufen ohne App-Bundle: Sie dürfen die gemerkte
    /// Version der App weder lesen noch überschreiben.
    func testVersionStoreOutsideAppBundleNeitherReadsNorWrites() {
        let key = PreferenceKeys.claudeCLILastKnownVersion
        let before = UserDefaults.standard.object(forKey: key)
        let store = ClaudeCLIVersionProbe.Store.forProcess(isAppBundle: false)
        store.save("9.9.9")
        XCTAssertNil(store.load())
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? String, before as? String)

        var saved: [String] = []
        let probe = ClaudeCLIVersionProbe(
            spawnEnabled: false, versionRunner: { ClaudeCLIVersion(components: [2, 1, 320]) },
            dispatch: { $0() }, store: .init(load: { nil }, save: { saved.append($0) }),
            binaryPath: { "/bin/claude" }, fingerprint: { _ in "fp1" })
        probe.prewarm()
        XCTAssertNil(probe.installedVersion())
        XCTAssertTrue(saved.isEmpty, "ohne Abruf wird nichts gemerkt")
    }

    func testDisabledVersionProbeNeverSpawns() {
        var runs = 0
        let probe = ClaudeCLIVersionProbe(spawnEnabled: false, versionRunner: { runs += 1; return nil },
                                          dispatch: { $0() })
        XCTAssertNil(probe.installedVersion())
        probe.prewarm()
        XCTAssertEqual(runs, 0)
    }
}
