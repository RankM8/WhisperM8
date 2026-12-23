import XCTest
@testable import WhisperM8

/// „Im Chat nennen“ setzt nur Namen ins Eingabefeld und schreibt nie in eine offene Rückfrage.
@MainActor final class ChatFileMentionTests: XCTestCase {
    private let chat = UUID()
    private let files = ["Bild 1.png", "Plan.md"].map {
        ChatFileShelf.Entry(id: UUID(), path: "/Beispiel/geheim/" + $0, date: Date(), stamp: .init(stat()), digest: Data(), copy: nil,
                            earlierCopy: $0 == "Plan.md")
    }

    private func mention(_ refusal: ChatFileMention.Block? = nil, hasText: Bool = false,
                         writes: Bool = true) -> (ChatFileMention, () -> [String]) {
        final class Log { var texts: [String] = [] }
        let log = Log()
        return (ChatFileMention(refusal: { _ in refusal }, fieldHasText: { _ in hasText },
                                insert: { [chat] text, id in XCTAssertEqual(id, chat); log.texts.append(text); return writes }),
                { log.texts })
    }

    func testOnlyNamesInOneLineWithoutPathOrSend() {
        let (say, log) = mention()
        XCTAssertEqual(say(files, chat: chat, title: "Ole · Titelbild"), .inserted)
        XCTAssertEqual(log().count, 1)
        let text = log()[0]
        XCTAssertTrue(text.contains("Bild 1.png") && text.contains("Plan.md"))
        XCTAssertFalse(text.contains("/")); XCTAssertFalse(text.contains("geheim"))
        XCTAssertFalse(text.contains(where: \.isNewline), "Ein Umbruch könnte absenden")
        XCTAssertTrue(text.hasSuffix(" "))
    }

    func testAppendsWithSpaceToExistingDraft() {
        let (say, log) = mention(hasText: true)
        _ = say(files, chat: chat, title: "Ole")
        XCTAssertTrue(log()[0].hasPrefix(" "))
    }

    func testQuestionApprovalMenuLimitAndStoppedChatGetNothing() {
        for refusal in [ChatFileMention.Block.board(.awaitingInput), .board(.viewOpen), .board(.starting), .board(.usageLimited),
                        .board(.notRunning), .board(.stillWorking), .board(.inputUncertain), .delivering, .menuOpen] {
            let (say, log) = mention(refusal)
            guard case .refused(let message) = say(files, chat: chat, title: "Ole · Titelbild") else { return XCTFail("\(refusal)") }
            XCTAssertTrue(log().isEmpty, "\(refusal)")
            XCTAssertTrue(message.contains("Ole"), message)
        }
    }

    func testFailedWriteAndEmptySelectionAreReported() {
        let (say, _) = mention(writes: false)
        XCTAssertNotEqual(say(files, chat: chat, title: "Ole"), .inserted)
        let (none, log) = mention()
        XCTAssertNotEqual(none([], chat: chat, title: "Ole"), .inserted)
        XCTAssertTrue(log().isEmpty)
    }

    /// Der echte Weg prüft den Zustand mit denselben Regeln wie „→ Jarvis“.
    func testLivePathUsesTheSharedGuard() {
        let inputs = BoardChatInputs.shared
        let old = (inputs.chatState, inputs.approvalPending, inputs.insert, inputs.fieldVisibility)
        defer { (inputs.chatState, inputs.approvalPending, inputs.insert, inputs.fieldVisibility) = old }
        var written = 0, state = DictationChatState.ready, approval = false
        inputs.chatState = { _ in state }; inputs.approvalPending = { _ in approval }
        inputs.insert = { _, _ in written += 1; return true }; inputs.fieldVisibility = { _ in .empty }
        XCTAssertEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        approval = true
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        approval = false; state = .questionAcceptsText
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        state = .viewOpen
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        XCTAssertEqual(written, 1)
    }

    // MARK: Echte Sperren an einem echten Terminal

