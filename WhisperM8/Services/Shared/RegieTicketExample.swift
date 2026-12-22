import Foundation

/// Derselbe Index und dasselbe Board, aber für das Beispiel nur eine lesende
/// lokale Quelle. Alle Namen, Personen und Tickets sind erfunden; nichts geht
/// an Linear. Viele gespeicherte Ansichten je Team (WM8-168), damit Reiter und
/// Auswahl „Ansichten“ mit realistischer Menge geprüft werden können.
struct RegieTicketSource: TicketSource {
    enum ExampleError: Error { case unavailable }

    static let viewer = TicketPerson(id: "regie-mira", name: "Mira Beispiel")
    static let tom = TicketPerson(id: "regie-tom", name: "Tom Muster")
    static let isa = TicketPerson(id: "regie-isa", name: "Isa Probe")
    /// Prüfung wartet auf dich, ebenso Tickets mit dem Label „Entscheidung“.
    static let rule = TicketTeamRule(statusMeanings: ["Prüfung": .waitsForMe], waitingLabels: ["Entscheidung"])

    static let statuses = [
        TicketStatus(id: "backlog", name: "Backlog", kind: .backlog, position: 0),
        TicketStatus(id: "open", name: "Offen", kind: .unstarted, position: 1),
        TicketStatus(id: "started", name: "In Arbeit", kind: .started, position: 2),
        TicketStatus(id: "review", name: "Prüfung", kind: .started, position: 3),
        TicketStatus(id: "done", name: "Erledigt", kind: .completed, position: 4),
    ]

    private static func status(_ id: String) -> TicketStatus { statuses.first { $0.id == id }! }

    /// Nummer, Status, Titel, Priorität, Person, Labels, Chat (Index in `RegieExample.examples`).
    private static let rows: [(String, String, String, Int, TicketPerson?, [String], Int?)] = [
        ("BUCH-42", "review", "Umschlag für den Druck freigeben", 1, viewer, [], 0),
        ("BUCH-38", "started", "Höhenprofile aller Etappen abgleichen", 3, tom, [], 1),
        ("BUCH-47", "started", "Druckprofil dokumentieren", 3, viewer, [], 1),
        ("BUCH-17", "started", "Kartenlegende für Rundwege", 2, viewer, [], 2),
        ("BUCH-44", "review", "Papierstärke für die zweite Auflage festlegen", 2, viewer, ["Entscheidung"], nil),
        ("BUCH-49", "started", "Seitenzahlen im Anhang angleichen", 3, tom, [], nil),
        ("BUCH-51", "open", "Bildrechte für die zweite Auflage klären", 2, nil, [], nil),
        ("BUCH-53", "open", "Register der Ortsnamen prüfen", 3, tom, [], nil),
        ("BUCH-54", "open", "Farbvariante für den Rücken wählen", 2, viewer, ["Entscheidung"], nil),
        ("BUCH-55", "backlog", "Etappe acht neu vermessen", 4, nil, [], nil),
        ("BUCH-56", "backlog", "Vorwort kürzen", 0, nil, [], nil),
        ("SHOP-8", "review", "Versand im Warenkorb ausweisen", 1, isa, [], 4),
        ("SHOP-12", "started", "Bestellbestätigung auf kleinen Displays", 3, isa, [], 5),
        ("SHOP-14", "started", "Kartenpaket offline bereitstellen", 2, tom, [], nil),
        ("SHOP-15", "open", "Gutscheinregeln vereinfachen", 4, nil, [], nil),
        ("SHOP-17", "open", "Rückgabeformular übersetzen", 3, viewer, ["Entscheidung"], nil),
        ("SHOP-19", "backlog", "Lieferzeiten je Region anzeigen", 3, nil, [], nil),
        ("SHOP-21", "backlog", "Newsletter-Anmeldung im Bestellabschluss", 4, nil, [], nil),
    ]

