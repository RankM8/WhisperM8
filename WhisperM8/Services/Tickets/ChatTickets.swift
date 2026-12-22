import Combine
import Foundation

// MARK: - Tickets am Chat (WM8-145)

/// Wie ein Ticket zu einem Chat gehört.
enum ChatTicketRelation: Equatable, Sendable {
    /// Verknüpft in Linear: Der Chat arbeitet daran.
    case working
    /// Der Chat zeigt es nur, in Linear steht davon nichts. Kommt mit Paket 5;
    /// bis dahin liefert die App nur `working`.
    case viewing
}

struct ChatTicket: Equatable, Identifiable {
    var ticket: Ticket
    var relation: ChatTicketRelation
    var id: String { ticket.id }
}

/// Die beiden Reiter der rechten Spalte.
enum ChatSideTab: Equatable, Sendable {
    case changes
    case files
    case tickets
}

/// Was die Marke am Chat zeigt. Ein kleiner Wert, damit sie sich nur neu
/// zeichnet, wenn sich an ihr etwas ändert.
struct ChatTicketMark: Equatable {
    var working: [String]
    var viewing: Int
    /// Titel und Verknüpfung passen nicht zusammen.
    var issue: TicketTitleIssue?

    /// `nil`, wenn es nichts zu zeigen gibt.
    static func make(tickets: [ChatTicket], issue: TicketTitleIssue?) -> ChatTicketMark? {
        let working = tickets.filter { $0.relation == .working }.map(\.ticket.key)
        let viewing = tickets.count - working.count
        guard !tickets.isEmpty || issue != nil else { return nil }
        return ChatTicketMark(working: working, viewing: viewing, issue: issue)
    }

    var total: Int { working.count + viewing }

    /// „ABC-12“ oder „ABC-12 +2“; ohne Arbeit die Nummer aus dem Titel, wenn
    /// sie nicht verknüpft ist. `nil`, wenn der Chat nur Tickets zeigt.
    var label: String? {
        guard let first = working.first else { return issue?.key }
        if working.count > 1 { return "\(first) +\(working.count - 1)" }
        return first
    }

    /// Alles ausgeschrieben, für Hinweis und Bedienungshilfe.
    var spoken: String {
        var parts: [String] = []
        if let issue { parts.append(issue.userText) }
        if !working.isEmpty { parts.append(String(localized: "Working on \(working.joined(separator: ", ")).")) }
        if viewing > 0 { parts.append(String(localized: "For viewing: \(viewing).")) }
        parts.append(String(localized: "Show tickets"))
        return parts.joined(separator: " ")
    }
}

extension TicketTitleIssue {
    /// Die Nummer aus dem Titel.
    var key: String {
        switch self {
        case .notLinked(let key), .otherLinked(let key, _), .closed(let key, _): return key
        }
    }

    /// Übersetzter Satz für Reiter und Marke.
    var userText: String {
        switch self {
        case .notLinked(let key):
            return String(localized: "\(key) is in the title but not linked.")
        case .otherLinked(let key, let linked):
            return String(localized: "The title says \(key), linked is \(linked.joined(separator: ", ")).")
        case .closed(let key, let status):
            return String(localized: "\(key) in the title is closed (\(status)).")
        }
    }
}

// MARK: - Gemeinsamer Stand für Reiter und Marken

/// Liest Tickets und Hinweise aus dem Verzeichnis und merkt sich bis zum
/// Neustart, was der Nutzer je Chat gewählt hat. Fragt nie bei Linear an:
/// Chat, Kachel oder Reiter zu wechseln kostet nichts.
///
/// Bewusst nicht `@Observable`: Eine Änderung an einem Chat soll nicht die
/// Marken aller anderen neu zeichnen. Wer etwas zeigt, hört auf `changes` und
/// vergleicht seinen eigenen Wert.
@MainActor
final class ChatTickets {
    static let shared = ChatTickets(index: .shared)