    /// Ein laufendes Terminal mit gezeichnetem Bildschirm. Der gemeldete Status hinkt
    /// absichtlich hinterher: Er sagt „arbeitet“, egal was unten steht.
    private func screen(_ bottom: String, _ body: (QueueFlowFixture, ChatFileMention, () -> Int) throws -> Void) throws {
        let fixture = try QueueFlowFixture()
        defer { fixture.tearDown() }
        fixture.draw(bottom: bottom.replacingOccurrences(of: "\n", with: "\r\n"))
        final class Log { var count = 0 }
        let log = Log(), inputs = BoardChatInputs(), controller = fixture.controller
        inputs.chatState = { _ in .ready }
        inputs.approvalPending = { _ in
            DelayedEnterGuard.approvalPending(status: .working, lifecycle: nil, screen: controller.sendCheckScreen().snapshot)
        }
        inputs.fieldVisibility = { _ in .unknown }; inputs.hasUnsentInput = { _ in false }
        inputs.insert = { _, _ in log.count += 1; return true }
        let say = ChatFileMention.make(inputs: inputs, controller: { $0 == fixture.sessionID ? controller : nil }, status: { _ in .working })
        try body(fixture, say, { log.count })
    }
    private let rule = String(repeating: "─", count: 100)
    private var field: String { rule + "\n\u{1b}[2m❯\u{a0}\u{1b}[0m\u{1b}[s\n" + rule + "\n  ? for shortcuts\u{1b}[u" }

    func testFreeFieldTakesTheNames() throws {
        try screen(field) { fixture, say, writes in
            XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            XCTAssertEqual(writes(), 1)
        }
    }

