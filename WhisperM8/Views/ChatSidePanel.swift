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
    let onOpenPHPStorm: () -> Void
    /// Für Tests: was bei jedem Zeichnen gezeigt wird (`nil` = keine Reiter).
    var onBody: (ChatSideTab?, Int) -> Void = { _, _ in }

    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false
    @State private var shown = ShownValue<Shown>()
    /// Zählt hoch, wenn sich an der gezeigten Kopfzeile etwas geändert hat.
    @State private var redraws = 0
    @State private var readingChat: UUID?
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
            if let current, current.tab != .files || readingChat != current.chat.id {
                ChatSideTabBar(tab: current.tab, count: current.count, showTickets: ticketsEnabled, chatID: current.chat.id) {
                    tickets.choose($0, chatID: current.chat.id)
                }
            }
            if let current, current.tab == .files {
                RegieFilePreview(project: chatProject, request: fileRequest, chatID: current.chat.id,
                                 reading: reading, focusMode: Binding(get: { readingChat == current.chat.id }, set: {
                                     readingChat = $0 ? current.chat.id : nil
                                 })).id(current.chat.id)
            } else if let current, current.tab == .tickets {
                ChatTicketsPanel(chat: current.chat, tickets: tickets, environment: environment)
            } else {
                changes(isTopmost: current == nil)
            }
        }
        .background(AgentTheme.background)
        .onChange(of: current?.chat.id) { readingChat = nil }
        .onChange(of: current?.tab) { readingChat = nil }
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
    @Environment(\.colorScheme) private var scheme
    private var colors: ShelfInk { ShelfInk(scheme) }

    static let fontSize: CGFloat = 12
    static let height: CGFloat = 43
    static let tabPadding: CGFloat = 4
    static let edge: CGFloat = 8
    /// So viel bleibt auch bei der schmalsten Spalte zum Verschieben.
    static let minimumDragWidth: CGFloat = 40

    private struct Counter: Equatable { let chat: UUID?; let refresh: Int }
    var body: some View {
        let amount = fileCount ?? (loaded?.chat == chatID ? loaded?.count : nil)
        GeometryReader { frame in
            let icons = frame.size.width >= 380
            let tiny = frame.size.width < 280
            HStack(spacing: icons ? 14 : tiny ? 1 : 5) {
                button(.changes, Text("Changes"), "arrow.triangle.branch", nil, icons, tiny)
                button(.files, Text("Files"), "folder", amount, icons, tiny)
                if showTickets { button(.tickets, Text("Tickets"), "ticket", count > 0 ? count : nil, icons, tiny) }
                Spacer(minLength: Self.minimumDragWidth).frame(maxHeight: .infinity).windowDragArea(depth: TabStripBand.height)
            }.padding(.leading, icons ? 14 : Self.edge)
        }
        .frame(height: Self.height).background(colors.bar)
        .overlay(alignment: .bottom) { colors.line.frame(height: 1) }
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

    private func button(_ target: ChatSideTab, _ title: Text, _ icon: String, _ badge: Int?, _ icons: Bool, _ tiny: Bool) -> some View {
        let selected = tab == target
        return Button { choose(target) } label: {
            HStack(spacing: icons ? 6 : 3) {
                if icons { Image(systemName: icon).accessibilityHidden(true) }
                title.font(.custom("Seravek-Medium", size: icons ? 13 : 12))
                if let badge {
                    Text(verbatim: badge > 99 ? "99+" : String(badge))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .padding(.horizontal, tiny ? 2 : 4).padding(.vertical, 2)
                        .background(colors.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityLabel(Text(verbatim: String(badge))).help(String(badge))
                }
            }.foregroundStyle(selected ? colors.accent : colors.dim).lineLimit(1)
                .padding(.horizontal, tiny ? 1 : 3).frame(height: Self.height).contentShape(Rectangle())
                .overlay(alignment: .bottom) { if selected { colors.accent.frame(height: 2) } }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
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