    let index: TicketLinkIndex
    let changes = PassthroughSubject<Void, Never>()
    /// Was der Nutzer geladen hat, für alle Fenster gemeinsam.
    let loaded = ChatTicketsLoaded()

    private var chosenTabs: [UUID: ChatSideTab] = [:]
    private var pickedTickets: [UUID: String] = [:]
    /// „So lassen“: Der Hinweis bleibt weg, solange der Titel derselbe ist.
    private var keptTitles: [UUID: String] = [:]
    private var subscription: AnyCancellable?

    private var switchSubscription: AnyCancellable?

    /// - Parameter switchChanges: meldet, dass sich Einstellungen geändert
    ///   haben können. Hier wird der Schalter der Ticket-Ansicht app-weit
    ///   beobachtet, auch ohne offenes Agent-Chats-Fenster.
    init(index: TicketLinkIndex, switchChanges: AnyPublisher<Void, Never> = ChatTickets.defaultsChanges) {
        self.index = index
        subscription = index.changes.sink { [weak self] in
            guard let self else { return }
            // Ausgeschaltet: Auch Geladenes gehört nicht mehr in den Speicher.
            if !self.index.isEnabled { self.loaded.clear() }
            self.changes.send()
        }
        var wasEnabled = index.isEnabled
        switchSubscription = switchChanges.sink { [weak self] in
            guard let self, self.index.isEnabled != wasEnabled else { return }
            wasEnabled = self.index.isEnabled
            // Das Verzeichnis leert sich beim Ausschalten und meldet das; der
            // Empfänger oben leert dann auch, was per Klick geladen wurde.
            self.index.enabledChanged()
            if !wasEnabled { self.loaded.clear() }
            self.changes.send()
        }
    }

    /// Jede Änderung der Einstellungen, auf dem Main Thread. Kostet je Meldung
    /// einen Vergleich.
    nonisolated static var defaultsChanges: AnyPublisher<Void, Never> {
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in () }
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    func tickets(of chatID: UUID) -> [ChatTicket] {
        (index.workingTickets[chatID] ?? []).map { ChatTicket(ticket: $0, relation: .working) }
    }

    func issue(chatID: UUID, title: String) -> TicketTitleIssue? {
        keptTitles[chatID] == title ? nil : index.titleIssue(chatID: chatID, title: title)
    }

    func mark(chatID: UUID, title: String) -> ChatTicketMark? {
        ChatTicketMark.make(tickets: tickets(of: chatID), issue: issue(chatID: chatID, title: title))
    }

    func keepIssue(chatID: UUID, title: String) {
        keptTitles[chatID] = title
        changes.send()
    }

    /// Die Wahl des Nutzers, sonst „Tickets“, wenn der Chat eines hat. Ein
    /// neues Ticket hebt die Wahl nicht auf.
    func tab(of chatID: UUID) -> ChatSideTab {
        chosenTabs[chatID] ?? (tickets(of: chatID).isEmpty ? .changes : .tickets)
    }

    func choose(_ tab: ChatSideTab, chatID: UUID) {
        guard chosenTabs[chatID] != tab else { return }
        chosenTabs[chatID] = tab
        changes.send()
    }

    /// Gewähltes Ticket, sonst das erste.
    func current(of chatID: UUID) -> ChatTicket? {
        let all = tickets(of: chatID)
        return all.first { $0.id == pickedTickets[chatID] } ?? all.first
    }

    func pick(_ ticketID: String, chatID: UUID) {
        guard pickedTickets[chatID] != ticketID else { return }
        pickedTickets[chatID] = ticketID
        changes.send()
    }

    // MARK: Übergabe beim Neustart

    /// Was der Nutzer an diesem Chat gewählt hat; `nil`, wenn nichts.
    func handoverState(chatID: UUID) -> HandoverChatTicketsView? {
        let state = HandoverChatTicketsView(tab: chosenTabs[chatID].map(\.handoverName), ticketID: pickedTickets[chatID],
                                            keptTitle: keptTitles[chatID])
        return state.isEmpty ? nil : state
    }

