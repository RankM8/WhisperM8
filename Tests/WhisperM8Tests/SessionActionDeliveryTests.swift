import SwiftUI
import XCTest
@testable import WhisperM8

/// Keine echten Prozesse: Der produktive Empfänger meldet an der Stelle, an
/// der die Detailansicht sonst den Start bzw. die Rückfrage übernimmt.
@MainActor
final class SessionActionDeliveryTests: XCTestCase {
    private func makePersistence() -> AgentSessionStore {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return AgentSessionStore(fileURL: base.appendingPathComponent("chats.json"),
                                 uiStateFileURL: base.appendingPathComponent("ui.json"))
    }

    private func makeStore() -> AgentWindowStore {
        AgentWindowStore(persistence: makePersistence())
    }

    private func detached(_ store: AgentWindowStore, chat: UUID) -> UUID {
        let primary = store.primaryWindowID
        store.openTab(chat, in: primary)
        store.openTab(UUID(), in: primary)
        return store.detachToNewWindow(chat, from: primary)
    }

    func testOwnerReceivesStartAndRestartAfterLateMountOnlyOnce() throws {
        for kind in [AgentSessionActionRequest.Kind.start, .restart] {
            let store = makeStore(), chat = UUID()
            let source = store.primaryWindowID, owner = detached(store, chat: chat)
            let previous = store.selectedSession(in: source)
            store.openTab(UUID(), in: owner)
            store.setTicketsMode(true, in: owner)
            let controller = kind == .restart ? UUID() : nil
            let request = AgentSessionActionRequest(sessionID: chat, kind: kind)
            var focused: [UUID] = []
            XCTAssertTrue(store.routeRuntimeAction(request, from: source, runningControllerID: controller) { focused.append($0) })
            XCTAssertEqual(focused, [owner])
            XCTAssertFalse(store.hidesChatContent(in: owner))
            XCTAssertEqual(store.selectedSession(in: owner), chat)
            XCTAssertEqual(store.selectedSession(in: source), previous)
            XCTAssertFalse(store.openTabIDs(in: source).contains(chat))
            let pending = try XCTUnwrap(store.pendingRuntimeActions[owner])
            XCTAssertNil(store.takeRuntimeAction(pending, in: source, session: chat, runningControllerID: controller))
            XCTAssertNil(store.takeRuntimeAction(pending, in: owner, session: UUID(), runningControllerID: controller))
            // Noch keine Detailansicht: beliebig viele andere Fensteränderungen dazwischen.
            for _ in 0..<20 { store.setSelectedProject(UUID(), in: source) }
            var delivered: [AgentSessionActionRequest] = []
            func mount() {
                let receiver = SessionActionReceiver(store: store, windowID: owner, sessionID: chat,
                    runningControllerID: { controller }, perform: { delivered.append($0) })
                let host = NSHostingView(rootView: Color.clear.frame(width: 180, height: 80).modifier(receiver))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 80),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
                window.contentView = nil
                window.close()
            }
            mount()
            mount()
            XCTAssertEqual(delivered, [request])
            XCTAssertNil(store.pendingRuntimeActions[owner])
        }
    }

    func testAlreadyMountedViewReceivesNewRequestWithoutChangingSelection() {
        let store = makeStore(), chat = UUID()
        let owner = store.primaryWindowID
        store.openTab(chat, in: owner)
        var delivered: [AgentSessionActionRequest] = []
        let receiver = SessionActionReceiver(store: store, windowID: owner, sessionID: chat,
            runningControllerID: { nil }, perform: { delivered.append($0) })
        let host = NSHostingView(rootView: Color.clear.frame(width: 180, height: 80).modifier(receiver))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
        let request = AgentSessionActionRequest(sessionID: chat, kind: .start)
        XCTAssertTrue(store.routeRuntimeAction(request, from: owner, runningControllerID: nil) { _ in XCTFail() })
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
        XCTAssertEqual(delivered, [request])
    }

    func testSelectionChangeMoveClosureAndHiddenContentCancelEvenWhenReturning() throws {
        for action in 0..<5 {
            let store = makeStore(), chat = UUID()
            let source = store.primaryWindowID, owner = detached(store, chat: chat)
            let request = AgentSessionActionRequest(sessionID: chat, kind: .start)
            XCTAssertTrue(store.routeRuntimeAction(request, from: source, runningControllerID: nil) { _ in })
            let pending = try XCTUnwrap(store.pendingRuntimeActions[owner])
            switch action {
            case 0: store.openTab(UUID(), in: owner)
            case 1: store.moveTab(chat, from: owner, to: source, before: nil)
            case 2: store.closeTab(chat, in: owner)
            case 3: store.setTicketsMode(true, in: owner)
            default: store.showScheduledTask(UUID(), in: owner)
            }
            XCTAssertNil(store.pendingRuntimeActions[owner])
            if store.hasWindow(owner) { store.navigateToSession(chat, in: owner) }
            XCTAssertNil(store.takeRuntimeAction(pending, in: owner, session: chat, runningControllerID: nil))
        }
    }

    func testRestartDoesNotKillAReplacementAndStaleCallbackCannotClaimANewerAction() throws {
        let store = makeStore(), chat = UUID(), controller = UUID()
        let owner = store.primaryWindowID
        let restart = AgentSessionActionRequest(sessionID: chat, kind: .restart)
        XCTAssertFalse(store.routeRuntimeAction(restart, from: owner, runningControllerID: nil) { _ in })
        XCTAssertTrue(store.routeRuntimeAction(restart, from: owner, runningControllerID: controller) { _ in })
        let older = try XCTUnwrap(store.pendingRuntimeActions[owner])
        let next = AgentSessionActionRequest(sessionID: chat, kind: .restart)
        XCTAssertTrue(store.routeRuntimeAction(next, from: owner, runningControllerID: controller) { _ in })
        XCTAssertNil(store.takeRuntimeAction(older, in: owner, session: chat, runningControllerID: controller))
        let fresh = try XCTUnwrap(store.pendingRuntimeActions[owner])
        XCTAssertNil(store.takeRuntimeAction(fresh, in: owner, session: chat, runningControllerID: UUID()))
        XCTAssertNil(store.pendingRuntimeActions[owner])
    }

    func testOnlyMatchingGridPaneCanStartAndLateRunningProcessCancelsStart() throws {
        let persistence = makePersistence(), first = UUID(), second = UUID()
        let store = AgentWindowStore(persistence: persistence)
        for id in [first, second] {
            _ = try persistence.upsertSession(AgentChatSession(id: id, provider: .claude, projectID: UUID(),
                                                             title: "Test", createdManually: true))
        }
        let owner = store.primaryWindowID
        store.createGridWorkspace(name: "Test", slots: [first, second], activateIn: owner)
        XCTAssertEqual(store.activeGridWorkspace(in: owner)?.occupiedSessionIDs, [first, second])
        let start = AgentSessionActionRequest(sessionID: second, kind: .start)
        XCTAssertFalse(store.routeRuntimeAction(start, from: owner, runningControllerID: UUID()) { _ in })
        XCTAssertTrue(store.routeRuntimeAction(start, from: owner, runningControllerID: nil) { _ in })
        XCTAssertTrue(store.showsGrid(in: owner))
        let action = try XCTUnwrap(store.pendingRuntimeActions[owner])
        XCTAssertNil(store.takeRuntimeAction(action, in: owner, session: first, runningControllerID: nil))
        XCTAssertNil(store.takeRuntimeAction(action, in: owner, session: second, runningControllerID: UUID()))
        XCTAssertNil(store.takeRuntimeAction(action, in: owner, session: second, runningControllerID: nil))
    }
}
