import XCTest
@testable import WhisperM8

@MainActor
final class ChatRelocationTests: XCTestCase {
    typealias Move = ChatRelocation
    typealias World = AccountSwitchCoordinatorTests.World

    func testGlobalScopeMembershipAndIndependentSources() {
        let a = AgentProject(name: "Atlas", path: "/demo/a")
        let b = AgentProject(name: "Garden", path: "/demo/b")
        let tab = AgentChatSession(provider: .claude, projectID: a.id, title: "First", groupName: "Hidden",
                                   claudeProfileName: "Studio", gptProfileName: "Desk")
        let pin = AgentChatSession(provider: .claude, projectID: b.id, title: "Pinned")
        let live = AgentChatSession(provider: .claude, projectID: a.id, title: "Live")
        let closed = AgentChatSession(provider: .claude, projectID: b.id, title: "History", status: .closed)
        let other = AgentChatSession(provider: .codex, projectID: a.id, title: "Other")
        let archived = AgentChatSession(provider: .claude, projectID: b.id, title: "Archive", status: .archived)
        let job = AgentChatSession(provider: .claude, projectID: a.id, title: "Job", kind: .backgroundChat)
        let x = AgentGridWorkspace(name: "First space", slots: [tab.id, pin.id])
        let y = AgentGridWorkspace(name: "Second space", slots: [tab.id, closed.id])
        let inventory = Move.Inventory(workspace: AgentWorkspace(projects: [a,b],
            sessions: [tab,pin,tab,live,closed,archived,other,job]), running: [live.id,job.id],
            tabs: [tab.id,other.id], pins: [pin.id,tab.id,archived.id], spaces: [x,y], claude: [], gpt: [])
        var filter = Move.Filter()
        func hits(_ mode: Move.Mode = .claude) -> [UUID] {
            inventory.items.filter { filter.matches($0, mode: mode) }.map(\.id)
        }
        XCTAssertEqual(hits(), [tab.id,pin.id,live.id])
        filter.includeClosed = true
        XCTAssertEqual(hits(), [tab.id,pin.id,live.id,closed.id])
        filter.space = y.id
        XCTAssertEqual(hits(), [tab.id,closed.id])
        filter.project = a.id
        filter.query = "fIrSt"
        filter.account = "Studio"
        XCTAssertEqual(hits(), [tab.id]); XCTAssertEqual(hits(.gptNext), [])
        filter.account = "Desk"
        XCTAssertEqual(hits(.gptRestart), [tab.id]); XCTAssertEqual(hits(), [])
        filter.space = x.id
        XCTAssertEqual(hits(.gptNext), [tab.id])
    }

    private final class Spy {
        var changes: [UUID] = []
        var target: String?
        var blocked = Set<UUID>()
        var enabled = true
        var unmonitored = Set<UUID>()
        var stillAlive = Set<pid_t>()
        var launchProfile: String? = "main"
        var failAfterStop = false
        var sourceChanged = false
        var failStamp = false
        var failResume = false
        var onStopped: (() -> Void)?
        var writers: [ClaudeSessionRecord] = []
        var scheduled = Set<String>()
        var unreadableRuns = false
        var scans = 0
        var onScan: ((Int) -> Void)?
        let ledger = ProcessTerminationLedger(startTimeOf: { _ in 100 })
    }

    private func coordinator(_ world: World, _ spy: Spy) -> AccountSwitchCoordinator {
        var dependencies = world.dependencies
        let stop = dependencies.terminate
        dependencies.terminate = { ids in stop(ids); spy.onStopped?() }
        let perform = dependencies.perform
        dependencies.perform = { moves, batch in
            var outcome = perform(moves, batch)
            outcome.moved = moves.map { .init(batchID: batch, sessionID: $0.sessionID, sessionTitle: $0.title,
                fromProfile: $0.fromProfile, toProfile: $0.toProfile, movedTranscript: true, timestamp: world.clock) }
            return outcome
        }
        let resume = dependencies.scheduleResume
        dependencies.scheduleResume = { id in
            if spy.failResume { throw CocoaError(.fileWriteUnknown) }
            try resume(id)
        }
        dependencies.relocation = .init(enabled: { _ in spy.enabled }, inspect: { sources, _ in
            var errors = Dictionary(uniqueKeysWithValues: spy.blocked.map { ($0, "No trust") })
            if spy.failAfterStop {
                for item in sources where world.terminated.contains(item.id) { errors[item.id] = "Target offline" }
            }
            return errors
        }, prefetch: { _ in }, stampGPT: { ids, name in
            if spy.failStamp { throw CocoaError(.fileWriteNoPermission) }
            spy.changes += ids; spy.target = name
            for i in world.sessions.indices where ids.contains(world.sessions[i].id) { world.sessions[i].gptProfileName = name }
        }, canMonitorTasks: { !spy.unmonitored.contains($0) }, hasExited: { !spy.stillAlive.contains($0) },
           runningGPT: { _ in spy.launchProfile }, proofs: { items in
            Dictionary(uniqueKeysWithValues: items.map { item in
                let changed = spy.sourceChanged && world.terminated.contains(item.id)
                return (item.id, Move.RecoveryProof(claudeAccount: "Demo", organization: nil,
                            gptAccount: "sample", gptMember: nil, fileNumber: changed ? 2 : 1))
            })
        })
        dependencies.relocation.writers = { @MainActor in
            spy.scans += 1
            spy.onScan?(spy.scans)
            return spy.writers
        }
        dependencies.relocation.activeRuns = {
            if spy.unreadableRuns { throw CocoaError(.fileReadCorruptFile) }
            return spy.scheduled
        }
        dependencies.relocation.ledger = spy.ledger
        return AccountSwitchCoordinator(dependencies: dependencies)
    }

