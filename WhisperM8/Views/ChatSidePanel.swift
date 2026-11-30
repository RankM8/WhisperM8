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
    let onOpenPHPStorm: () -> Void
    /// Für Tests: zählt, wie oft die Spalte neu gezeichnet wird.
    var onBody: () -> Void = {}

    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false
    @State private var shown: Shown?
    /// Eingeklappte Ordner je Projektpfad.
    @State private var collapsed: [String: Set<String>] = [:]

    /// Was die Kopfzeile zeigt, und für welchen Chat das gilt.
    private struct Shown: Equatable {
        var chatID: UUID
        var tab: ChatSideTab
        var count: Int
    }

    /// Die Closures zählen nicht: Sie tun für dasselbe Projekt immer dasselbe.
    /// So zeichnet ein Statuswechsel im Fenster die Spalte nicht neu.
    nonisolated static func == (lhs: ChatSidePanel, rhs: ChatSidePanel) -> Bool {
        lhs.project == rhs.project && lhs.chat == rhs.chat
    }

    var body: some View {
        let _ = (PerformanceCounters.shared.count(.bodyChatSidePanel), onBody())
        if ticketsEnabled, let chat {
            // Gehört der gemerkte Wert noch zum vorigen Chat, zählt der frische:
            // So erscheint nie kurz der falsche Reiter.
            let current = shown.flatMap { $0.chatID == chat.id ? $0 : nil } ?? read(chat)
            VStack(spacing: 0) {
                ChatSideTabBar(tab: current.tab, count: current.count) { tickets.choose($0, chatID: chat.id) }
                Divider().overlay(AgentTheme.border)
                switch current.tab {
                case .changes: changes(isTopmost: false)
                case .tickets: ChatTicketsPanel(chat: chat, tickets: tickets, environment: environment)
                }
            }
            .background(AgentTheme.background)
            .onReceive(tickets.changes) { update(chat) }
            .onChange(of: chat) { _, chat in update(chat) }
        } else {
            changes(isTopmost: true)
        }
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

    private func read(_ chat: ChatTicketsChat) -> Shown {
        Shown(chatID: chat.id, tab: tickets.tab(of: chat.id), count: tickets.tickets(of: chat.id).count)
    }

    private func update(_ chat: ChatTicketsChat) {
        let fresh = read(chat)
        if fresh != shown { shown = fresh }
    }
}

/// Die zwei Reiter. Rechts bleibt immer Platz, um das Fenster zu verschieben;
/// „Aktualisieren“ steht deshalb unten im Ticket-Reiter.
struct ChatSideTabBar: View {
    let tab: ChatSideTab
    let count: Int
    let choose: (ChatSideTab) -> Void

    static let fontSize: CGFloat = 12
    static let height: CGFloat = 34
    static let tabPadding: CGFloat = 9
    static let edge: CGFloat = 8
    /// So viel bleibt auch bei der schmalsten Spalte zum Verschieben.
    static let minimumDragWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: 2) {
            button(.changes, Text("Changes"), badge: 0)
            button(.tickets, Text("Tickets"), badge: count)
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
    static func dragWidth(panelWidth: CGFloat, changes: String, tickets: String, count: Int) -> CGFloat {
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        let badge = count > 0 ? 5 + width("\(count)", 11) : 0
        let tabs = width(changes, fontSize) + width(tickets, fontSize) + badge + 4 * tabPadding
        return panelWidth - edge - tabs - 2 * 2
    }
}
