import XCTest
@testable import WhisperM8

/// WM8-168: viele gespeicherte Ansichten je Team. Reiter sind nur Standard,
/// Favoriten, angeheftete und die gezeigte Ansicht; alles Übrige steht in der
/// durchsuchbaren Auswahl. Angeheftet und zuletzt gezeigt wird lokal gemerkt.
@MainActor
final class TicketViewShelfTests: XCTestCase {
    private func view(_ id: String, _ name: String, team: String? = "BUCH", favorite: Bool = false,
                      shared: Bool = true) -> TicketView {
        TicketView(id: id, name: name, teamKey: team, grouping: .status, ordering: .priority, showsSubIssues: true,
                   url: nil, isFavorite: favorite, isShared: shared)
    }

    /// Katalog wie aus Linear: zwei Favoriten, der Standard als persönliche
    /// „Als Nächstes“, dann viele weitere Ansichten.
    private func catalog(extra: Int = 0) -> TicketViewCatalog {
        var views = [
            view("next", "Als Nächstes: Mira", team: nil, shared: false),
            view("work", "In Arbeit", favorite: true),
            view("wait", "Wartet auf mich", team: nil, favorite: true),
            view("print", "Druckvorbereitung"),
            view("maps", "Karten und Höhenprofile"),
            view("mine", "Meine Prüfungen", team: nil, shared: false),
            view("ship", "Versand", team: "SHOP"),
            view("all", "Alle Teams · offen", team: nil),
        ]
        views += (0..<extra).map { view("x\($0)", "Ansicht \($0)") }
        return TicketViewCatalog(views: views, defaultID: "next")
    }

    // MARK: Reiter

    func testOnlyDefaultFavoritesPinsAndTheShownViewAreTabs() {
        let catalog = catalog(extra: 52)
        XCTAssertEqual(TicketViewShelf.tabs(catalog, pins: TicketViewPins(), active: "next").map(\.id),
                       ["next", "work", "wait"], "60 Ansichten, aber nur drei Reiter")
        let pins = TicketViewPins(pinned: ["maps", "print"], hidden: ["wait"])
        XCTAssertEqual(TicketViewShelf.tabs(catalog, pins: pins, active: "next").map(\.id), ["next", "work", "maps", "print"],
                       "angeheftete in der Reihenfolge des Anheftens, gelöster Favorit fehlt")
        XCTAssertEqual(TicketViewShelf.tabs(catalog, pins: pins, active: "x7").map(\.id).last, "x7",
                       "die gezeigte Ansicht steht vorübergehend am Ende")
        XCTAssertTrue(TicketViewShelf.isTemporary("x7", catalog: catalog, pins: pins))
        XCTAssertFalse(TicketViewShelf.isTemporary("maps", catalog: catalog, pins: pins))
    }

    func testTabsWithZeroAndOneView() {
        XCTAssertTrue(TicketViewShelf.tabs(.empty, pins: TicketViewPins(), active: nil).isEmpty)
        let one = TicketViewCatalog(views: [view("a", "Alle offenen", favorite: true)], defaultID: "a")
        XCTAssertEqual(TicketViewShelf.tabs(one, pins: TicketViewPins(), active: "a").map(\.id), ["a"])
        XCTAssertTrue(TicketViewShelf.sections(.empty, pins: TicketViewPins(), team: "BUCH").isEmpty)
    }

    func testPinningAndUnpinning() {
        let catalog = catalog()
        var pins = TicketViewShelf.toggle("print", catalog: catalog, pins: TicketViewPins())
        XCTAssertEqual(pins.pinned, ["print"])
        pins = TicketViewShelf.toggle("work", catalog: catalog, pins: pins)
        XCTAssertEqual(pins.hidden, ["work"], "ein Favorit wird aus der Zeile genommen, nicht in Linear geändert")
        pins = TicketViewShelf.toggle("work", catalog: catalog, pins: pins)
        XCTAssertTrue(pins.hidden.isEmpty)
        pins = TicketViewShelf.toggle("print", catalog: catalog, pins: pins)
        XCTAssertTrue(pins.pinned.isEmpty)
        XCTAssertEqual(TicketViewShelf.toggle("next", catalog: catalog, pins: pins), pins, "der Standard bleibt Reiter")
        XCTAssertEqual(TicketViewShelf.toggle("weg", catalog: catalog, pins: pins), pins)
    }

    // MARK: Suche und Gruppen

    func testSearchIgnoresCaseAndAccentsAndNeedsEveryWord() {
        let maps = view("maps", "Karten und Höhenprofile")
        XCTAssertTrue(TicketViewShelf.matches(maps, query: ""))
        XCTAssertTrue(TicketViewShelf.matches(maps, query: "hohen"))
        XCTAssertTrue(TicketViewShelf.matches(maps, query: "KARTEN profile"))
        XCTAssertTrue(TicketViewShelf.matches(maps, query: "buch karten"), "Teamkürzel zählt mit")
        XCTAssertFalse(TicketViewShelf.matches(maps, query: "karten versand"))
    }

