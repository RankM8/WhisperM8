import Combine
import Foundation

// MARK: - Verzeichnis der Verknüpfungen Chat ↔ Ticket (WM8-145)

/// Weiß für die ganze App, an welchen offenen Tickets ein Chat arbeitet, samt
/// Text der Tickets. Nur ein Zwischenspeicher: Die Wahrheit steht als Anhang
/// in Linear, auf der Platte liegt nichts.
///
/// **Ein Wechsel kostet nichts.** Chat, Kachel oder Reiter zu wechseln liest
/// nur aus diesem Speicher. Abgerufen wird aus drei Gründen:
/// - im Takt, solange ein Agent-Chats-Fenster sichtbar ist (`setVisible`),
/// - nach einer Änderung, die ein `tickets`-Befehl meldet (`linksChanged`),
/// - wenn der Nutzer es verlangt (`refresh`).
///
/// Jeder vollständige Board-Abruf ersetzt den Stand seines Teams. Hält das
/// Board alle Teams eines Workspaces frisch, genügt alle `fullLifetime` ein
/// eigener Abruf: Nur er sieht Tickets aus Teams, die nicht eingerichtet sind.
///
/// Was neuer ist, entscheidet eine laufende Nummer, die jeder Abruf bei seinem
/// **Beginn** und jede Änderung bekommt, nicht die Uhr und nicht das
/// Eintreffen der Antwort. Uhrzeiten dienen nur dem Takt und dem Alter.
@MainActor
final class TicketLinkIndex {
    /// Ein eingerichteter Workspace mit Key und seinen Teams (groß geschrieben).
    struct Scope: Equatable, Sendable {
        var workspace: String
        var teams: Set<String>
    }

    struct Environment {
        var isEnabled: @MainActor () -> Bool
        /// Liest `tickets.json` und Schlüsselbund, abseits des Main Threads.
        var scopes: @Sendable () async -> [Scope]
        var source: @MainActor (_ workspace: String) -> TicketSource
        var gate: @MainActor (_ workspace: String) -> LinearRateGate
        var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        var now: @MainActor () -> Date = Date.init
        /// Nur für die Bremse: läuft weiter, auch wenn jemand die Uhr verstellt.
        var uptime: @MainActor () -> TimeInterval = { TicketLoadBrake.uptime() }
    }

    /// Takt nach der Messung vom 30.11.2026: eine Seite je Workspace, also 12
    /// Anfragen je Stunde und Key (0,5 % des Budgets).
    static let interval: TimeInterval = 5 * 60
    /// So lange sammelt das Verzeichnis Meldungen, bevor es neu lädt.
    static let settle: TimeInterval = 2
    /// Mindestabstand zum letzten Abruf, nach Änderungen und bei Klicks.
    static let minimumGap: TimeInterval = 10
    /// Abstand bei Klicks, wenn die Bremse greift (`TicketLoadBrake`). Für
    /// alles andere gilt dann `interval`.
    static let brakedRefreshGap: TimeInterval = 60
    /// Spätestens dann lädt das Verzeichnis selbst, auch wenn das Board alle
    /// eingerichteten Teams frisch hält.
    static let fullLifetime: TimeInterval = 30 * 60
    /// Älteren Stand zeigt die App noch, folgert aber nichts mehr daraus.
    static let trustedAge: TimeInterval = 10 * 60
    /// Fehlt ein Workspace auf einmal, liest das Verzeichnis die Einrichtung
    /// nach dieser Zeit noch einmal, bevor es seinen Stand vergisst: Der
    /// Schlüsselbund antwortet manchmal kurz nicht.
    static let missingRecheck: TimeInterval = 10

    /// Was ein Klick auf „Aktualisieren“ gerade bewirkt.
    enum RefreshState: Equatable {
        case ready
        case loading
        /// Der Klick ist vorgemerkt und wirkt nach dem Abstand.
        case queued
        /// Gemeinsame Pause: Bis dahin bewirkt ein Klick nichts.
        case paused(until: Date)
    }

    /// Was die Oberfläche über einen Workspace wissen muss.
    struct WorkspaceState: Equatable {
        /// Beginn des ältesten gezeigten Stands. `nil`, solange kein eigener
        /// Abruf beantwortet ist: Dann heißt „nichts gefunden“ noch nichts.
        var standAt: Date?
        /// Die letzte eigene Antwort war unvollständig, es können Tickets fehlen.
        var isIncomplete = false
        /// Während der gemeinsamen Pause immer „Rate limited“.
        var error: TicketSourceError?
        var refresh: RefreshState = .ready
    }

