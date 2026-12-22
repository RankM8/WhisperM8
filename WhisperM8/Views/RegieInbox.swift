import SwiftUI
import Combine

private struct RegieTicketAction: EnvironmentKey {
    static let defaultValue: ((UUID) -> Void)? = nil
}

private struct RegieTicketKeys: EnvironmentKey {
    static let defaultValue: @MainActor (UUID) -> [String] = { id in
        ChatTickets.shared.tickets(of: id).map(\.ticket.key)
    }
}

extension EnvironmentValues {
    var regieTicketAction: ((UUID) -> Void)? {
        get { self[RegieTicketAction.self] }
        set { self[RegieTicketAction.self] = newValue }
    }

    var regieTicketKeys: @MainActor (UUID) -> [String] {
        get { self[RegieTicketKeys.self] }
        set { self[RegieTicketKeys.self] = newValue }
    }
}

/// Titel und Marke stammen aus derselben Momentaufnahme. Bei einem Wechsel
/// der Zeile nie den Schlüssel des vorherigen Chats verwenden.
struct RegieTicketContent<Content: View>: View {
    let id: UUID
    @ViewBuilder let content: (ChatTicketMark?) -> Content
    @Environment(\.regieTicketKeys) private var keys
    @State private var owner: UUID?
    @State private var mark: ChatTicketMark?
    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var ticketsEnabled = false

    private func refresh() {
        let items = ticketsEnabled ? keys(id) : []
        let next = items.isEmpty ? nil : ChatTicketMark(working: items, viewing: 0, issue: nil)
        if next != nil, owner != id { owner = id }
        if mark != next { mark = next }
    }

    var body: some View {
        content(ticketsEnabled && owner == id ? mark : nil)
            .onAppear { refresh() }
            .onChange(of: id) { refresh() }
            .onChange(of: ticketsEnabled) { refresh() }
            .onReceive(ChatTickets.shared.changes) { refresh() }
    }
}

struct RegieTicketLabel: View {
    let label: String
    var body: some View {
        Text(verbatim: label).font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.dynamic(light: Color(hex: "#6841A6"), dark: Color(hex: "#B399ED")))
            .fixedSize()
    }
}

/// Rein lesende Marke für Tabs, Postfach und Verlauf.
struct RegieRowMarks: View {
    let id: UUID
    var compact = false

    var body: some View {
        RegieTicketContent(id: id) { mark in
            HStack(spacing: 0) {
                if !compact, let label = mark?.label { RegieTicketLabel(label: label) }
            }
        }
    }
}

struct RegieReading: Identifiable {
    let session: AgentChatSession
    let path: String
    var exact: UUID?
    var fromBookmark = false
    var id: UUID { session.id }
}

struct RegieAnswerView: View {
    let request: RegieReading
    @ObservedObject private var attention = RegieAttention.shared
    @Environment(\.dismiss) private var dismiss
    @State private var result: AgentChatMessage?
    @State private var loading = true
    @State private var sheetWindow: NSWindow?
    @State private var visibleEnd = false

    private func acknowledgeIfVisible() {
        guard !request.fromBookmark, visibleEnd, NSApp.isActive, sheetWindow?.isKeyWindow == true,
              sheetWindow?.occlusionState.contains(.visible) == true, let result else { return }
        attention.read(RegieReply(chat: request.id, message: result.id))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: request.session.title).font(.headline).lineLimit(1)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading { ProgressView() }
            else if let result, let text = RegieReply.text(result) {
                let item = RegieReply(chat: request.id, message: result.id)
                if let date = result.timestamp { Text(date, style: .date).foregroundStyle(.secondary) }
                ScrollView {
                    Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    // Nur das Ende der explizit geöffneten Antwort zählt, nicht das Ende einer beliebigen Kachel.
                    Color.clear.frame(height: 1).onGeometryChange(for: Bool.self, of: { proxy in
                        let bounds = proxy.frame(in: .named("regie-reader"))
                        return bounds.minY >= 0 && bounds.maxY <= 270
                    }) { visible in
                        visibleEnd = visible
                        acknowledgeIfVisible()
                    }
                }.frame(height: 270).coordinateSpace(name: "regie-reader")
                Divider()
                HStack {
                    if attention.state.saved.contains(item) {
                        Button("Remove bookmark") { attention.toggle(item) }
                    } else { Button("Save for later") { attention.toggle(item) } }
                    Spacer()
                    if attention.state.unread[item.chat] == item.message {
                        Button("Mark as read") { attention.read(item) }
                    }
                }
            } else {
                Text("This reply is no longer available in the local history.").foregroundStyle(.secondary)
                if let exact = request.exact, attention.state.unread[request.id] == exact {
                    Button("Mark as read") { attention.read(RegieReply(chat: request.id, message: exact)) }
                }
            }
        }
        .padding(20).frame(width: 540, alignment: .leading)
        .background(RegieReaderWindow { window in sheetWindow = window; acknowledgeIfVisible() })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
            if let window = event.object as? NSWindow, window === sheetWindow { acknowledgeIfVisible() }
        }
        .task {
            result = await RegieReply.load(session: request.session, path: request.path, exact: request.exact)
            loading = false
        }
    }
}