    func testSectionsGroupByTabsTeamPersonalWorkspaceAndOtherTeams() {
        let sections = TicketViewShelf.sections(catalog(), pins: TicketViewPins(pinned: ["maps"]), team: "BUCH")
        XCTAssertEqual(sections.map(\.kind), [.tabs, .team("BUCH"), .personal, .workspace, .otherTeams])
        XCTAssertEqual(sections[0].views.map(\.id), ["next", "work", "wait", "maps"])
        XCTAssertEqual(sections[1].views.map(\.id), ["print"])
        XCTAssertEqual(sections[2].views.map(\.id), ["mine"])
        XCTAssertEqual(sections[3].views.map(\.id), ["all"])
        XCTAssertEqual(sections[4].views.map(\.id), ["ship"])
        XCTAssertEqual(TicketViewShelf.rows(sections).count, 8, "jede Ansicht genau einmal")

        let found = TicketViewShelf.sections(catalog(), pins: TicketViewPins(), team: "BUCH", query: "druck")
        XCTAssertEqual(found.map(\.kind), [.team("BUCH")], "leere Abschnitte fallen weg")
        XCTAssertTrue(TicketViewShelf.sections(catalog(), pins: TicketViewPins(), team: "BUCH", query: "gibtsnicht").isEmpty)
    }

    // MARK: Auswahl im Modell

    private func model(_ catalog: TicketViewCatalog) -> TicketBoardViewModel {
        let board = TicketBoardBuilder.build(snapshot: TicketFixtures.snapshot([TicketFixtures.ticket(1)]), chats: [],
                                             projectPath: nil)
        let model = TicketBoardViewModel(model: board, documents: .immediate)
        model.setViews(catalog, active: catalog.defaultID, isLoading: false, team: "BUCH")
        return model
    }

    func testKeyboardInThePickerSearchesMovesAndChooses() {
        let model = model(catalog(extra: 52))
        var asked: [String] = []
        model.onSelectView = { asked.append($0) }
        XCTAssertTrue(model.hasViewPicker)
        model.openViewPicker()
        XCTAssertTrue(model.isViewPickerOpen)
        XCTAssertEqual(model.viewPickerRows[model.viewPickerMarked].id, "next", "Markierung auf der gezeigten Ansicht")
        model.setViewPickerQuery("höhen")
        XCTAssertEqual(model.viewPickerRows.map(\.id), ["maps"])
        model.moveViewPickerMark(5)
        XCTAssertEqual(model.viewPickerMarked, 0, "ohne Umlauf, nie hinter den letzten Treffer")
        XCTAssertTrue(model.chooseMarkedView())
        XCTAssertEqual(asked, ["maps"])
        XCTAssertEqual(model.activeViewID, "maps")
        XCTAssertFalse(model.isViewPickerOpen, "Return zeigt die Ansicht und schließt")
        XCTAssertTrue(model.isActiveViewTemporary)
        XCTAssertEqual(model.tabs.shown.last?.id, "maps")
    }

    func testEscapeClearsTheSearchFirstThenCloses() {
        let model = model(catalog())
        model.openViewPicker()
        model.setViewPickerQuery("x")
        model.cancelViewPicker()
        XCTAssertTrue(model.isViewPickerOpen)
        XCTAssertEqual(model.viewPickerQuery, "")
        model.cancelViewPicker()
        XCTAssertFalse(model.isViewPickerOpen)
    }

    func testPickerStillOpensToUnpinWhenAllTabsFit() {
        let model = model(TicketViewCatalog(views: [view("next", "Standard"), view("maps", "Karten")], defaultID: "next"))
        model.setTabsWidth(850)
        model.openViewPicker()
        model.togglePin("maps")
        XCTAssertTrue(model.tabs.more.isEmpty)
        XCTAssertTrue(model.hasViewPicker)
        model.togglePin("maps")
        XCTAssertEqual(model.tabs.shown.map(\.id), ["next"])
    }

    func testPinningFromThePickerIsReportedAndKeepsTheMark() {
        let model = model(catalog())
        var saved: [TicketViewPins] = []
        model.onPinsChange = { saved.append($0) }
        model.openViewPicker()
        model.togglePin("print")
        XCTAssertEqual(saved, [TicketViewPins(pinned: ["print"])])
        XCTAssertEqual(model.tabs.shown.map(\.id), ["next", "work", "wait", "print"])
        XCTAssertTrue(model.isViewPickerOpen, "Anheften lässt die Auswahl offen")
        model.togglePin("next")
        XCTAssertEqual(saved.count, 1, "der Standard lässt sich nicht lösen")
    }

    /// Ein Mausklick räumt die Auswahl des Controllers, eine mit der Maus
    /// geöffnete bleibt offen (der Klick kann ihr gelten).
    func testMouseClickKeepsAMouseOpenedPicker() {
        let model = model(catalog())
        model.openViewPicker()
        TicketBoardControllers.leaveHeaders([model])
        XCTAssertTrue(model.isViewPickerOpen)
        model.closeViewPicker()
        model.openViewPickerByController()
        XCTAssertNotNil(model.morePickerIndex)
        TicketBoardControllers.leaveHeaders([model])
        XCTAssertNil(model.morePickerIndex, "der Controller führt nicht mehr")
    }

