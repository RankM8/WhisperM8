import AppKit
import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class SidebarChatLineTests: XCTestCase {
    func testOnlyAnExactLeadingKeyWithContentCanDisappear() {
        for title in ["BUCH-8", "BUCH-8  ", "BUCH-8 · ", "BUCH-8:", "BUCH-8 — ", "BUCH-8 - ",
                      "BUCH-81 Falz", "BUCH-8a Falz", "BUCH-8-Neu", "BUCH-8_test", "BUCH-8/3", "buch-8 Falz",
                      "Weiter mit BUCH-8", "BUCH-7 Falz"] {
            XCTAssertEqual(SidebarChatText.title(title, showing: "BUCH-8"), title)
        }
        for title in ["BUCH-8 Falz", "BUCH-8: Falz", "BUCH-8 · Falz", "BUCH-8 — Falz", "BUCH-8 - Falz"] {
            XCTAssertEqual(SidebarChatText.title(title, showing: "BUCH-8"), "Falz")
        }
        XCTAssertEqual(SidebarChatText.title("BUCH-8 BUCH-8 Falz", showing: "BUCH-8"), "BUCH-8 Falz")
    }

    func testElapsedUsesCompletedUnitsAndNoClock() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        for (seconds, label) in [(-12, "<1m"), (0, "<1m"), (59, "<1m"), (60, "1m"), (480, "8m"), (3599, "59m"),
                                 (3600, "1h"), (10800, "3h"), (86399, "23h"), (86400, "1T"), (172800, "2T")] {
            XCTAssertEqual(SidebarChatText.elapsed(now.addingTimeInterval(-Double(seconds)), now: now, day: "T"), label)
        }
        XCTAssertEqual(SidebarChatText.elapsed(now.addingTimeInterval(-172800), now: now, day: "d"), "2d")
    }

    private enum Row: CaseIterable { case project, workspace, pin }
    private final class Actions {
        var tickets: [UUID] = []
        var selected = 0
        var closed = 0
    }

    @ViewBuilder private func row(_ row: Row, _ chat: AgentChatSession, store: AgentSessionRuntimeStatusStore,
                                  actions: Actions, hover: Bool, selected: Bool = false,
                                  action: SidebarCloseAction = .archive) -> some View {
        let select = { actions.selected += 1 }
        let close = { actions.closed += 1 }
        switch row {
        case .project:
            SessionListButton(session: chat, isSelected: selected, isOpenTab: true, accentColorHex: nil,
                              statusStore: store, isAutoRenaming: false, closeIcon: action.icon, closeHelp: action.help,
                              onSelect: select, onClose: close, isHovered: hover)
        case .workspace, .pin:
            PinnedSessionRow(session: chat, project: nil, isSelected: selected, statusStore: store,
                             closeIcon: action.icon, closeHelp: action.help, inWorkspace: row == .workspace,
                             onSelect: select, onClose: close, isHovered: hover)
        }
    }

    private func image(_ kind: Row, title: String, keys: [String], width: CGFloat = 276,
                       enabled: Bool = true, clickable: Bool = true) throws -> NSBitmapImageRep {
        let chat = AgentChatSession(provider: .claude, projectID: UUID(), title: title)
        let store = AgentSessionRuntimeStatusStore()
        store.setStatus(.idle, for: chat.id)
        let suite = "SidebarTicket.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(enabled, forKey: PreferenceKeys.ticketBoardEnabled)
        let action: ((UUID) -> Void)? = clickable ? { _ in } : nil
        let view = row(kind, chat, store: store, actions: Actions(), hover: false)
            .environment(\.regieTicketKeys, { _ in keys }).environment(\.regieTicketAction, action)
            .defaultAppStorage(defaults)
        let data = try ViewSnapshotRenderer.pngData(view, size: CGSize(width: width, height: 26),
                                                    appearance: .light, scale: 2, settle: 0.04)
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }

    private func buttons(_ node: NSObject) -> [NSObject] {
        func attribute(_ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        if attribute("accessibilityRole") as? String == "AXButton" { return [node] }
        return (attribute("accessibilityChildren") as? [NSObject] ?? []).flatMap { buttons($0) }
    }

    func testAccessibleTimeAndIndependentTicketAndCloseTargets() throws {
        try checkTargets(minus: false, selected: false, status: .stopped)
    }

    func testMinusOnlyAppearsOnHoverEvenWhenSelected() throws {
        for selected in [false, true] {
            for status in [AgentSessionRuntimeStatus.stopped, .working, .awaitingInput, .idle] {
                try checkTargets(minus: true, selected: selected, status: status)
            }
        }
    }

    private func checkTargets(minus: Bool, selected: Bool, status: AgentSessionRuntimeStatus) throws {
        _ = NSApplication.shared
        let suite = "SidebarControls.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PreferenceKeys.ticketBoardEnabled)
        let store = AgentSessionRuntimeStatusStore()
        var chat = AgentChatSession(provider: .claude, projectID: UUID(), title: "BUCH-8 Falz prüfen und freigeben")
        chat.lastActivityAt = Date().addingTimeInterval(-480)
        store.setStatus(status, for: chat.id)
        let date = chat.lastActivityAt.formatted(date: .abbreviated, time: .standard)
        for kind in Row.allCases {
            var originalFrames: [CGRect] = []
            for hover in [false, true] {
                let actions = Actions()
                let end: SidebarCloseAction = kind == .workspace ? .endAndRemoveFromWorkspace : .endSession
                let view = row(kind, chat, store: store, actions: actions, hover: hover, selected: selected,
                               action: minus ? end : .archive)
                    .environment(\.regieTicketKeys, { _ in ["BUCH-8", "BUCH-3"] })
                    .environment(\.regieTicketAction, { actions.tickets.append($0) })
                    .environment(\.accessibilityEnabled, true).defaultAppStorage(defaults)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 276, height: 26),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.contentView = nil; window.close() }
                host.layoutSubtreeIfNeeded()
                _ = host.accessibilityChildren()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                // SwiftUI stellt die AX-Methoden auch auf Knoten bereit, die
                // NSAccessibilityProtocol nicht ausdrücklich deklarieren.
                let targets: [AnyObject] = buttons(host).map { $0 as AnyObject }
                    .sorted { $0.accessibilityFrame().minX < $1.accessibilityFrame().minX }
                let showsClose = !minus || hover
                let count = showsClose ? 3 : 2
                XCTAssertEqual(targets.count, count, "\(kind), \(status), Auswahl \(selected), Hover \(hover)")
                guard targets.count == count else { continue }
                let frames = targets.map { $0.accessibilityFrame() }
                if hover { XCTAssertEqual(Array(frames.prefix(originalFrames.count)), originalFrames) }
                else { originalFrames = frames }
                XCTAssertLessThanOrEqual(frames[0].maxX, frames[1].minX)
                if showsClose {
                    XCTAssertLessThanOrEqual(frames[1].maxX, frames[2].minX)
                    XCTAssertGreaterThanOrEqual(frames[2].width, 22)
                    XCTAssertGreaterThanOrEqual(frames[2].height, 22)
                }
                let label = targets[0].accessibilityLabel() ?? targets[0].accessibilityTitle() ?? ""
                XCTAssertTrue(label.contains(chat.title), label)
                if status == .stopped { XCTAssertTrue(label.contains(date), label) }
                let ticketLabel = targets[1].accessibilityLabel() ?? targets[1].accessibilityTitle() ?? ""
                XCTAssertTrue(ticketLabel.contains("BUCH-8") && ticketLabel.contains("BUCH-3"), ticketLabel)
                XCTAssertTrue(targets[1].accessibilityPerformPress())
                XCTAssertEqual(actions.tickets, [chat.id])
                XCTAssertEqual(actions.closed, 0)
                if showsClose {
                    XCTAssertTrue(targets[2].accessibilityPerformPress())
                    XCTAssertEqual(actions.closed, 1)
                }
                XCTAssertEqual(actions.selected, 0)
                XCTAssertTrue(targets[0].accessibilityPerformPress())
                XCTAssertEqual(actions.selected, 1)
                XCTAssertEqual(actions.closed, showsClose ? 1 : 0)
            }
        }
    }

    func testRenderedTitleFollowsOnlyTheVisibleButton() throws {
        for kind in Row.allCases {
            let title = "BUCH-8 Falz"
            let keys = ["BUCH-8", "BUCH-3"]
            let linked = try image(kind, title: title, keys: keys)
            let projected = try image(kind, title: "Falz", keys: keys)
            let plain = try image(kind, title: title, keys: [])
            func equal(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, points: Range<Int>) -> Bool {
                for x in (points.lowerBound * 2)..<(points.upperBound * 2) {
                    for y in 0..<a.pixelsHigh where a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) { return false }
                }
                return true
            }
            XCTAssertTrue(equal(linked, projected, points: 0..<276), "\(kind): doppelter Schlüssel")
            XCTAssertFalse(equal(linked, plain, points: 178..<238), "\(kind): Ticket fehlt")
            XCTAssertTrue(equal(try image(kind, title: title, keys: keys.reversed()), plain, points: 0..<125))
            XCTAssertTrue(equal(try image(kind, title: title, keys: keys, enabled: false), plain, points: 0..<276))
            XCTAssertTrue(equal(try image(kind, title: title, keys: keys, clickable: false), plain, points: 0..<276))
            let longKey = "DRUCKVORSCHAU-1234567890"
            let longTitle = longKey + " Falz prüfen"
            XCTAssertTrue(equal(try image(kind, title: longTitle, keys: [longKey]),
                                try image(kind, title: longTitle, keys: []), points: 0..<276))
        }
    }
}
