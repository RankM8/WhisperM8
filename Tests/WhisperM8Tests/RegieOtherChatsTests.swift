import XCTest
@testable import WhisperM8

/// Dieselben Fälle für die Logik und die Ansicht. Nur der erste Chat läuft außerhalb eines Workspaces.
struct OtherChatsSample {
    let now: Date
    let projects = ["Nordgrat", "Werkstatt", "Druck", "Lager", "Versand", "Skizzen"].enumerated().map {
        AgentProject(name: $0.element, path: "/demo/\($0.element)", createdManually: true, sortIndex: $0.offset)
    }
    let chats: [AgentChatSession]

    init(now: Date = Date(timeIntervalSince1970: 2_000_000)) {
        self.now = now
        let list = projects
        func chat(_ name: String, _ project: Int, age: TimeInterval = 0) -> AgentChatSession {
            AgentChatSession(provider: .claude, projectID: list[project].id, title: name, status: .closed,
                             lastActivityAt: now.addingTimeInterval(-age), createdManually: true)
        }
        let week = SidebarScopeFilter.defaultRecentWindow
        chats = [chat("Wegmarken prüfen", 0), chat("Höhenprofil", 0), chat("Frühe Karten", 0, age: week + 1),
                 chat("Papierwahl", 1, age: week), chat("Farbprobe", 2), chat("Bestand", 3),
                 chat("Paketliste", 4, age: week + 1)]
    }

    func snapshot(_ scope: SidebarScope, layout: SidebarLayout = .grouped, empty: Bool = false,
                  query: String = "", matches: Set<UUID> = []) -> AgentSidebarSnapshot {
        var grid = AgentGridWorkspace(slots: [chats[0].id])
        grid.sourceProjectID = projects[0].id
        let spaces = [AgentGridWorkspace(name: "Atelier", slots: [chats[1].id, chats[4].id]),
                      AgentGridWorkspace(name: "Freigabe", slots: [chats[4].id]), grid]
        let running = Set([chats[1].id, chats[4].id, chats[5].id] + (empty ? [] : [chats[0].id]))
        return AgentSidebarModelBuilder.snapshot(
            workspace: .init(projects: projects, sessions: chats), pinnedSessionIDs: [chats[5].id],
            scope: .init(scope: scope, runningSessionIDs: running, openTabIDs: [], now: now,
                         recentWindow: SidebarScopeFilter.defaultRecentWindow),
            layout: layout, query: query, flatVisibleLimit: 50, selectedSessionID: nil,
            gridWorkspaces: spaces, additionalMatches: matches, remainingOnly: true)
    }
}

final class RegieOtherChatsTests: XCTestCase {
    private let sample = OtherChatsSample()

    func testScopesCountOnlyRemainingChatsBeforeFolding() {
        let p = sample.projects, c = sample.chats
        for scope in SidebarScope.allCases {
            let grouped = sample.snapshot(scope)
            let flat = sample.snapshot(scope, layout: .flat)
            let projectCount = scope == .active ? 1 : scope == .recent ? 2 : p.count
            XCTAssertEqual(Set(grouped.visibleProjects.map(\.id)), Set(p.prefix(projectCount).map(\.id)))
            let expected = scope == .active ? [c[0]] : scope == .recent ? [c[0], c[3]] : [c[0], c[2], c[3], c[6]]
            let ids = grouped.visibleProjects.flatMap { grouped.sessionsByProject[$0.id] ?? [] }.map(\.id)
            XCTAssertEqual(Set(ids), Set(expected.map(\.id)))
            XCTAssertEqual(ids.count, expected.count)
            XCTAssertEqual(Set(flat.visibleFlatOrderIDs), Set(ids))
            for result in [flat, grouped] {
                XCTAssertEqual(result.scopeCounts, .init(active: 1, recent: 2, all: 4))
                XCTAssertEqual(result.chatCount, expected.count)
                XCTAssertEqual(result.visiblePinned.map(\.id), [c[5].id])
                XCTAssertFalse(result.chatListIsEmpty)
            }
            XCTAssertEqual(grouped.projectBlocks[p[0].id]?.workspaceHints.first?.titles, [c[1].title])
            XCTAssertEqual(grouped.olderByProject[p[0].id] ?? [], scope == .all ? [] : [c[2].id])
            XCTAssertEqual(grouped.firstCalmProjectIndex, scope == .active ? nil : scope == .recent ? 1 : 2)
        }
    }