    /// Nach der Übernahme durch die neue App.
    func restore(_ state: HandoverChatTicketsView?, chatID: UUID) {
        guard let state, !state.isEmpty else { return }
        if let tab = state.tab.flatMap(ChatSideTab.init(handoverName:)) { chosenTabs[chatID] = tab }
        if let ticketID = state.ticketID { pickedTickets[chatID] = ticketID }
        if let title = state.keptTitle { keptTitles[chatID] = title }
        changes.send()
    }
}

extension ChatSideTab {
    var handoverName: String {
        switch self {
        case .changes: return "changes"
        case .files: return "files"
        case .tickets: return "tickets"
        }
    }

    init?(handoverName: String) {
        switch handoverName {
        case "changes": self = .changes
        case "files": self = .files
        case "tickets": self = .tickets
        default: return nil
        }
    }
}

/// Was per Klick geladen wurde. Es liegt nicht in der Ansicht, sonst ginge es
/// bei jedem Reiterwechsel verloren, und zwei Fenster fragten doppelt. Je
/// Ticket und je Chat abgelegt: Eine späte Antwort trifft nie einen anderen.
@MainActor
final class ChatTicketsLoaded {
    /// So lange nach einer Anfrage bewirkt derselbe Klick nichts, sonst
    /// könnte schnelles Klicken die gemeinsame Pause auslösen.
    static let minimumGap: TimeInterval = 10

    struct Activity {
        /// `nil`, solange noch nie etwas kam.
        var load: TicketCommentsLoad?
        var loadedAt: Date?
        /// Wann zuletzt gefragt wurde.
        var askedAt: Date?
        /// Das letzte Neuladen ist gescheitert; `load` ist dann noch das vorige.
        var problem: TicketSourceError?
        var isLoading = false
    }

    struct Earlier {
        /// Je Workspace: Antwortet einer nicht, bleibt sein voriges Ergebnis.
        var tickets: [String: [Ticket]] = [:]
        /// Je Workspace, wann seine Antwort kam.
        var loadedAt: [String: Date] = [:]
        /// Workspaces, deren letzte Anfrage scheiterte, mit dem Grund.
        var failed: [String: TicketSourceError] = [:]
        /// Je Workspace, wann zuletzt gefragt wurde.
        var askedAt: [String: Date] = [:]
        var isLoading = false
    }

    /// Mehr geladene Verläufe behält die App nicht; die ältesten gehen zuerst.
    static let maxActivities = 40

    var resolutions: [String: TicketBoardResolution] = [:]
    var resolving = Set<String>()
    /// Stand der Einrichtung, zu dem `resolutions` gehören.
    var setupRevision = 0
    private(set) var activities: [String: Activity] = [:]
    var earlier: [UUID: Earlier] = [:]
    /// Zählt, wie oft geleert wurde. Eine Anfrage von vorher trägt nichts mehr
    /// ein, auch wenn die Ticket-Ansicht inzwischen wieder an ist.
    private(set) var generation = 0

    func clear() {
        generation += 1
        resolutions = [:]
        activities = [:]
        earlier = [:]
    }

    func set(_ activity: Activity, ticketID: String) {
        activities[ticketID] = activity
        // Der eben gesetzte bleibt immer: Ein Fehler hat keine Uhrzeit und wäre
        // sonst sofort der älteste.
        let finished = activities.filter { !$0.value.isLoading }
        guard finished.count > Self.maxActivities,
              let oldest = finished.filter({ $0.key != ticketID }).min(by: { ($0.value.loadedAt ?? .distantPast) < ($1.value.loadedAt ?? .distantPast) })
        else { return }
        activities[oldest.key] = nil
    }
}

// MARK: - Inhalt des Reiters (pur)

/// Alles, was der Reiter „Tickets“ zeigt, außer Text und Verlauf.
struct ChatTicketsContent: Equatable {
    enum Phase: Equatable {
        case loading
        /// Der Projektordner gehört zu keinem Team.
        case notMapped
        case noKey(workspace: String)
        /// Der erste Abruf ist gescheitert. Das heißt nicht „kein Ticket“.
        case failed(TicketSourceError)
        case ready
    }

