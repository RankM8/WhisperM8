import AppKit
import Combine
import SwiftUI
import XCTest
@testable import WhisperM8

/// Reiter „Tickets“ und Ticket-Marken (WM8-145). Ohne Netz, Schlüsselbund und
/// Dateien.
@MainActor
final class ChatTicketsTests: XCTestCase {
    private let chat = UUID(uuidString: "7493E390-0000-4000-8000-000000000001")!
    private let other = UUID(uuidString: "7493E390-0000-4000-8000-000000000002")!
    private let window = UUID()
    private let source = TicketSourceStub()
    private let gate = LinearRateGate()
    private var enabled = true
    private var now = Date(timeIntervalSince1970: 100_000)
    private var uptime: TimeInterval = 0
    private var linked: [Ticket] = []
    /// Meldungen „Einstellungen geändert“, vom Test ausgelöst.
    private let switches = PassthroughSubject<Void, Never>()

    private final class Counter { var value = 0 }

    /// Hält eine Antwort zurück, bis der Test sie freigibt.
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

    private func settle(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "Bedingung nicht erreicht", file: file, line: line)
    }

    /// Nur für „es passiert nichts“.
    private func drain() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
    }

    private func makeTickets(_ tickets: [Ticket]) async -> ChatTickets {
        linked = tickets
        source.onLinkedTickets = { [unowned self] in
            await MainActor.run { TicketLinkedTickets(tickets: self.linked, isComplete: true) }
        }
        let index = TicketLinkIndex(environment: .init(
            isEnabled: { [unowned self] in enabled },
            scopes: { [TicketLinkIndex.Scope(workspace: "one", teams: ["WM8"])] },
            source: { [unowned self] _ in source },
            gate: { [unowned self] _ in gate },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            now: { [unowned self] in now },
            uptime: { [unowned self] in uptime }))
        index.setVisible(true, window: window)
        await settle { index.state(workspace: "one")?.standAt != nil }
        return ChatTickets(index: index, switchChanges: switches.eraseToAnyPublisher())
    }

    /// Lädt das Verzeichnis neu, wie nach einer Änderung in Linear.
    private func reload(_ tickets: ChatTickets, _ fresh: [Ticket]) async {
        linked = fresh
        now += 60
        uptime += 60
        let before = loads
        tickets.index.refresh(workspace: "one")
        await settle { self.loads == before + 1 && !tickets.index.isLoading(workspace: "one") }
    }

    private var loads: Int { source.calls.filter { $0 == "linkedTickets" }.count }

    private func environment(_ resolve: @escaping @Sendable (String) async -> TicketBoardResolution = { path in
        .ready(team: "WM8", workspace: "one", projectPath: path)
    }) -> ChatTicketsEnvironment {
        ChatTicketsEnvironment(resolve: resolve, source: { [unowned self] _ in source },
                               gate: { [unowned self] _ in gate }, now: { [unowned self] in now },
                               sleep: { _ in try? await Task.sleep(for: .seconds(3600)) }, documents: .immediate)
    }

    private static func kind(_ load: TicketCommentsLoad?) -> String {
        switch load {
        case .failed?: return "failed"
        case .loading?: return "loading"
        case .loaded?: return "loaded"
        case nil: return "none"
        }
    }

    private func info(_ id: UUID, title: String = "Export", path: String? = "/tmp/demo") -> ChatTicketsChat {
        ChatTicketsChat(id: id, title: title, projectPath: path, projectName: "demo")
    }

    private func working(_ number: Int, _ chat: UUID? = nil, active: Bool = true) -> Ticket {
        TicketFixtures.ticket(number, status: "In Progress", links: [TicketFixtures.link(chat ?? self.chat, active: active)])
    }

    // MARK: Marke

    func testMarkNamesTheFirstTicketAndCountsTheRest() {
        func mark(_ working: Int, viewing: Int = 0, issue: TicketTitleIssue? = nil) -> ChatTicketMark? {
            let all = (0..<(working + viewing)).map {
                ChatTicket(ticket: TicketFixtures.ticket($0 + 1), relation: $0 < working ? .working : .viewing)
            }
            return ChatTicketMark.make(tickets: all, issue: issue)
        }
        XCTAssertNil(mark(0))
        XCTAssertEqual(mark(1)?.label, "WM8-1")
        XCTAssertEqual(mark(3)?.label, "WM8-1 +2")
        XCTAssertNil(mark(0, viewing: 3)?.label, "nur das Auge mit Zahl")
        XCTAssertEqual(mark(0, viewing: 3)?.viewing, 3)
        XCTAssertEqual(mark(2, viewing: 3)?.total, 5)
        XCTAssertEqual(mark(0, issue: .notLinked(key: "WM8-9"))?.label, "WM8-9")
        XCTAssertEqual(mark(1, issue: .otherLinked(key: "WM8-9", linked: ["WM8-1"]))?.label, "WM8-1")
        XCTAssertTrue(mark(2)?.spoken.contains("WM8-1, WM8-2") == true, "ausgeschrieben steht alles")
    }

    func testLeaveAsIsHidesTheHintForThisTitleOnly() async {
        let tickets = await makeTickets([working(1, other), working(2)])
        XCTAssertNotNil(tickets.mark(chatID: chat, title: "WM8-1 Ole")?.issue)
        tickets.keepIssue(chatID: chat, title: "WM8-1 Ole")
        XCTAssertNil(tickets.mark(chatID: chat, title: "WM8-1 Ole")?.issue)
        XCTAssertNotNil(tickets.mark(chatID: chat, title: "WM8-1 Kai")?.issue)
    }

    // MARK: Reiter

    func testTheTabFollowsTheChatUntilTheUserChooses() async {
        let tickets = await makeTickets([working(1)])
        XCTAssertEqual(tickets.tab(of: chat), .tickets)
        XCTAssertEqual(tickets.tab(of: other), .changes)
        tickets.choose(.changes, chatID: chat)
        tickets.choose(.changes, chatID: other)
        await reload(tickets, [working(1), working(2), working(3, other)])
        XCTAssertEqual(tickets.tickets(of: chat).count, 2)
        XCTAssertEqual(tickets.tab(of: chat), .changes, "ein neues Ticket hebt die Wahl nicht auf")
        XCTAssertEqual(tickets.tab(of: other), .changes)
        tickets.choose(.tickets, chatID: other)
        XCTAssertEqual(tickets.tab(of: chat), .changes, "die Wahl gilt je Chat")
    }

    func testDragAreaRemainsAtTheNarrowestWidthInBothLanguages() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("WhisperM8/Localization/Localizable.xcstrings")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        func german(_ key: String) throws -> String {
            let localizations = try XCTUnwrap(strings[key]?["localizations"] as? [String: [String: [String: String]]])
            return try XCTUnwrap(localizations["de"]?["stringUnit"]?["value"])
        }
        for (changes, files, name) in [("Changes", "Files", "Tickets"),
                                       (try german("Changes"), try german("Files"), try german("Tickets"))] {
            XCTAssertGreaterThanOrEqual(
                ChatSideTabBar.dragWidth(panelWidth: InspectorWidthResolver.minWidth, changes: changes, files: files, tickets: name, count: 20),
                ChatSideTabBar.minimumDragWidth)
        }
    }

    // MARK: Null Anfragen

    func testSwitchingChatsTabsAndTicketsAsksNothing() async {
        let tickets = await makeTickets([working(1), working(2), working(3, other)])
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        let before = source.calls
        for round in 0..<40 {
            let id = round.isMultiple(of: 2) ? chat : other
            model.show(info(id, title: "WM8-1 Ole"))
            model.step(1)
            model.step(-1)
            tickets.choose(round.isMultiple(of: 3) ? .changes : .tickets, chatID: id)
            _ = tickets.mark(chatID: id, title: "WM8-1 Ole")
            if round.isMultiple(of: 5) { model.hide() }
        }
        model.show(info(chat))
        await settle { model.content.phase == .ready && model.content.refreshTargets == ["one"] }
        await drain()
        XCTAssertEqual(source.calls, before, "Wechseln, Blättern und Öffnen kosten null Anfragen")
        XCTAssertNil(model.comments)
        XCTAssertNil(model.earlier)
    }

    // MARK: Verlauf und frühere Tickets

    func testActivityLoadsOnlyAfterAClickAndStaysWithItsTicket() async {
        let tickets = await makeTickets([working(1), working(2, other)])
        let hold = Hold()
        source.onComments = { _ in await hold.wait(); return TicketComments(items: [], hasMore: false) }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        await drain()
        XCTAssertFalse(source.calls.contains { $0.hasPrefix("comments") })

        model.loadComments()
        model.loadComments()
        await settle { hold.count == 1 }
        XCTAssertEqual(model.comments, .loading)
        // Der Nutzer wechselt den Chat, dann kommt die Antwort.
        model.show(info(other))
        hold.releaseAll()
        await settle { tickets.loaded.activities["id-1"]?.isLoading == false }
        XCTAssertEqual(model.document?.ticketKey, "WM8-2")
        XCTAssertNil(model.comments, "die späte Antwort gehört zum anderen Ticket")
        XCTAssertEqual(source.calls.filter { $0.hasPrefix("comments") }, ["comments id-1"], "zwei Klicks, eine Anfrage")

        model.show(info(chat))
        XCTAssertEqual(model.comments, .loaded(TicketComments(items: [], hasMore: false)))
    }

    func testEarlierTicketsLoadOnlyAfterAClickAndShowOnlyEndedOnes() async {
        let tickets = await makeTickets([working(1)])
        source.onLinked = { [unowned self] _ in
            await MainActor.run { [self.working(9, active: false), self.working(1), self.working(10, active: false)] }
        }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        await drain()
        XCTAssertFalse(source.calls.contains("linked"))
        model.loadEarlier()
        await settle { model.earlier != nil && model.earlier != .loading }
        guard case .loaded(let found, _, nil, _) = model.earlier else { return XCTFail("nicht geladen") }
        XCTAssertEqual(found.map(\.key), ["WM8-9", "WM8-10"])
        XCTAssertEqual(source.calls.filter { $0 == "linked" }.count, 1)
    }

    func testClicksRespectAndReportTheSharedPause() async {
        let tickets = await makeTickets([working(1)])
        source.onComments = { _ in throw TicketSourceError.rateLimited }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }
        model.loadComments()
        await settle { self.gate.isPaused(at: self.now) && model.comments != .loading }
        guard case .paused = model.content.refresh else { return XCTFail("der Knopf zeigt die Pause") }

        let before = source.calls
        model.loadComments()
        model.loadEarlier()
        model.refresh()
        await settle { model.earlier != .loading && model.comments != .loading }
        await drain()
        XCTAssertEqual(source.calls, before, "während der Pause keine Anfrage")
        guard case .loaded([], nil, .rateLimited, _) = model.earlier else { return XCTFail("der Grund fehlt") }
    }

    func testRefreshReloadsOnlyTheShownActivity() async {
        let tickets = await makeTickets([working(1), working(2)])
        source.onComments = { _ in TicketComments(items: [], hasMore: false) }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }
        model.loadComments()
        await settle { model.comments != .loading }
        model.step(1)
        model.loadComments()
        await settle { model.comments != .loading }
        let before = source.calls.count
        now += 60
        uptime += 60
        model.refresh()
        XCTAssertEqual(model.content.refresh, .loading)
        model.refresh()
        await settle { model.content.refresh == .ready && model.comments != .loading }
        XCTAssertEqual(Array(source.calls.dropFirst(before)).sorted(), ["comments id-2", "linkedTickets"])
        XCTAssertEqual(model.commentsLoadedAt, now)
        model.step(-1)
        XCTAssertEqual(model.commentsLoadedAt, now - 60, "der andere Verlauf bleibt, mit seiner eigenen Uhrzeit")
    }

    /// Ein Reiterwechsel baut den Reiter neu auf. Geladenes und laufende Anfragen bleiben.
    func testLoadedDataSurvivesATabChangeAndIsSharedBetweenWindows() async {
        let tickets = await makeTickets([working(1)])
        let hold = Hold()
        source.onComments = { _ in await hold.wait(); return TicketComments(items: [], hasMore: false) }
        var first: ChatTicketsPanelModel? = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        first?.show(info(chat))
        first?.loadComments()
        await settle { hold.count == 1 }
        first?.hide()
        first = nil

        let second = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        second.show(info(chat))
        XCTAssertEqual(second.comments, .loading, "die laufende Anfrage gilt auch hier")
        second.loadComments()
        hold.releaseAll()
        await settle { second.comments == .loaded(TicketComments(items: [], hasMore: false)) }
        XCTAssertEqual(source.calls.filter { $0.hasPrefix("comments") }.count, 1)
    }

    func testAFailedActivityCanBeLoadedAgainAndAGoodOneIsKept() async {
        let tickets = await makeTickets([working(1)])
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        source.onComments = { _ in throw TicketSourceError.network("-1009") }
        model.loadComments()
        await settle { Self.kind(model.comments) == "failed" }
        XCTAssertNil(model.commentsLoadedAt)
        source.onComments = { _ in TicketComments(items: [], hasMore: true) }
        now += ChatTicketsLoaded.minimumGap
        model.loadComments()
        await settle { model.comments == .loaded(TicketComments(items: [], hasMore: true)) }
        source.onComments = { _ in throw TicketSourceError.network("-1009") }
        now += ChatTicketsLoaded.minimumGap
        model.loadComments()
        await settle { tickets.loaded.activities["id-1"]?.isLoading == false }
        XCTAssertEqual(model.comments, .loaded(TicketComments(items: [], hasMore: true)))
        XCTAssertEqual(model.commentsProblem, .network("-1009"), "der Grund steht trotzdem da")
        source.onComments = { _ in TicketComments(items: [], hasMore: false) }
        now += ChatTicketsLoaded.minimumGap
        model.loadComments()
        await settle { model.comments == .loaded(TicketComments(items: [], hasMore: false)) }
        XCTAssertNil(model.commentsProblem)
    }

    func testTheLimitNeverRemovesTheNewestEntry() {
        let loaded = ChatTicketsLoaded()
        for n in 0..<ChatTicketsLoaded.maxActivities {
            loaded.set(.init(load: .loaded(TicketComments(items: [], hasMore: false)), loadedAt: now + Double(n)),
                       ticketID: "t\(n)")
        }
        loaded.set(.init(load: .failed("Grund")), ticketID: "neu")
        XCTAssertEqual(loaded.activities["neu"]?.load, .failed("Grund"))
        XCTAssertNil(loaded.activities["t0"], "der älteste geht")
        XCTAssertEqual(loaded.activities.count, ChatTicketsLoaded.maxActivities)
    }

    func testOlderTimesShowTheDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 14, minute: 5)))
        let today = ChatTicketsTime.text(date, now: date + 60, calendar: calendar)
        let later = ChatTicketsTime.text(date, now: date + 2 * 24 * 3600, calendar: calendar)
        XCTAssertFalse(today.contains("30"))
        XCTAssertTrue(later.contains("30"), later)
    }

    /// Aus und wieder an, während eine Anfrage läuft: Ihre Antwort zählt nicht mehr.
    func testAnAnswerFromBeforeSwitchingOffIsDropped() async {
        let tickets = await makeTickets([working(1)])
        let old = Hold(), fresh = Hold()
        source.onComments = { _ in await old.wait(); return TicketComments(items: [], hasMore: true) }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        model.loadComments()
        await settle { old.count == 1 }
        enabled = false
        tickets.index.enabledChanged()
        enabled = true
        tickets.index.enabledChanged()
        await settle { model.content.current != nil }

        source.onComments = { _ in await fresh.wait(); return TicketComments(items: [], hasMore: false) }
        model.loadComments()
        await settle { fresh.count == 1 }
        old.releaseAll()
        await drain()
        XCTAssertEqual(model.comments, .loading, "die alte Antwort beendet die neue Anfrage nicht")
        fresh.releaseAll()
        await settle { model.comments == .loaded(TicketComments(items: [], hasMore: false)) }
        XCTAssertEqual(source.calls.filter { $0.hasPrefix("comments") }.count, 2)
    }

    /// Ein Fenster liest, ein zweites wartet auf dieselbe Antwort. Ändert sich
    /// die Einrichtung und das erste verschwindet, liest das zweite selbst.
    func testAnOutdatedMappingIsReadAgainByWhoeverStillShowsIt() async {
        let tickets = await makeTickets([])
        let hold = Hold(), reads = Counter()
        let resolve: @Sendable (String) async -> TicketBoardResolution = { path in
            let first = await MainActor.run { reads.value += 1; return reads.value == 1 }
            guard first else { return .ready(team: "WM8", workspace: "one", projectPath: path) }
            await hold.wait()
            return .notMapped
        }
        let first = ChatTicketsPanelModel(tickets: tickets, environment: environment(resolve))
        first.show(info(chat))
        await settle { hold.count == 1 }
        let second = ChatTicketsPanelModel(tickets: tickets, environment: environment(resolve))
        second.show(info(chat))
        tickets.index.setupChanged()
        // Auf die Meldung der geänderten Einrichtung warten: Danach käme keine mehr.
        await settle { tickets.loaded.setupRevision == tickets.index.setupRevision }
        await drain()
        first.hide()
        XCTAssertEqual(second.content.phase, .loading)
        hold.releaseAll()
        await settle { second.content.phase == .ready }
        XCTAssertEqual(reads.value, 2)
    }

    func testEarlierTicketsDoNotGoStale() async {
        let tickets = await makeTickets([working(1)])
        source.onLinked = { [unowned self] _ in await MainActor.run { [self.working(9, active: false)] } }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        func keys() -> [String]? {
            if case .loaded(let found, _, _, _) = model.earlier { return found.map(\.key) }
            return nil
        }
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }
        model.loadEarlier()
        await settle { keys() == ["WM8-9"] }

        // Wieder verknüpft: Es steht nur noch oben.
        await reload(tickets, [working(1), working(9)])
        XCTAssertEqual(keys(), [])

        // Ein Workspace, der schon geliefert hat, wird nicht noch einmal gefragt.
        await reload(tickets, [working(1)])
        let asked = source.calls.filter { $0 == "linked" }.count
        model.loadEarlier()
        await drain()
        XCTAssertEqual(source.calls.filter { $0 == "linked" }.count, asked)
        XCTAssertEqual(keys(), ["WM8-9"])

        now += 60
        uptime += 60
        model.refresh()
        XCTAssertEqual(model.earlier, .notLoaded(canAsk: true), "nach „Aktualisieren“ lädt sie erst wieder ein Klick")

        // Scheitert es, steht der Grund da, und „Erneut versuchen“ wartet den Abstand ab.
        source.onLinked = { _ in throw TicketSourceError.network("-1009") }
        model.loadEarlier()
        await settle { tickets.loaded.earlier[self.chat]?.failed.isEmpty == false }
        guard case .loaded([], _, .network, false) = model.earlier else { return XCTFail("Grund oder Sperre fehlt") }
        source.onLinked = { [unowned self] _ in await MainActor.run { [self.working(9, active: false)] } }
        now += ChatTicketsLoaded.minimumGap
        tickets.changes.send()
        guard case .loaded(_, _, _, true) = model.earlier else { return XCTFail("wieder möglich") }
        model.loadEarlier()
        await settle { keys() == ["WM8-9"] }
    }

    /// Ausgeschaltet liest auch der Reiter weder Datei noch Schlüsselbund.
    func testSwitchedOffNothingIsResolvedAndEverythingIsForgotten() async {
        let tickets = await makeTickets([working(1)])
        let reads = Counter()
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment { _ in
            await MainActor.run { reads.value += 1 }
            return .noKey(workspace: "one")
        })
        source.onComments = { _ in TicketComments(items: [], hasMore: false) }
        model.show(info(chat))
        model.loadComments()
        await settle { model.commentsLoadedAt != nil && tickets.loaded.resolving.isEmpty && reads.value > 0 }
        // Ohne neue Antwort kommt keine Meldung, also auch kein Lesen in Schleife.
        await drain()
        let before = reads.value
        XCTAssertLessThanOrEqual(before, 4)

        enabled = false
        tickets.index.enabledChanged()
        tickets.changes.send()
        let calls = source.calls
        model.loadComments()
        model.loadEarlier()
        await drain()
        XCTAssertEqual(reads.value, before)
        XCTAssertEqual(source.calls, calls)
        XCTAssertTrue(tickets.loaded.activities.isEmpty)
    }

    // MARK: Chat und Projekt

    func testWorktreeChatsBelongToTheMainProject() {
        let main = AgentProject(name: "demo", path: "/tmp/demo")
        let tree = AgentProject(name: "demo-tree", path: "/tmp/demo-tree")
        var session = AgentChatSession(provider: .claude, projectID: tree.id, title: "WM8-1 Ole")
        let made = ChatTicketsChat.make(session: session, projects: [main, tree], parents: [tree.id: main.id])
        XCTAssertEqual(made?.projectPath, "/tmp/demo")
        XCTAssertEqual(made?.projectName, "demo")
        session.kind = .terminal
        XCTAssertNil(ChatTicketsChat.make(session: session, projects: [main], parents: [:]), "Terminal-Tabs haben keinen Reiter")
    }

    /// Das gewählte Projekt spielt keine Rolle, und eine späte Zuordnung trifft nur ihren Ordner.
    func testALateMappingOfAnotherProjectChangesNothing() async {
        let tickets = await makeTickets([])
        let hold = Hold()
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment { path in
            guard path == "/tmp/slow" else { return .ready(team: "WM8", workspace: "one", projectPath: path) }
            await hold.wait()
            return .notMapped
        })
        model.show(info(chat, path: "/tmp/slow"))
        await settle { hold.count == 1 }
        XCTAssertEqual(model.content.phase, .loading, "unbekannt heißt nicht „kein Ticket“")
        model.show(info(other, path: "/tmp/fast"))
        await settle { model.content.phase == .ready }
        hold.releaseAll()
        await settle { tickets.loaded.resolutions["/tmp/slow"] == .notMapped }
        XCTAssertEqual(model.content.phase, .ready)
        model.show(info(chat, path: "/tmp/slow"))
        XCTAssertEqual(model.content.phase, .notMapped)
    }

    // MARK: Inhalt

    func testEmptyNeverMeansNoTicketBeforeTheFirstAnswer() {
        func phase(_ resolution: TicketBoardResolution?, _ state: TicketLinkIndex.WorkspaceState?) -> ChatTicketsContent.Phase {
            ChatTicketsContent.make(tickets: [], currentID: nil, issue: nil, isSupervisor: false, resolution: resolution,
                                    ticketWorkspaces: [], states: state.map { ["one": $0] } ?? [:]).phase
        }
        let ready = TicketBoardResolution.ready(team: "WM8", workspace: "one", projectPath: "/tmp/demo")
        XCTAssertEqual(phase(nil, nil), .loading)
        XCTAssertEqual(phase(.notMapped, nil), .notMapped)
        XCTAssertEqual(phase(.noKey(workspace: "one"), nil), .noKey(workspace: "one"))
        XCTAssertEqual(phase(ready, nil), .loading)
        XCTAssertEqual(phase(ready, .init()), .loading)
        XCTAssertEqual(phase(ready, .init(error: .unauthorized)), .failed(.unauthorized))
        XCTAssertEqual(phase(ready, .init(error: .unauthorized, refresh: .loading)), .loading)
        XCTAssertEqual(phase(ready, .init(error: .rateLimited, refresh: .paused(until: now))), .failed(.rateLimited))
        XCTAssertEqual(phase(ready, .init(standAt: now)), .ready)
        XCTAssertEqual(phase(ready, .init(standAt: now, error: .unauthorized)), .ready, "der letzte Stand bleibt")
    }

    func testAMissingOtherWorkspaceIsNamed() {
        let content = ChatTicketsContent.make(
            tickets: [], currentID: nil, issue: nil, isSupervisor: false,
            resolution: .ready(team: "WM8", workspace: "one", projectPath: "/tmp/demo"), ticketWorkspaces: [],
            states: ["one": .init(standAt: now), "two": .init(error: .unauthorized), "three": .init(standAt: now),
                     "loading": .init(refresh: .loading), "partial": .init(standAt: now, isIncomplete: true)])
        XCTAssertEqual(content.missingWorkspaces, ["loading", "partial", "two"],
                       "auch dort kann ein Ticket dieses Chats liegen")
        XCTAssertEqual(content.refreshTargets, ["one"])
        XCTAssertNil(content.problem)
    }

    /// Das Modell kennt beide Arten; bis Paket 5 liefert die App nur Arbeit.
    func testTheAppOnlyDeliversWorkingTickets() async {
        let tickets = await makeTickets([working(1)])
        XCTAssertEqual(tickets.tickets(of: chat).map(\.relation), [.working])
    }

    // MARK: Öffnen, Merken

    func testOpenInLinearNeverGoesToTheBoard() throws {
        let url = try XCTUnwrap(URL(string: "https://linear.app/demo/issue/ABC-12/titel"))
        for target in LinearLinkTarget.allCases {
            for installed in [true, false] {
                var opened: [URL] = []
                let opener = LinearLinkOpener(
                    target: { target }, appInstalled: { installed }, openURL: { opened.append($0) },
                    openBoard: { _, _, _ in XCTFail("Board bei \(target)"); return true },
                    isAppActive: { true }, waitForDeadline: {}, attempts: LinearLinkAttempts())
                opener.openInLinear(url)
                XCTAssertEqual(opened.count, 1)
            }
        }
    }

    func testTheColumnStateIsTheStartValue() throws {
        let name = "ChatTicketsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(AppPreferences(defaults: defaults).isChatSidePanelOpen, "ab Werk zu")
        AppPreferences(defaults: defaults).isChatSidePanelOpen = true
        XCTAssertTrue(AppPreferences(defaults: defaults).isChatSidePanelOpen)
    }

    // MARK: Nur das Betroffene neu zeichnen

    @Observable
    final class Ticks { var value = 0 }

    /// Wie das Fenster: wertet seinen Body bei jedem Statuswechsel aus.
    private struct Harness: View {
        let ticks: Ticks
        let tickets: ChatTickets
        let environment: ChatTicketsEnvironment
        let chats: [ChatTicketsChat]
        let onWindow: () -> Void
        let onPanel: (ChatSideTab?, Int) -> Void
        let onMark: (UUID) -> Void

        var body: some View {
            let _ = (ticks.value, onWindow())
            VStack {
                ForEach(chats, id: \.id) { chat in
                    ChatTicketMarkView(chatID: chat.id, title: chat.title, tickets: tickets, show: {},
                                       onBody: { onMark(chat.id) })
                        .equatable()
                }
                ChatSidePanel(project: nil, chat: chats[0], tickets: tickets, environment: environment,
                              onOpenPHPStorm: {}, onBody: onPanel)
                    .equatable()
            }
        }
    }

    func testOnlyTheAffectedMarkIsRedrawn() async throws {
        let name = "ChatTicketsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: PreferenceKeys.ticketBoardEnabled)

        let tickets = await makeTickets([working(1), working(2, other)])
        let ticks = Ticks(), windowCount = Counter(), panelCount = Counter()
        let chatCount = Counter(), otherCount = Counter()
        let root = Harness(
            ticks: ticks, tickets: tickets, environment: environment(), chats: [info(chat), info(other)],
            onWindow: { windowCount.value += 1 }, onPanel: { _, _ in panelCount.value += 1 },
            onMark: { [chat] id in (id == chat ? chatCount : otherCount).value += 1 }
        ).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: root)
        let hostWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = host
        defer { hostWindow.contentView = nil; hostWindow.close() }
        func layout() async {
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                await drain()
            }
        }
        func layoutUntil(_ condition: () -> Bool, line: UInt = #line) async {
            for _ in 0..<60 where !condition() { await layout() }
            XCTAssertTrue(condition(), "Bedingung nicht erreicht", line: line)
        }
        await layoutUntil({ chatCount.value > 0 && otherCount.value > 0 })
        // Einmal ohne Änderung: Danach hat jede Ansicht ihren Wert gemerkt.
        tickets.changes.send()
        await layout()
        // Beim ersten Auswerten des Fensters ruft SwiftUI `==` der Spalte noch
        // nicht auf und zeichnet sie einmal neu (gemessen am 30.11.2026), ab
        // dem zweiten vergleicht es. Gezählt wird erst danach.
        let warmUp = windowCount.value
        ticks.value += 1
        await layoutUntil({ windowCount.value > warmUp })
        await layout()

        // Statuswechsel: Das Fenster wertet aus, Marke und Spalte nicht.
        var before = (windowCount.value, panelCount.value, chatCount.value, otherCount.value)
        for _ in 0..<3 {
            let evaluated = windowCount.value
            ticks.value += 1
            await layoutUntil({ windowCount.value > evaluated })
        }
        await layout()
        XCTAssertEqual(panelCount.value, before.1, "Spalte")
        XCTAssertEqual(chatCount.value, before.2)
        XCTAssertEqual(otherCount.value, before.3)

        // Ein Ticket mehr am anderen Chat: Nur dessen Marke zeichnet sich neu.
        before = (windowCount.value, panelCount.value, chatCount.value, otherCount.value)
        await reload(tickets, [working(1), working(2, other), working(3, other)])
        await layoutUntil({ otherCount.value > before.3 })
        await layout()
        XCTAssertEqual(chatCount.value, before.2, "andere Marken nicht")
        XCTAssertEqual(panelCount.value, before.1, "Spalte eines anderen Chats nicht")
        XCTAssertEqual(windowCount.value, before.0, "das Fenster samt Seitenleiste nicht")
    }

    @Observable
    final class Selection { var chat: ChatTicketsChat? }

    private struct PanelHarness: View {
        let selection: Selection
        let tickets: ChatTickets
        let environment: ChatTicketsEnvironment
        let onPanel: (ChatSideTab?, Int) -> Void

        var body: some View {
            ChatSidePanel(project: nil, chat: selection.chat, tickets: tickets, environment: environment,
                          onOpenPHPStorm: {}, onBody: onPanel)
                .equatable()
        }
    }

    /// Im Ticket-Modus oder bei einem Terminal-Tab gibt es keine Reiter. Was
    /// sich dabei ändert, muss beim Zurückkommen sofort stimmen.
    func testComingBackToAChatShowsItsCurrentTab() async throws {
        let name = "ChatTicketsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: PreferenceKeys.ticketBoardEnabled)

        final class Last { var tab: ChatSideTab?; var count = -1 }
        let tickets = await makeTickets([])
        let last = Last(), selection = Selection()
        selection.chat = info(chat)
        let host = NSHostingView(rootView: PanelHarness(
            selection: selection, tickets: tickets, environment: environment(),
            onPanel: { last.tab = $0; last.count = $1 }).defaultAppStorage(defaults))
        let hostWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = host
        defer { hostWindow.contentView = nil; hostWindow.close() }
        func shows(_ tab: ChatSideTab?, _ count: Int, line: UInt = #line) async {
            for _ in 0..<200 where last.tab != tab || last.count != count {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                await drain()
            }
            XCTAssertEqual(last.tab, tab, line: line)
            XCTAssertEqual(last.count, count, line: line)
        }
        await shows(.changes, 0)
        tickets.changes.send()
        selection.chat = nil
        await shows(nil, 0)
        await reload(tickets, [working(1)])
        selection.chat = info(chat)
        await shows(.tickets, 1)

        selection.chat = nil
        await shows(nil, 0)
        tickets.choose(.changes, chatID: chat)
        selection.chat = info(chat)
        await shows(.changes, 1)
        // Der Wert von ganz früher darf einen Wechsel dorthin nicht verschlucken.
        await reload(tickets, [])
        await shows(.changes, 0)
    }

    // MARK: Abstände, Schalter, Breite

    /// Schnelles Klicken auf „Verlauf neu laden“ fragt nicht jedes Mal.
    func testReloadingActivityKeepsAGap() async {
        let tickets = await makeTickets([working(1)])
        source.onComments = { _ in TicketComments(items: [], hasMore: false) }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        model.loadComments()
        await settle { model.commentsLoadedAt != nil }
        XCTAssertTrue(model.commentsWait, "der Knopf zeigt es")
        for _ in 0..<5 { model.loadComments() }
        await drain()
        XCTAssertEqual(source.calls.filter { $0.hasPrefix("comments") }.count, 1)
        now += ChatTicketsLoaded.minimumGap
        tickets.changes.send()
        XCTAssertFalse(model.commentsWait)
        model.loadComments()
        await settle { self.source.calls.filter { $0.hasPrefix("comments") }.count == 2 }
    }

    /// „Aktualisieren“ vergisst frühere Tickets, aber nicht, wann zuletzt gefragt wurde.
    func testRefreshingKeepsTheGapForEarlierTickets() async {
        let tickets = await makeTickets([working(1)])
        source.onLinked = { [unowned self] _ in await MainActor.run { [self.working(9, active: false)] } }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }
        model.loadEarlier()
        await settle { if case .loaded = model.earlier { return true } else { return false } }
        let asked = source.calls.filter { $0 == "linked" }.count

        now += 3
        uptime += 60
        model.refresh()
        XCTAssertEqual(model.earlier, .notLoaded(canAsk: false), "der Knopf zeigt die Sperre")
        model.loadEarlier()
        await drain()
        XCTAssertEqual(source.calls.filter { $0 == "linked" }.count, asked)

        now += ChatTicketsLoaded.minimumGap
        tickets.changes.send()
        XCTAssertEqual(model.earlier, .notLoaded(canAsk: true))
        model.loadEarlier()
        await settle { self.source.calls.filter { $0 == "linked" }.count == asked + 1 }
    }

    /// Nach dem Abstand werden die Knöpfe von selbst wieder frei, ohne dass sonst etwas geschieht.
    func testButtonsFreeThemselvesAfterTheGap() async {
        let tickets = await makeTickets([working(1)])
        let wake = Hold()
        var controlled = self.environment()
        controlled.sleep = { _ in await wake.wait() }
        source.onComments = { _ in TicketComments(items: [], hasMore: false) }
        source.onLinked = { _ in throw TicketSourceError.network("-1009") }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: controlled)
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }

        model.loadComments()
        await settle { model.commentsLoadedAt != nil && wake.count == 1 }
        XCTAssertTrue(model.commentsWait)
        now += ChatTicketsLoaded.minimumGap
        await drain()
        XCTAssertTrue(model.commentsWait, "bis zum Wecken zeichnet niemand neu")
        wake.releaseAll()
        await settle { !model.commentsWait }

        model.loadEarlier()
        await settle { wake.count == 1 }
        guard case .loaded(_, _, .network, false) = model.earlier else { return XCTFail("Sperre fehlt") }
        now += ChatTicketsLoaded.minimumGap
        wake.releaseAll()
        await settle { if case .loaded(_, _, _, true) = model.earlier { return true } else { return false } }
    }

    /// Auch nach „Aktualisieren“ wird „Frühere Tickets anzeigen“ von selbst wieder frei.
    func testShowEarlierTicketsFreesItselfAfterRefreshing() async {
        let tickets = await makeTickets([working(1)])
        let wake = Hold()
        var controlled = self.environment()
        controlled.sleep = { _ in await wake.wait() }
        source.onLinked = { [unowned self] _ in await MainActor.run { [self.working(9, active: false)] } }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: controlled)
        model.show(info(chat))
        await settle { model.content.refreshTargets == ["one"] }
        model.loadEarlier()
        await settle { wake.count == 1 }

        // Das Verzeichnis merkt den Klick nur vor (eigener Mindestabstand), und sein Warten endet im Test
        // nicht. Meldete es sich doch, würde der Knopf ohne Wecken frei: das prüft `before` unten.
        now += 3
        let before = loads
        model.refresh()
        await drain()
        XCTAssertEqual(model.earlier, .notLoaded(canAsk: false))
        now += ChatTicketsLoaded.minimumGap
        await drain()
        XCTAssertEqual(model.earlier, .notLoaded(canAsk: false), "bis zum Wecken zeichnet niemand neu")
        XCTAssertEqual(loads, before, "das Verzeichnis hat nicht abgerufen und sich nicht gemeldet")
        wake.releaseAll()
        await settle { model.earlier == .notLoaded(canAsk: true) }
    }

    /// „Erneut versuchen“ fragt nur, wo es gescheitert ist, und nicht gleich wieder.
    func testRetryingEarlierTicketsAsksOnlyTheFailedWorkspaces() {
        var earlier = ChatTicketsLoaded.Earlier()
        let all = ["one", "two", "three"]
        XCTAssertEqual(ChatTicketsPanelModel.earlierToAsk(earlier, workspaces: all, now: now), all)
        earlier.loadedAt = ["one": now, "two": now]
        earlier.failed = ["two": .network("-1009")]
        earlier.askedAt = ["one": now, "two": now, "three": now]
        XCTAssertEqual(ChatTicketsPanelModel.earlierToAsk(earlier, workspaces: all, now: now + 1), [])
        XCTAssertEqual(ChatTicketsPanelModel.earlierToAsk(earlier, workspaces: all, now: now + ChatTicketsLoaded.minimumGap),
                       ["two", "three"])
        XCTAssertEqual(ChatTicketsPanelModel.earlierToAsk(earlier, workspaces: all, now: now - 3600), ["two", "three"],
                       "eine zurückgestellte Uhr sperrt nicht")
    }

    /// Zeilen früherer Tickets und der Fuß öffnen nur Adressen von Linear.
    func testOnlyLinearAddressesAreOpened() {
        var ticket = TicketFixtures.ticket(9)
        XCTAssertNotNil(ChatTicketsPanelContent.linearURL(ticket))
        ticket.url = "https://example.com/issue/WM8-9"
        XCTAssertNil(ChatTicketsPanelContent.linearURL(ticket), "fremde https-Adresse")
        ticket.url = "http://linear.app/x/issue/WM8-9"
        XCTAssertNil(ChatTicketsPanelContent.linearURL(ticket), "kein https")
        ticket.url = "https://linear.app.evil.com/x/issue/WM8-9"
        XCTAssertNil(ChatTicketsPanelContent.linearURL(ticket), "fremder Host, der mit linear.app beginnt")
        ticket.url = "https://linear.app@evil.com/x/issue/WM8-9"
        XCTAssertNil(ChatTicketsPanelContent.linearURL(ticket), "linear.app nur als Benutzername")
    }

    /// Die Uhrzeit ist die der ältesten gezeigten Antwort.
    func testEarlierTicketsShowTheOldestAnswer() async {
        let tickets = await makeTickets([working(1)])
        var earlier = ChatTicketsLoaded.Earlier()
        earlier.loadedAt = ["one": now - 7200, "gone": now - 99_999]
        tickets.loaded.earlier[chat] = earlier
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        guard case .loaded(_, let at, _, _) = model.earlier else { return XCTFail("nicht geladen") }
        XCTAssertEqual(at, now - 7200, "ein entfernter Workspace zählt nicht")
    }

    /// Der Schalter wirkt app-weit, auch ohne offenes Fenster.
    func testSwitchingOffWithoutAWindowForgetsEverything() async {
        let tickets = await makeTickets([working(1)])
        tickets.index.setVisible(false, window: window)
        tickets.loaded.set(.init(load: .loaded(TicketComments(items: [], hasMore: false)), loadedAt: now), ticketID: "id-1")
        enabled = false
        switches.send()
        XCTAssertTrue(tickets.loaded.activities.isEmpty)
        XCTAssertTrue(tickets.tickets(of: chat).isEmpty)
        XCTAssertTrue(tickets.index.workspaces.isEmpty)
    }

    /// Kommt eine Antwort, wenn schon aus ist, aber noch niemand geleert hat: verwerfen.
    func testAnAnswerAfterSwitchingOffIsNotStored() async {
        let tickets = await makeTickets([working(1)])
        let hold = Hold()
        source.onComments = { _ in await hold.wait(); return TicketComments(items: [], hasMore: false) }
        let model = ChatTicketsPanelModel(tickets: tickets, environment: environment())
        model.show(info(chat))
        model.loadComments()
        await settle { hold.count == 1 }
        enabled = false
        hold.releaseAll()
        await settle { tickets.loaded.activities.isEmpty }
    }

    /// Was der Nutzer gewählt hat, geht beim Neustart mit.
    func testChoicesSurviveAHandover() throws {
        let index = TicketLinkIndex(environment: .init(
            isEnabled: { true }, scopes: { [] }, source: { _ in TicketSourceStub() }, gate: { _ in LinearRateGate() }))
        let before = ChatTickets(index: index, switchChanges: Empty().eraseToAnyPublisher())
        XCTAssertNil(before.handoverState(chatID: chat))
        before.choose(.changes, chatID: chat)
        before.pick("id-7", chatID: chat)
        before.keepIssue(chatID: chat, title: "WM8-1 Ole")
        var manifest = HandoverManifest(chatID: chat.uuidString, kind: "claude", pid: 1, cols: 80, rows: 24,
                                        sendsInterruptOnStop: true)
        manifest.chatTicketsView = before.handoverState(chatID: chat)
        let decoded = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))

        let after = ChatTickets(index: index, switchChanges: Empty().eraseToAnyPublisher())
        after.restore(decoded.chatTicketsView, chatID: chat)
        XCTAssertEqual(after.handoverState(chatID: chat), before.handoverState(chatID: chat))
        XCTAssertEqual(after.tab(of: chat), .changes)

        // Nur den Reiter merken, keine Datei oder Freigabe übergeben.
        before.choose(.files, chatID: chat)
        let fileTab = try XCTUnwrap(before.handoverState(chatID: chat))
        XCTAssertEqual(fileTab.tab, "files")
        after.restore(fileTab, chatID: chat)
        XCTAssertEqual(after.tab(of: chat), .files)

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
        old.removeValue(forKey: "chatTicketsView")
        let legacy = try JSONDecoder().decode(HandoverManifest.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.chatTicketsView, "ein älteres Manifest geht weiter")
    }

    /// Wie viel Platz die Marke bekommt, hängt an der Kachel abzüglich der Zusätze im Kopf.
    func testTheMarkLeavesNarrowTiles() {
        XCTAssertEqual(TicketTileWidth.of(width: 299), .hidden)
        XCTAssertEqual(TicketTileWidth.of(width: 300), .narrow)
        XCTAssertEqual(TicketTileWidth.of(width: 339), .narrow)
        XCTAssertEqual(TicketTileWidth.of(width: 340), .wide)
        let all = TicketTileWidth.reserved(workingCopy: true, noteChevron: true, usageLimit: "Limit bis 14:30")
        XCTAssertEqual(TicketTileWidth.of(width: 400, reserved: all), .hidden, "Arbeitsordner, Pfeil und Limit brauchen Platz")
        let withDate = TicketTileWidth.reserved(workingCopy: false, noteChevron: false,
                                                usageLimit: "Läuft um 28. Sept., 14:30 weiter")
        XCTAssertEqual(TicketTileWidth.of(width: 460, reserved: withDate), .hidden, "mit Datum braucht das Limit mehr")
        func width(_ tile: TicketTileWidth) -> CGFloat {
            let mark = ChatTicketMark(working: ["ABC-12", "ABC-31", "ABC-40"], viewing: 3,
                                      issue: .otherLinked(key: "ABC-12", linked: ["ABC-31"]))
            return NSHostingView(rootView: ChatTicketMarkButton(mark: mark, show: {}).environment(\.ticketTileWidth, tile))
                .fittingSize.width
        }
        XCTAssertEqual(width(.hidden), 0)
        // Ränder, Status-Punkt, Projekt-Symbol, Konto-Kürzel, vier Knöpfe und Abstände: rund 202 pt ohne Marke.
        XCTAssertLessThanOrEqual(202 + width(.narrow) + ChatTicketMarkView.stackSpacing, TicketTileWidth.hiddenBelow)
        XCTAssertLessThanOrEqual(202 + width(.wide) + ChatTicketMarkView.stackSpacing, TicketTileWidth.narrowBelow)
    }

    private struct TileProbe: View {
        @Environment(\.ticketTileWidth) private var tile
        let report: (TicketTileWidth) -> Void
        var body: some View {
            Color.clear.frame(width: 1, height: 1).onAppear { report(tile) }.onChange(of: tile) { _, tile in report(tile) }
        }
    }

    /// Die Nutzungsgrenze wird nie gekürzt: Ihr Platz reicht auch mit Datum, auf Deutsch und Englisch.
    func testTheUsageLimitGetsTheRoomItNeeds() throws {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 9, 28, 14, 30)
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: parts))
        for (locale, phrases) in [("de_DE", ["Läuft um %@ weiter", "Limit bis %@"]),
                                  ("en_US", ["Continues at %@", "Limit until %@"])] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: locale)
            formatter.setLocalizedDateFormatFromTemplate("dMMM jj:mm")
            for (index, phrase) in phrases.enumerated() {
                let text = String(format: phrase, formatter.string(from: date))
                // Der erste Satz („macht weiter“) trägt die Stoppuhr statt der Sanduhr.
                let shown = NSHostingView(rootView: AgentUsageLimitLabel.Content(text: text, continues: index == 0))
                    .fittingSize.width
                let room = TicketTileWidth.usageLimitWidth(text)
                XCTAssertGreaterThanOrEqual(room, shown + 8, text)
                XCTAssertLessThanOrEqual(room, shown + 8 + 12, "\(text): nicht viel mehr als nötig")
            }
        }
    }

    /// Der Messweg selbst: Auch wenn der Kopf überläuft, zählt die Breite der Kachel, und schrumpft sie, folgt die Marke.
    func testTheReaderMeasuresTheTileNotTheOverflowingHead() async {
        final class Seen { var tile: TicketTileWidth? }
        let seen = Seen()
        func root(_ width: CGFloat) -> some View {
            HStack(spacing: 8) {
                Color.clear.frame(width: 360, height: 10)
                TileProbe { seen.tile = $0 }
            }
            .modifier(TicketTileWidthReader())
            .frame(width: width, height: 28)
        }
        let host = NSHostingView(rootView: root(420))
        // Erst breit, damit „versteckt“ bei 240 pt nicht bloß der Startwert ist.
        for (tileWidth, expected) in [(CGFloat(420), TicketTileWidth.wide), (240, .hidden), (320, .narrow), (420, .wide)] {
            seen.tile = nil
            host.rootView = root(tileWidth)
            host.frame = CGRect(x: 0, y: 0, width: tileWidth, height: 28)
            for _ in 0..<40 where seen.tile != expected {
                host.layoutSubtreeIfNeeded()
                await drain()
            }
            XCTAssertEqual(seen.tile, expected, "Kachel \(tileWidth) pt")
        }
    }

    /// Wie in `withTicketMark`: Ohne sichtbare Marke ist der Kopf genau so breit wie ohne sie, und mit
    /// Marke kommt ihre Breite samt einem Abstand dazu.
    func testAnEmptyMarkLeavesNoGap() async throws {
        let name = "ChatTicketsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: PreferenceKeys.ticketBoardEnabled)
        let tickets = await makeTickets([working(1)])
        func width<V: View>(_ view: V) -> CGFloat {
            let host = NSHostingView(rootView: view.defaultAppStorage(defaults))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.width
        }
        let a = Color.red.frame(width: 40, height: 10), b = Color.blue.frame(width: 30, height: 10)
        let bare = width(HStack(spacing: ChatTicketMarkView.stackSpacing) { a; b })
        let without = width(HStack(spacing: ChatTicketMarkView.stackSpacing) {
            HStack(spacing: 0) { a; ChatTicketMarkView(chatID: other, title: "Frage", tickets: tickets, show: {}) }; b
        })
        let hidden = width(HStack(spacing: ChatTicketMarkView.stackSpacing) {
            HStack(spacing: 0) {
                a; ChatTicketMarkView(chatID: chat, title: "Export", tickets: tickets, show: {}).environment(\.ticketTileWidth, .hidden)
            }
            b
        })
        let shown = width(HStack(spacing: ChatTicketMarkView.stackSpacing) {
            HStack(spacing: 0) { a; ChatTicketMarkView(chatID: chat, title: "Export", tickets: tickets, show: {}) }; b
        })
        XCTAssertEqual(without, bare, accuracy: 0.5, "kein Ticket: kein Abstand")
        XCTAssertEqual(hidden, bare, accuracy: 0.5, "zu schmal: kein Abstand")
        XCTAssertGreaterThan(shown, bare + ChatTicketMarkView.stackSpacing, "mit Marke: Marke und ein Abstand")
    }
}