    /// Stand einer Antwort. Tickets nach Nummer (groß geschrieben).
    struct Stand {
        var tickets: [String: Ticket]
        /// Laufende Nummer beim Beginn des Abrufs; die höhere ist neuer.
        var order: Int
        var startedAt: Date
        var isComplete: Bool
        /// Einmal sortiert: Gelesen wird es bei jeder Meldung.
        let byTeam: [String: [Ticket]]

        init(tickets: [Ticket], order: Int, startedAt: Date, isComplete: Bool) {
            self.tickets = Dictionary(tickets.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
            self.order = order
            self.startedAt = startedAt
            self.isComplete = isComplete
            byTeam = Dictionary(grouping: self.tickets.values) { TicketConfig.team(ofKey: $0.key.uppercased()) }
        }
    }

    /// Alles zu einem Workspace.
    struct Partition {
        /// Letzter vollständiger eigener Abruf über den ganzen Workspace.
        var complete: Stand?
        /// Letzter unvollständiger eigener Abruf, wenn er neuer ist als `complete`.
        var partial: Stand?
        /// Beginn des letzten beantworteten eigenen Abrufs, auch eines
        /// unvollständigen. Sonst wäre ein behaltener Stand dauernd fällig.
        var answeredAt: Date?
        /// Letzter vollständiger Board-Abruf je Team.
        var boards: [String: Stand] = [:]
        /// Nummer des laufenden eigenen Abrufs. Antwortet ein anderer (der
        /// Workspace war zwischendurch weg), gehört er nicht hierher.
        var runningLoad: Int?
        var lastLoadStarted: Date?
        /// Nach einem Fehler nicht früher.
        var retryAt: Date?
        /// Nummer der letzten gemeldeten Änderung. Einem Stand, der vorher
        /// begann, glaubt `lookup` nicht.
        var changeOrder = 0
        /// Seit der letzten Änderung ist kein eigener Abruf gelungen, der nach
        /// ihr begann.
        var needsReload = false
        /// Nummern der laufenden Board-Abrufe; der Takt wartet auf sie.
        var boardFetches = Set<Int>()
        var waitsForBoard = false
        var error: TicketSourceError?

        var isLoading: Bool { runningLoad != nil }

        /// Maßgeblicher Stand eines Teams: der später begonnene vollständige
        /// (Board oder eigener Abruf). Ein neuerer unvollständiger löst ihn erst
        /// ab, wenn der vollständige überholt ist, also vor der letzten Änderung
        /// begann oder älter als `fullLifetime` ist: Sonst stünde ein
        /// abgegebenes Ticket ohne Ende als Arbeit am Chat. Lieber fehlt eines,
        /// und `isIncomplete` sagt es.
        func stand(forTeam team: String, now: Date) -> Stand? {
            guard let best = [boards[team], complete].compactMap({ $0 }).max(by: { $0.order < $1.order }) else {
                return partial
            }
            guard let partial, partial.order > best.order else { return best }
            let isFresh = (0...TicketLinkIndex.fullLifetime).contains(now.timeIntervalSince(best.startedAt))
            return isFresh && best.order > changeOrder ? best : partial
        }

        /// Teams, von denen Tickets gezeigt werden, mit ihrem maßgeblichen Stand.
        func shown(now: Date) -> [(team: String, stand: Stand, tickets: [Ticket])] {
            var teams = Set(boards.keys)
            for stand in [complete, partial] { teams.formUnion(stand.map { Array($0.byTeam.keys) } ?? []) }
            return teams.compactMap { team in
                guard let stand = stand(forTeam: team, now: now), let tickets = stand.byTeam[team] else { return nil }
                return (team, stand, tickets)
            }
        }