    var phase: Phase = .loading
    var tickets: [ChatTicket] = []
    var currentID: String?
    var issue: TicketTitleIssue?
    /// Supervisor-Chats brauchen kein Ticket.
    var isSupervisor = false
    /// Alter des Stands; `nil`, solange es keinen gibt.
    var standAt: Date?
    /// Der letzte Abruf ist gescheitert, gezeigt wird der Stand davor.
    var problem: TicketSourceError?
    var isIncomplete = false
    /// Andere eingerichtete Workspaces, deren Stand fehlt oder unvollständig
    /// ist. Auch dort kann ein Ticket dieses Chats liegen.
    var missingWorkspaces: [String] = []
    /// Workspaces, die „Aktualisieren“ neu lädt.
    var refreshTargets: [String] = []
    var refresh: TicketLinkIndex.RefreshState = .ready

    var current: ChatTicket? { tickets.first { $0.id == currentID } ?? tickets.first }
    var currentIndex: Int? { current.flatMap { ticket in tickets.firstIndex { $0.id == ticket.id } } }

    /// - Parameters:
    ///   - resolution: Team und Workspace des Chat-Projekts; `nil`, solange unbekannt.
    ///   - ticketWorkspaces: woher die Tickets stammen.
    ///   - states: Zustand aller eingerichteten Workspaces.
    static func make(tickets: [ChatTicket], currentID: String?, issue: TicketTitleIssue?, isSupervisor: Bool,
                     resolution: TicketBoardResolution?, ticketWorkspaces: Set<String>,
                     states: [String: TicketLinkIndex.WorkspaceState]) -> ChatTicketsContent {
        var content = ChatTicketsContent(tickets: tickets, currentID: currentID, issue: issue, isSupervisor: isSupervisor)
        var home: String?
        if case .ready(_, let workspace, _, _) = resolution { home = workspace }
        let targets = ticketWorkspaces.union(home.map { [$0] } ?? []).filter { states[$0] != nil }
        content.refreshTargets = targets.sorted()
        let shown = content.refreshTargets.compactMap { states[$0] }
        content.standAt = shown.contains { $0.standAt == nil } ? nil : shown.compactMap(\.standAt).min()
        content.isIncomplete = shown.contains(where: \.isIncomplete)
        content.problem = shown.compactMap(\.error).first
        content.refresh = combined(shown.map(\.refresh))
        content.missingWorkspaces = states
            .filter { !targets.contains($0.key) && ($0.value.standAt == nil || $0.value.isIncomplete) }
            .map(\.key).sorted()
        content.phase = phase(hasTickets: !tickets.isEmpty, resolution: resolution, home: home.flatMap { states[$0] })
        return content
    }

    private static func phase(hasTickets: Bool, resolution: TicketBoardResolution?,
                              home: TicketLinkIndex.WorkspaceState?) -> Phase {
        // Was geladen ist, wird gezeigt, gleich was sonst fehlt.
        if hasTickets { return .ready }
        switch resolution {
        case nil: return .loading
        case .notMapped: return .notMapped
        case .noKey(let workspace): return .noKey(workspace: workspace)
        case .ready:
            guard let home else { return .loading }
            if home.standAt != nil { return .ready }
            if let error = home.error, home.refresh != .loading { return .failed(error) }
            return .loading
        }
    }

    /// Lädt einer, lädt der Reiter. Ruht jeder, ruht der Knopf bis zur
    /// frühesten Uhrzeit.
    private static func combined(_ states: [TicketLinkIndex.RefreshState]) -> TicketLinkIndex.RefreshState {
        if states.contains(.loading) { return .loading }
        if states.contains(.queued) { return .queued }
        let pauses = states.compactMap { state -> Date? in
            if case .paused(let until) = state { return until }
            return nil
        }
        if let until = pauses.min(), pauses.count == states.count { return .paused(until: until) }
        return .ready
    }
}
