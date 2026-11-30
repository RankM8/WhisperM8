import Foundation

// MARK: - Passen Chat-Titel und Verknüpfung zusammen? (WM8-145, pur)

/// Was über ein Ticket sicher bekannt ist. `unknown` heißt: nichts behaupten.
enum TicketLookup: Equatable {
    case open(Ticket)
    case closed(Ticket)
    case unknown
}

/// Eine Abweichung zwischen dem Titel eines Chats und seinen Verknüpfungen.
enum TicketTitleIssue: Equatable {
    /// Das Ticket im Titel ist nicht verknüpft. Ein anderes ist nicht sicher
    /// bekannt; daraus folgt nicht, dass der Chat kein Ticket hat.
    case notLinked(key: String)
    /// Im Titel steht ein anderes Ticket als an der Verknüpfung.
    case otherLinked(key: String, linked: [String])
    /// Das Ticket im Titel ist erledigt oder verworfen.
    case closed(key: String, status: String)
}

/// Eine Regel für Reiter, Marke und `tickets board`.
///
/// Verglichen wird nur eine Nummer am Anfang des Titels, deren Team
/// eingerichtet ist: „UTF-8“ und „GPT-6“ sind keine Tickets. Im Zweifel gibt
/// es keinen Hinweis; gefragt wird dafür nie.
enum TicketTitleCheck {
    /// So viele Verknüpfungen holt das Board je Ticket
    /// (`LinearTicketSource.boardFields`). Sind es genau so viele, kann die
    /// gesuchte fehlen.
    static let loadedLinksLimit = 8

    /// Ticket-Nummer am Anfang des Titels, groß geschrieben.
    static func leadingKey(in title: String, knownTeams: Set<String>) -> String? {
        guard let range = title.range(of: #"^[A-Za-z][A-Za-z0-9]*-[0-9]+(?![A-Za-z0-9_-])"#, options: .regularExpression) else {
            return nil
        }
        let key = title[range].uppercased()
        return knownTeams.contains(TicketConfig.team(ofKey: key)) ? key : nil
    }

    /// - Parameters:
    ///   - linked: Tickets, an denen der Chat gerade arbeitet. Tickets „zur
    ///     Ansicht“ gehören nicht dazu.
    ///   - knownTeams: Kürzel der eingerichteten Teams, groß geschrieben.
    static func issue(title: String, chatID: UUID, linked: [String], knownTeams: Set<String>,
                      lookup: (String) -> TicketLookup) -> TicketTitleIssue? {
        guard let key = leadingKey(in: title, knownTeams: knownTeams) else { return nil }
        switch lookup(key) {
        case .unknown:
            return nil
        case .closed(let ticket):
            return .closed(key: key, status: ticket.status.name)
        case .open(let ticket):
            // Auch eine beendete Verknüpfung zählt: Der Chat hat abgegeben, das
            // Ticket wartet etwa auf den Merge.
            if ticket.links.contains(where: { $0.chatID == chatID }) { return nil }
            guard !ticket.mayMissLinks, ticket.links.count < loadedLinksLimit else { return nil }
            let others = linked.filter { $0 != key }.sorted(by: TicketBoardBuilder.keyOrder)
            return others.isEmpty ? .notLinked(key: key) : .otherLinked(key: key, linked: others)
        }
    }
}

// MARK: - Abweichungen für den Supervisor (`tickets board`)

/// Eine Zeile unter „Titel und Verknüpfung“.
struct TicketLinkIssue: Equatable {
    enum Problem: Equatable {
        case title(TicketTitleIssue)
        /// Der Chat läuft und steht noch als Bearbeiter an einem erledigten Ticket.
        case closedStillLinked(key: String, status: String)
    }

    var chat: TicketChat
    var problem: Problem

    /// Rechnet nur mit dem ohnehin geladenen Abzug, ohne weitere Anfrage.
    /// Geprüft werden laufende Chats: Was gestoppt ist, braucht keinen Hinweis.
    /// Der Titel zählt nur bei Chats des Projekts, zu dem der Abzug gehört.
    static func find(snapshot: TicketBoardSnapshot, chats: [TicketChat], projectPath: String?) -> [TicketLinkIssue] {
        let tickets = Dictionary(snapshot.tickets.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var working: [UUID: [String]] = [:]
        var closed: [UUID: [Ticket]] = [:]
        for ticket in snapshot.tickets {
            for link in ticket.activeLinks {
                if ticket.status.kind.isClosed {
                    closed[link.chatID, default: []].append(ticket)
                } else {
                    working[link.chatID, default: []].append(ticket.key)
                }
            }
        }
        let teams: Set<String> = [snapshot.team.uppercased()]
        var issues: [TicketLinkIssue] = []
        for chat in chats.filter(\.isRunning).sorted(by: {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }) {
            if projectPath == nil || chat.projectPath == projectPath,
               let issue = TicketTitleCheck.issue(
                   title: chat.title, chatID: chat.id, linked: working[chat.id] ?? [], knownTeams: teams,
                   lookup: { key in
                       // Was im Abzug fehlt, kann erledigt sein (nur Erledigte mit
                       // Verknüpfung sind dabei) oder hinter der Grenze liegen.
                       guard let ticket = tickets[key] else { return .unknown }
                       if ticket.status.kind.isClosed { return .closed(ticket) }
                       // Hinter der Grenze kann eine andere Verknüpfung liegen.
                       return snapshot.isComplete ? .open(ticket) : .unknown
                   }) {
                issues.append(TicketLinkIssue(chat: chat, problem: .title(issue)))
            }
            for ticket in (closed[chat.id] ?? []).sorted(by: { TicketBoardBuilder.keyOrder($0.key, $1.key) }) {
                issues.append(TicketLinkIssue(chat: chat, problem: .closedStillLinked(key: ticket.key, status: ticket.status.name)))
            }
        }
        return issues
    }
}
