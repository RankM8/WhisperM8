import XCTest
@testable import WhisperM8

final class SharedConversationCLITests: XCTestCase {
    private func record(_ id: String, pid: Int32, status: ClaudeRegistryStatus) -> ClaudeSessionRecord {
        ClaudeSessionRecord(profileName: "main", pid: pid, sessionID: id, kind: "interactive",
                            rawStatus: status.rawValue, status: status, messagingSocketPath: "/synthetic/\(pid).sock")
    }

    private func live(_ pid: Int32) -> ChatsLiveStatus {
        ChatsLiveStatus(runtimeStatus: nil, isAttachedPTY: true, canSend: false, canInterrupt: false, pid: pid)
    }

    func testBothChatsGetOnlyTheirOwnProcessEvenWhenOrderChanges() throws {
        let key = UUID().uuidString.lowercased()
        let project = UUID()
        let a = AgentChatSession(provider: .claude, projectID: project, externalSessionID: key, title: "A")
        let b = AgentChatSession(provider: .claude, projectID: project, externalSessionID: key, title: "B")
        let first = record(key, pid: 8101, status: .busy)
        let second = record(key, pid: 8102, status: .waiting)
        let snapshot = ChatsLiveSnapshot(entries: [a.id: live(first.pid), b.id: live(second.pid)], omittedAreDetached: true)
        for records in [[first, second], [second, first]] {
            for (chat, expected) in [(a, first), (b, second)] {
                let entry = ChatsSessionEntry(session: chat, projectName: "Test", projectPath: "/synthetic", sharesConversation: true)
                let own = ChatsRegistrySelection.record(for: entry, records: records, live: snapshot)
                XCTAssertEqual(own, expected)
                let estimate = ChatsRuntimeInfo(status: .idle, source: "transcriptEstimate", since: nil,
                                                revision: 12, transcriptPath: nil, transcriptSizeBytes: nil, availability: .available)
                let status = ChatsStatusProbe.overlayRegistry(estimate, record: own)
                XCTAssertEqual(status.status, expected.pid == first.pid ? .working : .awaitingInput)
                XCTAssertEqual(ChatsAddressLogic.resolve(entry: entry, records: records, live: snapshot), .address(expected))
            }
        }
    }

    func testNoPIDNoAmbiguousAddressAndNoBorrowedStatus() {
        let key = UUID().uuidString.lowercased()
        let session = AgentChatSession(provider: .claude, projectID: UUID(), externalSessionID: key, title: "A")
        let entry = ChatsSessionEntry(session: session, projectName: "Test", projectPath: "/synthetic", sharesConversation: true)
        let other = record(key, pid: 8102, status: .busy)
        let snapshots: [ChatsLiveSnapshot?] = [nil, .init(entries: [:], omittedAreDetached: true),
            .init(entries: [session.id: live(8101)], omittedAreDetached: true),
            .init(entries: [session.id: live(8102), UUID(): live(8102)], omittedAreDetached: true)]
        for live in snapshots {
            XCTAssertNil(ChatsRegistrySelection.record(for: entry, records: [other], live: live))
            XCTAssertEqual(ChatsAddressLogic.resolve(entry: entry, records: [other], live: live), .unavailable(.notRunning))
        }
        var plain = entry
        plain.sharesConversation = false
        XCTAssertEqual(ChatsAddressLogic.resolve(entry: plain, records: [other], live: nil), .address(other))
        XCTAssertNil(ChatsRegistrySelection.record(for: plain, records: [other, record(key, pid: 8101, status: .idle)], live: nil))
    }

    func testInvalidProfileOrWorkerCannotStandInForAnInteractiveTab() {
        let key = UUID().uuidString.lowercased()
        let chat = AgentChatSession(provider: .claude, projectID: UUID(), externalSessionID: key, title: "A")
        let entry = ChatsSessionEntry(session: chat, projectName: "Test", projectPath: "/synthetic", sharesConversation: true)
        let snapshot = ChatsLiveSnapshot(entries: [chat.id: live(8101)], omittedAreDetached: true)
        var worker = record(key, pid: 8101, status: .busy)
        worker.kind = "bg"
        var foreign = record(key, pid: 8101, status: .busy)
        foreign.profileName = "other"
        for candidate in [worker, foreign, record("other", pid: 8101, status: .busy)] {
            XCTAssertNil(ChatsRegistrySelection.record(for: entry, records: [candidate], live: snapshot))
        }
    }
    func testQuietSharedTranscriptKeepsIdleOrStoppedButNeverBorrowsActivity() {
        let chat = AgentChatSession(provider: .claude, projectID: UUID(), externalSessionID: "same", title: "Test", status: .closed)
        let entry = ChatsSessionEntry(session: chat, projectName: "Test", projectPath: "/synthetic", sharesConversation: true)
        let detached = ChatsLiveSnapshot(entries: [:], omittedAreDetached: true)
        for status in [AgentSessionRuntimeStatus.idle, .stopped, .working, .awaitingInput] {
            let estimate = ChatsRuntimeInfo(status: status, source: "transcriptEstimate", since: Date(), revision: 4,
                                            transcriptPath: nil, transcriptSizeBytes: 4, availability: .available)
            let result = ChatsStatusProbe.resolveRegistry(estimate, entry: entry, records: [], snapshot: detached)
            if status == .idle || status == .stopped {
                XCTAssertEqual(result, estimate)
                XCTAssertEqual(ChatsStatusProbe.resolveRegistry(estimate, entry: entry, records: [], snapshot: nil), estimate)
            } else {
                XCTAssertNil(result.status)
            }
            let busy = record("same", pid: 123, status: .busy)
            let other = ChatsStatusProbe.resolveRegistry(estimate, entry: entry, records: [busy], snapshot: detached)
            XCTAssertNotEqual(other.status, .working)
            XCTAssertNotEqual(other.status, .awaitingInput)
        }
    }

    func testWorkspaceMarksBothOwnersBeforeFilteringTheSelection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("sessions.json")
        let project = AgentProject(name: "Test", path: root.path)
        let key = UUID().uuidString
        var first = AgentChatSession(provider: .claude, projectID: project.id, externalSessionID: "old", title: "A")
        first.confirmForegroundSession(key.lowercased())
        let second = AgentChatSession(provider: .claude, projectID: project.id, externalSessionID: key, title: "B", status: .archived)
        let unrelated = AgentChatSession(provider: .claude, projectID: project.id, externalSessionID: "third", title: "C")
        try AgentWorkspaceRepository(fileURL: path).save(.init(projects: [project], sessions: [first, second, unrelated]))
        let view = ChatsWorkspaceReader(workspaceFileURL: path, uiStateFileURL: root.appendingPathComponent("ui.json")).load()
        XCTAssertEqual(view.entries.map(\.sharesConversation), [true, true, false])
        let active = record(key, pid: 8101, status: .busy)
        let snapshot = ChatsLiveSnapshot(entries: [first.id: live(active.pid)], omittedAreDetached: true)
        XCTAssertEqual(ChatsAddressLogic.resolve(entry: view.entries[0], records: [active], live: snapshot), .address(active))
        XCTAssertEqual(ChatsAddressLogic.resolve(entry: view.entries[1], records: [active], live: snapshot), .unavailable(.notRunning))
    }
}
