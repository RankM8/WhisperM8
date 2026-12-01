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
    /// Wartet bis zum Ende eines Mindestabstands; Tests steuern das.
    var sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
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
    /// Nach „Aktualisieren“: nichts geladen, aber eben erst gefragt. Bis zum
    /// Ende des Abstands wirkt der Knopf nicht (`canAsk`).
    case notLoaded(canAsk: Bool)
    case loading
    /// `at`: die älteste Antwort der gezeigten Workspaces. `problem`: Nicht
    /// alle haben geantwortet. `canAsk`: Ein Klick fragt gerade wirklich nach.
    case loaded([Ticket], at: Date?, problem: TicketSourceError?, canAsk: Bool = true)
}

/// Zustand des Reiters „Tickets“ in einem Fenster. Den Chat zu wechseln oder
/// zu blättern liest nur aus dem Speicher. Linear fragt er nur nach einem
/// Klick: Verlauf, frühere Tickets, Aktualisieren. Was er lädt, liegt in
/// `ChatTicketsLoaded` und übersteht einen Reiterwechsel. Er schreibt nie.
@MainActor
@Observable
final class ChatTicketsPanelModel {
    private(set) var chat: ChatTicketsChat?
    private(set) var content = ChatTicketsContent()
    private(set) var document: TicketDocument?
    /// Verlauf des gezeigten Tickets; `nil`, solange ihn niemand geladen hat.
    private(set) var comments: TicketCommentsLoad?
    /// Wann der gezeigte Verlauf geladen wurde: Er kann älter sein als der Stand.
    private(set) var commentsLoadedAt: Date?
    /// Warum das letzte Neuladen des Verlaufs scheiterte; gezeigt wird der vorige.
    private(set) var commentsProblem: TicketSourceError?
    /// „Verlauf neu laden“ wirkt gerade nicht: eben erst gefragt.
    private(set) var commentsWait = false
    /// Frühere Tickets dieses Chats; `nil`, solange sie niemand geladen hat.
    private(set) var earlier: ChatEarlierTickets?

    @ObservationIgnored private let tickets: ChatTickets
    @ObservationIgnored private let environment: ChatTicketsEnvironment
    @ObservationIgnored private var subscription: AnyCancellable?
    @ObservationIgnored private var documentInput: TicketTextDocument.Input?
    @ObservationIgnored private var documentRevision = 0
    @ObservationIgnored private var documentTask: Task<Void, Never>?

    init(tickets: ChatTickets, environment: ChatTicketsEnvironment) {
        self.tickets = tickets
        self.environment = environment
    }

    /// Fester Zustand für Bilder, ohne Verzeichnis und ohne Netz.
    static func fixed(chat: ChatTicketsChat, content: ChatTicketsContent, comments: TicketCommentsLoad? = nil,
                      commentsLoadedAt: Date? = nil, commentsProblem: TicketSourceError? = nil, commentsWait: Bool = false,
                      earlier: ChatEarlierTickets? = nil, environment: ChatTicketsEnvironment,
                      tickets: ChatTickets) -> ChatTicketsPanelModel {
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment)
        model.chat = chat
        model.content = content
        model.comments = comments
        model.commentsLoadedAt = commentsLoadedAt
        model.commentsProblem = commentsProblem
        model.commentsWait = commentsWait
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

    /// Lädt das Verzeichnis neu und dazu den gezeigten Verlauf, wenn er schon
    /// geladen war und nicht eben erst gefragt wurde. Frühere Tickets lädt
    /// wieder erst ein Klick; wann zuletzt gefragt wurde, bleibt, damit auch
    /// dieser Klick den Abstand einhält. Wirkt ein Klick gerade nicht, zeigt
    /// der Knopf es und tut nichts.
    func refresh() {
        guard let chat, content.refresh == .ready else { return }
        content.refreshTargets.forEach(tickets.index.refresh(workspace:))
        if let earlier = tickets.loaded.earlier[chat.id], !earlier.isLoading {
            tickets.loaded.earlier[chat.id] = ChatTicketsLoaded.Earlier(askedAt: earlier.askedAt)
        }
        if let id = content.current?.id, tickets.loaded.activities[id]?.load != nil { loadComments() }
        tickets.changes.send()
    }