        /// Wann der Workspace das nächste Mal dran ist.
        ///
        /// Es zählt der älteste Stand seiner Teams. Einen eigenen Abruf braucht
        /// es trotzdem, solange keiner gelungen ist, im normalen Takt bei
        /// Tickets aus nicht eingerichteten Teams (die sieht kein Board) und
        /// sonst alle `fullLifetime`. Ohne Änderung liegen zwischen zwei
        /// eigenen Abrufen immer mindestens fünf Minuten.
        ///
        /// Zeitpunkte in der Zukunft gibt es nur nach einer zurückgestellten
        /// Uhr. Jeder wird einzeln geprüft, damit die Frist nach einem Fehler
        /// auch dann gilt: Ein solcher Stand ist fällig, ein solcher letzter
        /// Abruf hält nichts auf.
        ///
        /// `brakedUntil` gilt für jeden Grund, auch für den ersten Abruf: Sonst
        /// umginge ihn, wer Fenster oder Schalter hin und her wechselt.
        func dueDate(teams: Set<String>, pausedUntil: Date?, brakedUntil: Date?, now: Date) -> Date {
            func expiry(_ start: Date, _ lifetime: TimeInterval) -> Date {
                start > now ? .distantPast : start.addingTimeInterval(lifetime)
            }
            let lastLoad = lastLoadStarted.flatMap { $0 > now ? nil : $0 }
            var due: Date
            if needsReload {
                due = lastLoad.map { $0.addingTimeInterval(TicketLinkIndex.minimumGap) } ?? .distantPast
            } else {
                if let own = complete ?? partial {
                    let hasOutside = shown(now: now).contains { !teams.contains($0.team) }
                    let lifetime = teams.isEmpty || hasOutside ? TicketLinkIndex.interval : TicketLinkIndex.fullLifetime
                    due = expiry(answeredAt ?? own.startedAt, lifetime)
                    for team in teams {
                        due = min(due, expiry((stand(forTeam: team, now: now) ?? own).startedAt, TicketLinkIndex.interval))
                    }
                } else {
                    due = .distantPast
                }
                if let lastLoad { due = max(due, lastLoad.addingTimeInterval(TicketLinkIndex.interval)) }
            }
            if let retryAt, retryAt.timeIntervalSince(now) <= TicketLinkIndex.interval { due = max(due, retryAt) }
            if let pausedUntil { due = max(due, pausedUntil) }
            if let brakedUntil { due = max(due, brakedUntil) }
            return due
        }
    }

    /// Offene Tickets, an denen ein Chat gerade arbeitet, nach Nummer sortiert.
    private(set) var workingTickets: [UUID: [Ticket]] = [:]
    /// Etwas Sichtbares kann sich geändert haben: Tickets, Zustand oder Alter.
    /// Nennt nicht, was. Jeder Empfänger liest seinen eigenen Wert und
    /// zeichnet nur neu, wenn der sich geändert hat. Kommt nur nach Abruf,
    /// Meldung, Klick und Takt, nie beim Chat-Wechsel.
    let changes = PassthroughSubject<Void, Never>()

    /// Zählt Änderungen der Einrichtung in dieser App. Wer sich eine
    /// Zuordnung gemerkt hat, verwirft sie, wenn sich der Wert ändert.
    private(set) var setupRevision = 0

    private let environment: Environment
    private var scopes: [Scope] = []
    private var partitions: [String: Partition] = [:]
    /// Getrennt von `partitions`: Weder Aus- und Einschalten noch ein kurz
    /// fehlender Workspace setzt den Zähler zurück, denn er schützt den Key.
    private var brakes: [String: TicketLoadBrake] = [:]
    private var visibleWindows = Set<UUID>()
    private var loop: Task<Void, Never>?
    private var settleTasks: [String: Task<Void, Never>] = [:]
    /// Vorgemerkte Klicks auf „Aktualisieren“.
    private var refreshTasks: [String: Task<Void, Never>] = [:]
    /// Workspaces, die beim letzten Lesen der Einrichtung gefehlt haben, und
    /// seit wann (`uptime`). Es zählt die Zeit, nicht wie oft gelesen wurde:
    /// Ein Klick oder eine Änderung der Einstellungen liest sofort noch einmal.
    private var missing: [String: TimeInterval] = [:]
    /// Workspace je gezeigtem Ticket, passend zu `workingTickets`.
    private var workspaceByTicket: [String: String] = [:]
    /// Zählt, wie oft das Verzeichnis geleert wurde. Eine Antwort aus der Zeit
    /// davor trägt nichts mehr ein.
    private var generation = 0
    private var lastOrder = 0

    init(environment: Environment) {
        self.environment = environment
    }

    var isRunning: Bool { loop != nil }

    // MARK: Sichtbarkeit und Takt