struct RegieInbox: View {
    let projects: [AgentProject]
    let spaces: [AgentGridWorkspace]
    let selection: UUID?
    let query: String
    @Binding var round: RegieRound?
    @Binding var scope: UUID?
    @Binding var saved: Bool
    let choose: (UUID) -> Void
    let read: (AgentChatSession, UUID?) -> Void
    let menu: (AgentChatSession) -> AnyView
    @ObservedObject private var attention = RegieAttention.shared
    @ObservedObject var runtime: AgentSessionRuntimeStatusStore
    var lookup: @MainActor (UUID) -> AgentChatSession? = { AgentWorkspaceUIModel.shared.session(id: $0) }
    @State private var ticketRevision = 0
    @Binding var collapsed: Set<RegieMailGroup>
    @Binding var searchFolds: Set<RegieMailGroup>
    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var effectiveFolds: Set<RegieMailGroup> { filtering ? searchFolds : collapsed }
    private func toggleFold(_ kind: RegieMailGroup) {
        var folds = effectiveFolds
        if !folds.insert(kind).inserted { folds.remove(kind) }
        if filtering { searchFolds = folds } else { collapsed = folds }
    }
    private func pick(_ id: UUID) {
        if round?.entries.contains(where: { $0.id == id }) == true { round?.cursor = id }
        choose(id)
    }
    var body: some View {
        let _ = ticketRevision
        let view = RegieMailProjection.make(statuses: RegieExample.statuses(runtime.statuses), state: attention.state,
            projects: projects, spaces: spaces, scope: scope, query: query, round: round, selected: selection,
            events: runtime.attentionEvents, lookup: lookup)
        let next = view.next(collapsed: effectiveFolds)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Inbox").font(.system(size: 15, weight: .semibold))
                Picker("Workspace", selection: $scope) {
                    Text("All inbox projects").tag(nil as UUID?)
                    ForEach(spaces) { space in Text(verbatim: space.name).tag(Optional(space.id)) }
                }.labelsHidden().controlSize(.small).frame(maxWidth: 130)
                Spacer(minLength: 0)
                if !saved {
                    Button { if let next { pick(next.id) } } label: {
                        HStack(spacing: 4) { Text("Next"); Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(height: 24)
                            .foregroundStyle(AgentTheme.accent).background(AgentTheme.accentTint, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).disabled(next == nil).opacity(next == nil ? 0.5 : 1)
                }
            }.padding(.horizontal, 11).padding(.vertical, 5)
            if !saved && !view.pending.isEmpty {
                Button {
                    round?.include(view.pending)
                    for item in view.pending {
                        if filtering { searchFolds.remove(RegieMailGroup(item.kind)) }
                        else { collapsed.remove(RegieMailGroup(item.kind)) }
                    }
                } label: {
                    HStack { Label("Add to round", systemImage: "plus"); Spacer(); Text(verbatim: String(view.pending.count)) }
                        .padding(.horizontal, 12).frame(height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(AgentTheme.accent)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if saved { bookmarks(view) }
                        else {
                            ForEach(view.groups) { kind in
                                let chats = view.rows[kind] ?? []
                                RegieSectionDivider()
                                RegieMailHeading(kind: kind, count: chats.count, collapsed: effectiveFolds.contains(kind)) {
                                    toggleFold(kind)
                                }
                                if !effectiveFolds.contains(kind) {
                                    ForEach(chats) { chat in
                                        row(chat, project: view.projects[chat.projectID], kind: kind)
                                    }
                                }
                            }
                            if view.remaining.isEmpty && view.pending.isEmpty {
                                if query.isEmpty { Text("No open items").padding(12).foregroundStyle(.secondary) }
                                else if view.byID.isEmpty { Text("No matching chats").padding(12).foregroundStyle(.secondary) }
                            }
                        }
                    }.background(ControllerListScrollFollower(proxy: proxy))
                    .overlayScrollers()
                }
                .onChange(of: selection) { _, selected in
                    if let selected, !saved { proxy.scrollTo(SidebarNavigationRow.chat(selected)) }
                }
            }
            RegieSectionDivider()
            Button { saved.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: saved ? "arrow.backward" : "bookmark")
                    if saved { Text("Back to round") } else { Text("For later") }
                    Spacer()
                    if !view.marks.isEmpty { Text(verbatim: String(view.marks.count)).monospacedDigit() }
                }.padding(.horizontal, 12).frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(AgentTheme.accent)
        }
        .font(.system(size: 12))
        .onAppear { if round == nil { round = view.round } }
        .onChange(of: query) { searchFolds = [] }
        .onChange(of: selection) { _, selected in
            if view.round.entries.contains(where: { $0.id == selected }) { round?.cursor = selected }
        }
        .onReceive(ChatTickets.shared.changes) { if !query.isEmpty { ticketRevision += 1 } }
        .onChange(of: spaces.map(\.id)) { _, ids in if let scope, !ids.contains(scope) { self.scope = nil } }
    }

    @ViewBuilder private func bookmarks(_ view: RegieMailProjection) -> some View {
        if view.marks.isEmpty { Text("No saved replies").foregroundStyle(.secondary).padding(10) }
        ForEach(view.marks) { mark in
            if let session = view.byID[mark.chat] {
                HStack {
                    Button { read(session, mark.message) } label: {
                        Label { Text(verbatim: session.title).lineLimit(1) } icon: { Image(systemName: "bookmark.fill") }
                    }
                    Spacer()
                    Button { attention.toggle(mark) } label: { Image(systemName: "xmark") }.help("Remove bookmark")
                }.buttonStyle(.plain).padding(9)
            }
        }
    }

    private func row(_ chat: AgentChatSession, project: AgentProject?, kind: RegieMailGroup) -> some View {
        RegieMailRow(chat: chat, project: project, kind: kind, selected: chat.id == selection,
                     exact: attention.state.unread[chat.id], pick: pick, read: read, menu: menu)
            .equatable()
    }
}