    /// Eine Anfrage. Läuft schon eine für dieses Ticket, auch aus einem
    /// anderen Fenster, genügt sie.
    func loadComments() {
        guard let ticket = content.current?.ticket,
              let workspace = tickets.index.workspace(ofTicketID: ticket.id) else { return }
        let tickets = tickets, environment = environment
        var activity = tickets.loaded.activities[ticket.id] ?? .init()
        guard !activity.isLoading, !Self.isRecent(activity.askedAt, environment.now()) else { return }
        activity.isLoading = true
        activity.askedAt = environment.now()
        tickets.loaded.set(activity, ticketID: ticket.id)
        let generation = tickets.loaded.generation
        tickets.changes.send()
        // Hält das Modell nicht fest: Die Antwort zählt auch nach einem Reiterwechsel.
        Task {
            let result = await Self.ask(workspace, tickets, environment) { source in
                try await PerfBudgets.ticketsComments.withInterval { try await source.comments(ticketID: ticket.id) }
            }
            guard generation == tickets.loaded.generation else { return }
            // Ausgeschaltet, ohne dass jemand geleert hat: verwerfen.
            guard tickets.index.isEnabled else { return tickets.loaded.clear() }
            var activity = activity
            activity.isLoading = false
            activity.problem = nil
            switch result {
            case .success(let fresh):
                activity.load = .loaded(fresh)
                activity.loadedAt = environment.now()
            case .failure(let error):
                // Ein geladener Verlauf geht durch einen Fehler nicht verloren; seine Uhrzeit bleibt.
                if activity.loadedAt == nil { activity.load = .failed(error.userText) } else { activity.problem = error }
            }
            tickets.loaded.set(activity, ticketID: ticket.id)
            tickets.changes.send()
            Self.wakeAfterGap(activity.askedAt, tickets, environment)
        }
    }

    /// Eine Anfrage je Workspace, der noch nichts geliefert hat oder zuletzt
    /// scheiterte; „Erneut versuchen“ fragt also nur die gescheiterten. Ein
    /// eben gefragter Workspace wartet `minimumGap`.
    func loadEarlier() {
        guard let chat else { return }
        let tickets = tickets, environment = environment
        var earlier = tickets.loaded.earlier[chat.id] ?? .init()
        let workspaces = Self.earlierToAsk(earlier, workspaces: tickets.index.workspaces, now: environment.now())
        guard !earlier.isLoading, !workspaces.isEmpty else { return }
        earlier.isLoading = true
        for workspace in workspaces { earlier.askedAt[workspace] = environment.now() }
        tickets.loaded.earlier[chat.id] = earlier
        let generation = tickets.loaded.generation
        tickets.changes.send()
        Task {
            var earlier = earlier
            earlier.isLoading = false
            for workspace in workspaces {
                let result = await Self.ask(workspace, tickets, environment) { try await $0.tickets(linkedTo: chat.id) }
                guard generation == tickets.loaded.generation else { return }
                guard tickets.index.isEnabled else { return tickets.loaded.clear() }
                switch result {
                case .success(let linked):
                    earlier.loadedAt[workspace] = environment.now()
                    earlier.failed[workspace] = nil
                    earlier.tickets[workspace] = linked.filter { ticket in
                        let own = ticket.links.filter { $0.chatID == chat.id }
                        return !own.isEmpty && own.allSatisfy { !$0.isActive }
                    }
                case .failure(let error):
                    earlier.failed[workspace] = error
                }
            }
            tickets.loaded.earlier[chat.id] = earlier
            tickets.changes.send()
            Self.wakeAfterGap(workspaces.compactMap { earlier.askedAt[$0] }.max(), tickets, environment)
        }
    }

    /// Welche Workspaces ein Klick fragt. Pur.
    static func earlierToAsk(_ earlier: ChatTicketsLoaded.Earlier, workspaces: [String], now: Date) -> [String] {
        workspaces.filter { workspace in
            guard earlier.loadedAt[workspace] == nil || earlier.failed[workspace] != nil else { return false }
            return !isRecent(earlier.askedAt[workspace], now)
        }
    }

    /// Eben gefragt? Eine Zeit in der Zukunft (Uhr zurückgestellt) zählt nicht.
    static func isRecent(_ askedAt: Date?, _ now: Date) -> Bool {
        guard let askedAt else { return false }
        return (0..<ChatTicketsLoaded.minimumGap).contains(now.timeIntervalSince(askedAt))
    }

    /// Zum Ende des Abstands (ab dem Klick) neu zeichnen, damit der Knopf
    /// wieder geht. Nie länger als der Abstand, auch nach zurückgestellter Uhr.
    private static func wakeAfterGap(_ askedAt: Date?, _ tickets: ChatTickets, _ environment: ChatTicketsEnvironment) {
        guard let askedAt else { return }
        let rest = askedAt.addingTimeInterval(ChatTicketsLoaded.minimumGap).timeIntervalSince(environment.now())
        guard rest > 0 else { return }
        Task {
            await environment.sleep(min(rest, ChatTicketsLoaded.minimumGap) + 0.05)
            tickets.changes.send()
        }
    }