    /// Befund 1: Das Enter eines anderen Auftrags geht 80 ms nach dessen Text raus und nähme die Namen mit.
    func testAnotherDeliveryWithPendingEnterBlocks() throws {
        try screen(field) { fixture, say, writes in
            AgentTerminalController.pendingEnterSince[fixture.sessionID] = Date()
            defer { AgentTerminalController.pendingEnterSince[fixture.sessionID] = nil }
            XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"),
                           .refused(ChatFileMention.Block.delivering.message(chatName: "Ole")))
            XCTAssertEqual(writes(), 0)
        }
    }

    /// Befund 1, frühes Ende: Zwischen dem Leeren eines alten Prompts und dem Einfügen des Auftrags
    /// liegen 150 ms, in denen noch kein Enter vermerkt ist.
    func testFieldJustClearedForAnotherDeliveryBlocks() throws {
        try screen(field) { fixture, say, writes in
            AgentTerminalController.clearedForPasteAt[fixture.sessionID] = Date()
            defer { AgentTerminalController.clearedForPasteAt[fixture.sessionID] = nil }
            XCTAssertNotEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            AgentTerminalController.clearedForPasteAt[fixture.sessionID] = Date(timeIntervalSinceNow: -5)
            XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            XCTAssertEqual(writes(), 1)
        }
    }

    /// Nach einem Abbruch liegt vermutlich der alte Prompt im Feld. Das Schreiben räumte es erst auf und
    /// fügte 150 ms später ein. In dieser Lücke kann die Warteschlange zustellen oder ein Dialog aufgehen.
    func testFieldThatNeedsClearingFirstTakesNothing() throws {
        try screen(field) { fixture, _, _ in
            let controller = fixture.controller, inputs = BoardChatInputs()
            var writes = 0
            inputs.chatState = { _ in .ready }; inputs.approvalPending = { _ in false }
            inputs.fieldVisibility = { _ in .empty }
            inputs.insert = { _, _ in writes += 1; return true }
            let say = ChatFileMention.make(inputs: inputs, controller: { _ in controller }, status: { _ in .idle })
            controller.noteInterruptSent(status: .working)
            XCTAssertTrue(AgentTerminalController.clearsBeforeSubmit(draft: controller.composerDraft, profile: .claudeCodeChat, status: .idle))
            XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"),
                           .refused(BoardChatInputRules.message(.inputUncertain, chatName: "Ole")))
            XCTAssertEqual(writes, 0)
            // Steht eigener Text im Feld, wird nicht aufgeräumt, sondern sofort angehängt.
            controller.noteComposerTextInserted()
            XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            XCTAssertEqual(writes, 1)
        }
    }

    /// Befund 2: Der Bildschirm zeigt den Dialog schon, der Status sagt noch „arbeitet“.
    func testDialogsOnScreenBlockEvenWhileTheStatusLags() throws {
        let question = rule + "\n ☐ Farbe\nWelche Farbe?\n❯ 1. Rot\n  2. Gruen\n  3. Type something.\n" + rule
            + "\n  4. Chat about this\nEnter to select · ↑/↓ to navigate · Esc to cancel"
        let approval = rule + "\n Bash command\n rm race.txt\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel · Tab to amend"
        let model = rule + "\n Select model\n ❯ 1. Default\n   2. Opus\n Enter to confirm · Esc to exit"
        for (name, bottom) in [("Frage", question), ("Freigabe", approval), ("Modellwahl", model)] {
            try screen(bottom) { fixture, say, writes in
                XCTAssertNotEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted, name)
                XCTAssertEqual(writes(), 0, name)
            }
        }
    }

    /// Befund 2: Listen ohne Nummern nehmen den Text als Filter, etwa die Wahl einer alten Sitzung.
    func testOpenChoiceListsBlock() throws {
        let resume = rule + "\n Resume session\n ⌕ Search…\n ❯ Reiseplan\n   Titelbild\n Type to search · Enter to select · Esc to cancel"
        try screen(resume) { fixture, say, writes in
            XCTAssertNotEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            XCTAssertEqual(writes(), 0)
        }
        // Vom Controller geöffnete Auswahl, am Bildschirm nicht sicher zu erkennen.
        try screen(field) { fixture, _, writes in
            fixture.controller.noteControllerChoiceListOpened(status: .idle)
            XCTAssertNotNil(fixture.controller.mentionBlock(status: .idle))
            XCTAssertEqual(writes(), 0)
        }
    }

    func testTerseHintsOfChoiceListsBlockToo() throws {
        let terse = rule + "\n Resume session\n ❯ Reiseplan\n   Titelbild\n enter select · esc cancel"
        try screen(terse) { fixture, say, writes in
            XCTAssertNotEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted)
            XCTAssertEqual(writes(), 0)
        }
    }

    /// Zu oft sperren wäre auch ein Fehler: Das Feld ist da, nur höher als die 16 Zeilen, die sonst reichen.
    func testLongDraftAndManyLinesBelowTheFieldStayFree() throws {
        let draft = rule + "\n❯ Bitte alles prüfen" + (1...13).map { "\n  Zeile \($0) vom Entwurf" }.joined() + "\n" + rule + "\n  opening… · esc to cancel"
        let agents = rule + "\n❯\u{a0}\u{1b}[s\n" + rule + (1...17).map { "\n  ◯ Prüfer \($0) liest" }.joined() + "\n  esc to interrupt\u{1b}[u"
        for (name, bottom) in [("langer Entwurf", draft), ("viele Zeilen darunter", agents)] {
            try screen(bottom) { fixture, say, writes in
                XCTAssertEqual(say(files, chat: fixture.sessionID, title: "Ole"), .inserted, name)
                XCTAssertEqual(writes(), 1, name)
            }
        }
    }

    func testCodexChoiceListBlocksAndItsComposerDoesNot() {
        func block(_ bottom: String) -> ChatFileMention.Block? {
            let controller = AgentTerminalController(
                sessionID: UUID(), command: AgentLaunchCommand(executablePath: "/bin/sh", arguments: ["-c", "sleep 30"],
                                                               workingDirectory: NSTemporaryDirectory(), keyboardProfile: .codexChat),
                onLaunched: {}, onTerminated: { _ in })
            controller.start(); defer { controller.terminate() }
            controller.terminal.getTerminal().resize(cols: 100, rows: 30)
            controller.terminal.feed(text: String(repeating: "Verlauf\r\n", count: 60) + bottom.replacingOccurrences(of: "\n", with: "\r\n"))
            return controller.mentionBlock(status: .idle)
        }
        XCTAssertNotNil(block("  Select Model\n› 1. gpt-6.3-astra\n  2. gpt-6.3\n\n  Press enter to confirm or esc to go back"))
        XCTAssertNil(block("• Working (3s • esc to interrupt)\n\n› Schreib den Reiseplan\n\n  100% context left · ? for shortcuts"))
    }

    /// Das Diktat darf weiter bewusst in eine erkannte Frage schreiben: Seine Regeln sind unberührt.
    func testDictationRulesStayAsTheyWere() {
        let id = UUID()
        XCTAssertEqual(DictationDeliveryRouter.decide(delivery: .init(target: .agentChat(sessionID: id)), text: "Rot",
                                                      chatState: { _ in .questionAcceptsText }), .writeToQuestion(sessionID: id))
    }
}