    func testWithoutFavoritesTheTeamListRemainsReachable() {
        let model = model(TicketViewCatalog(views: [view("print", "Druck")], defaultID: nil))
        XCTAssertEqual(model.activeViewID, TicketViewCatalog.openTeamID)
        model.selectView("print")
        XCTAssertEqual(model.activeView?.id, "print")
        XCTAssertTrue(model.tabs.shown.contains { $0.id == TicketViewCatalog.openTeamID })
        model.selectView(TicketViewCatalog.openTeamID)
        XCTAssertNil(model.activeView)
        XCTAssertEqual(model.activeViewID, TicketViewCatalog.openTeamID)
    }

    func testChangingProjectClearsViewSearchAndFocus() {
        let model = model(catalog())
        model.openViewPickerByController()
        model.setViewPickerQuery("Druck")
        model.reset()
        XCTAssertFalse(model.isViewPickerOpen)
        XCTAssertTrue(model.viewPickerQuery.isEmpty)
        XCTAssertNil(model.morePickerIndex)
    }

    func testExampleDirectoryAndBoardUseTheSameTeams() {
        let home = URL(fileURLWithPath: "/demo")
        let projects = RegieExample.teams.keys.map {
            TicketTeamDirectory.Project(id: UUID(), path: home.appendingPathComponent($0).path, name: $0, colorHex: "000000")
        }
        let directory = TicketTeamDirectory.resolve(config: RegieTicketSource.config(home: home), projects: projects)
        XCTAssertEqual(directory.teams.count, 2)
        for project in projects { XCTAssertEqual(directory.teamByProjectID[project.id], RegieExample.teams[project.name]) }
    }

    // MARK: Merken

    func testMemorySeparatesPinsAndLastViewByWorkspaceAndTeam() throws {
        let suite = "TicketViewShelfTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = TicketViewMemory(defaults: defaults)
        memory.setPins(TicketViewPins(pinned: ["maps"]), workspace: "regie", team: "BUCH")
        memory.setLastView("maps", workspace: "regie", team: "BUCH")
        memory.setLastView("ship", workspace: "regie", team: "SHOP")

        memory.setPins(TicketViewPins(hidden: ["wait"]), workspace: "regie", team: "SHOP")
        let again = TicketViewMemory(defaults: defaults)
        XCTAssertEqual(again.pins(workspace: "regie", team: "SHOP"), TicketViewPins(hidden: ["wait"]))
        XCTAssertEqual(again.pins(workspace: "regie", team: "BUCH").pinned, ["maps"])
        XCTAssertEqual(again.pins(workspace: "anderer", team: "BUCH"), TicketViewPins())
        XCTAssertEqual(again.lastView(workspace: "regie", team: "BUCH"), "maps")
        XCTAssertEqual(again.lastView(workspace: "regie", team: "SHOP"), "ship")
        XCTAssertNil(again.lastView(workspace: "anderer", team: "BUCH"))
        XCTAssertNil(TicketViewMemory(defaults: nil).lastView(workspace: "regie", team: "BUCH"), "ohne Defaults nichts gespeichert")
    }

    /// Das Board öffnet die zuletzt gezeigte Ansicht des Teams; fehlt sie im
    /// Katalog, gilt der Standard. Ein Reiterwechsel wird gemerkt.
    func testBoardOpensTheRememberedViewOfTheTeam() async {
        let memory = TicketViewMemory(defaults: nil)
        memory.setLastView("print", workspace: "regie", team: "BUCH")
        memory.setPins(TicketViewPins(pinned: ["maps"]), workspace: "regie", team: "BUCH")
        let source = TicketSourceStub()
        let catalog = catalog()
        source.onBoard = { _ in TicketFixtures.snapshot([TicketFixtures.ticket(1)], at: 100) }
        source.onViews = { catalog }
        let environment = TicketBoardEnvironment(
            resolve: { _ in .ready(team: "BUCH", workspace: "regie", projectPath: "/demo/nordgrat") },
            makeStore: { _ in TicketBoardStore(source: source, interval: .seconds(3600), sleep: { _ in try await Task.sleep(for: .seconds(3600)) }) },
            chats: { [] }, chatsSettle: {}, commentsSettle: {}, documents: .immediate, viewMemory: memory)
        let controller = TicketBoardController(environment: environment)
        await controller.show(projectPath: "/demo/nordgrat", projectName: "Nordgrat")
        for _ in 0..<2_000 where controller.viewModel.activeViewID != "print" { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.viewModel.activeViewID, "print")
        XCTAssertEqual(controller.viewModel.viewPins.pinned, ["maps"])
        controller.viewModel.selectView("maps")
        XCTAssertEqual(memory.lastView(workspace: "regie", team: "BUCH"), "maps")
        controller.viewModel.togglePin("print")
        XCTAssertEqual(memory.pins(workspace: "regie", team: "BUCH").pinned, ["maps", "print"])
        controller.hide()
    }
}
