import AppKit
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
    @Environment(\.ticketTileWidth) private var tileWidth
    @State private var shown = ShownValue<ChatTicketMark>()
    /// Abstand vor der Marke, wie zwischen den übrigen Teilen der Köpfe.
    static let stackSpacing: CGFloat = 8
    /// Zählt hoch, wenn sich der gezeigte Wert geändert hat.
    @State private var redraws = 0

    nonisolated static func == (lhs: ChatTicketMarkView, rhs: ChatTicketMarkView) -> Bool {
        lhs.chatID == rhs.chatID && lhs.title == rhs.title
    }

    var body: some View {
        let _ = (PerformanceCounters.shared.count(.bodyChatTicketMark), onBody(), redraws)
        if ticketsEnabled {
            let mark = tickets.mark(chatID: chatID, title: title)
            let _ = shown.value = mark
            // Auch ohne Marke im Baum: Sonst käme die erste Meldung nie an. Sie
            // steht in einem Stapel ohne Abstand (`withTicketMark`) und bringt
            // ihren Abstand nur mit, wenn sie zu sehen ist.
            ZStack {
                if let mark { ChatTicketMarkButton(mark: mark, show: show) }
            }
            .padding(.leading, mark != nil && tileWidth != .hidden ? Self.stackSpacing : 0)
            .onReceive(tickets.changes) {
                if tickets.mark(chatID: chatID, title: title) != shown.value { redraws += 1 }
            }
        }
    }
}

/// So sieht die Marke aus; getrennt, damit Bilder jeden Wert zeigen können.
struct ChatTicketMarkButton: View {
    let mark: ChatTicketMark
    let show: () -> Void
    @Environment(\.ticketTileWidth) private var tileWidth

    var body: some View {
        if tileWidth != .hidden { button }
    }

    private var isNarrow: Bool { tileWidth == .narrow }

    private var button: some View {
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

/// Wie viel Platz die Marke in einer Kachel hat.
enum TicketTileWidth: Equatable {
    case wide
    /// Nur Symbol und Gesamtzahl.
    case narrow
    /// Keine Marke: Der Kopf war schon vorher so voll, dass sonst Status-Punkt
    /// und Knöpfe abgeschnitten würden. Er sieht dann aus wie ohne Tickets.
    case hidden

    /// Grenzen für einen Kachelkopf ohne Zusätze. Ränder, Status-Punkt,
    /// Projekt-Symbol, Konto-Kürzel, vier Knöpfe und ihre Abstände brauchen
    /// ohne Marke rund 202 pt; die schmale Marke samt Abstand bis 52, die
    /// breite bis 102 („WM8-145 +2“ mit Ausrufezeichen).
    static let narrowBelow: CGFloat = 340
    static let hiddenBelow: CGFloat = 300

    /// `reserved`: was Zusätze im Kopf mindestens brauchen (`reserved(…)`).
    static func of(width: CGFloat, reserved: CGFloat = 0) -> TicketTileWidth {
        let room = width - reserved
        if room < hiddenBelow { return .hidden }
        return room < narrowBelow ? .narrow : .wide
    }

    /// Mindestbreite der Zusätze im Kachelkopf samt Abstand: Arbeitsordner
    /// und Notiz-Pfeil (sobald es Notiz-Karten gibt, auch wenn er gerade
    /// fehlt) geschätzt, die Nutzungsgrenze gemessen. Ihr Text wird nie
    /// gekürzt und trägt an einem anderen Tag noch das Datum
    /// („Läuft um 2. Dez., 14:30 weiter“).
    static func reserved(workingCopy: Bool, noteChevron: Bool, usageLimit: String?) -> CGFloat {
        (workingCopy ? 32 : 0) + (noteChevron ? 24 : 0) + (usageLimit.map(usageLimitWidth) ?? 0)
    }

    /// Breite von `AgentUsageLimitLabel` samt Abstand davor: Sanduhr, 3 pt,
    /// Text in derselben Schrift. Rechnet nur, liest nichts.
    static func usageLimitWidth(_ text: String) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + usageLimitIconAndGaps
    }

    /// Sanduhr oder Abspielzeichen (rund 10 pt), Abstand zum Text (3) und zum Nachbarn im Kopf (8), mit Luft.
    static let usageLimitIconAndGaps: CGFloat = 24
}

private struct TicketTileWidthKey: EnvironmentKey {
    static let defaultValue = TicketTileWidth.wide
}

extension EnvironmentValues {
    /// Nur die Marke liest das.
    var ticketTileWidth: TicketTileWidth {
        get { self[TicketTileWidthKey.self] }
        set { self[TicketTileWidthKey.self] = newValue }
    }
}

/// Am Kopf einer Kachel: misst die Breite, die die Kachel ihm anbietet, nicht
/// die eigene (läuft der Kopf über, wäre die größer und hielte die Marke breit).
/// Nur das Über- oder Unterschreiten einer Grenze ändert etwas. Bis zur ersten
/// Messung steht keine Marke da.
struct TicketTileWidthReader: ViewModifier {
    var reserved: CGFloat = 0
    @State private var width = TicketTileWidth.hidden

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity)
            .environment(\.ticketTileWidth, width)
            .background {
                GeometryReader { geometry in
                    let fresh = TicketTileWidth.of(width: geometry.size.width, reserved: reserved)
                    Color.clear
                        .onAppear { width = fresh }
                        .onChange(of: fresh) { _, fresh in width = fresh }
                }
            }
    }
}