/// Die Projektion reagiert auf den Gesamtstatus. Diese Zeile kennt nur ihre
/// sichtbaren Werte; die Aktionen lesen beim Aufruf aus den Fenster-Bindings.
struct RegieMailRow: View, Equatable {
    let chat: AgentChatSession
    let project: AgentProject?
    let kind: RegieMailGroup
    let selected: Bool
    let exact: UUID?
    let pick: (UUID) -> Void
    let read: (AgentChatSession, UUID?) -> Void
    let menu: (AgentChatSession) -> AnyView

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.chat == rhs.chat && lhs.project == rhs.project && lhs.kind == rhs.kind &&
            lhs.selected == rhs.selected && lhs.exact == rhs.exact
    }

    var body: some View {
        HStack(spacing: 4) {
            Button { pick(chat.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if let project { ProjectAvatar(project: project, size: 13) }
                        Text(verbatim: project?.name ?? "").font(.system(size: 11)).foregroundStyle(AgentTheme.textSecondary).lineLimit(1)
                        Spacer(minLength: 2)
                        RegieRowMarks(id: chat.id)
                        if exact != nil {
                            Circle().fill(Color.blue).frame(width: 7, height: 7)
                                .accessibilityLabel("New reply").help("New reply")
                        }
                    }
                    Text(verbatim: chat.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .foregroundStyle(AgentTheme.textPrimary)
                    if let i = RegieExample.number(chat.id), !RegieMailGroup.secondary.contains(kind) {
                        let example = RegieExample.examples[i]
                        Text(verbatim: kind == .question ? example.1 : example.2)
                            .font(.system(size: 11.5)).lineLimit(kind == .reply ? 1 : 2)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(AgentTheme.textSecondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            if chat.externalSessionID != nil, exact != nil || kind == .ready {
                Button { read(chat, exact) } label: {
                    Image(systemName: "text.bubble").frame(width: 22, height: 28).contentShape(Rectangle())
                }.help("Read reply").accessibilityLabel("Read reply")
            }
        }
        .buttonStyle(.plain).padding(.vertical, 5).padding(.horizontal, 9)
        .background(selected ? AgentTheme.accentTint : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(AgentTheme.accent).frame(width: 2.5, height: 18).padding(.leading, 2) }
        }
        .padding(.horizontal, 7).padding(.vertical, 1)
        .controllerListRow(.chat(chat.id))
        .contextMenu { RegieMailMenu(chat: chat, build: menu) }
    }
}

/// Erst wenn SwiftUI den Menüinhalt benötigt, wird die gemeinsame Menü-Policy
/// ausgewertet. Die Zeile selbst baut weder Untermenüs noch Kontoauswahlen.
struct RegieMailMenu: View {
    let chat: AgentChatSession
    let build: (AgentChatSession) -> AnyView
    var body: some View { build(chat) }
}

extension AgentChatsView {
    var regieSearch: Binding<String> { regieInboxOpen ? $regieMailQuery : $searchText }

    func openReply(_ session: AgentChatSession, exact: UUID?) {
        guard let path = workspace.projects.first(where: { $0.id == session.projectID })?.path else { return }
        regieReading = RegieReading(session: session, path: path, exact: exact, fromBookmark: regieInboxOpen && regieSaved && exact != nil)
    }

    func toggleRegieInbox() {
        multiSelection = []
        if !regieInboxOpen {
            regieOrigin = windowStore.window(for: windowID)
            regieOriginInspector = isInspectorVisible
            regieRound = nil
            regieSaved = false
            regieScope = nil
            regieMailQuery = ""
        } else if let origin = regieOrigin, let id = origin.selectedSessionID,
                  id != selectedSessionID, openTabIDs.contains(id), workspaceModel.session(id: id)?.status != .archived {
            if origin.showsGrid, let group = origin.activeWorkspaceID, let space = windowStore.gridWorkspace(id: group),
               space.occupiedSessionIDs.contains(id) {
                if activateWorkspaceFromSidebar(space) { windowStore.setGridFocusedSession(id, in: windowID) }
            } else { selectedSessionID = id }
            if let project = origin.selectedProjectID, workspace.projects.contains(where: { $0.id == project }) {
                selectedProjectID = project
            }
            isInspectorVisible = regieOriginInspector
        }
        regieInboxOpen.toggle()
    }

    var regieMailList: some View {
        RegieInbox(projects: workspace.projects,
            spaces: windowStore.gridWorkspaces.filter { $0.sourceProjectID == nil },
            selection: selectedSessionID, query: regieMailQuery, round: $regieRound, scope: $regieScope, saved: $regieSaved,
            choose: { id in multiSelection = []; selectedSessionID = id },
            read: { session, exact in openReply(session, exact: exact) },
            menu: { AnyView(sessionContextMenu($0, context: .sidebarRow, singleOnly: true)) },
            runtime: runtimeStatusStore, collapsed: $regieCollapsed, searchFolds: $regieSearchFolds)
    }

    /// Der aktive Suchmodus nutzt den flachen Pfad, damit auch eine eingeklappte Arbeitsfläche genau einen Treffer liefert.
    func regieSearchMatches(_ text: String) -> Set<UUID> {
        guard !text.isEmpty else { return [] }
        let _ = regieTicketRevision
        var result = Set<UUID>()
        for space in windowStore.gridWorkspaces where space.name.localizedCaseInsensitiveContains(text) {
            result.formUnion(space.occupiedSessionIDs)
        }
        if ChatTickets.shared.index.isEnabled {
            for (id, tickets) in ChatTickets.shared.index.workingTickets where tickets.contains(where: {
                $0.key.localizedCaseInsensitiveContains(text) || $0.title.localizedCaseInsensitiveContains(text)
            }) { result.insert(id) }
        }
        return result
    }
}

/// Nur der Zähler selbst hängt an Statuswechseln, nicht der ganze Fenster-Body.
struct RegieCount: View {
    @ObservedObject private var attention = RegieAttention.shared
    @ObservedObject private var runtime = AgentSessionStatusCoordinator.shared.statusStore
    static func eligible(_ chat: AgentChatSession) -> Bool {
        chat.isManuallyCreated && chat.status != .archived && !chat.isSubagentJob && !chat.isTerminal && !chat.isAgentView
    }
    var body: some View {
        let statuses = RegieExample.statuses(runtime.statuses)
        let ids = Set(statuses.compactMap { $0.value == .awaitingInput || $0.value == .errored ? $0.key : nil })
            .union(attention.state.unread.keys)
        let count = ids.compactMap { AgentWorkspaceUIModel.shared.session(id: $0) }.filter(Self.eligible).count
        if count > 0 {
            Text(verbatim: String(count)).font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }
}

extension AgentChatsView {
    /// Niemals Aktionen einer verdeckten Stapelzeile auf ein Postfachziel anwenden.
    func regieControllerRows() -> [AgentChatsListRow] {
        guard !regieSaved, let round = regieRound else { return [] }
        let status = RegieExample.statuses(runtimeStatusStore.statuses)
        let view = RegieMailProjection.make(statuses: status, state: RegieAttention.shared.state,
            projects: workspace.projects, spaces: windowStore.gridWorkspaces.filter { $0.sourceProjectID == nil },
            scope: regieScope, query: regieMailQuery, round: round, selected: selectedSessionID,
            events: runtimeStatusStore.attentionEvents)
        let folds = regieMailQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? regieCollapsed : regieSearchFolds
        return view.visibleChats(collapsed: folds).map { AgentChatsListRow(row: .chat($0.id), projectID: $0.projectID) }
    }
}

private struct RegieReaderWindow: NSViewRepresentable {
    let resolve: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { resolve(window) } }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

extension AgentChatsView {
    var regieWindowEvents: some View {
        Color.clear.frame(width: 0, height: 0)
        .onReceive(NotificationCenter.default.publisher(for: .regieShowTicket)) { event in
            guard let id = event.object as? UUID, windowStore.windowID(containingTab: id) == windowID else { return }
            showChatTickets(id)
        }
        .onReceive(NotificationCenter.default.publisher(for: RegiePreviewOffer.notification)) { event in
            guard let offer = event.object as? RegiePreviewOffer,
                  let session = selectedSession, !isGridActive, !archiveModeActive,
                  windowStore.windowID(containingTab: offer.chat) == windowID,
                  let request = offer.accept(activeChat: chatForTickets?.id,
                    projectPath: workspace.projects.first { $0.id == session.projectID }?.path,
                    isKeyWindow: hostWindow?.isKeyWindow == true && hostWindow?.attachedSheet == nil) else { return }
            regieFileRequest = request
            ChatTickets.shared.choose(.files, chatID: request.chat)
            // Eine Anzeige aus dem Chat ändert nicht die Vorgabe für neue Fenster.
            isInspectorVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: RegieFileRequest.requested)) { event in
            guard let request = event.object as? RegieFileRequest, hostWindow?.isKeyWindow == true,
                  hostWindow?.attachedSheet == nil, !archiveModeActive, !isGridActive,
                  windowStore.windowID(containingTab: request.chat) == windowID else { return }
            guard chatForTickets?.id == request.chat else {
                errorMessage = String(localized: "This preview requires an active chat.")
                return
            }
            regieFileRequest = request
            ChatTickets.shared.choose(.files, chatID: request.chat)
            setInspectorVisible(true)
        }
        .onChange(of: isInspectorVisible) { _, visible in if !visible { regieFileRequest = nil } }
        .sheet(item: $regieReading) { RegieAnswerView(request: $0) }
        .onReceive(ChatTickets.shared.changes) { if !searchText.isEmpty { regieTicketRevision += 1 } }
    }
}
