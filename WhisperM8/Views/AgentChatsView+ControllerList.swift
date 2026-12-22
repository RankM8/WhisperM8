import SwiftUI

/// Zeilen der Liste links für die Navigation ohne Maus (Controller).
extension AgentChatsView {
    /// Die Zeilen, die die Seitenleiste gerade zeigt, in Anzeige-Reihenfolge.
    ///
    /// Baut dasselbe Modell wie die Seitenleiste (`AgentSidebarModelBuilder`),
    /// aber nur im Ereignis-Pfad — nie aus einem Body. Was eine Projektgruppe
    /// über „N weitere anzeigen“ zusätzlich aufgeklappt hat, kennt nur die
    /// Gruppe selbst; die Navigation reicht deshalb bis zu ihrem Startlimit
    /// (und immer bis zum ausgewählten Chat).
    func controllerListRows() -> [AgentChatsListRow] {
        guard !archiveModeActive else { return [] }
        if regieInboxOpen { return regieControllerRows() }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let runningSessionIDs = terminalRegistry.activeSessionIDs
            .union(jobRuntimeModel.runningCountByParentSessionID.filter { $0.value > 0 }.keys)
            .union(jobRuntimeModel.activeSubagentSessionIDs)
        let snapshot = AgentSidebarModelBuilder.snapshot(
            workspace: workspace,
            pinnedSessionIDs: pinnedSessionIDs,
            scope: makeScopeFilter(openTabIDs: Set(openTabIDs), runningSessionIDs: runningSessionIDs),
            layout: sidebarLayout,
            query: query,
            flatVisibleLimit: flatVisibleSessionLimit,
            selectedSessionID: selectedSessionID,
            globalOpenTabIDs: windowStore.allWindowOpenTabIDs,
            gridWorkspaces: windowStore.gridWorkspaces,
            additionalMatches: regieSearchMatches(query), remainingOnly: true
        )
        let isSearching = !query.isEmpty
        let sessionsByID = Dictionary(workspace.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var input = AgentChatsListRowsBuilder.Input()
        input.pinned = snapshot.visiblePinned.map { .init(id: $0.id, projectID: $0.projectID) }
        input.isPinnedCollapsed = pinnedSectionCollapsed && !isSearching
        input.workspaces = windowStore.gridWorkspaces
            .filter { $0.sourceProjectID == nil }
            .map { entity in
                AgentChatsListRowsBuilder.Workspace(
                    id: entity.id,
                    isCollapsed: windowStore.isGridWorkspaceCollapsed(entity.id),
                    chats: entity.slots.compactMap { $0 }.compactMap { sessionsByID[$0] }
                        .map { .init(id: $0.id, projectID: $0.projectID) }
                )
            }
        input.isWorkspacesCollapsed = workspacesSectionCollapsed || isSearching
        input.isChatListHidden = chatsSectionCollapsed && !isSearching
        snapshot.fillChatList(&input, expanded: expandedProjectIDs, scope: effectiveScope,
                              openTabs: Set(openTabIDs), selected: selectedSessionID,
                              foldOverrides: windowStore.stoppedFoldOverrides)
        return AgentChatsListRowsBuilder.rows(input)
    }
}

extension AgentSidebarSnapshot {
    /// Die Suche liefert flache Treffer. In Gruppen sind Herkunft und Uhr keine Chatziele.
    @MainActor
    func fillChatList(_ input: inout AgentChatsListRowsBuilder.Input, expanded: Set<UUID>,
                      scope: SidebarScope, openTabs: Set<UUID>, selected: UUID?, foldOverrides: [UUID: Bool]) {
        if layout == .flat {
            input.flatChats = visibleFlatSessions.map { .init(id: $0.id, projectID: $0.projectID) }
            return
        }
        input.projects = visibleProjects.map { project in
            let isExpanded = expanded.contains(project.id)
            let visible = isExpanded ? ProjectChatGroup.defaultVisibleRowIDs(
                blocks: projectBlocks[project.id] ?? SidebarProjectBlocks(), scope: scope,
                isSearching: false, selectedSessionID: selected,
                stoppedFoldOverride: foldOverrides[project.id], openTabs: openTabs
            ) : []
            return AgentChatsListRowsBuilder.Project(
                id: project.id, isExpanded: isExpanded, visibleChats: visible,
                activeSessionIDs: activeSessionIDsByProject[project.id] ?? []
            )
        }
    }
}
