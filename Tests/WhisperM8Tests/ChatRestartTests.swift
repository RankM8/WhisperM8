import XCTest
@testable import WhisperM8

@MainActor
final class ChatRestartTests: XCTestCase {
    private let external = UUID().uuidString.lowercased()
    private let project = AgentProject(name: "Test", path: NSTemporaryDirectory())
    private let source = ClaudeRegistryStatusSource(rootsProvider: { [] })
    private let scheduled = ScheduledTasksOverviewModel(dependencies: .init(
        load: { .init() }, scheduler: { nil }, afterChange: {}))

    private func session() -> AgentChatSession {
        AgentChatSession(provider: .claude, projectID: project.id, externalSessionID: external,
                         title: "Test", status: .running, hasLaunchedInitialPrompt: true)
    }

    private func record(_ pid: Int32) -> ClaudeSessionRecord {
        ClaudeSessionRecord(profileName: "main", pid: pid, sessionID: external.uppercased(), kind: "interactive")
    }

    func testAnotherChatOrUnattributedTerminationStillBlocks() {
        let chat = session()
        let ledger = ProcessTerminationLedger(startTimeOf: { _ in 100 })
        source.apply(pid: 101, record: record(101))
        for owner in [nil, session().id] {
            ledger.noteTerminating(pid: 101, localID: owner)
            XCTAssertEqual(AgentSessionReadAlong.liveWriter(session: chat, ownProcessRunning: false,
                registry: source, scheduled: scheduled, ledger: ledger)?.pid, 101)
        }
    }

    func testOtherWriterAndScheduledRunStillBlockWhilePredecessorEnds() {
        let chat = session()
        let ledger = ProcessTerminationLedger(startTimeOf: { _ in 100 })
        ledger.noteTerminating(pid: 101, localID: chat.id)
        func writer(_ records: [ClaudeSessionRecord], tasks: [String: String] = [:]) -> AgentSessionReadAlong.Writer? {
            AgentSessionReadAlong.writer(session: chat, ownProcessRunning: false, registry: records,
                                          activeRunTasks: tasks, isOwnPredecessor: { ledger.isOwnPredecessor(pid: $0, of: chat.id) })
        }
        XCTAssertEqual(writer([record(101), record(102)])?.pid, 102)
        XCTAssertEqual(writer([record(102), record(101)])?.pid, 102)
        XCTAssertEqual(writer([record(101)], tasks: [external: "Testlauf"]),
                       .init(pid: nil, account: nil, scheduledTask: "Testlauf"))
    }

    func testReusedPIDAndExpiredTerminationStillBlock() {
        let chat = session()
        var now = Date()
        var start: UInt64? = 100
        let ledger = ProcessTerminationLedger(window: 30, now: { now }, startTimeOf: { _ in start })
        source.apply(pid: 101, record: record(101))
        func writer() -> AgentSessionReadAlong.Writer? {
            AgentSessionReadAlong.liveWriter(session: chat, ownProcessRunning: false,
                                             registry: source, scheduled: scheduled, ledger: ledger)
        }
        ledger.noteTerminating(pid: 101, localID: chat.id)
        XCTAssertNil(writer())
        start = nil
        XCTAssertNil(writer(), "Prozess schon beendet, Eintrag noch im Cache")
        start = 200
        XCTAssertEqual(writer()?.pid, 101, "Die neue PID gehört nicht dem Vorgänger")
        start = 100
        now.addTimeInterval(31)
        XCTAssertEqual(writer()?.pid, 101, "Keine dauerhafte Ausnahme")
    }

    func testRestartResumesBeforeRegistryRemovalWithoutSecondClick() throws {
        // Echte lokale PTYs, aber keine Anmeldung und kein Anbieterprozess.
        let chat = session()
        let registry = AgentTerminalRegistry(termination: .inert)
        let command = AgentLaunchCommand(executablePath: "/bin/sleep", arguments: ["30"],
                                         workingDirectory: project.path, keyboardProfile: .claudeCodeChat)
        var launches = 0
        func start() -> AgentTerminalController {
            registry.startController(sessionID: chat.id, command: command,
                                     onLaunched: { launches += 1 }, onTerminated: { _ in })
        }
        defer { registry.terminate(sessionID: chat.id) }
        let first = start()
        let pid = try XCTUnwrap(first.processID)
        source.apply(pid: pid, record: record(pid))
        registry.terminate(sessionID: chat.id)
        XCTAssertNil(registry.controller(for: chat.id))
        XCTAssertEqual(source.records(forExternalSessionID: external).count, 1)
        let writer = AgentSessionReadAlong.liveWriter(session: chat, ownProcessRunning: false,
                                                       registry: source, scheduled: scheduled)
        guard writer == nil else { return XCTFail("Der eigene Vorgänger blockiert den Neustart als fremder Schreiber") }
        var builder = AgentCommandBuilder(commandResolver: { "/usr/local/bin/\($0)" })
        builder.gptFastModeEnabledResolver = { false }
        builder.extraArgumentsResolver = { _ in [] }
        builder.backgroundWorkerResolver = { _, _ in nil }
        let records = source.records(forExternalSessionID: external)
        builder.runningSessionProcessResolver = {
            ClaudeSessionRunningGuard.runningForegroundProcess(sessionID: $0, in: records, localID: chat.id)
        }
        XCTAssertEqual(try builder.command(for: chat, project: project).arguments, ["--resume", external])
        let replacement = start()
        XCTAssertNotEqual(try XCTUnwrap(replacement.processID), pid)
        source.apply(pid: pid, record: nil)
        XCTAssertTrue(registry.controller(for: chat.id) === replacement)
        XCTAssertTrue(replacement.isRunning)
        XCTAssertEqual(launches, 2)
    }
}
