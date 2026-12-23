import SwiftUI

/// Änderungen gehören zum Projekt, Dateien und optionale Tickets zum lokalen Chat.
/// Ohne Chat und bei Terminal-Tabs bleibt nur die Projektansicht.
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
    var requestID: UUID? = nil
    var fileRequest: Binding<RegieFileRequest?> = .constant(nil)
    /// Großansicht dieses Fensters. Immer dasselbe Objekt, deshalb nicht im Vergleich.
    var stage = PictureStage()
    let onOpenPHPStorm: () -> Void
    /// Für Tests: was bei jedem Zeichnen gezeigt wird (`nil` = keine Reiter).
    var onBody: (ChatSideTab?, Int) -> Void = { _, _ in }

    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false
    @State private var shown = ShownValue<Shown>()
    /// Zählt hoch, wenn sich an der gezeigten Kopfzeile etwas geändert hat.
    @State private var redraws = 0
    @State private var reading = ShelfReading()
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
        lhs.project == rhs.project && lhs.chat == rhs.chat && lhs.chatProject == rhs.chatProject && lhs.requestID == rhs.requestID
    }

    var body: some View {
        let current = read()
        let _ = (PerformanceCounters.shared.count(.bodyChatSidePanel), redraws, onBody(current?.tab, current?.count ?? 0))
        let _ = shown.value = current
        // Ein Aufbau für beide Fälle: Kommt oder geht nur die Reiterzeile,
        // bleibt „Changes“ stehen und lädt nicht neu.
        VStack(spacing: 0) {
            if let current, current.tab != .files || !stage.readsWide {
                ChatSideTabBar(tab: current.tab, count: current.count, showTickets: ticketsEnabled, chatID: current.chat.id) {
                    tickets.choose($0, chatID: current.chat.id)
                }
            }
            if let current, current.tab == .files {
                RegieFilePreview(project: chatProject, request: fileRequest, chatID: current.chat.id,
                                 chatTitle: current.chat.title, reading: reading, stage: stage).id(current.chat.id)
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

/// Die Reiter. Rechts bleibt immer Platz, um das Fenster zu verschieben;
/// „Aktualisieren“ steht deshalb unten im Ticket-Reiter.
struct ChatSideTabBar: View {
    let tab: ChatSideTab
    let count: Int
    var showTickets: Bool = true
    var chatID: UUID?
    var fileCount: Int?
    let choose: (ChatSideTab) -> Void
    @State private var loaded: (chat: UUID, count: Int)?
    @State private var refresh = 0

    static let fontSize: CGFloat = 13
    static let narrowFontSize: CGFloat = 12
    static let height: CGFloat = 43
    static let tabPadding: CGFloat = 2
    static let edge: CGFloat = 6
    /// So viel bleibt auch bei der schmalsten Spalte zum Verschieben.
    static let minimumDragWidth: CGFloat = 40

    private struct Counter: Equatable { let chat: UUID?; let refresh: Int }
    var body: some View {
        let amount = fileCount ?? (loaded?.chat == chatID ? loaded?.count : nil)
        GeometryReader { frame in
            let narrow = frame.size.width < 380
            let padding = !narrow ? 8 : frame.size.width < 285 ? Self.tabPadding : 5
            HStack(spacing: narrow ? 1 : 4) {
                button(.changes, Text("Changes"), nil, narrow, padding)
                button(.files, Text("Files"), amount, narrow, padding)
                if showTickets { button(.tickets, Text("Tickets"), count > 0 ? count : nil, narrow, padding) }
                Spacer(minLength: Self.minimumDragWidth).frame(maxHeight: .infinity).windowDragArea(depth: TabStripBand.height)
            }.padding(.leading, Self.edge)
        }
        .frame(height: Self.height).background(AppTheme.background)
        .overlay(alignment: .bottom) { AppTheme.border.frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel(Text("Right column"))
        .onReceive(NotificationCenter.default.publisher(for: ChatFileShelf.countChanged)) { note in
            if let chatID, note.object as? UUID == chatID { refresh += 1 }
        }
        .task(id: Counter(chat: chatID, refresh: refresh)) {
            guard let chatID, fileCount == nil else { return }
            let number = await ChatFileShelf.shared.count(chatID) ?? 0
            if !Task.isCancelled { loaded = (chatID, number) }
        }
    }

    private func button(_ target: ChatSideTab, _ title: Text, _ badge: Int?, _ narrow: Bool, _ padding: CGFloat) -> some View {
        let selected = tab == target
        return Button { choose(target) } label: {
            HStack(spacing: narrow ? 3 : 4) {
                title.fontWeight(selected ? .semibold : .medium)
                if let badge {
                    Text(verbatim: badge > 99 ? "99+" : String(badge)).font(.system(size: narrow ? 11 : 13).monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                        .accessibilityLabel(Text(verbatim: String(badge))).help(String(badge))
                }
            }.font(.system(size: narrow ? Self.narrowFontSize : Self.fontSize)).foregroundStyle(selected ? AppTheme.accent : AppTheme.textSecondary).lineLimit(1).fixedSize()
                .padding(.horizontal, padding).frame(height: Self.height).contentShape(Rectangle())
                .overlay(alignment: .bottom) { if selected { AppTheme.accent.frame(height: 2) } }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Platz zum Verschieben bei einer Breite der Spalte. Pur, für den Test in
    /// beiden Sprachen. Rechnet mit der breiteren Schrift des gewählten Reiters.
    static func dragWidth(panelWidth: CGFloat, changes: String, files: String, tickets: String, count: Int) -> CGFloat {
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        // Zähler an „Dateien“ und an „Tickets“.
        let badge = count > 0 ? 3 + width("\(count)", 11) : 0
        let tabs = [changes, files, tickets].reduce(0) { $0 + width($1, narrowFontSize) } + 2 * badge + 6 * tabPadding
        return panelWidth - edge - tabs - 3
    }
}
