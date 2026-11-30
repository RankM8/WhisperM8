import SwiftUI

/// Ticket-Marke am Chat: `ABC-12` oder `ABC-12 +2`, dazu ein Auge mit Zahl für
/// Tickets zur Ansicht (WM8-145). Dieselbe in der Einzelansicht und in jeder
/// Kachel; in schmalen Kacheln nur ein Symbol mit der Gesamtzahl. Ein Klick
/// zeigt die Tickets in der rechten Spalte.
///
/// Hört auf `ChatTickets.changes` und zeichnet sich nur neu, wenn sich ihr
/// eigener Wert ändert. Status und andere Chats bewegen sie nicht.
struct ChatTicketMarkView: View, Equatable {
    let chatID: UUID
    let title: String
    var tickets: ChatTickets = .shared
    let show: () -> Void
    /// Für Tests: zählt, wie oft diese Marke neu gezeichnet wird.
    var onBody: () -> Void = {}

    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false
    @State private var shown: Shown?

    private struct Shown: Equatable {
        var chatID: UUID
        var title: String
        var mark: ChatTicketMark?
    }

    nonisolated static func == (lhs: ChatTicketMarkView, rhs: ChatTicketMarkView) -> Bool {
        lhs.chatID == rhs.chatID && lhs.title == rhs.title
    }

    var body: some View {
        let _ = (PerformanceCounters.shared.count(.bodyChatTicketMark), onBody())
        if ticketsEnabled {
            let current = shown.flatMap { $0.chatID == chatID && $0.title == title ? $0 : nil } ?? read()
            // Auch ohne Marke im Baum: Sonst käme die erste Meldung nie an.
            ZStack {
                if let mark = current.mark { ChatTicketMarkButton(mark: mark, show: show) }
            }
            .onReceive(tickets.changes) {
                let fresh = read()
                if fresh != shown { shown = fresh }
            }
        }
    }

    private func read() -> Shown {
        Shown(chatID: chatID, title: title, mark: tickets.mark(chatID: chatID, title: title))
    }
}

/// So sieht die Marke aus; getrennt, damit Bilder jeden Wert zeigen können.
struct ChatTicketMarkButton: View {
    let mark: ChatTicketMark
    let show: () -> Void
    @Environment(\.isNarrowTicketTile) private var isNarrow

    var body: some View {
        Button(action: show) {
            HStack(spacing: 5) {
                if mark.issue != nil {
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(AgentTheme.statusAwaiting)
                }
                if isNarrow {
                    part("ticket", "\(mark.total)")
                } else {
                    if let label = mark.label {
                        Text(verbatim: label).font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    if mark.viewing > 0 { part("eye", "\(mark.viewing)") }
                }
            }
            .foregroundStyle(AgentTheme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(AgentTheme.control.opacity(0.48), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(AgentTheme.border, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(Text(verbatim: mark.spoken))
        .accessibilityLabel(Text(verbatim: mark.spoken))
    }

    private func part(_ symbol: String, _ count: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium))
            Text(verbatim: count).font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }
}

// MARK: - Schmale Kacheln

private struct NarrowTicketTileKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Die Kachel ist zu schmal für Nummern; nur die Marke liest das.
    var isNarrowTicketTile: Bool {
        get { self[NarrowTicketTileKey.self] }
        set { self[NarrowTicketTileKey.self] = newValue }
    }
}

/// Am Kopf einer Kachel: misst seine Breite. Nur das Über- oder Unterschreiten
/// der Grenze ändert etwas, nicht jedes Ziehen am Rand.
struct TicketTileWidthReader: ViewModifier {
    static let narrowBelow: CGFloat = 320
    @State private var isNarrow = false

    func body(content: Content) -> some View {
        content
            .environment(\.isNarrowTicketTile, isNarrow)
            .background {
                GeometryReader { geometry in
                    let narrow = geometry.size.width < Self.narrowBelow
                    Color.clear
                        .onAppear { isNarrow = narrow }
                        .onChange(of: narrow) { _, narrow in isNarrow = narrow }
                }
            }
    }
}
