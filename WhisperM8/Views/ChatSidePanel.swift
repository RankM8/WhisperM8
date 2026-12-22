import SwiftUI

/// Rechte Spalte der Agent-Chats: „Changes“ am gewählten Projekt, „Tickets“
/// am gewählten Chat (WM8-145). Ohne Ticket-Ansicht, ohne Chat, bei
/// Terminal-Tabs und im Ticket-Modus gibt es keine Reiter, und die Spalte
/// sieht aus wie vorher.
///
/// Nur der gezeigte Reiter lebt: Im Ticket-Reiter läuft weder Git noch der
/// Datei-Wächter. Deshalb merkt sich diese Ansicht die eingeklappten Ordner.
struct ChatSidePanel: View, Equatable {
    let project: AgentProject?
    /// Chat für den Reiter „Tickets“; `nil`, wenn es ihn hier nicht gibt.
    let chat: ChatTicketsChat?
    var tickets: ChatTickets = .shared
    var environment: ChatTicketsEnvironment = .live
    var chatProject: AgentProject? = nil
    var fileRequest: Binding<RegieFileRequest?> = .constant(nil)
    let onOpenPHPStorm: () -> Void
    /// Für Tests: was bei jedem Zeichnen gezeigt wird (`nil` = keine Reiter).
    var onBody: (ChatSideTab?, Int) -> Void = { _, _ in }

    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false
    @State private var shown = ShownValue<Shown>()
    /// Zählt hoch, wenn sich an der gezeigten Kopfzeile etwas geändert hat.
    @State private var redraws = 0
    /// Eingeklappte Ordner je Projektpfad.
    @State private var collapsed: [String: Set<String>] = [:]

    /// Was die Kopfzeile zeigt, und für welchen Chat das gilt.
    private struct Shown: Equatable {
        var chat: ChatTicketsChat
        var tab: ChatSideTab
        var count: Int
    }

    /// Die Closures zählen nicht: Sie tun für dasselbe Projekt immer dasselbe.
    /// So zeichnet ein Statuswechsel im Fenster die Spalte nicht neu.
    nonisolated static func == (lhs: ChatSidePanel, rhs: ChatSidePanel) -> Bool {
        lhs.project == rhs.project && lhs.chat == rhs.chat && lhs.chatProject == rhs.chatProject
    }

    var body: some View {
        let current = read()
        let _ = (PerformanceCounters.shared.count(.bodyChatSidePanel), redraws, onBody(current?.tab, current?.count ?? 0))
        let _ = shown.value = current
        // Ein Aufbau für beide Fälle: Kommt oder geht nur die Reiterzeile,
        // bleibt „Changes“ stehen und lädt nicht neu.
        VStack(spacing: 0) {
            if let current {
                ChatSideTabBar(tab: current.tab, count: current.count, showTickets: ticketsEnabled) { tickets.choose($0, chatID: current.chat.id) }
                Divider().overlay(AgentTheme.border)
            }
            if let current, current.tab == .files {
                RegieFilePreview(project: chatProject, request: fileRequest, chatID: current.chat.id).id(current.chat.id)
            } else if let current, current.tab == .tickets {
                ChatTicketsPanel(chat: current.chat, tickets: tickets, environment: environment)
            } else {
                changes(isTopmost: current == nil)
            }
        }
        .background(AgentTheme.background)
        .onReceive(tickets.changes) {
            if read() != shown.value { redraws += 1 }
        }
    }

    /// `nil` heißt: keine Reiter.
    private func read() -> Shown? {
        guard let chat else { return nil }
        let tab = tickets.tab(of: chat.id)
        return Shown(chat: chat, tab: !ticketsEnabled && tab == .tickets ? .changes : tab,
                     count: ticketsEnabled ? tickets.tickets(of: chat.id).count : 0)
    }

    private func changes(isTopmost: Bool) -> some View {
        let path = project?.path ?? ""
        return ProjectDetailPanel(
            project: project,
            collapsedIDs: Binding(get: { collapsed[path] ?? [] }, set: { collapsed[path] = $0 }),
            isTopmost: isTopmost,
            onOpenPHPStorm: onOpenPHPStorm
        )
    }
}

/// Die zwei Reiter. Rechts bleibt immer Platz, um das Fenster zu verschieben;
/// „Aktualisieren“ steht deshalb unten im Ticket-Reiter.
struct ChatSideTabBar: View {
    let tab: ChatSideTab
    let count: Int
    var showTickets: Bool = true
    let choose: (ChatSideTab) -> Void

    static let fontSize: CGFloat = 12
    static let height: CGFloat = 34
    static let tabPadding: CGFloat = 4
    static let edge: CGFloat = 8
    /// So viel bleibt auch bei der schmalsten Spalte zum Verschieben.
    static let minimumDragWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: 2) {
            button(.changes, Text("Changes"), badge: 0)
            button(.files, Text("Files"), badge: 0)
            if showTickets { button(.tickets, Text("Tickets"), badge: count) }
            Spacer(minLength: Self.minimumDragWidth)
                .frame(maxHeight: .infinity)
                .windowDragArea(depth: TabStripBand.height)
        }
        .padding(.leading, Self.edge)
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Right column"))
    }

    private func button(_ target: ChatSideTab, _ title: Text, badge: Int) -> some View {
        let isSelected = tab == target
        return Button { choose(target) } label: {
            HStack(spacing: 5) {
                title.font(.system(size: Self.fontSize, weight: isSelected ? .semibold : .medium))
                if badge > 0 {
                    Text(verbatim: "\(badge)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(AgentTheme.textSecondary)
                }
            }
            .foregroundStyle(isSelected ? AgentTheme.textPrimary : AgentTheme.textSecondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Self.tabPadding)
            .frame(height: 24)
            .background(isSelected ? AgentTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Platz zum Verschieben bei einer Breite der Spalte. Pur, für den Test in
    /// beiden Sprachen. Rechnet mit der breiteren Schrift des gewählten Reiters.
    static func dragWidth(panelWidth: CGFloat, changes: String, files: String, tickets: String, count: Int) -> CGFloat {
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        let badge = count > 0 ? 5 + width("\(count)", 11) : 0
        let tabs = width(changes, fontSize) + width(files, fontSize) + width(tickets, fontSize) + badge + 6 * tabPadding
        return panelWidth - edge - tabs - 3 * 2
    }
}
