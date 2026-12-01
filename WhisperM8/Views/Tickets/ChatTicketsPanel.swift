import SwiftUI

/// Reiter „Tickets“ in der rechten Spalte: die Tickets des gewählten Chats zum
/// Lesen (WM8-145). Ändert nichts in Linear.
struct ChatTicketsPanel: View {
    let chat: ChatTicketsChat
    @State private var model: ChatTicketsPanelModel

    init(chat: ChatTicketsChat, tickets: ChatTickets, environment: ChatTicketsEnvironment) {
        self.chat = chat
        _model = State(initialValue: ChatTicketsPanelModel(tickets: tickets, environment: environment))
    }

    var body: some View {
        let _ = PerformanceCounters.shared.count(.bodyChatTicketsPanel)
        // Vor `show` gehört der Inhalt noch zum vorigen Chat: nicht zeigen. Die
        // Ansicht bleibt dabei stehen, sonst entstünde die Textansicht neu.
        ChatTicketsPanelContent(model: model)
        .opacity(model.chat?.id == chat.id ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgentTheme.background)
        .onAppear { model.show(chat) }
        .onChange(of: chat) { _, chat in model.show(chat) }
        .onDisappear { model.hide() }
    }
}

/// Der Inhalt, getrennt für Bilder in jedem Zustand.
struct ChatTicketsPanelContent: View {
    let model: ChatTicketsPanelModel
    var openURL: (URL) -> Void = { LinearLinkOpener.live.openInLinear($0) }
    var openSettings: () -> Void = {
        WindowRequestCenter.shared.requestSettings(routeID: SettingsPage.tickets.rawValue)
    }
    @State private var copiedID: String?

