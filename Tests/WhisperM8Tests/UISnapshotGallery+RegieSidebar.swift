import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    static func regieSidebarFixtures() -> [Fixture] {
        func fixture(_ height: CGFloat, plans: Bool, notice: Bool = false, share: Double = 0) -> Fixture {
            let modes: [SidebarExampleMode] = plans ? [.closed, .open, .short] : [.closed, .empty, .search]
            let name = (plans ? "regie-leisten-\(Int(height))" : "regie-leisten-ohne-termine") + (notice ? "-umzug" : "")
                + (share > 0 ? "-gezogen-\(Int(share * 100))" : "")
            return Fixture(name: name, size: CGSize(width: 878, height: height), storage: [
                PreferenceKeys.scheduledTasksEnabled: plans, "agentScheduledTasksSectionCollapsed": false,
                "agentSidebarChatsSplit": share
            ]) {
                let history = ChatRelocation.History()
                if notice {
                    history.notices = [.init(title: "Atlas", target: "Studio", failure: nil),
                                       .init(title: "Entwurf", target: "Studio", failure: "Vorgang abgebrochen")]
                }
                return AnyView(HStack(spacing: 1) {
                    ForEach(modes, id: \.self) { mode in
                        RegieSidebarExample(mode: mode, height: height, history: history)
                    }
                }.background(AgentTheme.border))
            }
        }
        return [fixture(420, plans: true), fixture(760, plans: true), fixture(420, plans: false),
                fixture(420, plans: true, notice: true), fixture(760, plans: true, notice: true),
                fixture(760, plans: true, share: 0.25), fixture(760, plans: true, share: 0.8)]
    }
}

enum SidebarExampleMode { case closed, open, short, empty, search }

/// Die echten Listen, Filter, Projektgruppen, Zeitpläne und Fußzeile. Oben nur
/// Platzhalter in den Produktionsmaßen statt der an echte Dienste gebundenen Knöpfe.
struct RegieSidebarExample: View {
    let mode: SidebarExampleMode
    let height: CGFloat
    let history: ChatRelocation.History
    let tasks = ScheduledTasksFixtureData()
    let sample = OtherChatsSample(now: Date())
    let store = AgentSessionRuntimeStatusStore()

    var body: some View {
        let scope: SidebarScope = mode == .empty || mode == .short ? .active : .all
        let snapshot = sample.snapshot(scope, empty: mode == .empty)
        let example = OtherChatsExample(sample: sample, snapshot: snapshot, scope: scope, store: store)
        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                Label("Neuer Chat", systemImage: "plus").frame(maxWidth: .infinity).frame(height: 30)
                    .background(AgentTheme.control, in: RoundedRectangle(cornerRadius: 7))
                HStack {
                    Label(mode == .search ? "Karte" : "Chats suchen", systemImage: "magnifyingglass")
                    Spacer()
                    Image(systemName: "tray")
                }.padding(.horizontal, 9).frame(height: 30)
                .background(AgentTheme.control, in: RoundedRectangle(cornerRadius: 7))
            }.font(.system(size: 12)).padding(.horizontal, 8).padding(.top, 30).padding(.bottom, 8)

            RegieSidebarDock(normal: true) {
                RegieSidebarLists(searching: mode == .search, hasUpper: mode != .search,
                    collapsed: .constant(mode == .closed || mode == .search), count: snapshot.chatCount,
                    selection: "Wegmarken prüfen", add: {}) {
                    if mode != .search {
                        RegieSectionHeader(title: "Workspaces", count: 3, collapsed: .constant(mode == .short), help: "") {
                            Image(systemName: "plus").frame(width: 22, height: 24)
                        }
                        if mode != .short {
                            ForEach(["Redaktion", "Atelier", "Versand"], id: \.self) { title in
                                Label(title, systemImage: "chevron.down").font(.system(size: 13, weight: .medium))
                                    .padding(.leading, 14).frame(height: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(["Umschlag", "Falz prüfen", "Wegweiser", "Rückseite", "Druckbogen", "Freigabe"], id: \.self) {
                                        row($0)
                                    }
                                }.background(alignment: .leading) { SidebarGroupGuide() }
                            }
                        }
                    }
                } filters: {
                    example.filters
                } rows: { _ in
                    if mode == .search { row("Frühe Karten"); row("Kartendruck") }
                    else { example.rows }
                }
            } tasks: {
                ScheduledTasksSidebarSection(selectedTaskID: nil, selectedRunSessionID: nil,
                    listHeight: .init(value: ScheduledTasksSidebarSection.maxListHeight(sidebarHeight: height)),
                    model: tasks.model(), expandedTaskIDs: [tasks.failing.id, tasks.running.id])
            }
            ChatMoveNoticeStrip(history: history)
            SidebarFooterBar(onOpenSettings: {}) { UISnapshotGallery.sidebarFooterTrailingPlaceholders() }
        }.frame(width: 292, height: height).background(AgentTheme.sidebar)
    }

    private func row(_ title: String) -> some View {
        Label(title, systemImage: "circle").font(.system(size: 12))
            .foregroundStyle(AgentTheme.textSecondary).padding(.leading, 35)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }
}
