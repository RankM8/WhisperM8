import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class RegieSidebarLayoutTests: XCTestCase {
    func testShortListsYieldSpaceAndCollapsedHeaderSitsAtTheBottom() {
        for available in [CGFloat(0), 40, 140, 300, 650] {
            let top = RegieSidebarLayout.upperHeight(available: available, upper: 900, lower: 900, collapsed: false)
            XCTAssertGreaterThanOrEqual(top, 0)
            XCTAssertLessThanOrEqual(top, available)
            if available >= 140 {
                XCTAssertGreaterThanOrEqual(top, 86)
                XCTAssertGreaterThanOrEqual(available - top, 54)
            }
            XCTAssertEqual(RegieSidebarLayout.upperHeight(available: available, upper: 0, lower: 0,
                                                         collapsed: true), available)
        }
        XCTAssertEqual(RegieSidebarLayout.upperHeight(available: 400, upper: 32, lower: 900, collapsed: false), 32)
        XCTAssertEqual(RegieSidebarLayout.upperHeight(available: 400, upper: 900, lower: 30, collapsed: false), 370)
        XCTAssertEqual(RegieSidebarLayout.upperHeight(available: 400, upper: 32, lower: 30, collapsed: false), 32)
        XCTAssertEqual(RegieSidebarLayout.upperHeight(available: 400, upper: 0, lower: 900, collapsed: false), 0)
    }

    func testChosenShareMovesTheSplitButNeverHidesAListOrLeavesAGap() {
        func top(_ share: Double, _ available: CGFloat = 600, upper: CGFloat = 900, lower: CGFloat = 900) -> CGFloat {
            RegieSidebarLayout.upperHeight(available: available, upper: upper, lower: lower, collapsed: false, share: share)
        }
        XCTAssertEqual(top(0.25), 150)
        XCTAssertEqual(top(0.8), 480)
        XCTAssertEqual(top(0.25, 400), 100, "Der Anteil folgt der Fensterhöhe")
        XCTAssertEqual(top(0.001), 54)
        XCTAssertEqual(top(1), 546)
        XCTAssertEqual(top(0.9, 80), 40)
        XCTAssertEqual(top(0.9, 0), 0)
        XCTAssertEqual(top(0.8, upper: 200), 200, "Unter einer kurzen oberen Liste bleibt keine Lücke")
        XCTAssertEqual(top(0.2, lower: 100), 500, "Unter einer kurzen unteren Liste bleibt keine Lücke")
        XCTAssertEqual(RegieSidebarLayout.upperHeight(available: 600, upper: 900, lower: 900, collapsed: true, share: 0.2), 600)
    }

    func testStoredShareStopsAtTheReachableEdge() {
        let room = RegieSidebarRoom()
        XCTAssertEqual(room.share(top: 200), 0, "Vor dem ersten Layout bleibt es bei automatisch")
        room.update(.init(available: 600, upper: 300, lower: 900))
        // Weit über das Ende hinaus gezogen: gemerkt wird die sichtbare Lage,
        // der nächste Zug nach oben greift damit sofort.
        XCTAssertEqual(room.top(share: room.share(top: 5_000)), 300)
        XCTAssertEqual(room.top(share: room.share(top: -5_000)), 54)
        XCTAssertGreaterThan(room.share(top: -5_000), 0, "0 hieße wieder automatisch")
        XCTAssertEqual(room.top(share: room.share(top: 210)), 210)
    }

    /// Echte Mausereignisse an die echte Ansicht, eigenes Einstellungsfach.
    func testMouseDragMovesTheHeaderKeepsItAfterReopeningAndDoubleClickResets() throws {
        let suite = "RegieSidebarSplit.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        final class Seen { var header = CGFloat.nan; var rowBuilds = 0 }
        let size = NSSize(width: 292, height: 600)
        func open(_ seen: Seen) -> (NSWindow, () -> Void) {
            let view = RegieSidebarLists(searching: false, hasUpper: true, collapsed: .constant(false), count: 9, add: {}) {
                Color.clear.frame(height: 900)
            } filters: {
                Color.clear.frame(height: 32)
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("list")).minY }) { seen.header = $0 - 37 }
            } rows: { _ in
                let _ = seen.rowBuilds += 1
                Color.clear.frame(height: 900)
            }.coordinateSpace(name: "list").defaultAppStorage(defaults).frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5_000, y: -5_000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            // Gesten kommen nur in eingereihten Fenstern an: durchsichtig und außerhalb des Bildschirms.
            window.alphaValue = 0
            window.orderFrontRegardless()
            return (window, {
                for _ in 0..<3 {
                    host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                }
            })
        }
        func send(_ type: NSEvent.EventType, _ y: CGFloat, to window: NSWindow, clicks: Int = 1) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 90, y: size.height - y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)))
        }
        let seen = Seen()
        let (window, settle) = open(seen)
        defer { window.contentView = nil; window.close() }
        settle()
        let automatic = seen.header, builds = seen.rowBuilds
        XCTAssertGreaterThan(automatic, 250)

        try send(.leftMouseDown, automatic + 4, to: window)
        for step in stride(from: CGFloat(20), through: 160, by: 20) {
            try send(.leftMouseDragged, automatic + 4 - step, to: window)
            settle()
        }
        XCTAssertEqual(seen.header, automatic - 160, accuracy: 3, "Der Kopf folgt schon während des Ziehens")
        XCTAssertEqual(defaults.double(forKey: "agentSidebarChatsSplit"), 0, "Gemerkt wird erst beim Loslassen")
        try send(.leftMouseUp, automatic - 156, to: window)
        settle()
        XCTAssertEqual(seen.header, automatic - 160, accuracy: 3)
        XCTAssertGreaterThan(defaults.double(forKey: "agentSidebarChatsSplit"), 0)
        XCTAssertEqual(seen.rowBuilds, builds, "Ziehen darf die Chatzeilen nicht neu bauen")

        let again = Seen()
        let (second, settleAgain) = open(again)
        defer { second.contentView = nil; second.close() }
        settleAgain()
        XCTAssertEqual(again.header, automatic - 160, accuracy: 3)
        for clicks in 1...2 {
            try send(.leftMouseDown, again.header + 4, to: second, clicks: clicks)
            try send(.leftMouseUp, again.header + 4, to: second, clicks: clicks)
        }
        settleAgain()
        XCTAssertEqual(again.header, automatic, accuracy: 1)
        XCTAssertEqual(defaults.double(forKey: "agentSidebarChatsSplit"), 0)
    }

    private final class Probe {
        var proxy: ScrollViewProxy?
        var filters = CGRect.null
        var tasks = CGRect.null
        var lastUpper = CGRect.null
        var lastLower = CGRect.null
        let workspace = SidebarNavigationRow.workspace(UUID())
        let chat = SidebarNavigationRow.chat(UUID())
    }

    /// Dieselben Scroll-Ziele wie Controller und Workspace-Sprung, aber ohne
    /// Eingaben oder Aufrufe an eine laufende App. Die Fenster bleiben unsichtbar.
    private func measure(height: CGFloat, collapsed: Bool = false, enabled: Bool = true,
                         searching: Bool = false, plansClosed: Bool = false, hasUpper: Bool = true,
                         check: (Probe, () -> Void) throws -> Void) throws {
        let suite = "RegieSidebarLayoutTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(enabled, forKey: PreferenceKeys.scheduledTasksEnabled)
        defaults.set(plansClosed, forKey: "agentScheduledTasksSectionCollapsed")
        let probe = Probe()
        let tasks = ScheduledTasksFixtureData()
        let content = RegieSidebarDock(normal: true) {
            RegieSidebarLists(searching: searching, hasUpper: hasUpper && !searching, collapsed: .constant(collapsed),
                              count: 24, add: {}) {
                if !searching {
                    Color.clear.frame(height: 900)
                    Color.clear.frame(height: 26).controllerListRow(probe.workspace)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("dock")) }) { probe.lastUpper = $0 }
                }
            } filters: {
                Color.clear.frame(height: 32)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("dock")) }) { probe.filters = $0 }
            } rows: { proxy in
                Color.clear.frame(height: 900).onAppear { probe.proxy = proxy }
                Color.clear.frame(height: 26).controllerListRow(probe.chat)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("dock")) }) { probe.lastLower = $0 }
            }
        } tasks: {
            VStack(spacing: 0) {
                ScheduledTasksSidebarSection(selectedTaskID: nil, selectedRunSessionID: nil,
                    listHeight: .init(value: ScheduledTasksSidebarSection.maxListHeight(sidebarHeight: height)),
                    model: tasks.model(), expandedTaskIDs: [tasks.failing.id, tasks.running.id])
            }.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("dock")) }) { probe.tasks = $0 }
        }
        .coordinateSpace(name: "dock")
        .defaultAppStorage(defaults)
        // Befehle und Fußzeile belegen zusammen 148 pt.
        .frame(width: 292, height: height - 148)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 292, height: height - 148),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        settle()
        try check(probe, settle)
    }

    func testControllerAndWorkspaceJumpScrollOnlyTheIntendedList() throws {
        for height in [CGFloat(420), 760] {
            try measure(height: height) { probe, settle in
                let proxy = try XCTUnwrap(probe.proxy)
                let filters = probe.filters, tasks = probe.tasks
                XCTAssertEqual(tasks.maxY, height - 148, accuracy: 1)
                XCTAssertGreaterThanOrEqual(tasks.height, 37 + 26)
                XCTAssertGreaterThanOrEqual(filters.minY - 37, 80)
                XCTAssertGreaterThanOrEqual(tasks.minY - filters.maxY, 52)
                XCTAssertGreaterThan(probe.lastLower.minY, tasks.minY)
                proxy.scrollTo(probe.chat)
                settle()
                XCTAssertLessThanOrEqual(probe.lastLower.maxY, tasks.minY + 1)
                XCTAssertGreaterThanOrEqual(probe.lastLower.minY, filters.maxY - 1)
                XCTAssertGreaterThan(probe.lastUpper.minY, filters.minY)
                let after = probe.lastLower
                proxy.scrollTo(probe.workspace, anchor: .top)
                settle()
                XCTAssertLessThanOrEqual(probe.lastUpper.maxY, filters.minY - 37 + 1)
                XCTAssertGreaterThanOrEqual(probe.lastUpper.minY, -1)
                XCTAssertEqual(probe.lastLower, after)
                XCTAssertEqual(probe.filters, filters)
                XCTAssertEqual(probe.tasks, tasks)
            }
        }
    }

    func testSearchOverridesCollapseAndDisabledPlansReserveNoSpace() throws {
        try measure(height: 420, collapsed: true, enabled: false, searching: true) { probe, settle in
            XCTAssertTrue(probe.filters.isNull)
            XCTAssertTrue(probe.lastUpper.isNull)
            XCTAssertEqual(probe.tasks.height, 0)
            let proxy = try XCTUnwrap(probe.proxy)
            proxy.scrollTo(probe.chat)
            settle()
            XCTAssertEqual(probe.lastLower.maxY, 420 - 148, accuracy: 3)
        }
    }

    func testNoUpperSectionStartsAtTopAndClosedPlansOnlyUseTheirHeader() throws {
        try measure(height: 420, plansClosed: true, hasUpper: false) { probe, _ in
            XCTAssertTrue(probe.lastUpper.isNull)
            XCTAssertEqual(probe.filters.minY, 28, accuracy: 1)
            XCTAssertEqual(probe.tasks.height, 37, accuracy: 1)
            XCTAssertEqual(probe.tasks.maxY, 420 - 148, accuracy: 1)
        }
    }

    func testNoScheduledTasksLeaveTheWholeHeightToBothLists() throws {
        try measure(height: 420, enabled: false) { probe, settle in
            XCTAssertEqual(probe.tasks.height, 0)
            let proxy = try XCTUnwrap(probe.proxy)
            proxy.scrollTo(probe.chat)
            settle()
            XCTAssertEqual(probe.lastLower.maxY, 420 - 148, accuracy: 3)
        }
    }

    func testCollapsedListDoesNotBuildProjectContent() throws {
        try measure(height: 420, collapsed: true) { probe, _ in
            XCTAssertNil(probe.proxy)
            XCTAssertTrue(probe.filters.isNull)
            XCTAssertTrue(probe.lastLower.isNull)
            XCTAssertFalse(probe.lastUpper.isNull)
            XCTAssertGreaterThan(probe.tasks.minY, 37)
            XCTAssertEqual(probe.tasks.maxY, 420 - 148, accuracy: 1)
        }
    }
}
