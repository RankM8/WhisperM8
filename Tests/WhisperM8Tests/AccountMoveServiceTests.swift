import Foundation
import XCTest
@testable import WhisperM8

/// Der komplette Umzugspfad ohne UI: Store-Stempel, Transcript-Bewegung,
/// Journal und Rueckgaengig greifen ineinander. Genau diese Verdrahtung waere
/// sonst nur manuell pruefbar.
@MainActor
final class AccountMoveServiceTests: XCTestCase {
    private var home: URL!
    private var storeURL: URL!
    private var journalURL: URL!
    private var profiles: ClaudeAccountProfiles!
    private var store: AgentSessionStore!
    private var service: AccountMoveService!
    private let cwd = "/tmp/whisperm8-service-test"
    /// Spion auf die Scan-Pause (siehe setUp).
    private var scanDepth = 0
    private var maxScanDepth = 0

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperM8ServiceHome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        storeURL = home.appendingPathComponent("AgentSessions.json")
        journalURL = home.appendingPathComponent("account-moves.jsonl")

        profiles = ClaudeAccountProfiles()
        profiles.homeDirectory = home
        try FileManager.default.createDirectory(
            at: profiles.configDir(forProfile: "ai3"), withIntermediateDirectories: true
        )
        store = AgentSessionStore(fileURL: storeURL)

        service = AccountMoveService()
        service.store = store
        service.profiles = profiles
        service.journal = AccountMoveJournal(fileURL: journalURL)
        // Scans NICHT an den echten Coordinator geben: dessen `resumeScans`
        // startet einen Scan gegen die Produktions-Workspace-Datei.
        scanDepth = 0
        maxScanDepth = 0
        service.suspendScans = { [self] in
            scanDepth += 1
            maxScanDepth = max(maxScanDepth, scanDepth)
        }
        service.resumeScans = { [self] in scanDepth -= 1 }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func projectsDir(_ profile: String) -> URL {
        profiles.configDir(forProfile: profile)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(AgentTranscriptLocator.encodeClaudeCwd(cwd), isDirectory: true)
    }

    private func makeSession(externalID: String, profile: String?) throws -> AgentChatSession {
        var session = try store.createSession(
            provider: .claude,
            projectPath: cwd,
            title: "Chat \(externalID)",
            claudeProfile: .explicit(profile)
        )
        session.externalSessionID = externalID
        return try store.upsertSession(session)
    }

    private func writeTranscript(_ id: String, in profile: String) throws {
        let dir = projectsDir(profile)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "verlauf-\(id)".write(
            to: dir.appendingPathComponent("\(id).jsonl"), atomically: true, encoding: .utf8
        )
    }

    private func move(_ session: AgentChatSession, to target: String?) -> AccountMoveService.Move {
        AccountMoveService.Move(
            sessionID: session.id,
            title: session.title,
            externalSessionID: session.externalSessionID,
            cwd: cwd,
            fromProfile: session.claudeProfileName,
            toProfile: target
        )
    }

    private func chatWithOriginal() throws -> AgentChatSession {
        var chat = try makeSession(externalID: "original", profile: nil)
        chat.confirmForegroundSession("selected")
        _ = try store.upsertSession(chat)
        try writeTranscript("original", in: "main")
        try writeTranscript("selected", in: "main")
        return chat
    }

    private func hasFile(_ name: String, _ profile: String) -> Bool {
        FileManager.default.fileExists(atPath: projectsDir(profile).appendingPathComponent(name + ".jsonl").path)
    }

