import Combine
import Foundation
import Observation

/// Der Chat, zu dem der Reiter gehört. Projekt und Workspace folgen aus ihm,
/// nicht aus dem gewählten Projekt: Die beiden können kurz abweichen.
struct ChatTicketsChat: Equatable, Sendable {
    var id: UUID
    var title: String
    /// Ordner des Projekts, unter dem der Chat erscheint. Arbeitsordner neben
    /// dem Projekt zählen zum Haupt-Projekt.
    var projectPath: String?
    var projectName: String

    var isSupervisor: Bool { TicketBoardBuilder.isSupervisor(title: title) }
}

/// Alles von außen als Closures: Tests und Bilder ersetzen Datei,
/// Schlüsselbund und Netz.
struct ChatTicketsEnvironment {
    /// Liest Zuordnung und Schlüsselbund, abseits des Main Threads.
    var resolve: @Sendable (_ projectPath: String) async -> TicketBoardResolution
    var source: @MainActor (_ workspace: String) -> TicketSource
    var gate: @MainActor (_ workspace: String) -> LinearRateGate
    var now: @MainActor () -> Date = Date.init
    /// Bilder und Tests bauen den Text sofort.
    var documents: TicketDocumentBuilding = .background

    @MainActor static let live = ChatTicketsEnvironment(
        resolve: TicketBoardEnvironment.live.resolve,
        source: { LinearTicketSource(client: .live(workspace: $0)) },
        gate: { LinearRateGates.shared.gate(for: $0) }
    )
}

/// Tickets, an denen der Chat früher saß.
enum ChatEarlierTickets: Equatable {
    case loading
    /// `problem`: Nicht alle Workspaces haben geantwortet.
    case loaded([Ticket], problem: TicketSourceError?)
}

/// Zustand des Reiters „Tickets“ in einem Fenster. Den Chat zu wechseln oder
/// zu blättern liest nur aus dem Speicher. Linear fragt er nur nach einem
/// Klick: Verlauf, frühere Tickets, Aktualisieren. Antworten merkt er sich je
/// Ticket und je Chat; eine späte ändert deshalb nie die Ansicht eines
/// anderen. Er schreibt nie.
@MainActor
@Observable
final class ChatTicketsPanelModel {
    private(set) var chat: ChatTicketsChat?
    private(set) var content = ChatTicketsContent()
    private(set) var document: TicketDocument?
    /// Verlauf des gezeigten Tickets; `nil`, solange ihn niemand geladen hat.
    private(set) var comments: TicketCommentsLoad?
    /// Frühere Tickets dieses Chats; `nil`, solange sie niemand geladen hat.
    private(set) var earlier: ChatEarlierTickets?

    @ObservationIgnored private let tickets: ChatTickets
    @ObservationIgnored private let environment: ChatTicketsEnvironment
    @ObservationIgnored private var subscription: AnyCancellable?
    @ObservationIgnored private var resolutions: [String: TicketBoardResolution] = [:]
    @ObservationIgnored private var resolving = Set<String>()
    @ObservationIgnored private var setupRevision = 0
    @ObservationIgnored private var loadedComments: [String: TicketCommentsLoad] = [:]
    @ObservationIgnored private var loadedEarlier: [UUID: ChatEarlierTickets] = [:]
    @ObservationIgnored private var documentInput: TicketTextDocument.Input?
    @ObservationIgnored private var documentRevision = 0
    @ObservationIgnored private var documentTask: Task<Void, Never>?

    init(tickets: ChatTickets, environment: ChatTicketsEnvironment) {
        self.tickets = tickets
        self.environment = environment
    }

