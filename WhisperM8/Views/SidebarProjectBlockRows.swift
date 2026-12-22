import SwiftUI

/// Erst bei aufgeklappter Herkunft: Sprung zur Gruppe, ohne den Chat zu wechseln.
struct SidebarWorkspaceHintRow: View {
    let hint: SidebarWorkspaceHint
    /// Stabile Store-Referenz wie bei `SessionListButton`: Jeder Punkt hört
    /// nur auf den Status seines Chats, die Zeile selbst beobachtet nichts.
    let statusStore: AgentSessionRuntimeStatusStore
    /// Der ausgewählte Chat steht in diesem Workspace. Die Zeile trägt dann
    /// die Auswahl, denn ist der Workspace oben eingeklappt, gibt es sonst
    /// keine sichtbare Zeile für ihn (z. B. nach dem Sprung aus einer
    /// Mitteilung).
    var containsSelection = false
    var onJump: () -> Void

    var body: some View {
        Button(action: onJump) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 12)
                    Text(verbatim: hint.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    HStack(spacing: 3) {
                        ForEach(hint.sessionIDs, id: \.self) { sessionID in
                            SidebarHintStatusDot(sessionID: sessionID, statusStore: statusStore)
                        }
                    }
                    .fixedSize()
                    Spacer(minLength: 0)
                }
                .foregroundStyle(containsSelection ? AgentTheme.textPrimary : AgentTheme.textTertiary)
                .padding(.leading, 31)
                .padding(.trailing, 10)
                .frame(height: 23)
                .contentShape(Rectangle())
                if !hint.titles.isEmpty {
                    Text(verbatim: hint.titles.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(AgentTheme.textSecondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 49).padding(.trailing, 10).padding(.bottom, 5)
                }
            }
        }
        .buttonStyle(.plain)
        .help(containsSelection
            ? String(localized: "The selected chat is in this workspace – click to show it")
            : String(localized: "These chats are shown above in the workspace"))
    }
}

/// Kleiner Status-Punkt eines Chats in der Hinweiszeile. Dieselbe Logik wie
/// in Zeile, Tab und Kopf (`AgentStatusIndicator`, kompakt); ein gestoppter
/// Chat bekommt einen leeren Platz, damit die Punkte nicht springen.
private struct SidebarHintStatusDot: View {
    let sessionID: UUID
    let statusStore: AgentSessionRuntimeStatusStore
    @State private var liveStatus: AgentSessionRuntimeStatus?

    var body: some View {
        Group {
            switch liveStatus {
            case .working, .awaitingInput, .idle, .errored:
                AgentStatusIndicator(status: liveStatus, compact: true)
            case .stopped, .none:
                Color.clear
            }
        }
        .frame(width: 7, height: 7)
        .onReceive(statusStore.statusPublisher(for: sessionID)) { liveStatus = $0 }
    }
}

/// Faltzeile „N gestoppt“ über den gestoppten Chats eines Projekts. Unter
/// „Aktiv“ zu, sonst offen; der Klick überstimmt das für diese Gruppe.
struct SidebarStoppedFoldRow: View {
    let count: Int
    let isOpen: Bool
    var onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12)
                Text("Inactive chats").font(.system(size: 11))
                Text(verbatim: String(count)).font(.system(size: 11).monospacedDigit())
                Spacer(minLength: 0)
            }
            .foregroundStyle(AgentTheme.textTertiary)
            .padding(.leading, 35)
            .padding(.trailing, 8)
            .frame(minHeight: 24, maxHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? String(localized: "Hide stopped chats") : String(localized: "Show stopped chats"))
    }
}

/// Trenner vor den Projekten ohne laufende Chats (WM8-80).
struct SidebarCalmProjectsBand: View {
    var body: some View {
        Text("No running chats")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AgentTheme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }
}