    var examples: [Ticket] {
        Self.rows.enumerated().map { number, row in
            let (key, status, title, priority, person, labels, chat) = row
            let links = chat.map { i -> [TicketChatLink] in
                let sample = RegieExample.examples[i]
                return [TicketChatLink(id: key, chatID: RegieExample.id(i), isActive: true, title: sample.0, subtitle: "",
                                       creatorName: nil, since: nil)]
            } ?? []
            let text = chat.map { RegieExample.examples[$0].2 } ?? "Beispielticket ohne Chat. Inhalt erfunden."
            return Ticket(id: key, key: key, title: title, description: text, priority: priority, status: Self.status(status),
                          project: nil, milestone: nil, assignee: person, labels: labels, links: links, isBlocked: false,
                          url: nil, updatedAt: Date(timeIntervalSince1970: 1_796_000_000 - Double(number) * 5_400))
        }
    }

    /// Gleiche Projektzuordnung für Controller und Maus, ohne Konfigurationsdatei.
    static func config(home: URL) -> TicketConfig {
        var config = TicketConfig()
        for (name, team) in RegieExample.teams {
            config.teamsByProjectPath[home.appendingPathComponent(name).path] = team
            config.workspacesByTeam[team] = "regie"
            config.rulesByTeam[team] = rule
        }
        return config
    }

    // MARK: Ansichten

    /// Wonach eine Beispielansicht filtert.
    enum Filter {
        case open, started, review, noChat, withChat, high, backlog, unassigned, decisions, mine, waiting, all
        case title(String)

        func keeps(_ ticket: Ticket) -> Bool {
            let isOpen = !ticket.status.kind.isClosed
            switch self {
            case .open, .all: return isOpen
            case .started: return ticket.status.id == "started"
            case .review: return ticket.status.id == "review"
            case .noChat: return isOpen && ticket.links.isEmpty
            case .withChat: return !ticket.links.isEmpty
            case .high: return isOpen && (1...2).contains(ticket.priority)
            case .backlog: return ticket.status.kind == .backlog
            case .unassigned: return isOpen && ticket.assignee == nil
            case .decisions: return ticket.labels.contains("Entscheidung")
            case .mine: return ticket.assignee?.id == RegieTicketSource.viewer.id
            case .waiting: return RegieTicketSource.rule.waitsForMe(ticket, viewerID: RegieTicketSource.viewer.id)
            case .title(let word): return isOpen && ticket.title.localizedCaseInsensitiveContains(word)
            }
        }
    }

    struct ExampleView {
        var view: TicketView
        var filter: Filter
    }

    /// Je Team 16 bis 18 Ansichten, dazu workspaceweite und persönliche.
    static let views: [ExampleView] = {
        func make(_ id: String, _ name: String, team: String?, _ filter: Filter, grouping: TicketViewGrouping = .status,
                  shared: Bool = true) -> ExampleView {
            ExampleView(view: TicketView(id: id, name: name, teamKey: team, grouping: grouping, ordering: .priority,
                                         showsSubIssues: true, url: nil, isFavorite: false, isShared: shared),
                        filter: filter)
        }
        let common: [(String, Filter, TicketViewGrouping)] = [
            ("Alle offenen", .open, .status), ("In Arbeit", .started, .assignee), ("Zur Prüfung", .review, .assignee),
            ("Ohne Chat", .noChat, .status), ("Mit Chat", .withChat, .status), ("Hohe Priorität", .high, .priority),
            ("Backlog", .backlog, .priority), ("Nicht zugewiesen", .unassigned, .priority),
            ("Entscheidungen", .decisions, .assignee), ("Nach Person", .open, .assignee),
            ("Nach Priorität", .open, .priority), ("Ohne Gruppen", .open, .none),
        ]
        var result: [ExampleView] = []
        for team in ["BUCH", "SHOP"] {
            for (n, entry) in common.enumerated() {
                result.append(make("\(team.lowercased())-\(n)", entry.0, team: team, entry.1, grouping: entry.2))
            }
        }
        let book: [(String, Filter)] = [
            ("Druckvorbereitung", .title("Druck")), ("Karten und Höhenprofile", .title("Karte")),
            ("Bildrechte", .title("Bild")), ("Lektorat", .title("Vorwort")), ("Zweite Auflage", .title("Auflage")),
            ("Register und Anhang", .title("Anhang")),
        ]
        let shop: [(String, Filter)] = [
            ("Versand", .title("Versand")), ("Kasse und Gutscheine", .title("Gutschein")),
            ("Mobile Ansicht", .title("Display")), ("Übersetzungen", .title("übersetzen")),
        ]
        result += book.enumerated().map { make("buch-x\($0.offset)", $0.element.0, team: "BUCH", $0.element.1) }
        result += shop.enumerated().map { make("shop-x\($0.offset)", $0.element.0, team: "SHOP", $0.element.1) }
        result += [
            make("ws-wait", "Wartet auf mich", team: nil, .waiting),
            make("ws-all", "Alle Teams · offen", team: nil, .open),
            make("ws-high", "Alle Teams · hohe Priorität", team: nil, .high, grouping: .priority),
            make("ws-chat", "Alle Teams · mit Chat", team: nil, .withChat),
            make("me-next", "Als Nächstes: Mira", team: nil, .mine, shared: false),
            make("me-review", "Meine Prüfungen", team: nil, .review, shared: false),
            make("me-decide", "Meine Entscheidungen", team: nil, .decisions, shared: false),
            make("me-book", "Mira · Nordgrat", team: "BUCH", .mine, shared: false),
            make("me-shop", "Mira · Werkstatt", team: "SHOP", .mine, shared: false),
            make("me-old", "Notizen von früher", team: nil, .backlog, shared: false),
        ]
        return result
    }()