    func testMoveAndUndoLeaveExclusiveOriginalInPlace() throws {
        let chat = try chatWithOriginal()
        let subagents = projectsDir("main").appendingPathComponent("original/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: subagents.appendingPathComponent("job.jsonl"))
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertEqual(result.moved.map(\.sessionID), [chat.id])
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(service.journal.lastBatch().count, 1)
        XCTAssertTrue(hasFile("selected", "ai3"))
        XCTAssertFalse(hasFile("selected", "main"))
        for key in ["original", "original/subagents/job"] {
            XCTAssertTrue(hasFile(key, "main"), key)
            XCTAssertFalse(hasFile(key, "ai3"), key)
        }
        let current = try XCTUnwrap(store.loadWorkspace().sessions.first { $0.id == chat.id })
        XCTAssertEqual(current.originalExternalSessionID, "original")
        XCTAssertEqual(current.confirmedExternalSessionID, "selected")
        XCTAssertEqual(current.claudeProfileName, "ai3")
        let undo = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: { _ in current.externalSessionID })
        XCTAssertEqual(undo.moved.map(\.sessionID), [chat.id])
        for key in ["selected", "original", "original/subagents/job"] {
            XCTAssertTrue(hasFile(key, "main"), key)
            XCTAssertFalse(hasFile(key, "ai3"), key)
        }
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == chat.id }?.claudeProfileName)
    }

    private func originalLocation(_ chat: AgentChatSession) async -> ClaudeExternalIDRecovery.OriginalLocation {
        await ClaudeExternalIDRecovery.originalLocation(for: chat, cwd: cwd, home: home)
    }

    func testReturnAfterMoveUsesOriginalAccountAndPersistsIt() async throws {
        let chat = try chatWithOriginal()
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertEqual(result.moved.count, 1)
        let moved = try XCTUnwrap(store.loadWorkspace().sessions.first { $0.id == chat.id })
        let available = await originalLocation(moved)
        XCTAssertEqual(available, .selectedAvailable)
        try FileManager.default.moveItem(at: projectsDir("ai3").appendingPathComponent("selected.jsonl"),
                                         to: home.appendingPathComponent("saved.jsonl"))
        let location = await originalLocation(moved)
        XCTAssertEqual(location, .found("main"))
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == chat.id }, moved, "Die Suche liest nur")
        guard case .found(let profile) = location else { return XCTFail() }
        XCTAssertTrue(try store.returnToOriginalConversation(moved, profile: profile))
        let disk = AgentWorkspaceRepository(fileURL: storeURL).loadReadOnly()
        let restored = try XCTUnwrap(disk.sessions.first { $0.id == chat.id })
        XCTAssertNil(restored.claudeProfileName)
        XCTAssertEqual(restored.externalSessionID, "original")
        XCTAssertNil(restored.confirmedExternalSessionID)
        XCTAssertEqual(restored.shouldLaunchOnOpen, true)
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertFalse(hasFile("original", "ai3"))
    }

    func testReturnUsesOnlyMatchingProfileAndBuildsResumeInIt() async throws {
        var chat = try makeSession(externalID: "original", profile: "ai3")
        chat.confirmForegroundSession("selected")
        _ = try store.upsertSession(chat)
        try writeTranscript("original", in: "third")
        let lookup = await originalLocation(chat)
        XCTAssertEqual(lookup, .found("third"))
        guard case .found(let profile) = lookup else { return XCTFail() }
        XCTAssertTrue(try store.returnToOriginalConversation(chat, profile: profile))
        let restored = try XCTUnwrap(store.loadWorkspace().sessions.first { $0.id == chat.id })
        XCTAssertEqual(restored.claudeProfileName, "third")
        var builder = AgentCommandBuilder(commandResolver: { _ in "/synthetic/claude" })
        builder.extraArgumentsResolver = { _ in [] }
        builder.gptBackendEnabledResolver = { false }
        builder.claudePluginEnvironmentResolver = { [:] }
        builder.backgroundWorkerResolver = { _, _ in nil }
        builder.runningSessionProcessResolver = { _ in nil }
        let profiles = try XCTUnwrap(profiles)
        builder.claudeProfileEnvironmentResolver = { profiles.environmentOverrides(forProfile: $0) }
        builder.claudeTranscriptLocator = { id, path in profiles.locateTranscript(externalSessionID: id, cwd: path) }
        let project = AgentProject(name: "Test", path: home.path)
        let command = try builder.command(for: restored, project: project)
        XCTAssertEqual(AgentSessionStore.resumedSessionID(in: command.arguments), "original")
        XCTAssertEqual(command.environmentOverrides["CLAUDE_CONFIG_DIR"], profiles.configDir(forProfile: "third").path)
    }

    func testReturnDoesNotGuessBetweenTwoProfilesOrWhenOriginalMissing() async throws {
        var chat = try makeSession(externalID: "original", profile: "ai3")
        chat.confirmForegroundSession("selected")
        _ = try store.upsertSession(chat)
        let missing = await originalLocation(chat)
        XCTAssertEqual(missing, .missing)
        try writeTranscript("original", in: "ai3")
        let unique = await originalLocation(chat)
        XCTAssertEqual(unique, .found("ai3"))
        try writeTranscript("original", in: "main")
        let ambiguous = await originalLocation(chat)
        XCTAssertEqual(ambiguous, .ambiguous)
        XCTAssertNotEqual(ambiguous.message, missing.message)
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == chat.id }, chat)
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertTrue(hasFile("original", "ai3"))
    }

    func testMoveLeavesAnotherChatsOriginalAlone() throws {
        let chat = try chatWithOriginal()
        let owner = try makeSession(externalID: "original", profile: nil)
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertEqual(result.moved.map(\.sessionID), [chat.id])
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertFalse(hasFile("original", "ai3"))
        XCTAssertTrue(hasFile("selected", "ai3"))
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == owner.id }, owner)
    }

    func testMoveIgnoresDuplicateOriginalInTarget() throws {
        let chat = try chatWithOriginal()
        try writeTranscript("original", in: "ai3")
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(result.moved.map(\.sessionID), [chat.id])
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertTrue(hasFile("original", "ai3"))
        XCTAssertTrue(hasFile("selected", "ai3"))
        XCTAssertFalse(hasFile("selected", "main"))
    }

    func testMoveCollisionAtSelectedLeavesOriginalInPlace() throws {
        let chat = try chatWithOriginal()
        try writeTranscript("selected", in: "ai3")
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertFalse(hasFile("original", "ai3"))
        XCTAssertTrue(hasFile("selected", "main"))
    }

    func testMoveDoesNotFetchMissingOriginalFromThirdProfile() throws {
        var chat = try makeSession(externalID: "original", profile: nil)
        chat.confirmForegroundSession("selected")
        _ = try store.upsertSession(chat)
        try writeTranscript("selected", in: "main")
        try writeTranscript("original", in: "third")
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertTrue(hasFile("original", "third"))
        XCTAssertFalse(hasFile("original", "ai3"))
    }

    func testOriginalOwnedByArchivedChatDoesNotMove() throws {
        let chat = try chatWithOriginal()
        let archived = try makeSession(externalID: "original", profile: nil)
        try store.archiveSession(id: archived.id)
        let outcome = service.perform([move(chat, to: "ai3")])
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertTrue(hasFile("original", "main"))
        XCTAssertFalse(hasFile("original", "ai3"))
        XCTAssertTrue(hasFile("selected", "ai3"))
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == archived.id }?.claudeProfileName)
    }

    func testUndoDoesNotClaimPreexistingOriginalInDestination() throws {
        var chat = try makeSession(externalID: "original", profile: nil)
        chat.confirmForegroundSession("selected")
        _ = try store.upsertSession(chat)
        try writeTranscript("selected", in: "main")
        try writeTranscript("original", in: "ai3")
        let result = service.perform([move(chat, to: "ai3")])
        XCTAssertEqual(result.moved.map(\.sessionID), [chat.id])
        let undo = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: { _ in "selected" })
        XCTAssertEqual(undo.moved.map(\.sessionID), [chat.id])
        XCTAssertTrue(undo.failed.isEmpty)
        XCTAssertTrue(hasFile("selected", "main"))
        XCTAssertTrue(hasFile("original", "ai3"))
        XCTAssertFalse(hasFile("original", "main"))
    }

    func testPartialUndoKeepsFailedAndRunningEntriesForRetry() throws {
        let first = try makeSession(externalID: "first", profile: nil)
        let blocked = try makeSession(externalID: "collision", profile: nil)
        let running = try makeSession(externalID: "running", profile: nil)
        let chats = [first, blocked, running]
        for chat in chats { try writeTranscript(try XCTUnwrap(chat.externalSessionID), in: "main") }
        let result = service.perform(chats.map { move($0, to: "ai3") })
        XCTAssertEqual(result.moved.count, 3)
        try writeTranscript("collision", in: "main")
        let external = { (id: UUID) in chats.first { $0.id == id }?.externalSessionID }
        let undo = service.undoLastBatch(isRunning: { $0 == running.id }, cwdResolver: { _ in self.cwd }, externalIDResolver: external)
        XCTAssertEqual(undo.moved.map(\.sessionID), [first.id])
        XCTAssertEqual(undo.failed.map(\.title), [blocked.title])
        XCTAssertEqual(undo.skippedRunning, [running.title])
        XCTAssertEqual(Set(service.journal.lastBatch().map(\.sessionID)), [blocked.id, running.id])
        XCTAssertTrue(hasFile("collision", "ai3"))
        try FileManager.default.moveItem(at: projectsDir("main").appendingPathComponent("collision.jsonl"),
                                         to: home.appendingPathComponent("kept.jsonl"))
        let retry = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: external)
        XCTAssertEqual(Set(retry.moved.map(\.sessionID)), [blocked.id, running.id])
        XCTAssertTrue(retry.failed.isEmpty)
        XCTAssertTrue(service.journal.lastBatch().isEmpty)
    }

    func testFinalRoundHiddenIndexRowFollowsMovedFileAndUndo() throws {
        let current = try makeSession(externalID: "entry", profile: nil)
        var hidden = try makeSession(externalID: "entry", profile: nil)
        hidden.createdManually = nil
        hidden.status = .closed
        _ = try store.upsertSession(hidden)
        try writeTranscript("entry", in: "main")
        let outcome = service.perform([move(current, to: "ai3")])
        XCTAssertEqual(outcome.moved.map(\.sessionID), [current.id])
        XCTAssertTrue(store.loadWorkspace().sessions.allSatisfy { $0.claudeProfileName == "ai3" })
        let reversed = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: { _ in "entry" })
        XCTAssertEqual(reversed.moved.map(\.sessionID), [current.id])
        XCTAssertTrue(store.loadWorkspace().sessions.allSatisfy { $0.claudeProfileName == nil })
    }

    func testSameIDInOtherProfileIsNotRestamped() throws {
        let session = try makeSession(externalID: "copy", profile: nil)
        var other = try makeSession(externalID: "copy", profile: "sample")
        other.createdManually = nil
        other.status = .closed
        _ = try store.upsertSession(other)
        try writeTranscript("copy", in: "main")
        let result = service.perform([move(session, to: "ai3")])
        XCTAssertEqual(result.moved.map(\.sessionID), [session.id])
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == other.id }, other)
    }

    func testSharedConversationCannotMoveEvenWithAnEarlierApproval() throws {
        let original = try makeSession(externalID: "first", profile: nil)
        let other = try makeSession(externalID: "selected", profile: nil)
        try writeTranscript("selected", in: "main")
        let approved = move(other, to: "ai3")
        try store.updateSession(id: original.id) { $0.confirmForegroundSession("selected") }
        let outcome = service.perform([approved])
        XCTAssertTrue(outcome.moved.isEmpty)
        XCTAssertTrue(try XCTUnwrap(outcome.failed.first?.message).contains(original.title))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectsDir("main").appendingPathComponent("selected.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectsDir("ai3").appendingPathComponent("selected.jsonl").path))
        try store.updateSession(id: original.id) { $0.confirmForegroundSession("first") }
        XCTAssertEqual(service.perform([approved]).moved.map(\.sessionID), [other.id])
    }

    func testMoveStampsSessionAndMovesTranscript() throws {
        let session = try makeSession(externalID: "svc-1", profile: nil)
        try writeTranscript("svc-1", in: "main")

        let outcome = service.perform([move(session, to: "ai3")])

        XCTAssertEqual(outcome.moved.count, 1)
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertEqual(
            store.loadWorkspace().sessions.first { $0.id == session.id }?.claudeProfileName,
            "ai3"
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: projectsDir("ai3").appendingPathComponent("svc-1.jsonl").path
        ))
    }

    func testSessionWithoutTranscriptIsStampedOnly() throws {
        let session = try makeSession(externalID: "svc-2", profile: nil)
        // Kein Transcript geschrieben — die Session wurde nie gestartet.

        let outcome = service.perform([move(session, to: "ai3")])

        XCTAssertEqual(outcome.moved.first?.movedTranscript, false)
        XCTAssertEqual(
            store.loadWorkspace().sessions.first { $0.id == session.id }?.claudeProfileName,
            "ai3"
        )
    }

    func testFailureLeavesOtherMovesIntact() throws {
        let ok = try makeSession(externalID: "svc-3", profile: nil)
        try writeTranscript("svc-3", in: "main")
        let clashing = try makeSession(externalID: "svc-4", profile: nil)
        try writeTranscript("svc-4", in: "main")
        try writeTranscript("svc-4", in: "ai3") // Kollision im Ziel

        let outcome = service.perform([move(ok, to: "ai3"), move(clashing, to: "ai3")])

        // Teilerfolge bleiben stehen — kein Auto-Rollback.
        XCTAssertEqual(outcome.moved.map(\.sessionID), [ok.id])
        XCTAssertEqual(outcome.failed.count, 1)
        let workspace = store.loadWorkspace()
        XCTAssertEqual(workspace.sessions.first { $0.id == ok.id }?.claudeProfileName, "ai3")
        XCTAssertNil(workspace.sessions.first { $0.id == clashing.id }?.claudeProfileName,
                     "gescheiterte Session behaelt ihr Herkunftskonto")
    }

    func testCancelStopsAfterCurrentSession() throws {
        let first = try makeSession(externalID: "svc-5", profile: nil)
        let second = try makeSession(externalID: "svc-6", profile: nil)
        try writeTranscript("svc-5", in: "main")
        try writeTranscript("svc-6", in: "main")

        var seen = 0
        let outcome = service.perform(
            [move(first, to: "ai3"), move(second, to: "ai3")],
            shouldCancel: {
                defer { seen += 1 }
                return seen >= 1 // vor der zweiten Session abbrechen
            }
        )

        XCTAssertTrue(outcome.wasCancelled)
        XCTAssertEqual(outcome.moved.map(\.sessionID), [first.id])
        // Die abgebrochene Session ist unberuehrt — nichts halb bewegt.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: projectsDir("main").appendingPathComponent("svc-6.jsonl").path
        ))
    }

    func testUndoRestoresProfileAndTranscript() throws {
        let session = try makeSession(externalID: "svc-7", profile: nil)
        try writeTranscript("svc-7", in: "main")
        _ = service.perform([move(session, to: "ai3")])

        let undo = service.undoLastBatch(
            cwdResolver: { _ in self.cwd },
            externalIDResolver: { _ in "svc-7" }
        )

        XCTAssertEqual(undo.moved.count, 1)
        XCTAssertNil(
            store.loadWorkspace().sessions.first { $0.id == session.id }?.claudeProfileName,
            "Rueckgaengig stellt den Haupt-Account wieder her"
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: projectsDir("main").appendingPathComponent("svc-7.jsonl").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: projectsDir("ai3").appendingPathComponent("svc-7.jsonl").path
        ))
    }

    func testUndoIsNotItselfUndoable() throws {
        let session = try makeSession(externalID: "svc-8", profile: nil)
        try writeTranscript("svc-8", in: "main")
        _ = service.perform([move(session, to: "ai3")])
        _ = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: { _ in "svc-8" })

        // Der Rueckweg darf nicht selbst der neueste Batch werden — sonst
        // pendelte ein zweites „Rueckgaengig" die Session wieder ins Ziel.
        XCTAssertTrue(AccountMoveJournal(fileURL: journalURL).lastBatch().isEmpty)
        let second = service.undoLastBatch(cwdResolver: { _ in self.cwd }, externalIDResolver: { _ in "svc-8" })
        XCTAssertTrue(second.moved.isEmpty)
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == session.id }?.claudeProfileName)
    }

    /// Rueckgaengig darf einem laufenden Chat den Verlauf nicht wegziehen —
    /// sein Prozess schriebe weiter in die jetzige Datei. Er wird gemeldet
    /// und bleibt im Journal, damit ein spaeteres Rueckgaengig ihn nachholt.
    func testUndoSkipsRunningChatAndKeepsItUndoable() throws {
        let running = try makeSession(externalID: "svc-10", profile: nil)
        let idle = try makeSession(externalID: "svc-11", profile: nil)
        try writeTranscript("svc-10", in: "main")
        try writeTranscript("svc-11", in: "main")
        _ = service.perform([move(running, to: "ai3"), move(idle, to: "ai3")])
        let externalIDs = [running.id: "svc-10", idle.id: "svc-11"]

        let undo = service.undoLastBatch(
            isRunning: { $0 == running.id },
            cwdResolver: { _ in self.cwd },
            externalIDResolver: { externalIDs[$0] }
        )

        XCTAssertEqual(undo.moved.map(\.sessionID), [idle.id])
        XCTAssertEqual(undo.skippedRunning, [running.title])
        let sessions = store.loadWorkspace().sessions
        XCTAssertEqual(sessions.first { $0.id == running.id }?.claudeProfileName, "ai3")
        XCTAssertNil(sessions.first { $0.id == idle.id }?.claudeProfileName)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: projectsDir("ai3").appendingPathComponent("svc-10.jsonl").path
        ), "der laufende Chat behaelt seinen Verlauf")
        XCTAssertEqual(
            AccountMoveJournal(fileURL: journalURL).lastBatch().map(\.sessionID), [running.id],
            "nur der uebersprungene Chat bleibt zuruecknehmbar"
        )

        // Nach dem Anhalten holt ein zweites Rueckgaengig ihn nach.
        let second = service.undoLastBatch(
            cwdResolver: { _ in self.cwd },
            externalIDResolver: { externalIDs[$0] }
        )
        XCTAssertEqual(second.moved.map(\.sessionID), [running.id])
        XCTAssertTrue(second.skippedRunning.isEmpty)
        XCTAssertNil(store.loadWorkspace().sessions.first { $0.id == running.id }?.claudeProfileName)
        XCTAssertTrue(AccountMoveJournal(fileURL: journalURL).lastBatch().isEmpty)
    }

    func testUndoWithOnlyRunningChatsChangesNothing() throws {
        let session = try makeSession(externalID: "svc-12", profile: nil)
        try writeTranscript("svc-12", in: "main")
        _ = service.perform([move(session, to: "ai3")])

        let undo = service.undoLastBatch(
            isRunning: { _ in true },
            cwdResolver: { _ in self.cwd },
            externalIDResolver: { _ in "svc-12" }
        )

        XCTAssertTrue(undo.moved.isEmpty)
        XCTAssertEqual(undo.skippedRunning, [session.title])
        XCTAssertEqual(store.loadWorkspace().sessions.first { $0.id == session.id }?.claudeProfileName, "ai3")
        XCTAssertEqual(AccountMoveJournal(fileURL: journalURL).lastBatch().map(\.sessionID), [session.id])
    }

    func testScanStaysSuspendedForTheWholeBatch() throws {
        let session = try makeSession(externalID: "svc-9", profile: nil)
        try writeTranscript("svc-9", in: "main")

        var suspendedDuringMove = false
        _ = service.perform(
            [move(session, to: "ai3")],
            progress: { _, _ in suspendedDuringMove = self.scanDepth > 0 }
        )

        XCTAssertTrue(suspendedDuringMove, "waehrend der Bewegung darf kein Scan starten")
        XCTAssertEqual(scanDepth, 0, "die Pause muss danach wieder aufgehoben sein")
        XCTAssertEqual(maxScanDepth, 1, "genau eine Pause pro Batch, nicht eine pro Session")
    }

    func testEmptyMoveListIsNoOp() {
        let outcome = service.perform([])
        XCTAssertTrue(outcome.moved.isEmpty)
        XCTAssertEqual(maxScanDepth, 0, "ohne Bewegung wird der Scan gar nicht erst angehalten")
    }
}