    /// Fester Zustand für Bilder, ohne Verzeichnis und ohne Netz.
    static func fixed(chat: ChatTicketsChat, content: ChatTicketsContent, comments: TicketCommentsLoad? = nil,
                      earlier: ChatEarlierTickets? = nil, environment: ChatTicketsEnvironment,
                      tickets: ChatTickets) -> ChatTicketsPanelModel {
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment)
        model.chat = chat
        model.content = content
        model.comments = comments
        model.earlier = earlier
        model.rebuildDocument()
        return model
    }

    /// Der Reiter ist zu sehen oder zeigt einen anderen Chat.
    func show(_ chat: ChatTicketsChat) {
        self.chat = chat
        if subscription == nil {
            subscription = tickets.changes.sink { [weak self] in self?.changed() }
        }
        reload()
        resolveIfNeeded()
    }

    /// Nicht mehr zu sehen: nichts mehr rechnen.
    func hide() {
        subscription = nil
        documentTask?.cancel()
        // Ein abgebrochener Text entsteht beim nächsten Zeigen neu.
        documentInput = nil
    }

    private func changed() {
        if setupRevision != tickets.index.setupRevision {
            setupRevision = tickets.index.setupRevision
            resolutions = [:]
        }
        reload()
        resolveIfNeeded()
    }

    // MARK: Klicks

    func pick(_ ticket: ChatTicket) {
        guard let chat else { return }
        tickets.pick(ticket.id, chatID: chat.id)
    }

    /// Zum vorigen (−1) oder nächsten (+1) Ticket.
    func step(_ offset: Int) {
        guard let index = content.currentIndex, content.tickets.indices.contains(index + offset) else { return }
        pick(content.tickets[index + offset])
    }

    func keepIssue() {
        guard let chat else { return }
        tickets.keepIssue(chatID: chat.id, title: chat.title)
    }

    /// Lädt das Verzeichnis neu und dazu nur, was schon geladen war. Wirkt ein
    /// Klick gerade nicht, zeigt der Knopf es und tut nichts.
    func refresh() {
        guard content.refresh == .ready else { return }
        content.refreshTargets.forEach(tickets.index.refresh(workspace:))
        // Andere Tickets und Chats laden ihren Verlauf wieder erst nach einem Klick.
        let shownID = content.current?.id
        let reloadsComments = shownID.flatMap { loadedComments[$0] } != nil
        loadedComments = loadedComments.filter { $0.key == shownID || $0.value == .loading }
        if reloadsComments { loadComments() }
    }

    /// Eine Anfrage. Läuft schon eine für dieses Ticket, genügt sie.
    func loadComments() {
        guard let ticket = content.current?.ticket, loadedComments[ticket.id] != .loading,
              let workspace = tickets.index.workspace(ofTicketID: ticket.id) else { return }
        let before = loadedComments[ticket.id]
        loadedComments[ticket.id] = .loading
        reload()
        Task { [weak self] in
            let result = await self?.ask(workspace) { source in
                try await PerfBudgets.ticketsComments.withInterval { try await source.comments(ticketID: ticket.id) }
            }
            guard let self, let result else { return }
            switch result {
            case .success(let fresh): self.loadedComments[ticket.id] = .loaded(fresh)
            // Ein geladener Verlauf geht durch einen Fehler nicht verloren.
            case .failure(let error): self.loadedComments[ticket.id] = before.flatMap(Self.loaded) ?? .failed(error.userText)
            }
            self.reload()
        }
    }

    private static func loaded(_ load: TicketCommentsLoad) -> TicketCommentsLoad? {
        if case .loaded = load { return load }
        return nil
    }

    /// Eine Anfrage je eingerichtetem Workspace.
    func loadEarlier() {
        guard let chat, loadedEarlier[chat.id] != .loading else { return }
        let workspaces = tickets.index.workspaces
        guard !workspaces.isEmpty else { return }
        loadedEarlier[chat.id] = .loading
        reload()
        Task { [weak self] in
            var found: [Ticket] = []
            var problem: TicketSourceError?
            for workspace in workspaces {
                guard let result = await self?.ask(workspace, { try await $0.tickets(linkedTo: chat.id) }) else { return }
                switch result {
                case .success(let linked): found += linked
                case .failure(let error): problem = problem ?? error
                }
            }
            guard let self else { return }
            let ended = found.filter { ticket in
                let own = ticket.links.filter { $0.chatID == chat.id }
                return !own.isEmpty && own.allSatisfy { !$0.isActive }
            }
            self.loadedEarlier[chat.id] = .loaded(
                ended.sorted { TicketBoardBuilder.keyOrder($0.key, $1.key) }, problem: problem)
            self.reload()
        }
    }

    /// Jede Anfrage beachtet die gemeinsame Pause und meldet ein Limit zurück.
    private func ask<T>(_ workspace: String, _ work: (TicketSource) async throws -> T) async -> Result<T, TicketSourceError> {
        let gate = environment.gate(workspace)
        guard !gate.isPaused(at: environment.now()) else { return .failure(.rateLimited) }
        let token = gate.begin()
        do {
            let value = try await work(environment.source(workspace))
            gate.succeeded(begunAt: token)
            return .success(value)
        } catch {
            let problem = (error as? TicketSourceError) ?? .network("Netzfehler")
            if problem == .rateLimited {
                gate.limited(at: environment.now())
                tickets.changes.send()
            }
            return .failure(problem)
        }
    }

    // MARK: Anzeige

    /// Rechnet den Inhalt neu und setzt nur, was sich geändert hat.
    private func reload() {
        guard let chat else { return }
        let index = tickets.index
        let all = tickets.tickets(of: chat.id)
        let fresh = ChatTicketsContent.make(
            tickets: all, currentID: tickets.current(of: chat.id)?.id,
            issue: tickets.issue(chatID: chat.id, title: chat.title),
            isSupervisor: chat.isSupervisor,
            resolution: chat.projectPath.map { resolutions[$0] } ?? .notMapped,
            ticketWorkspaces: Set(all.compactMap { index.workspace(ofTicketID: $0.id) }),
            states: Dictionary(uniqueKeysWithValues: index.workspaces.compactMap { name in
                index.state(workspace: name).map { (name, $0) }
            }))
        if fresh != content { content = fresh }
        let shownComments = fresh.current.flatMap { loadedComments[$0.id] }
        if shownComments != comments { comments = shownComments }
        let shownEarlier = loadedEarlier[chat.id]
        if shownEarlier != earlier { earlier = shownEarlier }
        rebuildDocument()
    }

    /// Nur solange das Projekt nicht fertig eingerichtet ist, und höchstens
    /// einmal zur selben Zeit: Das liest `tickets.json` und den Schlüsselbund.
    private func resolveIfNeeded() {
        guard let path = chat?.projectPath, !resolving.contains(path) else { return }
        // Fertig eingerichtet, und das Verzeichnis kennt den Workspace noch.
        if case .ready(_, let workspace, _, _) = resolutions[path],
           tickets.index.workspaces.isEmpty || tickets.index.workspaces.contains(workspace) { return }
        resolving.insert(path)
        let resolve = environment.resolve
        let revision = setupRevision
        Task { [weak self] in
            let resolution = await resolve(path)
            guard let self else { return }
            self.resolving.remove(path)
            // Währenddessen geändert: Diese Antwort ist überholt.
            guard revision == self.setupRevision else { return self.resolveIfNeeded() }
            self.resolutions[path] = resolution
            // Auch wenn inzwischen ein anderer Chat dran ist: Sein Pfad ist ein anderer.
            self.reload()
        }
    }

    private func rebuildDocument() {
        guard let ticket = content.current?.ticket else {
            documentTask?.cancel()
            documentInput = nil
            if document != nil { document = nil }
            return
        }
        let input = TicketTextDocument.Input(title: ticket.title, description: ticket.description,
                                             comments: comments, style: .column)
        let isOther = document?.ticketKey != ticket.key
        guard isOther || input != documentInput else { return }
        documentInput = input
        documentRevision += 1
        documentTask?.cancel()
        switch environment.documents {
        case .immediate:
            document = TicketDocument(ticketKey: ticket.key, revision: documentRevision, text: TicketTextDocument.make(input))
        case .background:
            if isOther {
                // Sofort der Titel, nie der Text des vorigen Tickets unter der neuen Nummer.
                document = TicketDocument(ticketKey: ticket.key, revision: documentRevision,
                                          text: TicketTextDocument.titleOnly(ticket.title, style: .column))
                documentRevision += 1
            }
            let revision = documentRevision
            documentTask = Task { [weak self] in
                let built = await Task.detached(priority: .userInitiated) {
                    TicketBuiltText(text: PerfBudgets.ticketsDocument.withInterval { TicketTextDocument.make(input) })
                }.value
                guard let self, !Task.isCancelled, revision == self.documentRevision else { return }
                self.document = TicketDocument(ticketKey: ticket.key, revision: revision, text: built.text)
            }
        }
    }
}
