import Foundation
import Observation

// MARK: - Abzug des Boards mit Takt

/// Hält den letzten Abzug eines Teams und fragt im Takt nach, aber nur,
/// solange jemand ihn braucht (`activate`/`deactivate`). Ansichten lesen nur;
/// Netz und Übersetzung laufen in der Quelle, abseits des Main Threads.
///
/// Ein Fehler lässt den letzten Abzug stehen: Das Board zeigt dann den alten
/// Stand samt Alter, statt leer zu werden.
@MainActor
@Observable
final class TicketBoardStore {
    private(set) var snapshot: TicketBoardSnapshot?
    /// Fehler des letzten Abrufs; `nil` nach einem gelungenen.
    private(set) var lastError: TicketSourceError?
    private(set) var isLoading = false
    private(set) var team: String?
    /// Reiter des Workspaces (WM8-125); `nil`, solange nicht geladen.
    private(set) var catalog: TicketViewCatalog?
    /// Tickets je Ansicht, zuletzt geholt. Nur die gezeigte wird im Takt geholt.
    private(set) var viewTickets: [String: TicketViewTickets] = [:]
    /// Fehler beim Holen der Reiter. Getrennt von den Fehlern je Ansicht: Ein
    /// gelungener Abruf des einen löscht den Fehler des anderen nicht.
    private(set) var catalogError: TicketSourceError?
    /// Fehler beim Holen der Tickets je Ansicht; das Board der Team-Tickets bleibt davon unberührt.
    private(set) var viewErrors: [String: TicketSourceError] = [:]
    /// Gezeigte Ansicht; `nil` = Standard des Katalogs.
    var viewID: String? {
        didSet {
            guard viewID != oldValue, loop != nil, let id = effectiveViewID, !isFresh(id) else { return }
            Task { [weak self] in await self?.refreshView(id) }
        }
    }

    /// Takt, solange die Ansicht sichtbar ist. Jeder Abruf kostet mindestens
    /// zwei Anfragen aus dem Stundenbudget des Keys (2.500), und derselbe Key
    /// trägt jeden `tickets`-Befehl aller Chats. Startwert nach der Messung
    /// vom 14.11.2026 (2 Anfragen, 140 Punkte je Abruf); siehe Feature-Doku.
    static let defaultInterval: Duration = .seconds(120)
    /// So lange ruht der Takt, nachdem Linear „Rate limited“ gemeldet hat.
    static let rateLimitPause: TimeInterval = LinearRateGate.pause
    /// So lange gelten die Reiter. Sie ändern sich selten; der Knopf holt sie sofort.
    static let catalogLifetime: TimeInterval = 10 * 60

