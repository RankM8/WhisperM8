import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class RegieInboxMenuTests: XCTestCase {
    private final class Probe {
        var menuIDs: [UUID] = []
        var lookups = 0
        func menu(_ chat: AgentChatSession) -> AnyView {
            menuIDs.append(chat.id)
            return AnyView(Button("Test") {})
        }
    }

    func testStatusChangesInALargeInboxNeverBuildSessionMenus() throws {
        let runtime = AgentSessionRuntimeStatusStore()
        let projectID = UUID()
        let chats = (0..<600).map { i in
            AgentChatSession(id: UUID(), provider: .claude, projectID: projectID, title: "Text \(i)",
                             lastActivityAt: Date(timeIntervalSince1970: Double(1000 - i)), createdManually: true)
        }
        let byID = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0) })
        for (i, chat) in chats.enumerated() {
            runtime.setStatus(i < 40 ? .working : .idle, for: chat.id)
        }
        let probe = Probe()
        let inbox = RegieInbox(projects: [], spaces: [], selection: nil, query: "", round: .constant(nil),
            scope: .constant(nil), saved: .constant(false), choose: { _ in }, read: { _, _ in }, menu: probe.menu,
            runtime: runtime, lookup: { probe.lookups += 1; return byID[$0] },
            collapsed: .constant([]), searchFolds: .constant([]))
        let host = NSHostingView(rootView: inbox)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        XCTAssertGreaterThanOrEqual(probe.lookups, chats.count)
        let initial = probe.lookups
        for i in 0..<20 {
            runtime.setStatus(.idle, for: chats[i].id)
            runtime.setStatus(.working, for: chats[40 + i].id)
            settle()
        }
        XCTAssertGreaterThan(probe.lookups, initial, "Die Ansicht muss die Änderungen wirklich verarbeitet haben")
        XCTAssertEqual(runtime.statuses.values.filter { $0 == .working }.count, 40)
        XCTAssertEqual(probe.menuIDs.count, 0, "Menüaufbau ohne Rechtsklick")
        // Gegenprobe: das Menü wird nicht unterschlagen und gehört zur richtigen Zeile.
        _ = RegieMailMenu(chat: chats[42], build: probe.menu).body
        XCTAssertEqual(probe.menuIDs, [chats[42].id])
    }
}
