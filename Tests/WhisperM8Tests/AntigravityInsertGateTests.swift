import XCTest
@testable import WhisperM8

/// WM8-142, Befunde M2 und M3: Abläufe mit echtem Controller und echtem
/// Prozess. Der Prozess schreibt jedes Byte, das im PTY ankommt, in eine Datei;
/// den Bildschirm zeichnet der Test.
@MainActor
final class AntigravityInsertGateTests: XCTestCase {
    private typealias Fixture = AntigravityScreenFixture
    private typealias C = AgentTerminalController
    private var directory: URL!
    private var controllers: [AgentTerminalController] = []

    private var withheldHandler: ((UUID) -> Void)?

    override func setUp() async throws {
        // Geteilter Hinweis der App; in Tests keiner.
        withheldHandler = C.onDelayedEnterWithheld
        C.onDelayedEnterWithheld = nil
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agy-insert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for controller in controllers {
            C.pendingEnterSince[controller.sessionID] = nil
            controller.terminate()
        }
        controllers = []
        C.onDelayedEnterWithheld = withheldHandler
        try? FileManager.default.removeItem(at: directory)
    }

    private struct Tab {
        var controller: AgentTerminalController
        var received: URL
        var bytes: [UInt8] { (try? Data(contentsOf: received)).map { [UInt8]($0) } ?? [] }
        func count(_ byte: UInt8) -> Int { bytes.filter { $0 == byte }.count }
    }