    /// Favoriten in Linear, in dieser Reihenfolge.
    static let favoriteIDs = ["me-next", "ws-wait", "buch-1", "shop-x0"]

    func views() async throws -> TicketViewCatalog {
        let all = Self.views.map(\.view)
        let favorites = Self.favoriteIDs.compactMap { id in all.first { $0.id == id } }
        return TicketViewCatalog.make(favorites: favorites, candidates: all, viewerName: Self.viewer.name)
    }

    func tickets(inView viewID: String) async throws -> [Ticket] {
        guard let entry = Self.views.first(where: { $0.view.id == viewID }) else { throw TicketSourceError.notFound("Ansicht") }
        return examples.filter { ticket in
            (entry.view.teamKey.map { ticket.key.hasPrefix($0 + "-") } ?? true) && entry.filter.keeps(ticket)
        }
    }

    // MARK: Board und Verknüpfungen

    func board(team: String) async throws -> TicketBoardSnapshot {
        TicketBoardSnapshot(team: team, statuses: Self.statuses, tickets: examples.filter { $0.key.hasPrefix(team + "-") },
                            fetchedAt: Date(), viewerID: Self.viewer.id)
    }
    func ticket(key: String) async throws -> TicketContext { throw ExampleError.unavailable }
    func tickets(linkedTo chatID: UUID) async throws -> [Ticket] { examples.filter { $0.activeLinks.contains { $0.chatID == chatID } } }
    func linkedTickets() async throws -> TicketLinkedTickets {
        TicketLinkedTickets(tickets: examples.filter { !$0.links.isEmpty }, isComplete: true)
    }
    func comments(ticketID: String) async throws -> TicketComments { TicketComments(items: [], hasMore: false) }
    func setStatus(ticketID: String, statusID: String) async throws { throw ExampleError.unavailable }
    func saveLink(ticketID: String, chat: TicketChat, active: Bool, at date: Date) async throws { throw ExampleError.unavailable }
    func removeLink(id: String) async throws { throw ExampleError.unavailable }
    func addComment(ticketID: String, body: String) async throws { throw ExampleError.unavailable }
    func setDescription(ticketID: String, description: String) async throws { throw ExampleError.unavailable }
    func create(_ draft: TicketDraft) async throws -> Ticket { throw ExampleError.unavailable }
    func assign(ticketID: String, personID: String?) async throws { throw ExampleError.unavailable }
    func changeLabels(ticketID: String, team: String, add: [String], remove: [String]) async throws { throw ExampleError.unavailable }
    func person(matching query: String) async throws -> TicketPerson { throw ExampleError.unavailable }
    func account() async throws -> TicketAccount { throw ExampleError.unavailable }
    func teams() async throws -> [String] { ["BUCH", "SHOP"] }
    func projects(team: String) async throws -> [String] { [] }
    func uploadImage(_ data: Data, fileName: String, contentType: String) async throws -> String { throw ExampleError.unavailable }
}