    @ObservationIgnored private let source: TicketSource
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let sleep: (Duration) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    /// Bis dahin fragt der Takt nicht: Das Budget des Keys ist erschöpft, und
    /// weiterzufragen nähme es auch den Chats. Der Knopf fragt trotzdem. Die
    /// Pause teilen sich alle Fenster und das Verzeichnis (WM8-145).
    var pausedUntil: Date? { gate.pausedUntil }
    @ObservationIgnored private let gate: LinearRateGate
    /// Gibt jeden Board-Abruf an das Verzeichnis der Verknüpfungen weiter.
    @ObservationIgnored private let feed: TicketBoardFeed?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Für welches Team gerade ein Abruf läuft. Je Team, nicht ein Schalter:
    /// Nach einem Teamwechsel darf das neue Team sofort laden.
    @ObservationIgnored private var loadingTeam: String?
    /// Jemand wollte abrufen, während ein Abruf lief. Endet der mit einem
    /// Abbruch (Ansicht kurz verdeckt), wird sofort nachgeholt; sonst stünde
    /// die wieder gezeigte Ansicht bis zum nächsten Takt ohne Stand da.
    @ObservationIgnored private var refreshWanted = false
    @ObservationIgnored private var catalogFetchedAt: Date?
    /// Ansichten, für die gerade ein Abruf läuft.
    @ObservationIgnored private var loadingViews = Set<String>()
    /// Beginn und Ende jedes Abrufs. Die Ansicht gleicht hier ab, statt den
    /// Speicher in ihrer Wurzel zu beobachten: So zeichnet ein Abruf nur die
    /// Zeile im Kopf neu.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    init(
        source: TicketSource,
        interval: Duration = TicketBoardStore.defaultInterval,
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init,
        gate: LinearRateGate? = nil,
        feed: TicketBoardFeed? = nil
    ) {
        self.gate = gate ?? LinearRateGate()
        self.feed = feed
        self.source = source
        self.interval = interval
        self.sleep = sleep
        self.now = now
    }

    /// Die Ansicht ist sichtbar: sofort laden, danach im Takt. Derselbe Aufruf
    /// für dasselbe Team ändert nichts; ein anderes Team verwirft den Abzug.
    func activate(team: String, initialViewID: String? = nil) {
        if self.team == team, loop != nil { return }
        loop?.cancel()
        loop = nil
        if self.team != team {
            snapshot = nil
            lastError = nil
            viewID = initialViewID
        } else if let initialViewID {
            // Vor dem ersten Takt setzen, damit der Beobachter keine zweite Anfrage auslöst.
            viewID = initialViewID
        }
        // `pausedUntil` bleibt: Das Budget gehört dem Key, nicht dem Team.
        self.team = team
        // Takt und Wartefunktion vorab kopieren: Während des Wartens soll die
        // Schleife den Speicher nicht am Leben halten.
        let interval = interval
        let sleep = sleep
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(byTimer: true)
                if self == nil { return }
                do { try await sleep(interval) } catch { return }
            }
        }
    }

    /// Die Ansicht ist verdeckt oder geschlossen: kein Abruf mehr. Der Abzug
    /// bleibt für das nächste Öffnen stehen.
    func deactivate() {
        loop?.cancel()
        loop = nil
    }

    /// Ein Abruf sofort. Läuft für dieses Team schon einer, wird kein zweiter gestartet.
    /// `byTimer`: Der Takt (und das Sichtbarwerden) fragt; während der Pause
    /// nach „Rate limited“ entfällt das. Der Knopf im Kopf fragt immer.
    func refresh(byTimer: Bool = false) async {
        guard let team else { return }
        if byTimer, gate.isPaused(at: now()) {
            // Die Pause kann aus einem anderen Fenster kommen. Ohne Grund
            // stünde hier sonst nur „lädt“, und der Knopf fehlte.
            if lastError != .rateLimited {
                lastError = .rateLimited
                onChange?()
            }
            return
        }
        guard loadingTeam != team else {
            refreshWanted = true
            return
        }
        loadingTeam = team
        refreshWanted = false
        isLoading = true
        onChange?()
        var wasCancelled = false
        defer {
            // Hat inzwischen ein anderes Team übernommen, gehört der Schalter ihm.
            if loadingTeam == team {
                loadingTeam = nil
                isLoading = false
            }
            onChange?()
            if wasCancelled, refreshWanted, self.team == team, loop != nil {
                // Eigene Task: Diese hier ist abgebrochen.
                Task { [weak self] in await self?.refresh(byTimer: true) }
            }
        }
        do {
            let source = source
            let gateToken = gate.begin()
            let ended = feed?.began()
            let result: Result<TicketBoardSnapshot, Error>
            do {
                result = .success(try await PerfBudgets.ticketsFetch.withInterval { try await source.board(team: team) })
            } catch {
                result = .failure(error)
            }
            // Erst die Pause, dann das Verzeichnis: Es lädt sonst womöglich
            // selbst, obwohl Linear gerade begrenzt hat.
            switch result {
            case .success: gate.succeeded(begunAt: gateToken)
            case .failure(let error):
                if (error as? TicketSourceError) == .rateLimited { gate.limited(at: now()) }
            }
            // Auch nach einem Teamwechsel: Für das Verzeichnis gilt der Stand trotzdem.
            ended?(try? result.get())
            let fresh = try result.get()
            // Zwischendurch das Team gewechselt: Antwort gehört nicht mehr hierher.
            guard self.team == team else { return }
            snapshot = fresh
            lastError = nil
            // Reiter und Ansicht nach dem Board: Ein Fehler dort lässt das Board stehen.
            await refreshCatalog(force: !byTimer)
            if let id = effectiveViewID { await refreshView(id) }
        } catch is CancellationError {
            // Ansicht geschlossen: kein Fehler, der letzte Stand bleibt.
            wasCancelled = true
        } catch let error as TicketSourceError {
            guard self.team == team else { return }
            lastError = error
        } catch {
            guard self.team == team else { return }
            lastError = .network("Netzfehler")
        }
    }

    var isActive: Bool { loop != nil }

    // MARK: Ansichten (WM8-125)

    /// Gewählte Ansicht, sonst der Standard des Katalogs.
    var effectiveViewID: String? {
        guard let catalog else { return nil }
        if let viewID, catalog.views.contains(where: { $0.id == viewID }) { return viewID }
        return catalog.defaultID
    }

    private func isFresh(_ viewID: String) -> Bool {
        guard let hit = viewTickets[viewID] else { return false }
        return now().timeIntervalSince(hit.fetchedAt) < TimeInterval(interval.components.seconds)
    }

    /// Eine Anfrage, höchstens alle zehn Minuten (der Knopf: sofort).
    private func refreshCatalog(force: Bool) async {
        // Ein anderes Fenster kann inzwischen „Rate limited“ bekommen haben.
        if !force, gate.isPaused(at: now()) {
            if catalog == nil { catalogError = .rateLimited }
            onChange?()
            return
        }
        if !force, catalog != nil, let catalogFetchedAt, now().timeIntervalSince(catalogFetchedAt) < Self.catalogLifetime { return }
        let team = team
        let source = source
        do {
            let fresh = try await PerfBudgets.ticketsFetch.withInterval { try await source.views() }
            guard self.team == team else { return }
            catalog = fresh
            catalogFetchedAt = now()
            catalogError = nil
        } catch is CancellationError {
            return
        } catch let error as TicketSourceError {
            if error == .rateLimited { gate.limited(at: now()) }
            catalogError = error
        } catch {
            catalogError = .network("Netzfehler")
        }
        onChange?()
    }

    /// Tickets einer Ansicht. Während der Pause nach „Rate limited“ nicht.
    func refreshView(_ viewID: String) async {
        guard !loadingViews.contains(viewID) else { return }
        if gate.isPaused(at: now()) {
            // Sonst lüde ein noch nie geholter Reiter ohne Ende.
            if viewErrors[viewID] != .rateLimited {
                viewErrors[viewID] = .rateLimited
                onChange?()
            }
            return
        }
        loadingViews.insert(viewID)
        defer { loadingViews.remove(viewID) }
        let source = source
        do {
            let tickets = try await PerfBudgets.ticketsFetch.withInterval { try await source.tickets(inView: viewID) }
            viewTickets[viewID] = TicketViewTickets(tickets: tickets, fetchedAt: now())
            viewErrors[viewID] = nil
        } catch is CancellationError {
            return
        } catch let error as TicketSourceError {
            if error == .rateLimited { gate.limited(at: now()) }
            // In Linear gelöscht (oder nicht mehr sichtbar): Beim nächsten Takt
            // die Reiter neu holen; fehlt sie dort, springt das Board von selbst
            // auf den Standard (`effectiveViewID`).
            if case .notFound = error { catalogFetchedAt = nil }
            viewErrors[viewID] = error
        } catch {
            viewErrors[viewID] = .network("Netzfehler")
        }
        onChange?()
    }

    /// Fehler, der für die gezeigte Ansicht gilt: zuerst ihr eigener, sonst der der Reiter.
    var viewError: TicketSourceError? {
        effectiveViewID.flatMap { viewErrors[$0] } ?? catalogError
    }

    /// Die Ansicht hat keine gespeicherten Tickets und ihr Abruf ist gescheitert:
    /// „Ansicht nicht verfügbar“ statt „Ansicht lädt …“.
    func isUnavailable(_ viewID: String) -> Bool {
        viewTickets[viewID] == nil && viewErrors[viewID] != nil
    }

    /// Linear kennt die Ansicht nicht (mehr).
    func isMissing(_ viewID: String) -> Bool {
        if case .notFound = viewErrors[viewID] { return true }
        return false
    }

    // MARK: Kommentare

    /// Kommentare je Ticket für diese Sitzung der App. Ein Eintrag gilt,
    /// solange sich das Ticket nicht geändert hat (`updatedAt`) und höchstens
    /// `commentLifetime` lang: Ob Linear `updatedAt` bei einem neuen Kommentar
    /// setzt, ist nicht geprüft, und Chats schreiben Zwischenstände als
    /// Kommentar. „Aktualisieren“ in der Triage verwirft ihn sofort. Je
    /// Workspace ein Speicher, also auch ein Cache.
    @ObservationIgnored private var commentCache: [String: (updatedAt: Date?, fetchedAt: Date, comments: TicketComments)] = [:]
    static let commentLifetime: TimeInterval = 120

    /// Schon geholt und noch gültig?
    func cachedComments(for ticket: Ticket) -> TicketComments? {
        guard let hit = commentCache[ticket.id], hit.updatedAt == ticket.updatedAt,
              now().timeIntervalSince(hit.fetchedAt) < Self.commentLifetime else { return nil }
        return hit.comments
    }

    func forgetComments(ticketID: String) {
        commentCache[ticketID] = nil
    }

    /// Eine Anfrage, außer der Zwischenspeicher hat das Ticket schon. Während
    /// der Pause nach „Rate limited“ wird nicht gefragt: Das Budget gehört auch
    /// den Chats.
    func comments(for ticket: Ticket) async throws -> TicketComments {
        if let cached = cachedComments(for: ticket) { return cached }
        if gate.isPaused(at: now()) { throw TicketSourceError.rateLimited }
        let source = source
        do {
            let fresh = try await PerfBudgets.ticketsComments.withInterval { try await source.comments(ticketID: ticket.id) }
            commentCache[ticket.id] = (ticket.updatedAt, now(), fresh)
            return fresh
        } catch let error as TicketSourceError {
            if error == .rateLimited { gate.limited(at: now()) }
            throw error
        }
    }
}

/// Verbindet einen Board-Speicher mit dem Verzeichnis der Verknüpfungen
/// (WM8-145), ohne dass der Speicher es kennt.
struct TicketBoardFeed {
    /// Ein Abruf beginnt. Der Rückgabewert wird genau einmal gerufen, sobald er
    /// endet: mit dem Abzug oder `nil` (Fehler, Abbruch). Die Pause nach „Rate
    /// limited“ ist dann schon auf dem neuesten Stand.
    var began: @MainActor () -> (@MainActor (_ snapshot: TicketBoardSnapshot?) -> Void)
}

/// Tickets einer Ansicht mit dem Zeitpunkt des Abrufs.
struct TicketViewTickets: Equatable {
    var tickets: [Ticket]
    var fetchedAt: Date
}