    private func items(_ world: World) -> [Move.Item] {
        Move.Inventory(workspace: world.dependencies.workspace(), running: world.running, tabs: [], pins: [],
                       spaces: [], claude: [], gpt: []).items
    }

    func testIndependentSharedConversationBlocksBothBeforeStopping() async {
        let world = World(), spy = Spy()
        let first = world.addSession("Eins", running: true, status: .idle)
        let second = world.addSession("Zwei", running: false)
        for i in world.sessions.indices { world.sessions[i].createdManually = true }
        world.sessions[1].externalSessionID = world.sessions[0].externalSessionID?.lowercased()
        let c = coordinator(world, spy)
        let selection = items(world)
        let preview = await c.previewRelocation(selection, to: .init(mode: .claude, name: "Studio"))
        XCTAssertEqual(preview.lines.count, 2)
        XCTAssertTrue(preview.lines.allSatisfy { !$0.action.allowed })
        guard case .blocked(let reason) = preview.lines.first(where: { $0.id == first })?.action else { return XCTFail() }
        XCTAssertTrue(reason.contains("Zwei"))
        let decision = c.decide(plan: world.plan([first, second]), targetTrustsProject: { _ in true })
        XCTAssertEqual(decision.actionableCount, 0)
        _ = await c.execute(decision, targetName: "Studio")
        XCTAssertTrue(world.terminated.isEmpty)
        XCTAssertTrue(world.moved.isEmpty)
    }

    func testSharedConversationDoesNotBlockChatGPTAssignment() async {
        let world = World(), spy = Spy()
        let first = world.addSession("Eins", running: true, status: .idle)
        _ = world.addSession("Zwei", running: false)
        for i in world.sessions.indices { world.sessions[i].createdManually = true }
        world.sessions[1].externalSessionID = world.sessions[0].externalSessionID
        let c = coordinator(world, spy)
        let selection = items(world).filter { $0.id == first }
        for mode in [Move.Mode.gptNext, .gptRestart] {
            let preview = await c.previewRelocation(selection, to: .init(mode: mode, name: "Studio"))
            XCTAssertEqual(preview.lines.map(\.action.allowed), [true], mode.rawValue)
        }
        let claude = await c.previewRelocation(selection, to: .init(mode: .claude, name: "Studio"))
        XCTAssertEqual(claude.lines.map(\.action.allowed), [false])
    }

    func testEndingPredecessorIsNotASecondProcess() {
        let id = UUID().uuidString
        let chat = AgentChatSession(provider: .claude, projectID: UUID(), externalSessionID: id, title: "Eins", createdManually: true)
        let peer = AgentChatSession(provider: .claude, projectID: UUID(), externalSessionID: id, title: "Zwei", createdManually: true)
        let records = [Int32(11), 12].map { ClaudeSessionRecord(profileName: "main", pid: $0, sessionID: id, kind: "interactive") }
        XCTAssertNotNil(AccountMoveFacts.sharing(in: [chat], records: records)[chat.id])
        XCTAssertTrue(AccountMoveFacts.sharing(in: [chat], records: records, isEnding: { $0 == 11 }).isEmpty)
        // Neustart für ChatGPT: Ein zweiter Tab stört nicht, ein zweiter Prozess schon.
        XCTAssertTrue(AccountMoveFacts.sharing(in: [chat, peer], records: [records[0]], processesOnly: true).isEmpty)
        XCTAssertEqual(AccountMoveFacts.sharing(in: [chat, peer], records: records, processesOnly: true).count, 2)
    }

    func testSharingAfterApprovalCancelsPendingStop() async throws {
        let world = World(), spy = Spy()
        let first = world.addSession("Eins", running: true, status: .working)
        _ = world.addSession("Zwei", running: false)
        for i in world.sessions.indices { world.sessions[i].createdManually = true }
        let c = coordinator(world, spy)
        let preview = await c.previewRelocation(items(world).filter { $0.id == first }, to: .init(mode: .claude, name: "Studio"))
        guard case .finished = await c.confirmRelocation(preview) else { return XCTFail() }
        XCTAssertNotNil(c.pending[first])
        let next = try XCTUnwrap(world.sessions[1].externalSessionID)
        world.sessions[0].confirmForegroundSession(next)
        world.status[first] = .idle
        await c.recheckPending()
        XCTAssertTrue(world.terminated.isEmpty)
        XCTAssertTrue(world.moved.isEmpty)
        XCTAssertNil(c.pending[first])
    }

