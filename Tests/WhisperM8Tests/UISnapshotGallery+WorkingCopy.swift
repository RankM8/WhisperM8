import CoreGraphics
import SwiftUI
@testable import WhisperM8

/// Fixtures für die Arbeitsordner-Marke (WM8-60): Kachelkopf mit Konto-Marke
/// und Ort/Branch (breit und schmal), dazu Tab und Seitenleisten-Zeile mit dem
/// kleinen Zeichen.
extension UISnapshotGallery {
    private static let workingCopyCases: [(title: String, account: String, copy: AgentWorkingCopy)] = [
        ("Demo · Übersicht", "main",
         AgentWorkingCopy(kind: .mainFolder, path: "/Users/demo/repos/atelier", name: nil, branch: "main",
                          defaultBranch: "main", source: .shell)),
        ("Demo · Shop", "main",
         AgentWorkingCopy(kind: .repository, path: "/Users/demo/sammlung/shop", name: "shop", branch: "main")),
        ("Demo · Lager", "main",
         AgentWorkingCopy(kind: .repository, path: "/Users/demo/sammlung/lager", name: "lager", branch: "main")),
        ("Demo · Sammelordner", "main",
         AgentWorkingCopy(kind: .folder, path: "/Users/demo/sammlung", name: nil, branch: nil)),
        ("Demo · Arbeitskopie", "main",
         AgentWorkingCopy(kind: .worktree, path: "/Users/demo/kopie/shop", name: "shop", branch: "main", source: .write)),
        ("Demo · Tastatur", "main",
         AgentWorkingCopy(kind: .mainFolder, path: "/Users/demo/repos/atelier", name: nil,
                          branch: "feat/insel-tastatur", defaultBranch: "main", source: .write)),
        ("Demo · Aufgaben", "main",
         AgentWorkingCopy(kind: .worktree, path: "/Users/demo/repos/atelier/.claude/worktrees/aufgaben",
                          name: "aufgaben", branch: "feat/aufgaben", defaultBranch: "main")),
        ("Demo · Sehr langer Titel für den schmalen Kopf", "Studio",
         AgentWorkingCopy(kind: .worktree, path: "/Users/demo/repos/atelier/.claude/worktrees/bindung-fremdes-transcript",
                          name: "bindung-fremdes-transcript", branch: "feat/arbeitsordner-anzeige")),
        ("Demo · Zähler", "main",
         AgentWorkingCopy(kind: .worktree, path: "/Users/demo/repos/atelier/.claude/worktrees/neustart",
                          name: "neustart", branch: "neustart/integration")),
        ("Codex · Notizen", "main",
         AgentWorkingCopy(kind: .otherFolder, path: "/tmp/skizze", name: "skizze", branch: nil)),
    ]

    private struct HeaderRow: View {
        let title: String
        let account: String
        let copy: AgentWorkingCopy

        var body: some View {
            HStack(spacing: 8) {
                Circle().fill(AgentTheme.statusWorking).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AgentTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Text(account)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AgentTheme.textTertiary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(AgentTheme.textTertiary.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                    .layoutPriority(0.5)
                AgentWorkingCopyBadge(copy: copy)
                Spacer(minLength: 6)
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AgentTheme.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(AgentTheme.hover, in: RoundedRectangle(cornerRadius: 3))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(AgentTheme.header)
        }
    }

    /// Die echten kompakten Zeilen: Auswahl ohne Minus, Hover mit Minus,
    /// Ticket und Ortsmarke nebeneinander, auch auf der schmalen Breite.
    @MainActor
    private static func tabAndSidebar() -> Fixture {
        let store = AgentSessionRuntimeStatusStore()
        let project = AgentProject(name: "Atelier", path: "/demo/atelier", color: "#3D6DF2")
        let rows = workingCopyCases.map { item in
            var session = AgentChatSession(provider: .claude, projectID: project.id, title: item.title)
            session.workingCopy = item.copy
            store.setStatus(.idle, for: session.id)
            return session
        }
        let action = SidebarCloseAction.endSession
        func column(_ width: CGFloat) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows.indices, id: \.self) { index in
                    if index < 5 {
                        PinnedSessionRow(session: rows[index], project: project, isSelected: index == 1,
                                         statusStore: store, closeIcon: action.icon, closeHelp: action.help,
                                         onSelect: {}, onClose: {}, isHovered: index == 2)
                    } else {
                        SessionListButton(session: rows[index], isSelected: index == 6, isOpenTab: true,
                                          accentColorHex: nil, statusStore: store, isAutoRenaming: false,
                                          closeIcon: action.icon, closeHelp: action.help,
                                          onSelect: {}, onClose: {}, isHovered: index == 7)
                    }
                }
            }.frame(width: width).background(AppTheme.sidebar)
        }
        return Fixture(name: "arbeitsordner-tab-seitenleiste", size: CGSize(width: 720, height: 360),
                       storage: [PreferenceKeys.ticketBoardEnabled: true]) {
            AnyView(VStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { index in
                        ChatTabButton(session: rows[index], project: project, isSelected: index == 1,
                                      isMultiSelected: false, statusStore: store, width: 133, onSelect: {}, onClose: {})
                    }
                }.background(AgentTheme.tabBar)
                HStack(spacing: 12) { column(276); column(354) }
            }
            .environment(\.regieTicketKeys, { $0 == rows[2].id || $0 == rows[7].id ? ["DEMO-12"] : [] })
            .environment(\.regieTicketAction, { _ in })
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(AgentTheme.background))
        }
    }

    @MainActor
    static func workingCopyFixtures() -> [Fixture] {
        // Breit (Einzelkachel) und schmal (vier Spalten, ~400 pt je Kachel).
        func headers(_ name: String, width: CGFloat) -> Fixture {
            Fixture(name: "arbeitsordner-kachelkopf-\(name)", size: CGSize(width: width, height: 325)) {
                AnyView(VStack(spacing: 1) {
                    ForEach(Array(workingCopyCases.enumerated()), id: \.offset) { _, item in
                        HeaderRow(title: item.title, account: item.account, copy: item.copy)
                    }
                }
                .background(AgentTheme.border)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AgentTheme.background))
            }
        }
        return [
            headers("breit", width: 720),
            headers("schmal", width: 424),
            tabAndSidebar(),
        ]
    }
}