    /// Ein Agent-Chats-Fenster ist zu sehen oder nicht. Der Takt gehört der
    /// App, nicht dem Fenster: Zwei Fenster lösen nur einen Abruf aus.
    func setVisible(_ visible: Bool, window: UUID) {
        if visible { visibleWindows.insert(window) } else { visibleWindows.remove(window) }
        if visibleWindows.isEmpty {
            loop?.cancel()
            loop = nil
            cancelQueuedRefreshes()
        } else if loop == nil {
            enabledChanged()
        }
    }

    /// In den Einstellungen hat sich ein Key oder eine Zuordnung geändert:
    /// gleich neu lesen statt erst beim nächsten Takt.
    func setupChanged() {
        setupRevision += 1
        guard let running = loop, environment.isEnabled() else { return }
        running.cancel()
        startLoop()
    }

    /// Der Schalter „Show tickets in Agent Chats“ hat sich geändert.
    func enabledChanged() {
        if environment.isEnabled() {
            if loop == nil, !visibleWindows.isEmpty { startLoop() }
        } else if loop != nil || !scopes.isEmpty || !partitions.isEmpty {
            clear()
        }
    }

    private func startLoop() {
        let sleep = environment.sleep
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.tick() else { return }
                do { try await sleep(delay) } catch { return }
            }
        }
    }

    /// Lädt, was fällig ist, und sagt, wann der Takt wieder nachsehen soll;
    /// `nil` beendet ihn.
    private func tick() async -> TimeInterval? {
        guard environment.isEnabled() else {
            clear()
            return nil
        }
        let generation = generation
        let fresh = await environment.scopes()
        guard !Task.isCancelled, generation == self.generation else { return nil }
        guard environment.isEnabled() else {
            clear()
            return nil
        }
        apply(fresh)
        for scope in fresh { loadIfDue(scope) }
        changes.send()
        let now = environment.now()
        // Läuft schon ein Abruf oder wartet der Workspace auf das Board, weckt
        // dessen Ende ihn; der Takt muss nicht jede Sekunde nachsehen.
        let next = fresh.filter { scope in
            guard let partition = partitions[scope.workspace] else { return true }
            return !partition.isLoading && !partition.waitsForBoard
        }.map { dueDate($0).timeIntervalSince(now) }.min() ?? Self.interval
        // Auch zum Ende einer Pause aufwachen: Der Knopf soll es gleich zeigen.
        let pauseEnd = fresh.compactMap { scope -> TimeInterval? in
            let gate = environment.gate(scope.workspace)
            return gate.isPaused(at: now) ? gate.pausedUntil?.timeIntervalSince(now) : nil
        }.min() ?? Self.interval
        return min(max(min(next, pauseEnd), 1), missing.isEmpty ? Self.interval : Self.missingRecheck)
    }

    /// Fehlt ein Workspace, bleibt sein Stand noch `missingRecheck` stehen,
    /// geladen wird für ihn nichts. Fehlt er dann immer noch, sind Workspace
    /// oder Key entfernt, und sein Stand gehört nicht mehr hierher.
    private func apply(_ fresh: [Scope]) {
        let known = Set(fresh.map(\.workspace))
        let absent = Set(scopes.map(\.workspace)).union(partitions.keys).subtracting(known)
        let uptime = environment.uptime()
        let gone = absent.filter { workspace in missing[workspace].map { uptime - $0 >= Self.missingRecheck } ?? false }
        for workspace in gone {
            partitions[workspace] = nil
            settleTasks.removeValue(forKey: workspace)?.cancel()
            refreshTasks.removeValue(forKey: workspace)?.cancel()
        }
        let kept = absent.subtracting(gone)
        scopes = fresh + scopes.filter { kept.contains($0.workspace) }
        missing = Dictionary(uniqueKeysWithValues: kept.map { ($0, missing[$0] ?? uptime) })
        publish()
    }

    private func dueDate(_ scope: Scope) -> Date {
        let now = environment.now()
        let gate = environment.gate(scope.workspace)
        let wait = brakeWait(scope.workspace, gap: Self.interval)
        return (partitions[scope.workspace] ?? Partition())
            .dueDate(teams: scope.teams, pausedUntil: gate.isPaused(at: now) ? gate.pausedUntil : nil,
                     brakedUntil: wait > 0 ? now.addingTimeInterval(wait) : nil, now: now)
    }

    private func brakeWait(_ workspace: String, gap: TimeInterval) -> TimeInterval {
        brakes[workspace]?.wait(gap: gap, at: environment.uptime()) ?? 0
    }

    private func nextOrder() -> Int {
        lastOrder += 1
        return lastOrder
    }

    private func loadIfDue(_ scope: Scope) {
        guard isRunning, missing[scope.workspace] == nil, dueDate(scope) <= environment.now() else { return }
        var partition = partitions[scope.workspace] ?? Partition()
        guard !partition.isLoading else { return }
        if !partition.boardFetches.isEmpty {
            // Vielleicht hält der Board-Abruf den Stand schon frisch: danach neu prüfen.
            partition.waitsForBoard = true
            partitions[scope.workspace] = partition
            return
        }
        startLoad(scope.workspace)
    }

    // MARK: Abruf

    /// Der Nutzer will den neuesten Stand. Läuft schon ein Abruf, genügt der.
    /// Ist der Abstand zum letzten noch nicht um (`minimumGap`; greift die
    /// Bremse, höchstens `brakedRefreshGap`), ist der Klick vorgemerkt und
    /// wirkt danach. Ein Abruf in der Zwischenzeit erfüllt ihn auch; ist kein
    /// Fenster mehr zu sehen, verfällt er. Was ein Klick gerade bewirkt, sagt
    /// `state(workspace:)`. Auf die Frist nach einem Fehler wartet ein
    /// Klick nicht, auf die Pause nach „Rate limited“ schon: Lehnt Linear
    /// wieder ab, beginnt sie von vorn, und das Budget gehört auch den Chats.
    /// Die Pause nennt `error(workspace:)`.
    func refresh(workspace: String) {
        // Fehlte der Workspace eben: gleich noch einmal nachsehen.
        if missing[workspace] != nil { return setupChanged() }
        guard environment.isEnabled(), scopes.contains(where: { $0.workspace == workspace }),
              partitions[workspace]?.isLoading != true, refreshTasks[workspace] == nil,
              !environment.gate(workspace).isPaused(at: environment.now()) else { return }
        let wait = remainingGap(workspace, whenBraked: Self.brakedRefreshGap)
        guard wait > 0 else { return startLoad(workspace) }
        guard isRunning else { return }
        let sleep = environment.sleep
        refreshTasks[workspace] = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.refreshTasks[workspace] = nil
            // Hat inzwischen ein anderer Abruf begonnen, gibt es diese Aufgabe nicht mehr.
            self.refresh(workspace: workspace)
            self.changes.send()
        }
        changes.send()
    }

    private func cancelQueuedRefreshes() {
        guard !refreshTasks.isEmpty else { return }
        for task in refreshTasks.values { task.cancel() }
        refreshTasks = [:]
        changes.send()
    }

    private func startLoad(_ workspace: String) {
        var partition = partitions[workspace] ?? Partition()
        guard !partition.isLoading else { return }
        let startedAt = environment.now()
        let order = nextOrder()
        partition.runningLoad = order
        partition.lastLoadStarted = startedAt
        partition.waitsForBoard = false
        partitions[workspace] = partition
        refreshTasks.removeValue(forKey: workspace)?.cancel()
        brakes[workspace, default: TicketLoadBrake()].started(at: environment.uptime())
        let gateToken = environment.gate(workspace).begin()
        let source = environment.source(workspace)
        Task { [weak self] in
            let result: Result<TicketLinkedTickets, Error>
            do {
                result = .success(try await PerfBudgets.ticketsFetch.withInterval { try await source.linkedTickets() })
            } catch {
                result = .failure(error)
            }
            self?.finishLoad(workspace, result, order: order, startedAt: startedAt, gateToken: gateToken)
        }
        changes.send()
    }

    private func finishLoad(_ workspace: String, _ result: Result<TicketLinkedTickets, Error>,
                            order: Int, startedAt: Date, gateToken: Int) {
        let gate = environment.gate(workspace)
        // Die Pause gilt dem Key, auch wenn den Stand niemand mehr braucht.
        switch result {
        case .success: gate.succeeded(begunAt: gateToken)
        case .failure(let error):
            if (error as? TicketSourceError) == .rateLimited { gate.limited(at: environment.now()) }
        }
        // Geleert oder Workspace neu angelegt: Diese Antwort gehört nicht mehr hierher.
        guard var partition = partitions[workspace], partition.runningLoad == order else { return }
        guard environment.isEnabled() else {
            clear()
            return
        }
        partition.runningLoad = nil
        // Kam währenddessen eine Änderung, ist auch diese Antwort überholt.
        let isOvertaken = partition.changeOrder > order
        switch result {
        case .success(let linked):
            // Ein unvollständiger Stand ersetzt keinen vollständigen; welcher
            // gilt, entscheidet `stand(forTeam:now:)`.
            let stand = Stand(tickets: linked.tickets, order: order, startedAt: startedAt, isComplete: linked.isComplete)
            if linked.isComplete {
                partition.complete = stand
                partition.partial = nil
            } else {
                partition.partial = stand
            }
            partition.answeredAt = startedAt
            partition.error = nil
            partition.retryAt = nil
            // Auch nach einer unvollständigen Antwort: Sofort noch einmal zu
            // fragen brächte dasselbe.
            if !isOvertaken { partition.needsReload = false }
        case .failure(let error):
            if !(error is CancellationError) {
                partition.error = (error as? TicketSourceError) ?? .network("Netzfehler")
            }
            partition.retryAt = environment.now().addingTimeInterval(Self.interval)
        }
        partitions[workspace] = partition
        publish()
        if isOvertaken { loadSoon(workspace) }
        changes.send()
    }

    // MARK: Änderungen

    /// Ein `tickets`-Befehl hat eine Verknüpfung oder einen Status geändert. Welche, sagt die
    /// Meldung bewusst nicht: Es zählt, was Linear antwortet.
    func linksChanged(workspace: String) {
        guard environment.isEnabled(), var partition = partitions[workspace] else { return }
        partition.changeOrder = nextOrder()
        partition.needsReload = true
        // Eine neue Änderung wartet nicht auf die Frist nach einem alten Fehler.
        partition.retryAt = nil
        let isLoading = partition.isLoading
        partitions[workspace] = partition
        publish()
        if !isLoading { loadSoon(workspace) }
        changes.send()
    }

    /// Sammelt weitere Meldungen und hält Mindestabstand und Bremse ein. Ist
    /// kein Fenster sichtbar, lädt erst der nächste Takt. Ist seit der letzten
    /// Änderung ein Abruf gescheitert, gilt dessen Frist, und der Takt holt nach.
    private func loadSoon(_ workspace: String) {
        guard isRunning, settleTasks[workspace] == nil, partitions[workspace]?.retryAt == nil else { return }
        let sleep = environment.sleep
        let delay = max(Self.settle, remainingGap(workspace))
        settleTasks[workspace] = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.settleTasks[workspace] = nil
            // Hat der Takt seit der Änderung geladen, ist nichts mehr zu tun.
            guard self.isRunning, self.environment.isEnabled(), self.missing[workspace] == nil, let partition = self.partitions[workspace],
                  partition.needsReload, !partition.isLoading, partition.retryAt == nil,
                  !self.environment.gate(workspace).isPaused(at: self.environment.now()) else { return }
            if self.remainingGap(workspace) > 0 {
                // Inzwischen lief ein anderer Abruf: den Abstand zu ihm einhalten.
                self.loadSoon(workspace)
            } else {
                self.startLoad(workspace)
            }
        }
    }

    /// Was vom Abstand zum letzten Abruf noch übrig ist: der Mindestabstand
    /// oder, wenn die Bremse greift, `whenBraked`. Liegt der letzte Abruf nach
    /// der Uhr in der Zukunft, wurde sie zurückgestellt: Dann zählt nur die Bremse.
    private func remainingGap(_ workspace: String, whenBraked: TimeInterval = TicketLinkIndex.interval) -> TimeInterval {
        let braked = brakeWait(workspace, gap: whenBraked)
        guard let last = partitions[workspace]?.lastLoadStarted else { return braked }
        let since = environment.now().timeIntervalSince(last)
        return max(braked, since >= 0 && since < Self.minimumGap ? Self.minimumGap - since : 0)
    }

    // MARK: Board

    /// Für den Board-Speicher eines Workspaces: meldet Beginn und Ende seiner Abrufe.
    func boardFeed(workspace: String) -> TicketBoardFeed {
        TicketBoardFeed { [weak self] in
            guard let self, self.environment.isEnabled() else { return { _ in } }
            let order = self.nextOrder()
            let startedAt = self.environment.now()
            self.partitions[workspace, default: Partition()].boardFetches.insert(order)
            return { [weak self] snapshot in
                self?.boardEnded(workspace, snapshot, order: order, startedAt: startedAt)
            }
        }
    }

    private func boardEnded(_ workspace: String, _ snapshot: TicketBoardSnapshot?, order: Int, startedAt: Date) {
        // Geleert oder Workspace neu angelegt: Dieser Abruf gehört nicht mehr hierher.
        guard var partition = partitions[workspace], partition.boardFetches.remove(order) != nil else { return }
        guard environment.isEnabled() else {
            clear()
            return
        }
        var changed = false
        if let snapshot, snapshot.isComplete {
            let team = snapshot.team.uppercased()
            if partition.boards[team].map({ $0.order < order }) ?? true {
                partition.boards[team] = Stand(tickets: snapshot.tickets, order: order, startedAt: startedAt, isComplete: true)
                changed = true
            }
        }
        let checkAgain = partition.waitsForBoard && partition.boardFetches.isEmpty
        if checkAgain { partition.waitsForBoard = false }
        partitions[workspace] = partition
        if changed { publish() }
        if checkAgain, let scope = scopes.first(where: { $0.workspace == workspace }) { loadIfDue(scope) }
        // Auch nach einem Fehler: Das Board kann die Pause begonnen oder beendet haben.
        changes.send()
    }

    // MARK: Lesen

    /// Was sicher über ein Ticket bekannt ist. Bei einem alten, überholten oder
    /// unvollständigen Stand: nichts.
    func lookup(_ key: String) -> TicketLookup {
        let key = key.uppercased()
        let team = TicketConfig.team(ofKey: key)
        guard let scope = scopes.first(where: { $0.teams.contains(team) }),
              let partition = partitions[scope.workspace],
              let stand = partition.stand(forTeam: team, now: environment.now()), stand.isComplete, stand.order > partition.changeOrder,
              (0...Self.trustedAge).contains(environment.now().timeIntervalSince(stand.startedAt)),
              let ticket = stand.tickets[key] else { return .unknown }
        return ticket.status.kind.isClosed ? .closed(ticket) : .open(ticket)
    }

    /// Abweichung zwischen Titel und Verknüpfung, ohne jede Anfrage.
    /// Als „verknüpft ist …“ nennt sie nur Tickets mit verlässlichem Stand.
    func titleIssue(chatID: UUID, title: String) -> TicketTitleIssue? {
        let linked = (workingTickets[chatID] ?? []).map(\.key).filter { key in
            guard case .open(let ticket) = lookup(key) else { return false }
            return ticket.activeLinks.contains { $0.chatID == chatID }
        }
        return TicketTitleCheck.issue(
            title: title, chatID: chatID, linked: linked,
            knownTeams: scopes.reduce(into: Set<String>()) { $0.formUnion($1.teams) },
            lookup: lookup)
    }

    /// Läuft für den Workspace gerade ein eigener Abruf?
    func isLoading(workspace: String) -> Bool { partitions[workspace]?.isLoading ?? false }

    /// Fehler des letzten Abrufs eines Workspaces; `nil` nach einem gelungenen.
    /// Während der gemeinsamen Pause immer „Rate limited“, auch wenn sie von
    /// einem Board kommt: Sonst bliebe ein Klick ohne Erklärung.
    func error(workspace: String) -> TicketSourceError? {
        guard scopes.contains(where: { $0.workspace == workspace }) else { return nil }
        if environment.gate(workspace).isPaused(at: environment.now()) { return .rateLimited }
        return partitions[workspace]?.error
    }

    /// Die letzte eigene Antwort für den Workspace war unvollständig.
    /// Welcher Stand dann gilt, steht bei `Partition.stand(forTeam:now:)`.
    func isIncomplete(workspace: String) -> Bool { partitions[workspace]?.partial != nil }

    /// Eingerichtete Workspaces mit Key, sortiert. Leer, solange die
    /// Einrichtung noch nicht gelesen ist.
    var workspaces: [String] { scopes.map(\.workspace).sorted() }

    /// Alles, was die Oberfläche über einen Workspace zeigt; `nil`, wenn er
    /// nicht eingerichtet oder die Einrichtung noch nicht gelesen ist.
    func state(workspace: String) -> WorkspaceState? {
        guard let scope = scopes.first(where: { $0.workspace == workspace }) else { return nil }
        var state = WorkspaceState(isIncomplete: isIncomplete(workspace: workspace), error: error(workspace: workspace))
        let now = environment.now()
        let gate = environment.gate(workspace)
        if gate.isPaused(at: now), let until = gate.pausedUntil {
            state.refresh = .paused(until: until)
        } else if isLoading(workspace: workspace) {
            state.refresh = .loading
        } else if refreshTasks[workspace] != nil {
            state.refresh = .queued
        }
        if let partition = partitions[workspace], let own = partition.complete ?? partition.partial {
            let stands = scope.teams.compactMap { partition.stand(forTeam: $0, now: now) }
                + partition.shown(now: now).map(\.stand)
            state.standAt = stands.map(\.startedAt).min() ?? own.startedAt
        }
        return state
    }

    /// Workspace, aus dem ein gezeigtes Ticket stammt.
    func workspace(ofTicketID id: String) -> String? { workspaceByTicket[id] }

    /// Ist die Ticket-Ansicht eingeschaltet? Wer etwas liest, fragt das vorher.
    var isEnabled: Bool { environment.isEnabled() }

    // MARK: Aufbau

    /// Alles vergessen. Laufende Antworten tragen danach nichts mehr ein.
    private func clear() {
        generation += 1
        loop?.cancel()
        loop = nil
        for task in settleTasks.values { task.cancel() }
        settleTasks = [:]
        cancelQueuedRefreshes()
        scopes = []
        missing = [:]
        partitions = [:]
        publish()
        changes.send()
    }

    /// Rechnet die Tickets je Chat neu aus.
    private func publish() {
        let now = environment.now()
        var fresh: [UUID: [Ticket]] = [:]
        workspaceByTicket = [:]
        for (workspace, partition) in partitions {
            for ticket in Self.currentTickets(of: partition, now: now) where !ticket.status.kind.isClosed {
                workspaceByTicket[ticket.id] = workspace
                for chatID in Set(ticket.activeLinks.map(\.chatID)) { fresh[chatID, default: []].append(ticket) }
            }
        }
        for chatID in fresh.keys {
            fresh[chatID]?.sort { TicketBoardBuilder.keyOrder($0.key, $1.key) }
        }
        if fresh != workingTickets { workingTickets = fresh }
    }

    /// Je Team nur der maßgebliche Stand (`stand(forTeam:now:)`), sonst bliebe
    /// ein gelöstes Ticket aus dem älteren stehen. Steht dasselbe Ticket unter
    /// zwei Nummern da (nach einem Teamwechsel), zählt der neuere Stand.
    private static func currentTickets(of partition: Partition, now: Date) -> [Ticket] {
        var newest: [String: (ticket: Ticket, order: Int)] = [:]
        for (_, stand, tickets) in partition.shown(now: now) {
            for ticket in tickets {
                if let known = newest[ticket.id], known.order >= stand.order { continue }
                newest[ticket.id] = (ticket, stand.order)
            }
        }
        return newest.values.map(\.ticket)
    }
}

// MARK: - In der App

extension TicketLinkIndex {
    static let shared = TicketLinkIndex(environment: .live)
}

extension TicketLinkIndex.Environment {
    @MainActor static let live = TicketLinkIndex.Environment(
        isEnabled: { UserDefaults.standard.bool(forKey: PreferenceKeys.ticketBoardEnabled) },
        scopes: {
            if RegieExample.enabled { return [TicketLinkIndex.Scope(workspace: "regie", teams: ["BUCH", "SHOP"])] }
            return await TicketBlockingWork.run {
                let config = TicketConfigStore.live.load()
                let teams = config.knownTeams.map { $0.uppercased() }
                return config.knownWorkspaces.compactMap { workspace in
                    let hasKey = TicketCredentialCache.shared.value(for: workspace) { TicketCredentialStore.live.read(workspace) } != nil
                    guard hasKey else { return nil }
                    return TicketLinkIndex.Scope(workspace: workspace,
                                                 teams: Set(teams.filter { config.workspace(forTeam: $0) == workspace }))
                }
            }
        },
        source: { RegieExample.source($0) },
        gate: { LinearRateGates.shared.gate(for: $0) }
    )
}