    func testNextLaunchOnlyStampsConfirmedIDsOnceEvenIfWorking() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Live", running: true, status: .working)
        _ = world.addSession("Not selected", running: false)
        let coordinator = coordinator(world, spy)
        let item = items(world)[0]
        let plan = await coordinator.previewRelocation([item,item], to: .init(mode: .gptNext, name: "Desk"))
        XCTAssertEqual(plan.lines.map(\.action), [.next]); XCTAssertTrue(spy.changes.isEmpty)
        guard case .finished(let result) = await coordinator.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertEqual(result.moved, [id]); XCTAssertEqual(spy.changes, [id]); XCTAssertEqual(spy.target, "Desk")
        XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty && world.resumed.isEmpty)
    }

    func testSafeSwitchDefersDraftQuestionTurnAndTasksAndNeverStopsBlockedChat() async throws {
        let world = World(), spy = Spy()
        let draft = world.addSession("Draft", running: true, status: .idle)
        let question = world.addSession("Question", running: true, status: .awaitingInput)
        let work = world.addSession("Working", running: true, status: .working)
        let tasks = world.addSession("Tasks", running: true, status: .idle)
        let blocked = world.addSession("Folder", running: true, status: .idle)
        let idle = world.addSession("Idle", running: true, status: .idle)
        world.drafts.insert(draft); world.backgroundTasks[tasks] = 1; spy.blocked.insert(blocked)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
        XCTAssertEqual(plan.allowed.count, 5); XCTAssertTrue(world.terminated.isEmpty)
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertEqual(result.scheduled, [draft,question,work,tasks]); XCTAssertEqual(world.terminated, [idle])
        XCTAssertEqual(c.pending[draft]?.reason, .unsentInput); XCTAssertEqual(c.pending[question]?.reason, .awaitingInput)
        XCTAssertEqual(c.pending[tasks]?.reason, .backgroundTasks); XCTAssertEqual(c.pending[work]?.reason, .turnRunning)
        let entry = try XCTUnwrap(c.pending[work])
        let handover = try HandoverJSONValue(encoding: HandoverPendingAccountSwitch(entry))
        let restored = try XCTUnwrap(handover.decoded(as: HandoverPendingAccountSwitch.self)?.pendingSwitch)
        XCTAssertEqual(restored.approval, entry.approval)
        c.cancel(sessionID: work); c.restore(restored, for: work)
        world.status[work] = .idle; world.drafts.remove(draft); spy.blocked.insert(draft)
        world.backgroundTasks.removeAll(); world.running.remove(tasks)
        c.cancel(sessionID: question)
        await c.recheckPending()
        XCTAssertEqual(world.terminated, [idle,work]); XCTAssertEqual(world.resumed, [idle,work])
        XCTAssertEqual(Set(spy.changes), [idle,work,tasks]); XCTAssertTrue(world.moved.isEmpty); XCTAssertTrue(c.pending.isEmpty)
    }

    func testConfirmationRefreshesAndNeverStopsChangedProcess() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Live", running: true, status: .idle)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .claude, name: "Studio"))
        world.drafts.insert(id)
        guard case .changed(let updated) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertTrue(world.terminated.isEmpty && c.pending.isEmpty)
        _ = await c.confirmRelocation(updated)
        world.drafts.removeAll(); world.pids[id] = 7331
        await c.recheckPending()
        XCTAssertTrue(world.terminated.isEmpty && c.pending.isEmpty && world.moved.isEmpty)
        world.sessions[0].status = .archived
        guard case .changed(let refreshed) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertTrue(refreshed.allowed.isEmpty)
    }

    func testClaudeAndGPTUseDisjointOperationsAndRespectMissingTrust() async {
        let world = World(), spy = Spy()
        let stopped = world.addSession("Stopped", running: false)
        let idle = world.addSession("Idle", running: true, status: .idle)
        let blocked = world.addSession("Blocked", running: true, status: .working)
        spy.blocked.insert(blocked)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .claude, name: "Studio"))
        _ = await c.confirmRelocation(plan)
        XCTAssertEqual(Set(world.moved.map(\.sessionID)), [stopped,idle]); XCTAssertEqual(world.batchIDs.count, 1)
        XCTAssertEqual(world.terminated,[idle]); XCTAssertTrue(c.pending.isEmpty); XCTAssertTrue(spy.changes.isEmpty)
    }

    func testTimeoutMissingPIDDisabledAndAlreadyInTarget() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Hang", running: true, status: .idle)
        let missing = world.addSession("No PID", running: true, status: .idle)
        world.pids[missing] = nil; world.hanging.insert(id)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
        XCTAssertEqual(plan.allowed.map(\.id), [id])
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertEqual(result.failures.count,1); XCTAssertTrue(world.resumed.isEmpty && spy.changes.isEmpty)
        let already = await c.previewRelocation(items(world), to: .init(mode: .gptNext, name: "main"))
        XCTAssertTrue(already.allowed.isEmpty)
        spy.enabled = false
        let disabled = await c.previewRelocation(items(world), to: plan.target)
        XCTAssertTrue(disabled.allowed.isEmpty)
    }

    func testWorktreeMatchesParentButKeepsOwnFolder() {
        let parent = AgentProject(name: "Atlas", path: "/demo/atlas", createdManually: true)
        var child = AgentProject(name: "Design", path: "/demo/atlas-design")
        child.parentProjectID = parent.id
        let chat = AgentChatSession(provider: .claude, projectID: child.id, title: "Details")
        let inventory = Move.Inventory(workspace: .init(projects: [parent, child], sessions: [chat]),
            running: [], tabs: [chat.id], pins: [], spaces: [], claude: [], gpt: [])
        let item = inventory.items[0]
        XCTAssertTrue(Move.Filter(project: parent.id).matches(item, mode: .claude))
        XCTAssertTrue(Move.Filter(project: child.id).matches(item, mode: .claude))
        XCTAssertEqual(item.source.cwd, child.path)
    }

    func testUnavailableTaskMonitorAndConflictingRequestsNeverStop() async {
        let world = World(), spy = Spy()
        let id = world.addSession("No evidence", running: true, status: .idle)
        spy.unmonitored.insert(id)
        let c = coordinator(world, spy)
        let target = Move.Destination(mode: .gptRestart, name: "Desk")
        let unavailable = await c.previewRelocation(items(world), to: target)
        XCTAssertTrue(unavailable.allowed.isEmpty)
        spy.unmonitored.removeAll()
        c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        let conflict = await c.previewRelocation(items(world), to: target)
        XCTAssertTrue(conflict.allowed.isEmpty)
        XCTAssertEqual(c.pending[id]?.targetName, "Studio")
        c.cancel(sessionID: id)
        XCTAssertTrue(world.terminated.isEmpty && spy.changes.isEmpty)
    }

    func testUnknownActivityWaitsAndNeverMigratesWithChangedSource() async {
        let world = World(), spy = Spy()
        let id = world.addSession("No status yet", running: true)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
        _ = await c.confirmRelocation(plan)
        XCTAssertEqual(c.pending[id]?.reason, .turnRunning)
        world.sessions[0].gptProfileName = "Other"
        world.status[id] = .idle
        await c.recheckPending()
        XCTAssertTrue(c.pending.isEmpty && world.terminated.isEmpty && spy.changes.isEmpty)
    }
    func testMissingControllerIsNotEvidenceOfExit() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Finishing", running: true, status: .working)
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .claude, name: "Studio"))
        _ = await c.confirmRelocation(plan)
        spy.stillAlive.insert(try XCTUnwrap(world.pids[id]))
        world.running.remove(id)
        await c.recheckPending()
        XCTAssertNotNil(c.pending[id]); XCTAssertTrue(world.moved.isEmpty)
        spy.stillAlive.removeAll()
        await c.recheckPending()
        XCTAssertEqual(world.moved.map(\.sessionID), [id])
        XCTAssertTrue(world.resumed.isEmpty && world.terminated.isEmpty && c.pending.isEmpty)
    }

    func testLostTargetAfterStopResumesOnlyVerifiedSource() async throws {
        for mode: Move.Mode in [.claude, .gptRestart] {
            for changed in [false, true] {
                let world = World(), spy = Spy()
                let id = world.addSession("Review", running: true, status: .idle)
                spy.failAfterStop = true; spy.sourceChanged = changed
                let c = coordinator(world, spy)
                let preview = await c.previewRelocation(items(world), to: .init(mode: mode, name: "Desk"))
                guard case .finished(let result) = await c.confirmRelocation(preview) else { return XCTFail() }
                XCTAssertEqual(world.terminated, [id]); XCTAssertTrue(spy.changes.isEmpty && world.moved.isEmpty)
                XCTAssertTrue(result.moved.isEmpty)
                XCTAssertEqual(world.resumed, changed ? [] : [id]); XCTAssertEqual(result.recovered.contains(id), !changed)
                let message = try XCTUnwrap(result.failures[id])
                XCTAssertTrue(message.contains("Target offline"))
                XCTAssertTrue(message.contains(changed
                    ? String(localized: "Check the process, original account, folder approval and history before manually resuming the chat.")
                    : String(localized: "Resume requested in the original account.")))
            }
        }
    }

    func testOnlySuccessfulSingleRetryClearsItsOwnExpiration() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Atlas", running: true, status: .working)
        let other = world.addSession("Atlas", running: true, status: .working)
        let c = coordinator(world, spy)
        c.schedule([(id, .turnRunning), (other, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        world.clock.addTimeInterval(AccountSwitchCoordinator.maxPendingAge + 1)
        await c.recheckPending()
        XCTAssertEqual(c.relocationHistory.notices.count, 2)
        c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        await c.recheckPending()
        XCTAssertEqual(c.relocationHistory.notices.count, 2)
        world.status[id] = .idle
        await c.recheckPending()
        XCTAssertEqual(world.moved.map(\.sessionID), [id])
        XCTAssertEqual(c.relocationHistory.notices.compactMap { $0.expiration?.sessionID }, [other])
    }

    func testRetryOfExpiredMoveRechecksOnlyThatChatAndDoesNotReuseApproval() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Atlas", running: true, status: .working)
        let c = coordinator(world, spy)
        let target = Move.Destination(mode: .gptRestart, name: "Desk")
        let plan = await c.previewRelocation(items(world), to: target)
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        world.clock.addTimeInterval(AccountSwitchCoordinator.maxPendingAge + 1)
        await c.recheckPending()
        let expiration = try XCTUnwrap(c.relocationHistory.notices.first?.expiration)
        XCTAssertEqual(expiration.destination, target)
        XCTAssertEqual(expiration.reason, .turnRunning)
        XCTAssertEqual(result.failures[id], expiration.message)
        _ = world.addSession("Atlas", running: true, status: .idle)
        world.status[id] = .idle
        spy.blocked.insert(id)
        let inventory = Move.Inventory(workspace: world.dependencies.workspace(), running: world.running,
            tabs: [], pins: [], spaces: [], claude: ["main"], gpt: ["Desk"])
        let retry = await c.previewExpiredRelocation(expiration, inventory: inventory)
        XCTAssertEqual(retry?.inventory.items.map(\.id), [id])
        XCTAssertEqual(retry?.preview.lines.map(\.id), [id])
        XCTAssertEqual(retry?.preview.lines.first?.action, .blocked("No trust"))
        spy.blocked.remove(id)
        world.pids[id] = 9876
        let fresh = await c.previewExpiredRelocation(expiration, inventory: inventory)
        XCTAssertEqual(fresh?.preview.lines.first?.action, .restart(9876))
        XCTAssertTrue(c.pending.isEmpty && world.terminated.isEmpty && spy.changes.isEmpty)
        guard case .finished(let retried) = await c.confirmRelocation(try XCTUnwrap(fresh?.preview)) else { return XCTFail() }
        XCTAssertEqual(retried.moved, [id])
        XCTAssertEqual(spy.changes, [id])
        XCTAssertFalse(c.relocationHistory.notices.contains { $0.expiration?.sessionID == id })
    }

    func testDeferredResultReachesOpenSheetAndHistoryEvenOnFailure() async throws {
        for scenario in ["success", "before", "after", "stamp", "resume", "expired"] {
            let world = World(), spy = Spy()
            let id = world.addSession("Demo", running: true, status: .working)
            let c = coordinator(world, spy)
            let preview = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
            guard case .finished(let result) = await c.confirmRelocation(preview) else { return XCTFail() }
            XCTAssertEqual(result.scheduled, [id]); XCTAssertTrue(c.relocationHistory.notices.isEmpty)
            if scenario == "before" { spy.blocked.insert(id) }
            spy.failAfterStop = scenario == "after"
            spy.failStamp = scenario == "stamp"
            spy.failResume = scenario == "resume"
            if scenario == "expired" { world.clock.addTimeInterval(AccountSwitchCoordinator.maxPendingAge + 1) }
            world.status[id] = .idle
            await c.recheckPending(); await c.recheckPending()
            XCTAssertTrue(result.scheduled.isEmpty && c.pending.isEmpty)
            XCTAssertEqual(c.relocationHistory.notices.count, 1, scenario)
            let notice = try XCTUnwrap(c.relocationHistory.notices.first)
            XCTAssertEqual(notice.title, "Demo"); XCTAssertTrue(notice.target.contains("Desk"))
            XCTAssertEqual(notice.failure, result.failures[id]); XCTAssertEqual(notice.failure == nil, scenario == "success")
            XCTAssertEqual(result.moved.contains(id), ["success", "resume"].contains(scenario))
            XCTAssertEqual(result.recovered.contains(id), ["after", "stamp"].contains(scenario))
            if scenario == "before" || scenario == "expired" { XCTAssertTrue(world.terminated.isEmpty) }
        }
    }

    func testNextLaunchThenSafeRestartOfSameDestination() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Demo", running: true, status: .working)
        let c = coordinator(world, spy)
        let first = await c.previewRelocation(items(world), to: .init(mode: .gptNext, name: "Desk"))
        _ = await c.confirmRelocation(first)
        XCTAssertEqual(spy.changes, [id]); XCTAssertTrue(world.terminated.isEmpty)
        let next = await c.previewRelocation(items(world), to: first.target)
        XCTAssertTrue(next.allowed.isEmpty)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
        let item = plan.lines[0].item
        XCTAssertEqual(item.source.gpt, "Desk"); XCTAssertEqual(item.runningGPT, "main")
        XCTAssertTrue(Move.Filter(account: "main").matches(item, mode: .gptRestart))
        XCTAssertFalse(Move.Filter(account: "Desk").matches(item, mode: .gptRestart))
        guard case .wait(.turnRunning, _) = plan.lines[0].action else { return XCTFail() }
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertTrue(world.terminated.isEmpty)
        world.status[id] = .idle
        await c.recheckPending()
        XCTAssertEqual(world.terminated, [id]); XCTAssertEqual(world.resumed, [id]); XCTAssertEqual(spy.changes, [id])
        XCTAssertEqual(result.moved, [id]); XCTAssertTrue(world.moved.isEmpty)
        world.running.insert(id); spy.launchProfile = "Desk"
        let already = await c.previewRelocation(items(world), to: plan.target)
        XCTAssertTrue(already.allowed.isEmpty)
    }

    func testDifferentNextStampNeverBlindlyRestartsAfterFailure() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Demo", running: true, status: .idle)
        world.sessions[0].gptProfileName = "Desk"; spy.failAfterStop = true
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .gptRestart, name: "Desk"))
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertEqual(world.terminated, [id]); XCTAssertNotNil(result.failures[id])
        XCTAssertTrue(result.recovered.isEmpty && world.resumed.isEmpty && spy.changes.isEmpty)
        XCTAssertTrue(result.failures[id]?.contains("Desk") == true)
        XCTAssertTrue(result.failures[id]?.contains("main") == true)
    }

    func testWorkspaceChangeDuringStopNeverReopensOtherSource() async {
        let world = World(), spy = Spy()
        let id = world.addSession("Review", running: true, status: .idle)
        spy.failAfterStop = true
        spy.onStopped = { world.sessions[0].claudeProfileName = "Other" }
        let c = coordinator(world, spy)
        let plan = await c.previewRelocation(items(world), to: .init(mode: .claude, name: "Studio"))
        guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
        XCTAssertEqual(world.terminated, [id]); XCTAssertTrue(world.resumed.isEmpty)
        XCTAssertTrue(result.recovered.isEmpty && world.moved.isEmpty); XCTAssertNotNil(result.failures[id])
    }

    func testLaunchProfileUsesOnlyASingleValidProfileLine() {
        var command = AgentLaunchCommand(executablePath: "/demo/app", arguments: [], workingDirectory: "/demo")
        XCTAssertNil(Move.startedGPT(command))
        let key = AgentCommandBuilder.customHeadersEnvironmentKey
        command.environmentOverrides[key] = "X-WhisperM8-GPT-Profile: Workshop\nX-Example: demo"
        XCTAssertEqual(Move.startedGPT(command), "Workshop")
        command.environmentOverrides[key] = "X-WhisperM8-GPT-Profile: A\nX-WhisperM8-GPT-Profile: B"
        XCTAssertNil(Move.startedGPT(command))
        command.environmentOverrides[key] = "X-WhisperM8-GPT-Profile: invalid/name"
        XCTAssertNil(Move.startedGPT(command))
    }

    func testExternalAndScheduledWritersBlockOnlyTranscriptMoves() async throws {
        let world = World(), spy = Spy()
        let closed = world.addSession("Atlas", running: false)
        let live = world.addSession("Index", running: true, status: .idle)
        let id = try XCTUnwrap(world.sessions[0].externalSessionID)
        let pid = try XCTUnwrap(world.pids[live])
        spy.writers = [.init(profileName: "main", pid: 201, sessionID: id.uppercased(), kind: "interactive"),
                       .init(profileName: "main", pid: pid, sessionID: try XCTUnwrap(world.sessions[1].externalSessionID), kind: "interactive")]
        let c = coordinator(world, spy)
        let target = Move.Destination(mode: .claude, name: "Studio")
        let plan = await c.previewRelocation(items(world), to: target)
        XCTAssertEqual(plan.allowed.map(\.id), [live])
        spy.ledger.noteTerminating(pid: 201, localID: live)
        let foreign = await c.previewRelocation(items(world), to: target)
        XCTAssertEqual(foreign.allowed.map(\.id), [live])
        spy.ledger.noteTerminating(pid: 201, localID: closed)
        let own = await c.previewRelocation(items(world), to: target)
        XCTAssertEqual(own.allowed.count, 2)
        spy.scheduled = [id.lowercased()]
        let scheduled = await c.previewRelocation(items(world), to: target)
        XCTAssertEqual(scheduled.allowed.map(\.id), [live])
        spy.unreadableRuns = true
        let unknown = await c.previewRelocation(items(world), to: target)
        XCTAssertTrue(unknown.allowed.isEmpty)
        XCTAssertEqual(unknown.lines.first?.action.reason, String(localized: "The schedule could not be read. Check it before moving chats."))
        let scans = spy.scans
        let gpt = await c.previewRelocation(items(world), to: .init(mode: .gptNext, name: "Desk"))
        XCTAssertEqual(gpt.allowed.count, 2); XCTAssertEqual(spy.scans, scans)
    }

    func testWriterArrivingJustBeforeMoveNeverSplitsHistory() async throws {
        for running in [false, true] {
            let world = World(), spy = Spy()
            let chat = world.addSession("Atlas", running: running, status: .idle)
            let external = try XCTUnwrap(world.sessions.first?.externalSessionID)
            let c = coordinator(world, spy)
            let plan = await c.previewRelocation(items(world), to: .init(mode: .claude, name: "Studio"))
            XCTAssertEqual(plan.allowed.count, 1)
            spy.onScan = { [weak spy] n in
                if n == 3 { spy?.writers = [.init(profileName: "main", pid: 301, sessionID: external, kind: "interactive")] }
            }
            guard case .finished(let result) = await c.confirmRelocation(plan) else { return XCTFail() }
            XCTAssertTrue(world.moved.isEmpty); XCTAssertTrue(world.resumed.isEmpty)
            XCTAssertNotNil(result.failures[chat])
            let stopped = String(localized: "The chat remains stopped.")
            XCTAssertEqual(result.failures[chat]?.contains(stopped), running)
        }
    }

    func testForeignWriterCannotBeStoppedEvenWithForce() {
        let item = AccountMovePlanner.Candidate(sessionID: UUID(), title: "Atlas", currentProfile: nil,
            provider: .claude, kind: .chat, isRunning: true, hasTargetConflict: false, externalWriter: true)
        let plan = AccountMovePlanner.plan(candidates: [item], targetProfile: "Studio", targetIsLoggedIn: true)
        XCTAssertEqual(plan.skippedByReason().first?.reason, .externalWriter)
        XCTAssertTrue(plan.movable.isEmpty)
        let selection = AccountMoveStopResumePlanner.select(plan: plan, force: true, isCaller: { _ in false },
            isWorking: { _ in false }, mayHaveUnsentInput: { _ in false })
        XCTAssertTrue(selection.toStop.isEmpty)
    }

    func testResumeFailureIsNotAnAdditionalFailedMove() {
        let result = Move.Result(), first = UUID(), second = UUID()
        result.scheduled = [first, second]
        result.finish(first, moved: true, failure: "Stopped")
        result.finish(second, moved: false, failure: "Unavailable")
        XCTAssertEqual(result.moved.count, 1)
        XCTAssertEqual(result.errorCount, 1)
        XCTAssertEqual(result.resumeFailureCount, 1)
        let world = World()
        _ = world.addSession("Atlas", running: false)
        let plan = Move.Preview(target: .init(mode: .claude, name: "Studio"),
                                lines: [.init(item: items(world)[0], action: .blocked("Busy"))])
        XCTAssertEqual(plan.blockedCount, 1)
        XCTAssertTrue(result.scheduled.isEmpty)
    }

    func testBackgroundRegistryAndRosterBlockMovesButNotOrdinaryStartLookup() async throws {
        let world = World(), spy = Spy()
        _ = world.addSession("Hafen", running: false)
        let session = try XCTUnwrap(world.sessions.first?.externalSessionID)
        let c = coordinator(world, spy)
        let target = Move.Destination(mode: .claude, name: "Studio")
        spy.writers = [.init(profileName: "main", pid: 71, sessionID: session, kind: "bg")]
        XCTAssertNil(ClaudeSessionRunningGuard.runningForegroundProcess(sessionID: session,
            records: spy.writers, isBeingTerminated: { _ in false }))
        let bg = await c.previewRelocation(items(world), to: target)
        XCTAssertTrue(bg.allowed.isEmpty)
        XCTAssertEqual(bg.lines.first?.action.reason, String(localized: "A background agent is using this chat."))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let roster = SupervisorRosterReader.rosterURL(configDir: folder)
        try FileManager.default.createDirectory(at: roster.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = ClaudeSessionRegistry.Root(profileName: "Studio", url: folder.appendingPathComponent("sessions"))
        for fork in [false, true] {
            let worker = fork ? UUID().uuidString : session.lowercased()
            let data = #"{"workers":{"demo":{"pid":72,"sessionId":"\#(worker)","dispatch":{"source":"respawn","launch":{"fork":\#(fork),"sessionId":"/demo/\#(session).jsonl"}}}}}"#
            try Data(data.utf8).write(to: roster)
            spy.writers = AccountMoveWriters.records(roots: [root], alive: { $0 == 72 && $1 == nil })
            let live = await c.previewRelocation(items(world), to: target)
            XCTAssertTrue(live.allowed.isEmpty)
            XCTAssertTrue(spy.writers.contains { $0.sessionID == worker })
            spy.writers = AccountMoveWriters.records(roots: [root], alive: { _, _ in false })
            let dead = await c.previewRelocation(items(world), to: target)
            XCTAssertEqual(dead.allowed.count, 1)
        }
    }

    func testContextMoveRechecksWritersEvenWithEmptyStatusCache() async throws {
        for running in [false, true] {
            let world = World(), spy = Spy()
            let id = world.addSession("Hafen", running: running, status: .idle)
            let external = try XCTUnwrap(world.sessions.first?.externalSessionID)
            let c = coordinator(world, spy)
            let plan = world.dependencies.plan(world.sessions, [world.project], "Studio")
            let decision = c.decide(plan: plan, targetTrustsProject: { _ in true })
            XCTAssertEqual(decision.actionableCount, 1)
            if running {
                spy.onStopped = { [weak spy] in spy?.scheduled.insert(external.lowercased()) }
            } else {
                spy.writers = [.init(profileName: "main", pid: 77, sessionID: external, kind: "interactive")]
            }
            let outcome = await c.execute(decision, targetName: "Studio")
            XCTAssertTrue(world.moved.isEmpty)
            XCTAssertFalse(world.resumed.contains(id))
            XCTAssertFalse(outcome.failed.isEmpty)
        }
    }

    func testPreviewAndExecutionUseFreshRecordsWithoutStatusWatcher() throws {
        let world = World()
        let id = world.addSession("Karte", running: false)
        let session = try XCTUnwrap(world.sessions.first), external = try XCTUnwrap(session.externalSessionID)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var profiles = ClaudeAccountProfiles()
        profiles.homeDirectory = folder
        let root = ClaudeSessionRegistry.Root(profileName: "main", url: folder)
        func scan() -> AccountMoveWriters.Snapshot {
            .init(records: AccountMoveWriters.records(roots: [root], alive: { pid, _ in pid == 77 }))
        }
        XCTAssertFalse(scan().preventsMove(id, external))
        let record = #"{"pid":77,"sessionId":"\#(external)","kind":"interactive"}"#
        try Data(record.utf8).write(to: folder.appendingPathComponent("77.json"))
        let fresh = scan()
        let candidates = AccountMoveFacts.candidates(for: [session], projects: [world.project], target: "Studio",
            profiles: profiles, writers: fresh, isRunning: { _ in false })
        XCTAssertTrue(candidates[0].externalWriter)
        XCTAssertTrue(fresh.preventsMove(id, external))
    }


    func testPendingSwitchReportsBlockedBeforeAndAfterStopAndOnlyRecoversSafeSource() async throws {
        for stop in [false, true] {
            for leaves in [false, true] {
                let world = World(), spy = Spy()
                let id = world.addSession("Papier", running: true, status: .idle)
                let external = try XCTUnwrap(world.sessions.first?.externalSessionID)
                let c = coordinator(world, spy)
                c.schedule([(id, .turnRunning)], targetProfile: "Atelier", targetName: "Atelier")
                spy.onScan = { [weak spy] n in
                    if n == (stop ? 2 : 1) { spy?.writers = [.init(profileName: "main", pid: 77, sessionID: external)] }
                    if n > 2 && leaves { spy?.writers = [] }
                }
                await c.recheckPending()
                XCTAssertTrue(c.pending.isEmpty && world.moved.isEmpty)
                XCTAssertEqual(world.terminated, stop ? [id] : [])
                XCTAssertEqual(world.resumed, stop && leaves ? [id] : [])
                let notice = try XCTUnwrap(c.relocationHistory.notices.first)
                XCTAssertEqual(notice.title, "Papier")
                XCTAssertEqual(notice.expiration?.sessionID, id)
                XCTAssertEqual(notice.expiration?.destination.name, "Atelier")
                XCTAssertTrue(notice.target.contains("Atelier"))
                let message = try XCTUnwrap(notice.failure)
                XCTAssertTrue(message.contains(AccountMovePlanner.SkipReason.externalWriter.label))
                XCTAssertEqual(message.contains(String(localized: "The chat remains stopped.")), stop && !leaves)
                XCTAssertEqual(message.contains(String(localized: "Resume requested in the original account.")), stop && leaves)
                await c.recheckPending()
                XCTAssertEqual(c.relocationHistory.notices.count, 1)
            }
        }
    }

    func testPendingSwitchOnUserStoppedChatReportsBlockWithoutResume() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Legende", running: false)
        let c = coordinator(world, spy)
        c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        spy.scheduled.insert(try XCTUnwrap(world.sessions.first?.externalSessionID).lowercased())
        await c.recheckPending()
        XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty && world.resumed.isEmpty)
        XCTAssertEqual(c.relocationHistory.notices.first?.title, "Legende")
        XCTAssertNotNil(c.relocationHistory.notices.first?.failure)
    }


    func testPendingSwitchNeverRestartsChangedSourceAndReportsResumeFailure() async throws {
        for changed in [true, false] {
            let world = World(), spy = Spy()
            let id = world.addSession("Atlas", running: true, status: .idle)
            spy.sourceChanged = changed
            spy.failResume = !changed
            if changed {
                let external = try XCTUnwrap(world.sessions.first?.externalSessionID).lowercased()
                spy.onScan = { [weak spy] n in
                    spy?.writers = n == 2 ? [.init(profileName: "main", pid: 82, sessionID: external)] : []
                }
            }
            let c = coordinator(world, spy)
            c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
            await c.recheckPending()
            XCTAssertTrue(world.resumed.isEmpty)
            let notice = try XCTUnwrap(c.relocationHistory.notices.first)
            XCTAssertNotNil(notice.failure)
            XCTAssertEqual(notice.expiration != nil, changed)
            XCTAssertEqual(world.moved.isEmpty, changed)
        }
    }


    func testDeferredFailureCanBeRetriedOnlyThroughNewPreview() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Garten", running: true, status: .idle)
        let c = coordinator(world, spy)
        spy.scheduled.insert(try XCTUnwrap(world.sessions.first?.externalSessionID).lowercased())
        c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        await c.recheckPending()
        let retry = try XCTUnwrap(c.relocationHistory.notices.first?.expiration)
        XCTAssertFalse(retry.fromBulkMove)
        spy.scheduled = []
        await c.recheckPending()
        XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty)
        c.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        await c.recheckPending()
        XCTAssertEqual(world.moved.map(\.sessionID), [id]); XCTAssertTrue(c.relocationHistory.notices.isEmpty)
    }


    func testRosterPIDReuseUsesProcessStampNotSessionAge() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = SupervisorRosterReader.rosterURL(configDir: folder)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = ClaudeSessionRegistry.Root(profileName: "main", url: folder.appendingPathComponent("sessions"))
        let data = #"{"workers":{"a":{"pid":75,"sessionId":"Atlas","startedAt":1000,"procStart":"Sat Oct 17 10:12:17 2026"},"b":{"pid":76,"sessionId":"Buch","startedAt":1000,"procStart":"Sat Oct 17 10:12:18 2026"}}}"#
        try Data(data.utf8).write(to: url)
        let records = AccountMoveWriters.records(roots: [root], alive: { pid, stamp in
            // Beide PIDs existieren, nur die zweite gehört noch zum ursprünglichen Worker.
            stamp == nil || (pid == 76 && stamp == "Sat Oct 17 10:12:18 2026")
        })
        XCTAssertEqual(records.map(\.sessionID), ["Buch"])
        let legacy = #"{"workers":{"a":{"pid":75,"sessionId":"Atlas","startedAt":1000}}}"#
        try Data(legacy.utf8).write(to: url)
        let saved = try XCTUnwrap(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        for delta in [-10.0, 60.0] {
            let rows = AccountMoveWriters.records(roots: [root], alive: { _, _ in true },
                                                processStart: { _ in saved.addingTimeInterval(delta) })
            XCTAssertEqual(rows.isEmpty, delta > 0)
        }
    }


    func testRecheckingAfterAnotherTurnKeepsOriginalDeadline() async throws {
        let world = World(), spy = Spy()
        let id = world.addSession("Skizze", running: true, status: .idle)
        let c = coordinator(world, spy), original = world.clock
        c.schedule([(id, .turnRunning)], targetProfile: "Atelier", targetName: "Atelier")
        world.clock = original.addingTimeInterval(AccountSwitchCoordinator.maxPendingAge - 1)
        spy.onScan = { [weak world] _ in world?.status[id] = .working }
        await c.recheckPending()
        XCTAssertEqual(c.pending[id]?.since, original)
        world.clock = world.clock.addingTimeInterval(2)
        await c.recheckPending()
        XCTAssertNil(c.pending[id]); XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty)
    }

}