    private func makeTab(profile: TerminalKeyboardProfile = .antigravityChat) async throws -> Tab {
        let name = UUID().uuidString
        let received = directory.appendingPathComponent(name)
        let ready = directory.appendingPathComponent(name + ".ready")
        let controller = C(
            sessionID: UUID(),
            command: AgentLaunchCommand(
                executablePath: "/bin/sh",
                arguments: ["-c", "stty raw -echo; : > '\(ready.path)'; exec cat > '\(received.path)'"],
                workingDirectory: NSTemporaryDirectory(), keyboardProfile: profile),
            onLaunched: {}, onTerminated: { _ in })
        controller.antigravityStatusBlock = { nil }
        controller.antigravityRests = { true }
        controllers.append(controller)
        controller.start()
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: ready.path), Date() < deadline { await pause(0.02) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path), "Prozess läuft")
        return Tab(controller: controller, received: received)
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Wartet, bis der Bildschirm wieder als verlässlich gilt.
    private func settle(_ tab: Tab) async {
        let marks = tab.controller.antigravityMarks
        await wait { marks.userInput.isQuiet && marks.userInputBesidesEditing.isQuiet && marks.appInsert.isQuiet }
    }

    private func wait(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { await pause(0.02) }
    }

    /// Schickt zuletzt ein eigenes Byte und wartet darauf: Alles davor ist dann
    /// in der Datei. Für „es kam nichts“ ohne feste Pausen.
    private func flushed(_ tab: Tab) async -> [UInt8] {
        tab.controller.terminal.send([0x00])
        await wait { tab.bytes.last == 0x00 }
        XCTAssertEqual(tab.bytes.last, 0x00, "Kontroll-Byte kam an")
        return tab.bytes.filter { $0 != 0x00 }
    }

    private func draw(_ screen: Fixture.Screen, in tab: Tab) {
        let terminal = tab.controller.terminal
        terminal.getTerminal().resize(cols: screen.cols, rows: 40)
        var text = "\u{1B}[?25l\u{1B}[2J"
        for (row, line) in screen.lines.enumerated() { text += "\u{1B}[\(row + 1);1H\(line)" }
        text += "\u{1B}[\(screen.cursor.row + 1);\(screen.cursor.col + 1)H\u{1B}[?25h"
        terminal.feed(text: text)
        tab.controller.scrollHistoryToBottom()
    }

    /// Der Text, dessen Ende `Fixture.mediumCutOff` unter „↑ 3 more lines“ zeigt.
    private var longText: String {
        var text = "", index = 0
        while text.count < 700 { text += "wort\(index) "; index += 1 }
        return String(text.prefix(700)).trimmingCharacters(in: .whitespaces) + "."
    }

    private func outcome(_ tab: Tab) async -> AntigravityEnterCheck.Outcome {
        await C.antigravityEnterOutcome(C.currentAntigravityPaste(tab.controller.sessionID))
    }

    // MARK: M2

    /// Gegenprobe: Ein einzelner Text im abgeschnittenen Feld bekommt sein Enter.
    /// Ohne sie wären die Tests darunter auch grün, wenn nie eins ginge.
    func testSingleTextInACutOffFieldGetsItsEnter() async throws {
        let tab = try await makeTab()
        draw(Fixture.mediumEmpty, in: tab)
        XCTAssertNil(tab.controller.antigravityTextBlock())
        tab.controller.sendPrompt(longText, submit: true)
        draw(Fixture.mediumCutOff, in: tab)
        guard case .sent = await outcome(tab) else { return XCTFail("kein Enter") }
        XCTAssertNil(tab.controller.antigravityMarks.enterOutstanding)
        let bytes = await flushed(tab)
        XCTAssertEqual(bytes.filter { $0 == 0x0D }.count, 1)
    }

    /// Der Ablauf aus dem Befund: A ist eingefügt, aber noch nicht gezeichnet.
    /// Das Feld sieht leer aus, trotzdem darf B nicht hinein.
    func testSecondTextIsRefusedWhileTheFirstIsNotVisibleYet() async throws {
        for submit in [false, true] {
            let tab = try await makeTab()
            draw(Fixture.mediumEmpty, in: tab)
            XCTAssertNil(tab.controller.antigravityTextBlock())
            tab.controller.sendPrompt("Text A", submit: submit)
            XCTAssertEqual(tab.controller.antigravityInputScreen(), .empty, "noch nicht gezeichnet")
            XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertPending))
            XCTAssertFalse(tab.controller.sendUserText("Text B"), "auch der Bericht und abgelegte Dateien")
            if submit {
                // Nach der kurzen Frist sperrt weiter das ausstehende Enter.
                await settle(tab)
                XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertPending))
                // Auch wenn die 5 s der allgemeinen Prüfung um sind (Hänger, Schlaf).
                C.pendingEnterSince[tab.controller.sessionID] = nil
                XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertPending))
            }
            let bytes = await flushed(tab)
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("Text B"))
            XCTAssertFalse(bytes.contains(0x0D))
        }
    }

    /// Die Frist nach einem Text ohne Enter läuft ab; dann gilt der Bildschirm.
    func testWithoutEnterTheScreenDecidesAfterTheWait() async throws {
        let tab = try await makeTab()
        draw(Fixture.empty, in: tab)
        XCTAssertTrue(tab.controller.sendUserText("entwurf eins"))
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertPending))
        draw(Fixture.draft, in: tab)
        await settle(tab)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.draft))
        draw(Fixture.empty, in: tab)
        XCTAssertNil(tab.controller.antigravityTextBlock())
    }

    /// agy hängt: Der Text ist nach der Frist noch nicht zu sehen und kann
    /// später kommen. Gesperrt, bis er da war oder der Nutzer im Tab war.
    func testUnseenTextKeepsTheFieldLocked() async throws {
        let tab = try await makeTab()
        draw(Fixture.empty, in: tab)
        XCTAssertTrue(tab.controller.sendUserText("entwurf eins"))
        await settle(tab)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertUnseen))
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityWait(.insertUnseen), .hold, "mit Pille")
        tab.controller.noteAntigravityUserInput()
        await settle(tab)
        XCTAssertNil(tab.controller.antigravityTextBlock())
    }

    /// Der Main Thread hängt länger als die Frist. Ein Auftrag, der davor
    /// eingereiht war, läuft vor agys Ausgabe und muss die Sperre noch sehen.
    func testQuietOutlastsABlockedMainThread() async throws {
        let tab = try await makeTab()
        draw(Fixture.mediumEmpty, in: tab)
        tab.controller.sendPrompt("Text A", submit: false)
        // Die zweite Sperre allein trüge diesen Test sonst auch.
        tab.controller.antigravityMarks.insertUnseen = false
        var seen: DictationChatState?
        var overlapped = false
        let ran = expectation(description: "eingereihter Auftrag")
        DispatchQueue.main.async {
            seen = tab.controller.antigravityTextBlock()
            tab.controller.noteAntigravityInsert()
            overlapped = tab.controller.antigravityMarks.insertOverlapped
            ran.fulfill()
        }
        Thread.sleep(forTimeInterval: C.antigravityQuietSeconds + 0.3)
        await fulfillment(of: [ran], timeout: 5)
        XCTAssertEqual(seen, .fieldNotFree(.insertPending))
        XCTAssertTrue(overlapped, "auch die zweite Sicherung")
    }

    /// Cmd+V der App: Die Marke steht schon vor der Zustellung, danach meldet
    /// sich die Ansicht selbst (auch Bearbeiten > Einfügen).
    func testPasteOfTheAppAndOfTheMenuAreNoted() async throws {
        let tab = try await makeTab()
        draw(Fixture.empty, in: tab)
        tab.controller.noteAntigravityInsert(viaPasteKey: true)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertPending))
        await settle(tab)
        XCTAssertNil(tab.controller.antigravityTextBlock(), "kam es woanders an, bleibt nichts gesperrt")
        tab.controller.terminal.onPaste?(false)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.recentInput))
        await settle(tab)
        XCTAssertNil(tab.controller.antigravityTextBlock(), "nur ein Bild: nichts zu erwarten")

        // Mit Text: agy hängt, das Feld bleibt leer. Der Tastenmonitor läuft
        // vor `paste:` und darf die Sperre nicht aufheben.
        tab.controller.noteAntigravityUserInput()
        tab.controller.terminal.onPaste?(true)
        await settle(tab)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertUnseen))
        // Esc der App (`chats interrupt`) hebt sie auch nicht auf.
        tab.controller.sendInterrupt()
        await settle(tab)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.insertUnseen))
        draw(Fixture.draft, in: tab)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.draft))
        draw(Fixture.empty, in: tab)
        XCTAssertNil(tab.controller.antigravityTextBlock(), "war zu sehen")

        let other = NSView()
        let terminals = [AntigravityPasteGuard.Terminal(view: tab.controller.terminal, sessionID: tab.controller.sessionID,
                                                        profile: .antigravityChat),
                         .init(view: other, sessionID: UUID(), profile: .claudeCodeChat)]
        XCTAssertEqual(AntigravityPasteGuard.antigravityChats(responders: [tab.controller.terminal, other],
                                                              terminals: terminals), [tab.controller.sessionID])
    }

    /// Die echte Ansicht meldet, ob agy den Cursor versteckt hat.
    func testTheRealViewReportsTheCursor() async throws {
        let tab = try await makeTab()
        draw(Fixture.empty, in: tab)
        XCTAssertEqual(tab.controller.antigravityInputScreen(), .empty)
        tab.controller.terminal.feed(text: "\u{1B}[?25l")
        XCTAssertEqual(tab.controller.antigravityInputScreen(), .redrawing)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.redrawing))
        // Dauerhaft versteckt: mit Grund und Pille, nicht still jede Sekunde.
        let long = ContinuousClock.now.advanced(by: .seconds(-C.antigravityRedrawingLimit))
        tab.controller.antigravityMarks.redrawing = (since: long, last: long)
        XCTAssertEqual(tab.controller.antigravityTextBlock(), .fieldNotFree(.redrawing), "zwei einzelne Ablesungen, keine Folge")
        tab.controller.antigravityMarks.redrawing = (since: long, last: .now)
        guard case .fieldNotFree(.layoutUnknown)? = tab.controller.antigravityTextBlock() else { return XCTFail("bleibt still") }
        tab.controller.terminal.feed(text: "\u{1B}[?25h")
        XCTAssertNil(tab.controller.antigravityTextBlock())
        XCTAssertNil(tab.controller.antigravityMarks.redrawing)
        // Ein Soft-Reset zeigt den Cursor wieder.
        tab.controller.terminal.feed(text: "\u{1B}[?25l\u{1B}[!p")
        XCTAssertFalse(tab.controller.terminal.programHidCursor)
    }

    /// Zweite Sicherung: Kommt B an der Textprüfung vorbei, zeigt das
    /// abgeschnittene Feld genau das Ende von B. Trotzdem geht kein Enter.
    func testTwoTextsInACutOffFieldNeverGetAnEnter() async throws {
        for firstSubmits in [false, true] {
            let tab = try await makeTab()
            draw(Fixture.mediumEmpty, in: tab)
            tab.controller.sendPrompt("Text A", submit: firstSubmits)
            tab.controller.sendPrompt(longText, submit: true)
            draw(Fixture.mediumCutOff, in: tab)
            guard case .text(let field) = tab.controller.antigravityInputScreen() else { return XCTFail("kein Feld") }
            XCTAssertTrue(AntigravityInputScreen.shows(longText, in: field), "genau die Lücke: Nur das Ende ist zu sehen")
            let result = await outcome(tab)
            XCTAssertEqual(result, .withheld(.touched))
            let bytes = await flushed(tab)
            let text = String(decoding: bytes, as: UTF8.self)
            XCTAssertTrue(text.contains("Text A") && text.contains("wort0"), "beide Texte kamen an")
            XCTAssertFalse(bytes.contains(0x0D))
        }
    }

    // MARK: M3

    func testClearingNeedsAFreeField() async throws {
        let tab = try await makeTab()
        for screen in [Fixture.model, Fixture.skills, Fixture.question, Fixture.permission, Fixture.suggestions,
                       Fixture.working] {
            draw(screen, in: tab)
            XCTAssertFalse(tab.controller.clearInputFromController())
        }
        draw(Fixture.draft, in: tab)
        tab.controller.antigravityRests = { false }
        XCTAssertFalse(tab.controller.clearInputFromController(), "offene Frage sieht aus wie Arbeit")
        let before = await flushed(tab)
        XCTAssertEqual(before, [])

        tab.controller.antigravityRests = { true }
        XCTAssertTrue(tab.controller.clearInputFromController())
        XCTAssertEqual(tab.controller.antigravityFieldProblem(), .recentInput, "kein Text der App zwischen die Stöße")
        await wait { tab.count(0x15) >= 128 }
        let after = await flushed(tab)
        XCTAssertEqual(after.filter { $0 == 0x05 }.count, 1)
        XCTAssertEqual(after.filter { $0 == 0x15 }.count, 128)
    }

    /// Geht ein Dialog auf, bevor alle Stöße draußen sind, entfällt der Rest.
    func testClearingStopsWhenADialogOpens() async throws {
        let tab = try await makeTab()
        draw(Fixture.draft, in: tab)
        XCTAssertTrue(tab.controller.clearInputFromController())
        draw(Fixture.model, in: tab)
        await settle(tab)  // die acht Stöße enden nach rund 0,1 s
        let bytes = await flushed(tab)
        XCTAssertEqual(bytes, [])
    }

    func testEditingKeysNeedTheFieldAndMayRepeat() async throws {
        let tab = try await makeTab()
        draw(Fixture.model, in: tab)
        for key in C.antigravityEditingKeys { XCTAssertFalse(tab.controller.sendKey(key), "\(key)") }
        draw(Fixture.draft, in: tab)
        for _ in 0..<3 { XCTAssertTrue(tab.controller.sendKey(.backspace)) }
        XCTAssertFalse(tab.controller.antigravityAcceptsKeys(for: .enter), "Enter wartet auf das neue Bild")
        await settle(tab)
        XCTAssertTrue(tab.controller.antigravityAcceptsKeys(for: .enter))
        // Taste oder Klick des Nutzers: Der Dialog ist vielleicht noch nicht gezeichnet.
        tab.controller.noteAntigravityUserInput()
        XCTAssertFalse(tab.controller.sendKey(.backspace))
        XCTAssertFalse(tab.controller.antigravityAcceptsKeys(for: .enter))
        let bytes = await flushed(tab)
        XCTAssertEqual(bytes, [0x7F, 0x7F, 0x7F])
    }

    func testArrowsTabAndEscapeStayFree() async throws {
        let tab = try await makeTab()
        draw(Fixture.model, in: tab)
        tab.controller.antigravityRests = { false }
        for key in [TerminalControlKey.up, .down, .left, .right, .tab, .escape] {
            XCTAssertTrue(tab.controller.sendKey(key), "\(key)")
        }
    }

    func testOtherChatTypesAreUnchanged() async throws {
        for profile in [TerminalKeyboardProfile.claudeCodeChat, .codexChat, .plainShell] {
            let tab = try await makeTab(profile: profile)
            tab.controller.antigravityRests = { XCTFail("nur für agy"); return false }
            XCTAssertTrue(tab.controller.sendKey(.backspace))
            XCTAssertTrue(tab.controller.clearInputFromController())
            tab.controller.terminal.onPaste?(true)
            XCTAssertTrue(tab.controller.sendUserText("Text"))
            XCTAssertNil(tab.controller.antigravityTextBlock())
            XCTAssertNil(tab.controller.antigravityMarks.userInput.lastAt)
            XCTAssertNil(tab.controller.antigravityMarks.appInsert.lastAt)
            XCTAssertFalse(tab.controller.antigravityMarks.insertUnseen)
        }
    }

    // MARK: Reihenfolge

    /// Der Blick aufs Feld kommt vor dem Einfügen. Ein Umbau, der das
    /// vertauscht, fiele in keinem Verhaltenstest auf.
    func testFieldIsCheckedBeforeTheTextIsSent() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WhisperM8/Services/AgentChats")
        for name in ["AgentControlRequestHandler+Send.swift", "AgentPromptQueueDelivery.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            let sends = source.components(separatedBy: "controller.sendPrompt(")
            XCTAssertEqual(sends.count, 2, "\(name): genau ein Einfügen, sonst diesen Test erweitern")
            XCTAssertTrue(sends[0].contains("controller.antigravityFieldProblem()"), name)
        }
    }
}