    private var content: ChatTicketsContent { model.content }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            notices
            switch content.phase {
            case .ready where content.tickets.isEmpty: noTickets
            case .ready: ticket
            default: empty
            }
            if content.phase == .ready { earlier }
            if content.standAt != nil || !content.tickets.isEmpty { footer }
        }
    }

    // MARK: Hinweise

    @ViewBuilder
    private var notices: some View {
        if let issue = content.issue {
            notice("exclamationmark.triangle", Text("Title and link differ")) {
                Text(verbatim: issue.userText)
                Button("Leave as Is") { model.keepIssue() }
                    .buttonStyle(SettingsButtonStyle.standard)
                    .padding(.top, 2)
            }
        }
        if content.phase == .ready {
            if let problem = content.problem {
                notice("wifi.exclamationmark", Text("Not up to date")) { Text(verbatim: problem.userText) }
            }
            if content.isIncomplete {
                notice("ellipsis.circle", Text("Some tickets may be missing")) {
                    Text("Linear did not send all linked tickets.")
                }
            }
            if !content.missingWorkspaces.isEmpty {
                notice("questionmark.folder", Text("Some tickets may be missing")) {
                    Text("Not fully loaded: \(content.missingWorkspaces.joined(separator: ", "))")
                }
            }
        }
    }

    private func notice<Detail: View>(_ symbol: String, _ title: Text, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AgentTheme.statusAwaiting)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.system(size: 12, weight: .semibold)).foregroundStyle(AgentTheme.textPrimary)
                detail().font(.system(size: 11)).foregroundStyle(AgentTheme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AgentTheme.control.opacity(0.35))
        .overlay(alignment: .bottom) { line }
        .accessibilityElement(children: .contain)
    }

    private var line: some View { Rectangle().fill(AgentTheme.border).frame(height: 1) }

    // MARK: Ohne Tickets

    private var noTickets: some View {
        message(
            "ticket",
            content.isSupervisor ? Text("Supervisor chats need no ticket") : Text("This chat has no tickets"),
            content.isSupervisor ? nil : Text("Ask the chat to link itself with “whisperm8 tickets link”."))
    }

    @ViewBuilder
    private var empty: some View {
        switch content.phase {
        case .loading, .ready:
            // Hält die Bremse den ersten Abruf auf, lädt gerade nichts.
            if !content.refreshTargets.isEmpty, content.refresh != .loading {
                message("ticket", Text("Tickets are not loaded yet"), nil) { refreshAction(Text("Refresh")) }
            } else {
                message("arrow.clockwise", Text("Loading tickets…"), nil)
            }
        case .notMapped:
            message("link", Text("This project is not linked to a team"),
                    Text("Link the folder of \(model.chat?.projectName ?? "") to a team in Settings › Tickets.")) {
                Button("Open Ticket Settings", action: openSettings).buttonStyle(SettingsButtonStyle.primary)
            }
        case .noKey(let workspace):
            message("key", Text("No Linear key for this workspace"),
                    Text("Save a key for linear.app/\(workspace) in Settings › Tickets.")) {
                Button("Open Ticket Settings", action: openSettings).buttonStyle(SettingsButtonStyle.primary)
            }
        case .failed(let error):
            message("exclamationmark.triangle", Text("Tickets could not be loaded"), Text(verbatim: error.userText)) {
                refreshAction(Text("Try Again"))
            }
        }
    }

    @ViewBuilder
    private func refreshAction(_ title: Text) -> some View {
        Button { model.refresh() } label: { title }
            .buttonStyle(SettingsButtonStyle.standard)
            .disabled(content.refresh != .ready)
            .opacity(content.refresh == .ready ? 1 : 0.4)
        refreshHint.font(.system(size: 11)).foregroundStyle(AgentTheme.textSecondary)
    }

    private func message(_ symbol: String, _ title: Text, _ detail: Text?) -> some View {
        message(symbol, title, detail) { EmptyView() }
    }

    private func message<Actions: View>(_ symbol: String, _ title: Text, _ detail: Text?,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(AgentTheme.textTertiary)
            title.font(.system(size: 13, weight: .semibold)).foregroundStyle(AgentTheme.textPrimary)
            if let detail { detail.font(.system(size: 12)).foregroundStyle(AgentTheme.textSecondary) }
            actions()
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Tickets

    /// Ab zwei Tickets oder einem zur Ansicht steht oben die Liste.
    private var showsList: Bool {
        content.tickets.count > 1 || content.tickets.contains { $0.relation == .viewing }
    }

    @ViewBuilder
    private var ticket: some View {
        if showsList {
            ChatTicketList(tickets: content.tickets, currentID: content.current?.id) { model.pick($0) }
            line
        }
        if content.tickets.count > 1, let index = content.currentIndex {
            stepper(index)
            line
        }
        if let current = content.current?.ticket {
            ChatTicketFacts(ticket: current)
            line
        }
        TicketTextView(document: model.document?.text ?? NSAttributedString(),
                       revision: model.document?.revision ?? -1,
                       ticketKey: model.document?.ticketKey ?? "",
                       inset: NSSize(width: 8, height: 10), scrollsWithController: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        if model.comments != .loading {
            line
            if let problem = model.commentsProblem {
                Text("Activity could not be reloaded: \(problem.userText)").chatTicketsNote()
            }
            if let loadedAt = model.commentsLoadedAt {
                linkButton(Text("Reload activity (updated \(ChatTicketsTime.text(loadedAt)))")) {
                    model.loadComments()
                }
                .disabled(model.commentsWait)
            } else {
                linkButton(Text("Load activity")) { model.loadComments() }
                    .disabled(model.commentsWait)
            }
            if model.commentsWait { Text("Possible again in a few seconds.").chatTicketsNote() }
        }
    }

    private func stepper(_ index: Int) -> some View {
        HStack(spacing: 4) {
            Text("\(index + 1) of \(content.tickets.count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(AgentTheme.textSecondary)
            Spacer(minLength: 4)
            stepButton("chevron.left", Text("Previous ticket"), -1, enabled: index > 0)
            stepButton("chevron.right", Text("Next ticket"), 1, enabled: index < content.tickets.count - 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func stepButton(_ symbol: String, _ name: Text, _ offset: Int, enabled: Bool) -> some View {
        Button { model.step(offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(name)
        .accessibilityLabel(name)
    }

    // MARK: Frühere Tickets

    @ViewBuilder
    private var earlier: some View {
        line
        switch model.earlier {
        case nil:
            linkButton(Text("Show earlier tickets")) { model.loadEarlier() }
        case .notLoaded(let canAsk):
            linkButton(Text("Show earlier tickets")) { model.loadEarlier() }
                .disabled(!canAsk)
            if !canAsk { Text("Possible again in a few seconds.").chatTicketsNote() }
        case .loading:
            Text("Loading earlier tickets…").chatTicketsNote()
        case .loaded(let tickets, let loadedAt, let problem, let canAsk):
            VStack(alignment: .leading, spacing: 4) {
                earlierTitle(loadedAt)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AgentTheme.textSecondary)
                if let problem {
                    Text(verbatim: problem.userText)
                } else if tickets.isEmpty {
                    Text("None")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(tickets) { earlierRow($0) }
                    }
                }
                .frame(maxHeight: CGFloat(min(tickets.count, 4)) * 20)
                if problem != nil {
                    HStack(spacing: 6) {
                        Button("Try Again") { model.loadEarlier() }
                            .buttonStyle(.link).font(.system(size: 11))
                            .disabled(!canAsk)
                            .opacity(canAsk ? 1 : 0.4)
                            .help(Text("Asks again only where it failed"))
                        if !canAsk { Text("Possible again in a few seconds.") }
                    }
                }
            }
            .chatTicketsNote()
        }
    }

    private func earlierTitle(_ loadedAt: Date?) -> Text {
        guard let loadedAt else { return Text("Earlier tickets") }
        return Text("Earlier tickets (updated \(ChatTicketsTime.text(loadedAt)))")
    }

    @ViewBuilder
    private func earlierRow(_ ticket: Ticket) -> some View {
        // Wie im Fuß: nur Adressen von Linear; ohne sie ist die Zeile nur Text.
        let url = Self.linearURL(ticket)
        Button {
            if let url { openURL(url) }
        } label: {
            HStack(spacing: 6) {
                TicketStatusSymbol(status: ticket.status, meaning: nil)
                Text(verbatim: ticket.key).fixedSize()
                Text(verbatim: ticket.title).lineLimit(1)
            }
            .frame(height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .help(url == nil ? Text(verbatim: "") : Text("Open in Linear"))
    }

    /// Die Adresse des Tickets, wenn sie zu Linear führt; sonst nichts.
    static func linearURL(_ ticket: Ticket) -> URL? {
        guard let address = TicketCopyText.safeURL(ticket), let url = URL(string: address),
              LinearLink(url: url) != nil else { return nil }
        return url
    }

    private func linkButton(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title }
            .buttonStyle(.link)
            .modifier(DimmedWhenDisabled())
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
    }

    // MARK: Fuß

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Nur Adressen von Linear: Die Ticket-Daten stammen auch von anderen.
            if let current = content.current?.ticket, let url = Self.linearURL(current) {
                HStack(spacing: 6) {
                    Button("Open in Linear") { openURL(url) }
                    Button {
                        TicketClipboard.copy(TicketCopyText.link(current))
                        copiedID = current.id
                    } label: {
                        if copiedID == current.id { Text("Link copied") } else { Text("Copy link") }
                    }
                }
                .buttonStyle(SettingsButtonStyle.standard)
            }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    if let standAt = content.standAt {
                        Text("Updated \(ChatTicketsTime.text(standAt))")
                    }
                    refreshHint
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(AgentTheme.textSecondary)
                Spacer(minLength: 4)
                refreshButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { line }
    }

    /// Sagt, warum ein Klick auf „Aktualisieren“ gerade nicht sofort wirkt.
    @ViewBuilder
    private var refreshHint: some View {
        switch content.refresh {
        case .ready: EmptyView()
        case .loading: Text("Refreshing…")
        case .queued: Text("Refreshes shortly")
        case .paused(let until): Text("Paused until \(ChatTicketsTime.text(until))")
        }
    }

    private var refreshButton: some View {
        let isReady = content.refresh == .ready
        return Button { model.refresh() } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isReady)
        .opacity(isReady ? 1 : 0.4)
        .help(Text("Refresh"))
        .accessibilityLabel(Text("Refresh"))
    }
}

/// Uhrzeit, und wenn sie nicht von heute ist, mit Datum: Sonst sähe ein alter
/// Stand nach einer Nacht aus wie von heute.
enum ChatTicketsTime {
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard calendar.isDate(date, inSameDayAs: now) else {
            return date.formatted(.dateTime.day().month().hour().minute())
        }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// `.link` zeigt einen gesperrten Knopf kaum anders: deutlich ausgrauen.
private struct DimmedWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View { content.opacity(isEnabled ? 1 : 0.4) }
}

private extension View {
    func chatTicketsNote() -> some View {
        font(.system(size: 11))
            .foregroundStyle(AgentTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Liste und Eckdaten

/// Beide Arten mit Überschrift und Symbol, nicht nur mit Farbe. Scrollt ab
/// etwa sechs Zeilen für sich.
struct ChatTicketList: View {
    let tickets: [ChatTicket]
    let currentID: String?
    let pick: (ChatTicket) -> Void

    private static let rowHeight: CGFloat = 26
    private static let visibleRows: CGFloat = 6.5

    var body: some View {
        let working = tickets.filter { $0.relation == .working }
        let viewing = tickets.filter { $0.relation == .viewing }
        let sections: CGFloat = (working.isEmpty ? 0 : 1) + (viewing.isEmpty ? 0 : 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !working.isEmpty { section("hammer", Text("Working on · \(working.count)"), working) }
                if !viewing.isEmpty { section("eye", Text("For viewing · \(viewing.count)"), viewing) }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: min(CGFloat(tickets.count) + sections, Self.visibleRows) * Self.rowHeight)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func section(_ symbol: String, _ title: Text, _ tickets: [ChatTicket]) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium))
            title.font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(AgentTheme.textSecondary)
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .accessibilityAddTraits(.isHeader)
        ForEach(tickets) { row($0) }
    }

    private func row(_ ticket: ChatTicket) -> some View {
        let isCurrent = ticket.id == currentID
        return Button { pick(ticket) } label: {
            HStack(spacing: 6) {
                TicketStatusSymbol(status: ticket.ticket.status, meaning: nil)
                Text(verbatim: ticket.ticket.key)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(AgentTheme.textSecondary)
                    .fixedSize()
                Text(verbatim: ticket.ticket.title)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(AgentTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Self.rowHeight)
            .background(isCurrent ? AgentTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: "\(ticket.ticket.key) \(ticket.ticket.title)"))
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }
}

/// Status, Priorität, Person, Kästchen und Labels über dem Text.
struct ChatTicketFacts: View {
    let ticket: Ticket

    var body: some View {
        StatisticsFlowLayout(horizontalSpacing: 10, verticalSpacing: 5) {
            HStack(spacing: 5) {
                TicketStatusSymbol(status: ticket.status, meaning: nil)
                Text(verbatim: "\(ticket.key) · \(ticket.status.name)")
            }
            HStack(spacing: 5) {
                TicketPriorityBars(priority: ticket.priority)
                Text(verbatim: TicketBoardText.priority(ticket.priority))
            }
            if let assignee = ticket.assignee { Text(verbatim: assignee.name) } else { Text("Nobody") }
            if let criteria = ticket.criteria { TicketCriteriaBadge(progress: criteria) }
            ForEach(ticket.labels, id: \.self) { label in
                Text(verbatim: label)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(AgentTheme.control.opacity(0.48), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(AgentTheme.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
