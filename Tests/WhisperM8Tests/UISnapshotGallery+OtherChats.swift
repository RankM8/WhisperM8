import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    static func otherChatsFixture() -> Fixture {
        Fixture(name: "regie-weitere-chats", size: CGSize(width: 1171, height: 420)) {
            let sample = OtherChatsSample(now: Date())
            let store = AgentSessionRuntimeStatusStore()
            store.setStatus(.working, for: sample.chats[0].id)
            store.setStatus(.idle, for: sample.chats[1].id)

            @MainActor func column(_ scope: SidebarScope, empty: Bool = false) -> some View {
                let snapshot = sample.snapshot(scope, empty: empty)
                return VStack(alignment: .leading, spacing: 2) {
                    RegieSectionHeader(title: "Other chats", count: 0, collapsed: .constant(false), help: "") {
                        Image(systemName: "plus").frame(width: 22, height: 24)
                    }
                    let example = OtherChatsExample(sample: sample, snapshot: snapshot, scope: scope, store: store)
                    example.filters
                    example.rows
                }
                .frame(width: 292).frame(maxHeight: .infinity, alignment: .topLeading).background(AgentTheme.sidebar)
            }
            return AnyView(HStack(spacing: 1) {
                column(.active)
                column(.recent)
                column(.all)
                column(.active, empty: true)
            }.background(AgentTheme.border))
        }
    }
}


/// Zeigt in beiden Galerien dieselben echten Projektgruppen und Filter.
@MainActor
struct OtherChatsExample {
    let sample: OtherChatsSample
    let snapshot: AgentSidebarSnapshot
    let scope: SidebarScope
    let store: AgentSessionRuntimeStatusStore

    var filters: some View {
        HStack(spacing: 6) {
            SidebarScopeSegments(scope: scope, counts: snapshot.scopeCounts, onSelect: { _ in })
            Image(systemName: SidebarLayout.grouped.toggleIcon).frame(width: 30, height: 26)
        }.padding(.horizontal, 8).padding(.bottom, 6)
    }

    @ViewBuilder var rows: some View {
        if snapshot.chatListIsEmpty { SidebarScopeEmptyHint {} }
        ForEach(Array(snapshot.visibleProjects.enumerated()), id: \.element.id) { index, project in
            if index == snapshot.firstCalmProjectIndex { SidebarCalmProjectsBand() }
            ProjectChatGroup(
                project: project, blocks: snapshot.projectBlocks[project.id] ?? SidebarProjectBlocks(),
                isExpanded: scope != .recent || project.id != sample.projects[1].id,
                selectedSessionID: sample.chats[0].id, multiSelection: [], openTabIDs: [],
                onSelectProject: {}, onToggleExpanded: {}, onSelectSession: { _ in }, onNewChat: { _ in },
                canOpenAsWorkspace: snapshot.activeSessionIDsByProject[project.id] != nil,
                onOpenAsWorkspace: {}, onCloseSession: { _ in }, sidebarScope: scope, onRename: { _, _ in },
                sessionMenu: { _ in AnyView(EmptyView()) }, subagentChildMenu: { _ in AnyView(EmptyView()) },
                statusStore: store, autoRenamingSessionIDs: [], onRenameProjectRequest: { _ in },
                onSetProjectColor: { _, _ in }, onChooseProjectIcon: { _ in }, onAutoDetectProjectIcon: { _ in },
                onClearProjectIcon: { _ in }, onDeleteProject: { _ in }, onSessionDrop: { _, _, _ in },
                onProjectDrop: { _, _ in }, showsOrigins: scope == .recent,
                olderIDs: snapshot.olderByProject[project.id] ?? [])
        }
    }
}
