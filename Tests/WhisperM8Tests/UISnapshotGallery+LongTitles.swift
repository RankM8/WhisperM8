import SwiftUI
@testable import WhisperM8

/// Lange Titel in den Chat-Zeilen der Seitenleiste (Zeit, Status und
/// Nutzungsgrenze rechts) und die Konto-Marke im Kachelkopf.
extension UISnapshotGallery {
    @MainActor
    static func longTitleFixtures() -> [Fixture] {
        [sidebarLongTitles(), sidebarPointer(), accountBadges()]
    }

    @MainActor
    private static func sidebarLongTitles() -> Fixture {
        let statusStore = AgentSessionRuntimeStatusStore()
        let project = AgentProject(name: "demo", path: "/Users/demo/repos/demo", color: "#3D6DF2")
        let title = "Export: Spalten prüfen, Fehler beheben und Vorlage anpassen"
        // Lang genug: Die Liste entsteht vor dem ersten Bild eines vollen Laufs.
        let soon = Date().addingTimeInterval(95 * 60)
        let later = Date().addingTimeInterval(5 * 24 * 3600)

        func chat(_ title: String, _ status: AgentSessionRuntimeStatus? = nil, reset: Date? = nil,
                  continues: Bool = false, kind: AgentSessionKind? = nil, elsewhere: Bool = false) -> AgentChatSession {
            var session = AgentChatSession(provider: .claude, projectID: project.id, title: title)
            session.createdManually = true
            session.status = .closed
            session.kind = kind
            session.lastActivityAt = Date().addingTimeInterval(-3 * 24 * 3600 - 60)
            if elsewhere {
                session.workingCopy = AgentWorkingCopy(
                    kind: .worktree, path: "/Users/demo/repos/demo-export", name: "demo-export", branch: "export")
            }
            if let reset {
                session.usageLimit = AgentUsageLimit(
                    resetsAt: reset, kind: "five_hour", since: nil, autoContinues: continues)
            }
            if let status { statusStore.setStatus(status, for: session.id) }
            return session
        }
        let chats: [AgentChatSession] = [
            chat("Kurzer Titel"),
            chat(title),
            chat(title, .working),
            chat(title, .awaitingInput),
            chat("Kurzer Titel", .idle, reset: soon),
            chat(title, .idle, reset: soon),
            chat(title, .idle, reset: soon, continues: true),
            chat(title, .idle, reset: later),
            chat(title, .idle, reset: later, continues: true),
            chat(title, .idle, reset: soon, continues: true, kind: .backgroundChat, elsewhere: true),
            chat(title, .idle, reset: later, continues: true, kind: .backgroundChat, elsewhere: true),
        ]
        func column(_ width: CGFloat) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(chats) { session in
                    SessionListButton(session: session, isSelected: false, isOpenTab: false, accentColorHex: nil,
                                      statusStore: statusStore, isAutoRenaming: false, childCount: session.workingCopy == nil ? 0 : 3,
                                      onSelect: {}, onClose: {})
                }
                SessionListButton(session: chats[6], isSelected: false, isOpenTab: false, accentColorHex: nil,
                                  statusStore: statusStore, isAutoRenaming: false, indentAsSubagent: true,
                                  onSelect: {}, onClose: {})
                SessionListButton(session: chats[1], isSelected: true, isOpenTab: true, accentColorHex: nil,
                                  statusStore: statusStore, isAutoRenaming: false, onSelect: {}, onClose: {})
                Divider()
                ForEach([1, 5, 6, 8], id: \.self) { index in
                    PinnedSessionRow(session: chats[index], project: project, isSelected: false,
                                     statusStore: statusStore, slotBadge: "S2", onSelect: {}, onClose: {})
                }
            }
            .padding(.vertical, 8)
            .frame(width: width, alignment: .leading)
            .background(AppTheme.sidebar)
        }
        return Fixture(name: "sidebar-lange-titel", size: CGSize(width: 680, height: 530)) {
            AnyView(HStack(alignment: .top, spacing: 16) {
                column(SidebarWidthResolver.minWidth)
                column(354)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }
    }

    /// Je Chat drei Zeilen untereinander: ruhig, überfahren, ausgewählt. Der
    /// Titel endet in allen dreien an derselben Stelle; rechts steht dann der
    /// Schließen-Knopf, wo vorher Zeit oder Limit standen.
    @MainActor
    private static func sidebarPointer() -> Fixture {
        let statusStore = AgentSessionRuntimeStatusStore()
        let project = AgentProject(name: "demo", path: "/Users/demo/repos/demo", color: "#3D6DF2")
        let title = "Export: Spalten prüfen, Fehler beheben und Vorlage anpassen"
        func chat(_ reset: Date? = nil, continues: Bool = false) -> AgentChatSession {
            var session = AgentChatSession(provider: .claude, projectID: project.id, title: title)
            session.createdManually = true
            session.status = .closed
            session.lastActivityAt = Date().addingTimeInterval(-3 * 24 * 3600 - 60)
            if let reset {
                session.usageLimit = AgentUsageLimit(resetsAt: reset, kind: "five_hour", since: nil, autoContinues: continues)
                statusStore.setStatus(.idle, for: session.id)
            }
            return session
        }
        let soon = Date().addingTimeInterval(95 * 60)
        let chats = [chat(), chat(soon), chat(soon, continues: true)]
        func column(_ width: CGFloat) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(chats) { session in
                    ForEach(0..<3, id: \.self) { pointer in
                        SessionListButton(session: session, isSelected: pointer == 2, isOpenTab: pointer == 2,
                                          accentColorHex: nil, statusStore: statusStore, isAutoRenaming: false,
                                          onSelect: {}, onClose: {}, isHovered: pointer == 1)
                    }
                    Spacer().frame(height: 6)
                }
                Divider()
                ForEach(chats) { session in
                    ForEach(0..<3, id: \.self) { pointer in
                        PinnedSessionRow(session: session, project: project, isSelected: pointer == 2,
                                         statusStore: statusStore, slotBadge: "S2", onSelect: {}, onClose: {},
                                         isHovered: pointer == 1)
                    }
                    Spacer().frame(height: 6)
                }
            }
            .padding(.vertical, 8)
            .frame(width: width, alignment: .leading)
            .background(AppTheme.sidebar)
        }
        return Fixture(name: "sidebar-hover-auswahl", size: CGSize(width: 680, height: 560)) {
            AnyView(HStack(alignment: .top, spacing: 16) {
                column(SidebarWidthResolver.minWidth)
                column(354)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }
    }

    /// Der Kachelkopf ist nachgebaut, die Marke ist die echte.
    @MainActor
    private static func accountBadges() -> Fixture {
        func chat(_ title: String, profile: String? = nil, kind: AgentSessionKind? = nil) -> AgentChatSession {
            var session = AgentChatSession(provider: .claude, projectID: UUID(), title: title)
            session.claudeProfileName = profile
            session.kind = kind
            return session
        }
        let chats = [
            chat("Export: Spalten prüfen"),
            chat("Export: Spalten prüfen", profile: "abc"),
            chat("Export: Spalten prüfen", profile: "firmenkonto"),
            chat("Export", profile: "sehr-langer-profilname"),
            chat("Export: Spalten prüfen, Fehler beheben und Vorlage anpassen", profile: "firmenkonto"),
            chat("Terminal", kind: .terminal),
        ]
        func head(_ session: AgentChatSession, focused: Bool) -> some View {
            HStack(spacing: 8) {
                AgentStatusIndicator(status: .awaitingInput)
                Text(session.title)
                    .font(.system(size: 12, weight: focused ? .semibold : .regular))
                    .foregroundStyle(focused ? AgentTheme.textPrimary : AgentTheme.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: "#3D6DF2")).frame(width: 13, height: 13)
                AgentAccountBadge(session: session).layoutPriority(0.5)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AgentTheme.textTertiary)
                Spacer(minLength: 6)
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(AgentTheme.textSecondary)
            }
            .padding(.horizontal, 10)
            .frame(height: AgentChatsView.gridPaneHeaderHeight)
            .background(AgentTheme.header)
        }
        return Fixture(name: "konto-marke", size: CGSize(width: 720, height: 420)) {
            AnyView(HStack(alignment: .top, spacing: 14) {
                ForEach([CGFloat(400), 260], id: \.self) { width in
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach([true, false], id: \.self) { focused in
                            ForEach(chats) { head($0, focused: focused).frame(width: width) }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }
    }
}
