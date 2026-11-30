import Combine
import XCTest
@testable import WhisperM8

/// Verzeichnis der Verknüpfungen (WM8-145): Takt, Board, Änderungen, Pause,
/// Schalter. Ohne Netz, Schlüsselbund und Dateien; die Uhr stellt der Test.
@MainActor
final class TicketLinkIndexTests: XCTestCase {
    private typealias Scope = TicketLinkIndex.Scope

    /// Wartefunktion, die der Test weiterlaufen lässt, samt der verlangten Dauer.
    private final class Sleeper: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [UUID: (seconds: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = [:]
        private var log: [TimeInterval] = []

        func sleep(_ seconds: TimeInterval) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.lock()
                    log.append(seconds)
                    let cancelled = Task.isCancelled
                    if !cancelled { waiting[id] = (seconds, continuation) }
                    lock.unlock()
                    if cancelled { continuation.resume(throwing: CancellationError()) }
                }
            } onCancel: {
                lock.lock(); let entry = waiting.removeValue(forKey: id); lock.unlock()
                entry?.continuation.resume(throwing: CancellationError())
            }
        }

        /// Dauer der Wartenden, kürzeste zuerst.
        var pending: [TimeInterval] {
            lock.lock(); defer { lock.unlock() }
            return waiting.values.map(\.seconds).sorted()
        }

        /// Weckt den Wartenden mit der kürzesten Dauer.
        func wakeShortest() {
            lock.lock()
            let id = waiting.min { $0.value.seconds < $1.value.seconds }?.key
            let entry = id.flatMap { waiting.removeValue(forKey: $0) }
            lock.unlock()
            entry?.continuation.resume()
        }
    }

    /// Hält Antworten zurück, bis der Test sie freigibt.
    private final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var count: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock(); waiting.append(continuation); lock.unlock()
            }
        }

        func releaseAll() {
            lock.lock(); let pending = waiting; waiting = []; lock.unlock()
            pending.forEach { $0.resume() }
        }
    }

    private final class ScopeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Scope]
        private var reads = 0
        init(_ scopes: [Scope]) { stored = scopes }
        var value: [Scope] {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
        var readCount: Int { lock.lock(); defer { lock.unlock() }; return reads }
        func read() -> [Scope] { lock.lock(); defer { lock.unlock() }; reads += 1; return stored }
    }

    private let chat = UUID(uuidString: "7493E390-0000-4000-8000-000000000001")!
    private let other = UUID(uuidString: "7493E390-0000-4000-8000-000000000002")!
    private let windowA = UUID()
    private let windowB = UUID()

    /// Vorwärts vergeht Zeit, rückwärts wird nur die Uhr zurückgestellt.
    private var now = Date(timeIntervalSince1970: 100_000) {
        didSet { uptime += max(0, now.timeIntervalSince(oldValue)) }
    }
    private var uptime: TimeInterval = 0
    private var enabled = true
    private var sources: [String: TicketSourceStub] = [:]
    private var gates: [String: LinearRateGate] = [:]
    private var sleeper = Sleeper()
    private var scopes = ScopeBox([])

    private func source(_ workspace: String = "one") -> TicketSourceStub {
        if let known = sources[workspace] { return known }
        let fresh = TicketSourceStub()
        sources[workspace] = fresh
        return fresh
    }

    private func gate(_ workspace: String = "one") -> LinearRateGate {
        if let known = gates[workspace] { return known }
        let fresh = LinearRateGate()
        gates[workspace] = fresh
        return fresh
    }

    private func makeIndex(_ list: [Scope] = [Scope(workspace: "one", teams: ["WM8"])]) -> TicketLinkIndex {
        scopes = ScopeBox(list)
        let sleeper = sleeper
        let scopes = scopes
        return TicketLinkIndex(environment: .init(
            isEnabled: { [unowned self] in enabled },
            scopes: { scopes.read() },
            source: { [unowned self] in source($0) },
            gate: { [unowned self] in gate($0) },
            sleep: { try await sleeper.sleep($0) },
            now: { [unowned self] in now },
            uptime: { [unowned self] in uptime }))
    }

    private func loads(_ workspace: String = "one") -> Int {
        source(workspace).calls.filter { $0 == "linkedTickets" }.count
    }

    private func linked(_ tickets: [Ticket], complete: Bool = true) -> TicketLinkedTickets {
        TicketLinkedTickets(tickets: tickets, isComplete: complete)
    }

    private func settle(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "Bedingung nicht erreicht", file: file, line: line)
    }

    /// Lässt alles laufen, was ohne Zutun laufen könnte.
    private func drain() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// Wartet, bis der n-te Abruf nicht nur begonnen hat, sondern eingetragen ist.
    private func finished(_ index: TicketLinkIndex, loads count: Int, workspace: String = "one",
                          file: StaticString = #filePath, line: UInt = #line) async {
        await settle({ self.loads(workspace) == count && !index.isLoading(workspace: workspace) }, file: file, line: line)
    }

    /// Verzeichnis mit geladenem ersten Stand; der Takt schläft.
    private func loadedIndex(_ tickets: [Ticket], complete: Bool = true) async -> TicketLinkIndex {
        source().onLinkedTickets = { [linked = linked(tickets, complete: complete)] in linked }
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        await finished(index, loads: 1)
        await settle { self.sleeper.pending.count == 1 }
        return index
    }

    // MARK: Takt

    func testLoadsOnceForTwoWindowsAndListsActiveTicketsPerChat() async {
        source().onLinkedTickets = { [chat, other] in
            TicketLinkedTickets(tickets: [
                TicketFixtures.ticket(12, status: "In Progress", links: [TicketFixtures.link(chat), TicketFixtures.link(other, id: "b")]),
                TicketFixtures.ticket(3, links: [TicketFixtures.link(chat)]),
                TicketFixtures.ticket(4, links: [TicketFixtures.link(chat, active: false)]),
            ], isComplete: true)
        }
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        index.setVisible(true, window: windowB)
        await settle { !index.workingTickets.isEmpty }

        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-3", "WM8-12"], "nur laufende, nach Nummer")
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["WM8-12"])
        XCTAssertEqual(loads(), 1, "zwei Fenster, ein Abruf")
        index.setVisible(false, window: windowA)
        XCTAssertTrue(index.isRunning, "das zweite Fenster ist noch zu sehen")
        index.setVisible(false, window: windowB)
        XCTAssertFalse(index.isRunning)
    }

    func testReadingNeverAsksLinear() async {
        let index = await loadedIndex([TicketFixtures.ticket(12, links: [TicketFixtures.link(chat)])])
        let before = source().calls
        // So viel liest die App bei hundert Wechseln zwischen Chats, Kacheln und Reitern.
        for round in 0..<100 {
            let id = round.isMultiple(of: 2) ? chat : other
            _ = index.workingTickets[id]
            _ = index.lookup("WM8-12")
            _ = index.titleIssue(chatID: id, title: "WM8-12 Ole · Export")
        }
        await drain()
        XCTAssertEqual(source().calls, before, "ein Wechsel kostet null Anfragen")
    }

    func testHidingAndShowingWithAFreshStandDoesNotLoadAgain() async {
        let index = await loadedIndex([])
        for _ in 0..<5 {
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), 1)
        now += TicketLinkIndex.interval
        index.setVisible(false, window: windowA)
        index.setVisible(true, window: windowA)
        await settle { self.loads() == 2 }
    }

    func testTimerWaitsFiveMinutesAndDoesNotPollDuringALoad() async {
        let hold = Hold()
        source().onLinkedTickets = { await hold.wait(); return TicketLinkedTickets(tickets: [], isComplete: true) }
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        await settle { hold.count == 1 && self.sleeper.pending.count == 1 }
        XCTAssertEqual(sleeper.pending, [TicketLinkIndex.interval], "läuft ein Abruf, wacht der Takt nicht jede Sekunde auf")
        XCTAssertEqual(scopes.readCount, 1, "tickets.json wird nicht ständig gelesen")
        hold.releaseAll()
        await finished(index, loads: 1)

        now += TicketLinkIndex.interval
        sleeper.wakeShortest()
        await settle { hold.count == 1 && self.loads() == 2 }
        hold.releaseAll()
        index.setVisible(false, window: windowA)
    }

    func testEachWorkspaceLoadsOnItsOwn() async {
        source("one").onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        source("two").onLinkedTickets = { throw TicketSourceError.unauthorized }
        let index = makeIndex([Scope(workspace: "one", teams: ["WM8"]), Scope(workspace: "two", teams: ["ABC"])])
        index.setVisible(true, window: windowA)
        await settle { index.error(workspace: "two") != nil && index.workingTickets[self.chat] != nil }
        XCTAssertEqual(index.error(workspace: "two"), .unauthorized)
        XCTAssertNil(index.error(workspace: "one"))
        XCTAssertEqual(loads("one"), 1)
        XCTAssertEqual(loads("two"), 1)

        // Workspace aus der Einrichtung genommen: Sein Stand verschwindet.
        await settle { self.sleeper.pending.count == 1 }
        scopes.value = [Scope(workspace: "two", teams: ["ABC"])]
        sleeper.wakeShortest()
        await settle { self.sleeper.pending == [TicketLinkIndex.missingRecheck] }
        XCTAssertNotNil(index.workingTickets[chat], "ein einzelnes Fehlen kann der Schlüsselbund sein")
        now += TicketLinkIndex.missingRecheck
        sleeper.wakeShortest()
        await settle { index.workingTickets.isEmpty }
        XCTAssertEqual(index.workspaces, ["two"])
    }

    func testAWorkspaceMissingOnceKeepsItsStand() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        now += TicketLinkIndex.interval
        scopes.value = []
        sleeper.wakeShortest()
        await settle { self.sleeper.pending == [TicketLinkIndex.missingRecheck] }
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 1, "ohne Key wird nicht gefragt")
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-1"])
        scopes.value = [Scope(workspace: "one", teams: ["WM8"])]
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertNotNil(index.workingTickets[chat])
    }

    /// Es zählt die Zeit, nicht wie oft die Einrichtung gelesen wird.
    func testAClickDoesNotShortenTheWaitForAMissingWorkspace() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        scopes.value = []
        sleeper.wakeShortest()
        await settle { self.sleeper.pending == [TicketLinkIndex.missingRecheck] }
        for read in 3...5 {
            now += 1
            index.refresh(workspace: "one")
            await settle { self.scopes.readCount == read && self.sleeper.pending.count == 1 }
            XCTAssertNotNil(index.workingTickets[chat])
        }
        now += TicketLinkIndex.missingRecheck
        index.refresh(workspace: "one")
        await settle { index.workingTickets.isEmpty }
    }

    /// Ein fremdes Team nur im neueren, unvollständigen Stand: Alter und Takt müssen es kennen.
    func testAgeAndTimerCountEveryShownTeam() async {
        let index = await loadedIndex([TicketFixtures.ticket(1)])
        let feed = index.boardFeed(workspace: "one")
        var outside = TicketFixtures.ticket(5, links: [TicketFixtures.link(other)])
        outside.key = "OPS-5"
        source().onLinkedTickets = { [outside] in TicketLinkedTickets(tickets: [outside], isComplete: false) }
        now += TicketLinkIndex.fullLifetime + 60
        feed.began()(TicketFixtures.snapshot([]))
        let loadedAt = now
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["OPS-5"])
        XCTAssertEqual(index.workspace(ofTicketID: "id-5"), "one")

        now += TicketLinkIndex.interval - 1
        feed.began()(TicketFixtures.snapshot([]))
        XCTAssertEqual(index.state(workspace: "one")?.standAt, loadedAt, "nicht das frischere Board")
        now += 1
        sleeper.wakeShortest()
        await finished(index, loads: 3)
    }

    func testTheTimerWakesAtTheEndOfAPause() async {
        let index = await loadedIndex([])
        gate().limited(at: now)
        now += LinearRateGate.pause - 60
        // Das frische Board schiebt den nächsten Abruf hinter das Ende der Pause.
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([]))
        index.setVisible(false, window: windowA)
        index.setVisible(true, window: windowA)
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(sleeper.pending.first ?? 0, 60, accuracy: 0.01)
    }

    func testChangedSettingsAreReadAtOnce() async {
        source("two").onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        let index = await loadedIndex([])
        XCTAssertNil(index.state(workspace: "two"))
        scopes.value = [Scope(workspace: "one", teams: ["WM8"]), Scope(workspace: "two", teams: ["ABC"])]
        index.setupChanged()
        await finished(index, loads: 1, workspace: "two")
        XCTAssertEqual(loads("one"), 1, "der frische Workspace lädt deswegen nicht neu")
        XCTAssertNotNil(index.state(workspace: "two")?.standAt)
    }

    func testFailureKeepsTheStandAndWaitsForTheNextInterval() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        now += TicketLinkIndex.interval
        sleeper.wakeShortest()
        await settle { index.error(workspace: "one") != nil }
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-1"], "der letzte Stand bleibt")

        await settle { self.sleeper.pending.count == 1 }
        now += 60
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 2, "nach einem Fehler nicht sofort wieder")
    }

    // MARK: Board

    func testCompleteBoardReplacesItsTeamAndSparesTheTimer() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        let feed = index.boardFeed(workspace: "one")

        // Kurz vor dem Takt lädt das Board; die Verknüpfung ist dort gelöst.
        now += TicketLinkIndex.interval - 10
        let ended = feed.began()
        ended(TicketFixtures.snapshot([TicketFixtures.ticket(1), TicketFixtures.ticket(2, links: [TicketFixtures.link(other)])]))
        XCTAssertNil(index.workingTickets[chat], "gelöste Verknüpfung bleibt nicht aus dem älteren Stand stehen")
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["WM8-2"])

        now += 10
        sleeper.wakeShortest()
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(loads(), 1, "alle Teams sind frisch, der Takt entfällt")
        XCTAssertEqual(sleeper.pending.first ?? 0, TicketLinkIndex.interval - 10, accuracy: 1)
    }

    func testBoardOfOneTeamIsNotEnoughForAWorkspaceWithTwo() async {
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        let index = makeIndex([Scope(workspace: "one", teams: ["WM8", "ABC"])])
        index.setVisible(true, window: windowA)
        await finished(index, loads: 1)
        await settle { self.sleeper.pending.count == 1 }
        now += TicketLinkIndex.interval
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([]))
        sleeper.wakeShortest()
        await settle { self.loads() == 2 }
    }

    /// Nur ein eigener Abruf sieht Tickets aus nicht eingerichteten Teams.
    func testAFreshBoardSparesOnlyWhatItCanSee() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        let feed = index.boardFeed(workspace: "one")
        let start = now
        // Das Board ist immer frisch; nach 30 Minuten lädt das Verzeichnis trotzdem selbst.
        while now.timeIntervalSince(start) < TicketLinkIndex.fullLifetime - TicketLinkIndex.interval {
            now += TicketLinkIndex.interval
            feed.began()(TicketFixtures.snapshot([]))
            sleeper.wakeShortest()
            await settle { self.sleeper.pending.count == 1 }
        }
        XCTAssertEqual(loads(), 1)
        // Ein Ticket aus einem fremden Team: ab jetzt im normalen Takt.
        var outside = TicketFixtures.ticket(5, links: [TicketFixtures.link(other)])
        outside.key = "OPS-5"
        source().onLinkedTickets = { [outside] in TicketLinkedTickets(tickets: [outside], isComplete: true) }
        now += TicketLinkIndex.interval
        feed.began()(TicketFixtures.snapshot([]))
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["OPS-5"])

        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        now += TicketLinkIndex.interval
        feed.began()(TicketFixtures.snapshot([]))
        sleeper.wakeShortest()
        await settle { self.loads() == 3 && index.workingTickets[self.other] == nil }
    }

    func testTheFirstLoadHappensEvenIfTheBoardWasFaster() async {
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        let index = makeIndex()
        let ended = index.boardFeed(workspace: "one").began()
        index.setVisible(true, window: windowA)
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(loads(), 0)
        ended(TicketFixtures.snapshot([]))
        await settle { self.loads() == 1 }
    }

    func testOldAndIncompleteAnswersReplaceNothing() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        let feed = index.boardFeed(workspace: "one")

        let early = feed.began()
        now += 20
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        early(TicketFixtures.snapshot([]))
        XCTAssertNotNil(index.workingTickets[chat], "ein früher begonnener Board-Abruf überschreibt nichts")

        now += 20
        var partial = TicketFixtures.snapshot([])
        partial.isComplete = false
        feed.began()(partial)
        XCTAssertNotNil(index.workingTickets[chat], "ein abgeschnittener Board-Abruf auch nicht")

        feed.began()(nil)
        XCTAssertNotNil(index.workingTickets[chat], "ein gescheiterter erst recht nicht")

        // Ein eigener Abruf beginnt vor dem Board und antwortet nach ihm.
        let hold = Hold()
        source().onLinkedTickets = { [chat] in
            await hold.wait()
            return TicketLinkedTickets(tickets: [TicketFixtures.ticket(9, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        index.refresh(workspace: "one")
        await settle { hold.count == 1 }
        now += 1
        feed.began()(TicketFixtures.snapshot([TicketFixtures.ticket(5, links: [TicketFixtures.link(chat)])]))
        hold.releaseAll()
        await finished(index, loads: 3)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-5"], "es zählt der Beginn, nicht das Eintreffen")
    }

    func testIncompleteOwnLoadDoesNotReplaceABoard() async {
        let index = await loadedIndex([], complete: false)
        now += 10
        index.boardFeed(workspace: "one").began()(
            TicketFixtures.snapshot([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])]))
        now += 10
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-1"])
    }

    func testIncompleteLoadAfterAChangeDoesNotMakeAnOldBoardTrusted() async {
        let index = await loadedIndex([], complete: false)
        now += 60
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([TicketFixtures.ticket(1)]))
        XCTAssertNotEqual(index.lookup("WM8-1"), .unknown)
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertEqual(index.lookup("WM8-1"), .unknown, "der Board-Stand ist älter als die Änderung")
        XCTAssertNil(index.titleIssue(chatID: chat, title: "WM8-1 Ole"))
    }

    func testIncompleteLoadsStillKeepTheInterval() async {
        let index = await loadedIndex([], complete: false)
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([]))
        now += TicketLinkIndex.interval
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        await settle { self.sleeper.pending.count == 1 }
        for _ in 0..<5 {
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), 2, "der ältere Board-Stand macht es nicht sofort wieder fällig")
    }

    func testIncompleteLoadKeepsACompleteStand() async {
        let index = await loadedIndex([
            TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)]),
            TicketFixtures.ticket(2, links: [TicketFixtures.link(other)]),
        ])
        XCTAssertFalse(index.isIncomplete(workspace: "one"))
        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(9, links: [TicketFixtures.link(chat)])], isComplete: false)
        }
        now += TicketLinkIndex.interval
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-1"])
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["WM8-2"], "nichts verschwindet")
        XCTAssertTrue(index.isIncomplete(workspace: "one"), "aber es ist erkennbar")
        XCTAssertNil(index.error(workspace: "one"), "ein Fehler ist es nicht")

        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(9, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 3)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-9"])
        XCTAssertNil(index.workingTickets[other])
        XCTAssertFalse(index.isIncomplete(workspace: "one"))
    }

    func testANewerIncompleteLoadReplacesAnIncompleteOne() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])], complete: false)
        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(2, links: [TicketFixtures.link(chat)])], isComplete: false)
        }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-2"])
    }

    /// Auch einzelne Tickets eines Teams mit Board-Stand kommen nicht daraus.
    func testIncompleteLoadDoesNotMixIntoABoard() async {
        let index = await loadedIndex([], complete: false)
        index.boardFeed(workspace: "one").began()(
            TicketFixtures.snapshot([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])]))
        var outside = TicketFixtures.ticket(5, links: [TicketFixtures.link(chat)])
        outside.key = "OPS-5"
        source().onLinkedTickets = { [other, outside] in
            TicketLinkedTickets(tickets: [
                TicketFixtures.ticket(1, links: [TicketFixtures.link(other)]),
                TicketFixtures.ticket(2, links: [TicketFixtures.link(other)]),
                outside,
            ], isComplete: false)
        }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        XCTAssertNil(index.workingTickets[other], "für WM8 gilt nur das Board")
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["OPS-5", "WM8-1"], "für Teams ohne Board der eigene Abruf")
    }

    func testAKeptStandStaysDoubtfulAfterAChangeAndCausesNoExtraLoads() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        XCTAssertNotEqual(index.lookup("WM8-1"), .unknown)
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: false) }
        now += 60
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertEqual(index.lookup("WM8-1"), .unknown, "der behaltene Stand ist älter als die Änderung")
        XCTAssertNil(index.titleIssue(chatID: other, title: "WM8-1 Ole"))

        // Weder sofort noch nach dem Mindestabstand noch beim Zeigen.
        for _ in 0..<5 {
            now += TicketLinkIndex.minimumGap
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), 2)
        XCTAssertEqual(index.lookup("WM8-1"), .unknown)
    }

    /// S2: Nach `done` darf das Ticket nicht ohne Ende als Arbeit am Chat stehen,
    /// auch wenn jede eigene Antwort unvollständig bleibt.
    func testAHandedOverTicketLeavesTheChatDespiteIncompleteAnswers() async {
        for fromBoard in [false, true] {
            sources = [:]
            sleeper = Sleeper()
            let first = TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])
            let index = await loadedIndex(fromBoard ? [] : [first], complete: !fromBoard)
            if fromBoard { index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([first])) }
            XCTAssertNotNil(index.workingTickets[chat])

            // Ohne Änderung und frisch: Der vollständige Stand gilt weiter.
            source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: false) }
            now += 60
            index.refresh(workspace: "one")
            await finished(index, loads: 2)
            XCTAssertNotNil(index.workingTickets[chat], "nichts verschwindet grundlos")

            now += 60
            index.linksChanged(workspace: "one")
            XCTAssertNil(index.workingTickets[chat], "überholt, und es gibt eine neuere Antwort")
            await settle { self.sleeper.pending.count == 2 }
            sleeper.wakeShortest()
            await finished(index, loads: 3)
            XCTAssertNil(index.workingTickets[chat])
            XCTAssertEqual(index.lookup("WM8-1"), .unknown)
            XCTAssertEqual(index.isIncomplete(workspace: "one"), true)
            index.setVisible(false, window: windowA)
        }
    }

    /// Ohne Meldung, etwa nach einer Änderung in Linear: spätestens nach einer halben Stunde.
    func testACompleteStandExpiresOnlyWhenThereIsANewerAnswer() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        let start = now
        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        now = start + TicketLinkIndex.fullLifetime + 1
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertNotNil(index.workingTickets[chat], "ohne Netz bleibt der letzte Stand")
        XCTAssertEqual(index.state(workspace: "one")?.standAt, start, "mit seiner Uhrzeit")

        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: false) }
        now += TicketLinkIndex.interval
        let answered = now
        sleeper.wakeShortest()
        await finished(index, loads: 3)
        XCTAssertNil(index.workingTickets[chat])
        XCTAssertEqual(index.state(workspace: "one")?.standAt, answered)
    }

    /// S3: Auch wenn kein Ticket sich ändert, erfährt die Oberfläche davon.
    func testStateChangesAreReportedWithoutATicketChange() async {
        let index = await loadedIndex([])
        var states: [TicketLinkIndex.WorkspaceState?] = []
        let subscription = index.changes.sink { [unowned index] in
            let state = index.state(workspace: "one")
            if states.last != state { states.append(state) }
        }
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: false) }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        XCTAssertEqual(states.compactMap { $0?.refresh }, [.loading, .ready])
        XCTAssertEqual(states.last??.isIncomplete, true)

        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 3)
        XCTAssertEqual(states.last??.error, .network("-1009"))

        // Eine Pause, die ein Board ausgelöst hat.
        let ended = index.boardFeed(workspace: "one").began()
        gate().limited(at: now)
        ended(nil)
        XCTAssertEqual(states.last??.error, .rateLimited)
        XCTAssertEqual(states.last??.refresh, .paused(until: now + LinearRateGate.pause))
        subscription.cancel()
    }

    /// Vor der ersten Antwort heißt „nichts gefunden“ noch nichts.
    func testNoStandIsNotNoTicket() async {
        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        let index = makeIndex()
        XCTAssertNil(index.state(workspace: "one"), "die Einrichtung ist noch nicht gelesen")
        index.setVisible(true, window: windowA)
        await finished(index, loads: 1)
        XCTAssertNotNil(index.state(workspace: "one"))
        XCTAssertNil(index.state(workspace: "one")?.standAt)
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([]))
        XCTAssertNil(index.state(workspace: "one")?.standAt, "ein Board allein sieht nicht alle Teams")
    }

    /// Hält das Board alles frisch, bleibt es auch nach einer unvollständigen
    /// Antwort bei einem eigenen Abruf je halbe Stunde.
    func testAKeptStandDoesNotShortenTheHalfHour() async {
        let index = await loadedIndex([])
        let feed = index.boardFeed(workspace: "one")
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: false) }
        now += TicketLinkIndex.fullLifetime
        feed.began()(TicketFixtures.snapshot([]))
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        await settle { self.sleeper.pending.count == 1 }
        for _ in 0..<5 {
            now += TicketLinkIndex.interval
            feed.began()(TicketFixtures.snapshot([]))
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), 2)
    }

    func testAMovedTicketAppearsOnceUnderItsNewNumber() async {
        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        let index = makeIndex([Scope(workspace: "one", teams: ["WM8", "ABC"])])
        index.setVisible(true, window: windowA)
        await settle { index.workingTickets[self.chat] != nil }
        var moved = TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])
        moved.key = "ABC-9"
        var snapshot = TicketFixtures.snapshot([moved])
        snapshot.team = "ABC"
        index.boardFeed(workspace: "one").began()(snapshot)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["ABC-9"])
    }

    // MARK: Board-Speicher und Verzeichnis zusammen

    func testTheBoardStoreFeedsTheIndex() async {
        let index = await loadedIndex([])
        let boardSource = TicketSourceStub()
        boardSource.onBoard = { [chat] _ in
            TicketFixtures.snapshot([TicketFixtures.ticket(4, links: [TicketFixtures.link(chat)])])
        }
        let clock = now
        let store = TicketBoardStore(source: boardSource, now: { clock }, gate: gate(), feed: index.boardFeed(workspace: "one"))
        store.activate(team: "WM8")
        await settle { index.workingTickets[self.chat]?.map(\.key) == ["WM8-4"] }
        XCTAssertEqual(loads(), 1, "ohne eigenen Abruf")
        store.deactivate()
    }

    func testEveryBoardFetchEndsExactlyOnce() async {
        for failure in [nil, TicketSourceError.network("-1009"), .rateLimited] as [TicketSourceError?] {
            let boardSource = TicketSourceStub()
            boardSource.onBoard = { _ in
                if let failure { throw failure }
                return TicketFixtures.snapshot([])
            }
            var began = 0
            var ended: [Bool] = []
            let store = TicketBoardStore(source: boardSource, feed: TicketBoardFeed {
                began += 1
                return { ended.append($0 != nil) }
            })
            store.activate(team: "WM8")
            await settle { !ended.isEmpty && !store.isLoading }
            store.deactivate()
            XCTAssertEqual(began, 1)
            XCTAssertEqual(ended, [failure == nil])
        }
    }

    func testCancelledFetchAndTeamChangeAlsoEnd() async {
        let hold = Hold()
        let boardSource = TicketSourceStub()
        boardSource.onBoard = { team in
            await hold.wait()
            try Task.checkCancellation()
            var snapshot = TicketFixtures.snapshot([])
            snapshot.team = team
            return snapshot
        }
        var began = 0
        var ended: [String?] = []
        let store = TicketBoardStore(source: boardSource, feed: TicketBoardFeed {
            began += 1
            return { ended.append($0?.team) }
        })
        // Abbruch: Die Ansicht wird verdeckt, während der Abruf läuft.
        store.activate(team: "WM8")
        await settle { hold.count == 1 }
        store.deactivate()
        hold.releaseAll()
        await settle { ended.count == 1 }
        XCTAssertEqual(ended, [nil])

        // Teamwechsel während eines Abrufs von Hand: Sein Stand zählt trotzdem.
        let manual = Task { await store.refresh() }
        await settle { hold.count == 1 }
        store.activate(team: "ABC")
        await settle { hold.count == 2 }
        hold.releaseAll()
        await manual.value
        await settle { ended.count == 3 }
        XCTAssertEqual(began, 3)
        XCTAssertEqual(Set(ended.compactMap { $0 }), ["WM8", "ABC"])
        store.deactivate()
    }

    func testARateLimitedBoardDoesNotTriggerALoad() async {
        let index = await loadedIndex([])
        let hold = Hold()
        let boardSource = TicketSourceStub()
        boardSource.onBoard = { _ in
            await hold.wait()
            throw TicketSourceError.rateLimited
        }
        now += TicketLinkIndex.interval
        let clock = now
        let store = TicketBoardStore(source: boardSource, now: { clock }, gate: gate(), feed: index.boardFeed(workspace: "one"))
        store.activate(team: "WM8")
        await settle { hold.count == 1 }
        // Das Verzeichnis ist fällig und wartet auf das Board.
        sleeper.wakeShortest()
        await settle { self.sleeper.pending.count == 1 }
        hold.releaseAll()
        await settle { store.lastError == .rateLimited }
        await drain()
        XCTAssertEqual(loads(), 1, "erst die Pause, dann das Verzeichnis")
        store.deactivate()
    }

    func testTimerWaitsForARunningBoardFetch() async {
        let index = await loadedIndex([])
        now += TicketLinkIndex.interval
        let ended = index.boardFeed(workspace: "one").began()
        sleeper.wakeShortest()
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(loads(), 1, "erst das Ende des Board-Abrufs abwarten")
        ended(TicketFixtures.snapshot([]))
        await drain()
        XCTAssertEqual(loads(), 1, "das Board hat den Stand schon aufgefrischt")

        // Scheitert das Board, holt das Verzeichnis selbst nach.
        now += TicketLinkIndex.interval
        let failed = index.boardFeed(workspace: "one").began()
        sleeper.wakeShortest()
        await settle { self.sleeper.pending.count == 1 }
        XCTAssertEqual(loads(), 1)
        failed(nil)
        await settle { self.loads() == 2 }
    }

    // MARK: Änderungen

    func testChangesAreCollectedIntoOneLoad() async {
        let index = await loadedIndex([])
        now += 60
        for _ in 0..<10 { index.linksChanged(workspace: "one") }
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first, TicketLinkIndex.settle)
        XCTAssertEqual(loads(), 1)

        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(7, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        sleeper.wakeShortest()
        await settle { index.workingTickets[self.chat] != nil }
        XCTAssertEqual(loads(), 2, "zehn Meldungen, ein Abruf")
    }

    func testChangesKeepTheMinimumGap() async {
        let index = await loadedIndex([])
        now += 3
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first ?? 0, TicketLinkIndex.minimumGap - 3, accuracy: 0.01)
    }

    func testATimerLoadDuringTheSettleTimeMakesItsLoadUnnecessary() async {
        let index = await loadedIndex([])
        now += 60
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 2, "der Abruf nach der Änderung genügt")
    }

    func testAChangeDuringALoadLoadsAgain() async {
        let index = await loadedIndex([])
        let hold = Hold()
        source().onLinkedTickets = { await hold.wait(); return TicketLinkedTickets(tickets: [], isComplete: true) }
        now += 60
        index.refresh(workspace: "one")
        await settle { hold.count == 1 }
        index.linksChanged(workspace: "one")
        hold.releaseAll()
        await settle { self.sleeper.pending.count == 2 }
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await settle { self.loads() == 3 }
        hold.releaseAll()
    }

    func testAnOldBoardStandIsNotEnoughAfterAChange() async {
        let index = await loadedIndex([TicketFixtures.ticket(1)])
        now += 60
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([TicketFixtures.ticket(1)]))
        XCTAssertNotEqual(index.lookup("WM8-1"), .unknown)
        index.linksChanged(workspace: "one")
        XCTAssertEqual(index.lookup("WM8-1"), .unknown, "bis zum neuen Stand wird nichts behauptet")
        await settle { self.sleeper.pending.count == 2 }
        sleeper.wakeShortest()
        await settle { self.loads() == 2 && index.lookup("WM8-1") != .unknown }
    }

    func testAChangeWhileHiddenLoadsWhenShownAgain() async {
        let index = await loadedIndex([])
        index.setVisible(false, window: windowA)
        now += 60
        index.linksChanged(workspace: "one")
        await drain()
        XCTAssertEqual(loads(), 1, "verdeckt wird nicht geladen")
        index.setVisible(true, window: windowA)
        await settle { self.loads() == 2 }
    }

    func testAnAnswerFromBeforeAWorkspaceWasRemovedIsDropped() async {
        let first = Hold(), second = Hold()
        source().onLinkedTickets = { [chat] in
            await first.wait()
            return TicketLinkedTickets(tickets: [TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        await settle { first.count == 1 && self.sleeper.pending.count == 1 }
        scopes.value = []
        for read in 2...3 {
            now += TicketLinkIndex.missingRecheck
            sleeper.wakeShortest()
            await settle { self.sleeper.pending.count == 1 && self.scopes.readCount == read }
        }

        source().onLinkedTickets = { [other] in
            await second.wait()
            return TicketLinkedTickets(tickets: [TicketFixtures.ticket(2, links: [TicketFixtures.link(other)])], isComplete: true)
        }
        scopes.value = [Scope(workspace: "one", teams: ["WM8"])]
        sleeper.wakeShortest()
        await settle { second.count == 1 }
        second.releaseAll()
        await settle { index.workingTickets[self.other] != nil }
        first.releaseAll()
        await drain()
        XCTAssertNil(index.workingTickets[chat], "die alte Antwort kommt zuletzt und zählt nicht")
        XCTAssertNotNil(index.workingTickets[other])
    }

    func testTurningTheClockBackBlocksNothing() async {
        let index = await loadedIndex([TicketFixtures.ticket(1)])
        now -= 3600
        XCTAssertEqual(index.lookup("WM8-1"), .unknown, "Alter unbekannt")
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first, TicketLinkIndex.settle, "nicht eine Stunde warten")
        sleeper.wakeShortest()
        await settle { self.loads() == 2 && index.lookup("WM8-1") != .unknown }

        gate().limited(at: now)
        now -= 3600
        XCTAssertFalse(gate().isPaused(at: now))
        XCTAssertTrue(index.isRunning)
    }

    func testTurningTheClockBackAlsoFreesTheTimer() async {
        // Festhalten: Der Takt hält das Verzeichnis nicht selbst am Leben.
        let index = await loadedIndex([])
        now -= 3600
        sleeper.wakeShortest()
        await settle { self.loads() == 2 }
        XCTAssertTrue(index.isRunning)
    }

    /// Weniger als eine halbe Stunde zurück: auch das darf den Takt nicht aufhalten.
    func testASmallStepBackAlsoFreesTheTimerAndAChange() async {
        let index = await loadedIndex([])
        now -= 20 * 60
        sleeper.wakeShortest()
        await finished(index, loads: 2)

        index.setVisible(false, window: windowA)
        now -= 20 * 60
        index.linksChanged(workspace: "one")
        index.setVisible(true, window: windowA)
        await finished(index, loads: 3)
    }

    func testAFailureAfterTheClockWentBackStillWaits() async {
        let index = await loadedIndex([])
        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        now -= 3600
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        for _ in 0..<5 {
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), 2, "die Frist nach einem Fehler gilt auch dann")
        now += TicketLinkIndex.interval
        index.setVisible(false, window: windowA)
        index.setVisible(true, window: windowA)
        await finished(index, loads: 3)
    }

    func testUnknownWorkspaceIsIgnored() async {
        let index = await loadedIndex([])
        index.linksChanged(workspace: "unbekannt")
        index.refresh(workspace: "unbekannt")
        await drain()
        XCTAssertNil(sources["unbekannt"])
        XCTAssertEqual(sleeper.pending.count, 1)
    }

    // MARK: Obergrenze je Stunde

    /// Lädt so oft nacheinander, bis die Bremse greift; der erste Abruf zählt mit.
    private func exhaustBrake(_ index: TicketLinkIndex) async {
        for count in 2...TicketLoadBrake.burst {
            now += TicketLinkIndex.minimumGap
            index.refresh(workspace: "one")
            await finished(index, loads: count)
        }
    }

    /// Größte Zahl von Abrufen, die in irgendeiner Stunde begannen.
    private func busiestHour(_ starts: [TimeInterval]) -> Int {
        starts.map { first in starts.filter { $0 >= first && $0 < first + 3600 }.count }.max() ?? 0
    }

    func testTheBrakeCapsEveryHour() {
        // Alle zehn Sekunden möchte jemand laden, sechs Stunden lang; auch mit einem ruhigen Anfang.
        for quietLoads in [0, 5, 11] {
            for (gap, limit) in [(TicketLinkIndex.interval, 35), (TicketLinkIndex.brakedRefreshGap, 83)] {
                var brake = TicketLoadBrake()
                var starts: [TimeInterval] = (0..<quietLoads).map { Double($0) * TicketLinkIndex.interval }
                starts.forEach { brake.started(at: $0) }
                for second in stride(from: 3600.0, to: 7 * 3600, by: TicketLinkIndex.minimumGap)
                where brake.wait(gap: gap, at: second) == 0 {
                    brake.started(at: second)
                    starts.append(second)
                }
                XCTAssertLessThanOrEqual(busiestHour(starts), limit)
                XCTAssertGreaterThan(busiestHour(starts), TicketLoadBrake.burst, "ganz still wird es nie")
            }
        }
    }

    func testABarrageOfChangesIsBraked() async {
        let index = await loadedIndex([])
        for count in 2...TicketLoadBrake.burst {
            now += TicketLinkIndex.minimumGap
            index.linksChanged(workspace: "one")
            await settle { self.sleeper.pending.count == 2 }
            XCTAssertEqual(sleeper.pending.first, TicketLinkIndex.settle)
            sleeper.wakeShortest()
            await finished(index, loads: count)
        }
        now += TicketLinkIndex.minimumGap
        for _ in 0..<10 { index.linksChanged(workspace: "one") }
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first ?? 0, TicketLinkIndex.interval - TicketLinkIndex.minimumGap, accuracy: 0.01)

        // Wacht die Aufgabe zu früh auf, wartet sie den Rest ab.
        sleeper.wakeShortest()
        await settle { self.sleeper.pending.count == 2 }
        await drain()
        XCTAssertEqual(loads(), TicketLoadBrake.burst)

        // Nach dem größeren Abstand wird die Änderung nachgeholt.
        now += TicketLinkIndex.interval - TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await finished(index, loads: TicketLoadBrake.burst + 1)
    }

    func testShowingAgainDoesNotBypassTheBrake() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now += TicketLinkIndex.minimumGap
        index.linksChanged(workspace: "one")
        for _ in 0..<5 {
            index.setVisible(false, window: windowA)
            now += TicketLinkIndex.minimumGap
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), TicketLoadBrake.burst, "der Takt hält sie auch ein")
        index.setVisible(false, window: windowA)
        now += TicketLinkIndex.interval
        index.setVisible(true, window: windowA)
        await finished(index, loads: TicketLoadBrake.burst + 1)
    }

    /// Sobald ältere Abrufe aus der Stunde fallen, wartet auch eine Änderung nicht länger.
    func testTheBrakeReleasesAsSoonAsOldLoadsDropOut() async {
        let index = await loadedIndex([])
        now += TicketLoadBrake.window - Double(TicketLoadBrake.burst + 1) * TicketLinkIndex.minimumGap
        await exhaustBrake(index)
        now += TicketLinkIndex.minimumGap
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        // Der erste Abruf liegt jetzt 59:50 zurück.
        XCTAssertEqual(sleeper.pending.first ?? 0, TicketLinkIndex.minimumGap, accuracy: 0.01)
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await finished(index, loads: TicketLoadBrake.burst + 1)
    }

    func testTheBrakeSurvivesAMissingWorkspace() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        await exhaustBrake(index)
        now += TicketLinkIndex.minimumGap
        scopes.value = []
        sleeper.wakeShortest()
        await settle { self.sleeper.pending == [TicketLinkIndex.missingRecheck] }
        now += TicketLinkIndex.missingRecheck
        sleeper.wakeShortest()
        await settle { index.workingTickets.isEmpty && self.sleeper.pending.count == 1 }
        let reads = scopes.readCount
        scopes.value = [Scope(workspace: "one", teams: ["WM8"])]
        sleeper.wakeShortest()
        await settle { self.scopes.readCount == reads + 1 && self.sleeper.pending.count == 1 }
        await drain()
        XCTAssertEqual(loads(), TicketLoadBrake.burst, "sein Stand ist weg, der Zähler nicht")
    }

    func testTheBrakeSurvivesSwitchingOff() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now += TicketLinkIndex.minimumGap
        enabled = false
        index.enabledChanged()
        enabled = true
        index.enabledChanged()
        await settle { self.sleeper.pending.count == 1 }
        await drain()
        XCTAssertEqual(loads(), TicketLoadBrake.burst, "Aus- und Einschalten leert den Zähler nicht")
    }

    func testClicksAreSlowedButNotBlockedByTheBrake() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now += TicketLinkIndex.brakedRefreshGap - 1
        index.refresh(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first ?? 0, 1, accuracy: 0.01)
        await drain()
        XCTAssertEqual(loads(), TicketLoadBrake.burst)
        now += 1
        sleeper.wakeShortest()
        await finished(index, loads: TicketLoadBrake.burst + 1)
    }

    func testTheBrakeReleasesAfterAnHour() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now += TicketLoadBrake.window
        index.refresh(workspace: "one")
        await finished(index, loads: TicketLoadBrake.burst + 1)
        now += TicketLinkIndex.minimumGap
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.first == TicketLinkIndex.settle }
    }

    func testTurningTheClockBackNeitherEmptiesNorFreezesTheBrake() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now -= 3 * 3600
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending, [TicketLinkIndex.interval, TicketLinkIndex.interval],
                       "der Zähler bleibt, gewartet wird aber keine drei Stunden")
        index.setVisible(false, window: windowA)
        index.setVisible(true, window: windowA)
        await drain()
        XCTAssertEqual(loads(), TicketLoadBrake.burst)

        // Die Frist wandert nicht mit der Uhr mit.
        now += TicketLinkIndex.interval
        index.setVisible(false, window: windowA)
        index.setVisible(true, window: windowA)
        await finished(index, loads: TicketLoadBrake.burst + 1)
    }

    func testTimeBeforeTheClockWentBackCountsForTheBrake() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        now += TicketLinkIndex.interval - 30
        now -= 3 * 3600
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first ?? 0, 30, accuracy: 0.01, "die Wartezeit beginnt nicht von vorn")
    }

    func testTurningTheClockForwardDoesNotEmptyTheBrake() async {
        let index = await loadedIndex([])
        await exhaustBrake(index)
        for step: TimeInterval in [3 * 3600, -3 * 3600, 3 * 3600] {
            let before = uptime
            now += step
            uptime = before // nur die Uhr, es ist keine Zeit vergangen
            index.linksChanged(workspace: "one")
            index.refresh(workspace: "one")
            index.setVisible(false, window: windowA)
            index.setVisible(true, window: windowA)
            await drain()
        }
        XCTAssertEqual(loads(), TicketLoadBrake.burst)
    }

    /// Die Änderung kam vor dem Fehler: Seine Frist gilt. Eine neue wartet nicht darauf.
    func testAFailureAfterAChangeWaitsButANewChangeDoesNot() async {
        let index = await loadedIndex([])
        let hold = Hold()
        source().onLinkedTickets = { await hold.wait(); throw TicketSourceError.network("-1009") }
        now += 60
        index.refresh(workspace: "one")
        await settle { hold.count == 1 }
        index.linksChanged(workspace: "one")
        hold.releaseAll()
        await finished(index, loads: 2)
        await drain()
        XCTAssertEqual(sleeper.pending.count, 1, "kein neuer Versuch nach zehn Sekunden")

        // Eine neue Änderung schon.
        now += TicketLinkIndex.minimumGap
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first, TicketLinkIndex.settle)
    }

    func testTheTimerCatchesUpOnAChangeAfterAFailure() async {
        let index = await loadedIndex([])
        let hold = Hold()
        source().onLinkedTickets = { await hold.wait(); throw TicketSourceError.network("-1009") }
        now += 60
        index.refresh(workspace: "one")
        await settle { hold.count == 1 }
        index.linksChanged(workspace: "one")
        hold.releaseAll()
        await finished(index, loads: 2)

        source().onLinkedTickets = { [chat] in
            TicketLinkedTickets(tickets: [TicketFixtures.ticket(7, links: [TicketFixtures.link(chat)])], isComplete: true)
        }
        now += TicketLinkIndex.interval
        // Mit frischem Board wäre ohne die Änderung erst nach 30 Minuten wieder ein Abruf dran.
        index.boardFeed(workspace: "one").began()(TicketFixtures.snapshot([]))
        sleeper.wakeShortest()
        await finished(index, loads: 3)
        XCTAssertEqual(index.workingTickets[chat]?.map(\.key), ["WM8-7"])
        XCTAssertNotEqual(index.lookup("WM8-7"), .unknown)
    }

    // MARK: Pause

    func testRateLimitPausesTimerChangesAndTheButton() async {
        let index = await loadedIndex([])
        source().onLinkedTickets = { throw TicketSourceError.rateLimited }
        now += TicketLinkIndex.interval
        sleeper.wakeShortest()
        await settle { self.gate().pausedUntil != nil }
        XCTAssertEqual(gate().pausedUntil, now.addingTimeInterval(LinearRateGate.pause))
        XCTAssertEqual(loads(), 2)

        now += 60
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 2, "während der Pause keine Anfrage")

        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        for _ in 0..<3 { index.refresh(workspace: "one") }
        await drain()
        XCTAssertEqual(loads(), 2, "auch der Knopf wartet: Ein weiteres Limit finge die Pause von vorn an")
        XCTAssertEqual(index.error(workspace: "one"), .rateLimited, "und der Grund steht da")

        now += LinearRateGate.pause
        index.refresh(workspace: "one")
        await finished(index, loads: 3)
        XCTAssertNil(gate().pausedUntil)
        XCTAssertNil(index.error(workspace: "one"))
    }

    func testAPauseFromABoardIsNamedAsTheReason() async {
        let index = await loadedIndex([])
        XCTAssertNil(index.error(workspace: "one"))
        gate().limited(at: now)
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await drain()
        XCTAssertEqual(loads(), 1)
        XCTAssertEqual(index.error(workspace: "one"), .rateLimited)
        // Gelingt ein Board-Abruf, ist die Pause für alle vorbei.
        gate().succeeded(begunAt: gate().begin())
        XCTAssertNil(index.error(workspace: "one"))
    }

    // MARK: Klicks

    func testClicksKeepTheMinimumGap() async {
        let index = await loadedIndex([])
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .ready)
        now += 3
        for _ in 0..<5 { index.refresh(workspace: "one") }
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .queued, "der Klick geht nicht verloren, und das ist zu sehen")
        await settle { self.sleeper.pending.count == 2 }
        XCTAssertEqual(sleeper.pending.first ?? 0, TicketLinkIndex.minimumGap - 3, accuracy: 0.01)
        await drain()
        XCTAssertEqual(loads(), 1, "der letzte Abruf ist keine zehn Sekunden her")

        now += TicketLinkIndex.minimumGap - 3
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .ready)
        XCTAssertEqual(sleeper.pending.count, 1, "fünf Klicks, ein Abruf")
    }

    func testAnotherLoadFulfilsAQueuedClick() async {
        let index = await loadedIndex([])
        now += 2
        index.refresh(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        // Wartet kürzer als der Klick, wacht also sicher zuerst auf.
        now += 1
        index.linksChanged(workspace: "one")
        await settle { self.sleeper.pending.count == 3 }
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await finished(index, loads: 2)
        await settle { index.state(workspace: "one")?.refresh == .ready }
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 2, "Klick und Änderung brauchen nur einen Abruf")
    }

    func testAQueuedClickEndsWithTheWindowAndWithThePause() async {
        let index = await loadedIndex([])
        index.refresh(workspace: "one")
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .queued)
        index.setVisible(false, window: windowA)
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .ready)
        index.setVisible(true, window: windowA)
        await settle { self.sleeper.pending.count == 1 }

        index.refresh(workspace: "one")
        await settle { self.sleeper.pending.count == 2 }
        gate().limited(at: now)
        now += TicketLinkIndex.minimumGap
        sleeper.wakeShortest()
        await drain()
        XCTAssertEqual(loads(), 1)
        XCTAssertEqual(index.state(workspace: "one")?.refresh, .paused(until: gate().pausedUntil!))
    }

    func testAClickDoesNotWaitForTheDelayAfterAFailure() async {
        let index = await loadedIndex([])
        source().onLinkedTickets = { throw TicketSourceError.network("-1009") }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 2)
        source().onLinkedTickets = { TicketLinkedTickets(tickets: [], isComplete: true) }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        await finished(index, loads: 3)
        XCTAssertNil(index.error(workspace: "one"))
    }

    func testIndexAndEveryBoardShareOnePause() async {
        let boardSource = TicketSourceStub()
        boardSource.onBoard = { _ in throw TicketSourceError.rateLimited }
        let clock = now
        let first = TicketBoardStore(source: boardSource, now: { clock }, gate: gate())
        let secondSource = TicketSourceStub()
        secondSource.onBoard = { _ in TicketFixtures.snapshot([]) }
        let second = TicketBoardStore(source: secondSource, now: { clock }, gate: gate())
        first.activate(team: "WM8")
        await settle { first.lastError == .rateLimited }

        second.activate(team: "WM8")
        // Das setzt der eigene Takt des zweiten Boards: darauf warten, nicht auf den des Verzeichnisses.
        await settle { second.lastError == .rateLimited }
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        await settle { self.sleeper.pending.count == 1 }
        await drain()
        XCTAssertTrue(secondSource.calls.isEmpty, "das Board des zweiten Fensters ruht mit und nennt den Grund")
        XCTAssertEqual(loads(), 0, "das Verzeichnis auch")
        // Der Knopf fragt trotzdem und beendet die Pause für alle.
        await second.refresh()
        XCTAssertNil(second.lastError)
        XCTAssertNil(gate().pausedUntil)
        first.deactivate()
        second.deactivate()
    }

    func testAViewThatWasNeverLoadedNamesThePauseInsteadOfLoadingForever() async {
        let boardSource = TicketSourceStub()
        let store = TicketBoardStore(source: boardSource, gate: gate())
        gate().limited(at: Date())
        var changes = 0
        store.onChange = { changes += 1 }
        await store.refreshView("v1")
        XCTAssertEqual(store.viewErrors["v1"], .rateLimited)
        XCTAssertTrue(store.isUnavailable("v1"))
        XCTAssertFalse(store.isMissing("v1"), "eine Pause heißt nicht „gelöscht“")
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(boardSource.calls.isEmpty)
    }

    func testALateSuccessFromBeforeTheLimitDoesNotEndThePause() {
        let gate = LinearRateGate()
        let early = gate.begin()
        gate.limited(at: now)
        let late = gate.begin()
        gate.succeeded(begunAt: early)
        XCTAssertTrue(gate.isPaused(at: now))
        gate.succeeded(begunAt: late)
        XCTAssertFalse(gate.isPaused(at: now))
    }

    func testEachWorkspaceHasItsOwnPause() {
        let gates = LinearRateGates()
        gates.gate(for: "one").limited(at: now)
        XCTAssertTrue(gates.gate(for: "one").isPaused(at: now))
        XCTAssertFalse(gates.gate(for: "two").isPaused(at: now))
    }

    // MARK: Schalter

    func testSwitchedOffNothingIsReadOrAsked() async {
        enabled = false
        let index = makeIndex()
        index.setVisible(true, window: windowA)
        index.linksChanged(workspace: "one")
        index.refresh(workspace: "one")
        index.boardFeed(workspace: "one").began()(
            TicketFixtures.snapshot([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])]))
        await drain()
        XCTAssertFalse(index.isRunning)
        XCTAssertEqual(scopes.readCount, 0, "weder tickets.json noch Schlüsselbund")
        XCTAssertTrue(sources.isEmpty, "kein Zugriff auf Linear")
        XCTAssertTrue(index.workingTickets.isEmpty)

        enabled = true
        index.enabledChanged()
        await settle { self.loads() == 1 }
    }

    func testSwitchingOffForgetsEverythingAndDropsRunningAnswers() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        let hold = Hold()
        source().onLinkedTickets = { [other] in
            await hold.wait()
            return TicketLinkedTickets(tickets: [TicketFixtures.ticket(2, links: [TicketFixtures.link(other)])], isComplete: true)
        }
        now += TicketLinkIndex.minimumGap
        index.refresh(workspace: "one")
        let boardEnded = index.boardFeed(workspace: "one").began()
        await settle { hold.count == 1 }

        enabled = false
        index.enabledChanged()
        XCTAssertTrue(index.workingTickets.isEmpty)
        XCTAssertFalse(index.isRunning)

        // Auch wenn inzwischen wieder eingeschaltet ist, gehören die alten Antworten nicht hierher.
        enabled = true
        hold.releaseAll()
        boardEnded(TicketFixtures.snapshot([TicketFixtures.ticket(3, links: [TicketFixtures.link(other)])]))
        await drain()
        XCTAssertTrue(index.workingTickets.isEmpty)
    }

    // MARK: Nachschlagen

    func testLookupOnlyClaimsWhatIsSure() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(chat)])])
        guard case .open(let ticket) = index.lookup("wm8-1") else { return XCTFail("offenes Ticket nicht gefunden") }
        XCTAssertEqual(ticket.key, "WM8-1")
        XCTAssertEqual(index.lookup("WM8-99"), .unknown, "fehlt: erledigt, ohne Anhang oder falsch")
        XCTAssertEqual(index.lookup("XYZ-1"), .unknown, "fremdes Team")

        index.boardFeed(workspace: "one").began()(
            TicketFixtures.snapshot([TicketFixtures.ticket(2, status: "Done")]))
        guard case .closed = index.lookup("WM8-2") else { return XCTFail("der Board-Stand kennt das erledigte Ticket") }

        now += TicketLinkIndex.trustedAge + 2
        XCTAssertEqual(index.lookup("WM8-2"), .unknown, "zu alt")
    }

    func testIncompleteStandClaimsNothing() async {
        let index = await loadedIndex([TicketFixtures.ticket(1, links: [TicketFixtures.link(other)])], complete: false)
        XCTAssertEqual(index.workingTickets[other]?.map(\.key), ["WM8-1"], "gezeigt wird es")
        XCTAssertEqual(index.lookup("WM8-1"), .unknown)
        XCTAssertNil(index.titleIssue(chatID: chat, title: "WM8-1 Ole · Export"))
    }

    func testTitleIssueUsesTheLoadedStand() async {
        let index = await loadedIndex([
            TicketFixtures.ticket(1, links: [TicketFixtures.link(other)]),
            TicketFixtures.ticket(2, links: [TicketFixtures.link(chat)]),
        ])
        XCTAssertEqual(index.titleIssue(chatID: chat, title: "WM8-1 Ole · Export"), .otherLinked(key: "WM8-1", linked: ["WM8-2"]))
        XCTAssertNil(index.titleIssue(chatID: chat, title: "WM8-2 Ole · Export"))
        XCTAssertNil(index.titleIssue(chatID: chat, title: "UTF-8 Ole · Export"))
    }

    func testTitleIssueDoesNotNameALinkFromAnOldStand() async {
        source().onLinkedTickets = { [chat, other] in
            var old = TicketFixtures.ticket(7, links: [TicketFixtures.link(chat)])
            old.key = "ABC-7"
            return TicketLinkedTickets(tickets: [old, TicketFixtures.ticket(1, links: [TicketFixtures.link(other)])], isComplete: true)
        }
        let index = makeIndex([Scope(workspace: "one", teams: ["WM8", "ABC"])])
        index.setVisible(true, window: windowA)
        await settle { index.workingTickets[self.chat] != nil }
        XCTAssertEqual(index.titleIssue(chatID: chat, title: "WM8-1 Ole"), .otherLinked(key: "WM8-1", linked: ["ABC-7"]))
        // Nur das Board von WM8 ist noch frisch.
        now += TicketLinkIndex.trustedAge + 1
        index.boardFeed(workspace: "one").began()(
            TicketFixtures.snapshot([TicketFixtures.ticket(1, links: [TicketFixtures.link(other)])]))
        XCTAssertEqual(index.titleIssue(chatID: chat, title: "WM8-1 Ole"), .notLinked(key: "WM8-1"))
    }
}