    /// Jede Anfrage beachtet Schalter und gemeinsame Pause und meldet ein Limit zurück.
    private static func ask<T>(_ workspace: String, _ tickets: ChatTickets, _ environment: ChatTicketsEnvironment,
                               _ work: (TicketSource) async throws -> T) async -> Result<T, TicketSourceError> {
        guard tickets.index.isEnabled else { return .failure(.notConfigured) }
        let gate = environment.gate(workspace)
        guard !gate.isPaused(at: environment.now()) else { return .failure(.rateLimited) }
        let token = gate.begin()
        do {
            let value = try await work(environment.source(workspace))
            gate.succeeded(begunAt: token)
            return .success(value)
        } catch {
            let problem = (error as? TicketSourceError) ?? .network("Netzfehler")
            if problem == .rateLimited { gate.limited(at: environment.now()) }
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
            resolution: chat.projectPath.map { tickets.loaded.resolutions[$0] } ?? .notMapped,
            ticketWorkspaces: Set(all.compactMap { index.workspace(ofTicketID: $0.id) }),
            states: Dictionary(uniqueKeysWithValues: index.workspaces.compactMap { name in
                index.state(workspace: name).map { (name, $0) }
            }))
        if fresh != content { content = fresh }
        let activity = fresh.current.flatMap { tickets.loaded.activities[$0.id] }
        let shownComments = activity.flatMap { $0.isLoading ? .loading : $0.load }
        if shownComments != comments { comments = shownComments }
        if activity?.loadedAt != commentsLoadedAt { commentsLoadedAt = activity?.loadedAt }
        if activity?.problem != commentsProblem { commentsProblem = activity?.problem }
        let wait = activity.map { !$0.isLoading && Self.isRecent($0.askedAt, environment.now()) } ?? false
        if wait != commentsWait { commentsWait = wait }
        let shownEarlier = earlierTickets(chat.id, working: Set(all.map(\.id)))
        if shownEarlier != earlier { earlier = shownEarlier }
        rebuildDocument()
    }

    /// Ein wieder verknüpftes Ticket steht nur oben, und ein entfernter
    /// Workspace zählt nicht mehr.
    private func earlierTickets(_ chatID: UUID, working: Set<String>) -> ChatEarlierTickets? {
        guard let earlier = tickets.loaded.earlier[chatID] else { return nil }
        if earlier.isLoading { return .loading }
        let workspaces = tickets.index.workspaces
        let canAsk = !Self.earlierToAsk(earlier, workspaces: workspaces, now: environment.now()).isEmpty
        // Ohne Workspace gibt es nichts zu fragen und also auch keine Sperre.
        if earlier.loadedAt.isEmpty, earlier.failed.isEmpty { return .notLoaded(canAsk: canAsk || workspaces.isEmpty) }
        let found = workspaces.flatMap { earlier.tickets[$0] ?? [] }.filter { !working.contains($0.id) }
        return .loaded(found.sorted { TicketBoardBuilder.keyOrder($0.key, $1.key) },
                       at: workspaces.compactMap { earlier.loadedAt[$0] }.min(),
                       problem: workspaces.compactMap { earlier.failed[$0] }.first,
                       canAsk: canAsk)
    }

    /// Nur solange der Reiter zu sehen, die Ticket-Ansicht an und das Projekt
    /// nicht fertig eingerichtet ist, je Ordner höchstens einmal zur selben
    /// Zeit: Das liest `tickets.json` und den Schlüsselbund.
    private func resolveIfNeeded() {
        let tickets = tickets, loaded = tickets.loaded
        guard subscription != nil, tickets.index.isEnabled else { return }
        if loaded.setupRevision != tickets.index.setupRevision {
            loaded.setupRevision = tickets.index.setupRevision
            loaded.resolutions = [:]
        }
        guard let path = chat?.projectPath, !loaded.resolving.contains(path) else { return }
        // Fertig eingerichtet, und das Verzeichnis kennt den Workspace noch.
        if case .ready(_, let workspace, _, _) = loaded.resolutions[path],
           tickets.index.workspaces.isEmpty || tickets.index.workspaces.contains(workspace) { return }
        loaded.resolving.insert(path)
        let resolve = environment.resolve
        let revision = loaded.setupRevision
        Task {
            let resolution = await resolve(path)
            loaded.resolving.remove(path)
            guard tickets.index.isEnabled else { return }
            guard revision == tickets.index.setupRevision else {
                // Währenddessen geändert: Diese Antwort ist überholt. Wer den
                // Ordner noch zeigt, liest neu, auch ein anderes Fenster.
                tickets.changes.send()
                return
            }
            let isNew = loaded.resolutions[path] != resolution
            loaded.resolutions[path] = resolution
            // Andere Fenster zeigen es mit. Ohne Änderung keine Meldung: Sie
            // löste bei „kein Key“ sofort das nächste Lesen aus.
            if isNew { tickets.changes.send() }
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