    func testOnlyHistoryWorkspaceAndPinLeaveAnEmptyList() {
        for layout in [SidebarLayout.grouped, .flat] {
            let result = sample.snapshot(.active, layout: layout, empty: true)
            XCTAssertTrue(result.hasManualProjects)
            XCTAssertTrue(result.chatListIsEmpty)
            XCTAssertTrue(result.visibleProjects.isEmpty)
            XCTAssertNil(result.firstCalmProjectIndex)
            XCTAssertEqual(result.chatCount, 0)
            XCTAssertEqual(result.scopeCounts, .init(active: 0, recent: 2, all: 4))
            XCTAssertEqual(result.eligibleRootRowCount, 1) // nur der Pin
        }
    }

    func testWorktreeMatchesKeepOnlyTheirParentAndDisappearOnWorkspaceAssignment() {
        let parent = sample.projects[0]
        var child = sample.projects[1]
        child.parentProjectID = parent.id
        let chat = sample.chats[3]
        for assigned in [false, true] {
            let result = AgentSidebarModelBuilder.snapshot(
                workspace: .init(projects: [parent, child], sessions: [chat]), pinnedSessionIDs: [],
                scope: .init(scope: .active, runningSessionIDs: [chat.id], openTabIDs: [], now: sample.now,
                             recentWindow: SidebarScopeFilter.defaultRecentWindow),
                layout: .grouped, query: "", flatVisibleLimit: 50, selectedSessionID: chat.id,
                gridWorkspaces: assigned ? [AgentGridWorkspace(slots: [chat.id])] : [], remainingOnly: true)
            XCTAssertEqual(result.visibleProjects, assigned ? [] : [parent])
            XCTAssertEqual(result.chatCount, assigned ? 0 : 1)
            XCTAssertEqual(result.scopeCounts.active, result.chatCount)
            XCTAssertEqual(result.activeSessionIDsByProject[parent.id], [chat.id])
        }
    }

    func testRecentWithoutMatchesAndOldOpenTab() {
        let p = sample.projects, c = sample.chats
        for scope in [SidebarScope.active, .recent] {
            for open in [false, true] {
                let ids: Set<UUID> = open ? [c[6].id] : []
                let result = AgentSidebarModelBuilder.snapshot(
                    workspace: .init(projects: p, sessions: [c[2], c[4], c[5], c[6]]), pinnedSessionIDs: [c[5].id],
                    scope: .init(scope: scope, runningSessionIDs: [c[4].id], openTabIDs: ids, now: sample.now,
                                 recentWindow: SidebarScopeFilter.defaultRecentWindow),
                    layout: .grouped, query: "  ", flatVisibleLimit: 50, selectedSessionID: nil,
                    gridWorkspaces: [AgentGridWorkspace(slots: [c[4].id])], remainingOnly: true)
                XCTAssertEqual(result.visibleProjects, open ? [p[4]] : [])
                XCTAssertEqual(result.chatListIsEmpty, !open)
                XCTAssertEqual(result.scopeCounts, .init(active: ids.count, recent: ids.count, all: 2))
                XCTAssertEqual(result.chatCount, ids.count)
            }
        }
    }

    @MainActor
    func testCollapsedProjectKeepsItsCountAndHeaderButNoChatTarget() {
        let p = sample.projects, c = sample.chats
        let result = sample.snapshot(.recent)
        var input = AgentChatsListRowsBuilder.Input()
        result.fillChatList(&input, expanded: [p[0].id], scope: .recent, openTabs: [], selected: nil, foldOverrides: [:])
        XCTAssertEqual(AgentChatsListRowsBuilder.rows(input).map(\.row),
                       [.project(p[0].id), .chat(c[0].id), .project(p[1].id)])
        XCTAssertEqual(result.chatCount, 2)
        XCTAssertEqual(input.projects.last?.visibleChats, [])
    }

    @MainActor
    func testSearchReachesOldAndWorkspaceMatchesOnceEvenWithAllProjectsCollapsed() {
        let c = sample.chats
        let result = sample.snapshot(.active, query: "Paket", matches: [c[4].id, c[5].id, c[6].id])
        XCTAssertEqual(result.layout, .flat)
        XCTAssertEqual(result.visiblePinned.map(\.id), [c[5].id])
        XCTAssertEqual(result.visibleFlatOrderIDs, [c[4].id, c[6].id])
        XCTAssertEqual(result.chatCount, 2)
        XCTAssertEqual(result.scopeCounts, .init(active: 1, recent: 2, all: 4))
        var input = AgentChatsListRowsBuilder.Input()
        result.fillChatList(&input, expanded: [], scope: .all, openTabs: [], selected: nil, foldOverrides: [:])
        XCTAssertEqual(AgentChatsListRowsBuilder.rows(input).map(\.row), [.chat(c[4].id), .chat(c[6].id)])
        XCTAssertEqual(sample.snapshot(.active, query: "Frühe").visibleFlatOrderIDs, [c[2].id])
        XCTAssertTrue(sample.snapshot(.recent, query: "Unbekannt").chatListIsEmpty)
    }
}
