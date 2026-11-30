import SwiftTerm
import XCTest
@testable import WhisperM8

/// WM8-142: Anbindung der Bildschirm-Prüfung an Senden, Warteschlange und Diktat.
@MainActor
final class AntigravityFieldGateTests: XCTestCase {
    private typealias Fixture = AntigravityScreenFixture
    private let id = UUID()

    // MARK: Echtes Terminal

    private final class Delegate: TerminalDelegate {
        var cursorVisible = true
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
        func showCursor(source: Terminal) { cursorVisible = true }
        func hideCursor(source: Terminal) { cursorVisible = false }
    }

    /// Zeichnet einen Bildschirm in ein echtes SwiftTerm-Terminal und liest ihn
    /// über denselben Weg wie die App.
    private func readThroughTerminal(_ screen: Fixture.Screen, redrawing: Bool = false,
                                     hideCursor: Bool = false) -> AntigravityInputScreen {
        let delegate = Delegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: screen.cols, rows: 40))
        if screen.alternate { terminal.feed(text: "\u{1B}[?1049h") }
        for (row, line) in screen.lines.enumerated() { terminal.feed(text: "\u{1B}[\(row + 1);1H\(line)") }
        terminal.feed(text: "\u{1B}[\(screen.cursor.row + 1);\(screen.cursor.col + 1)H")
        if redrawing { terminal.feed(text: "\u{1B}[?2026h") }
        if hideCursor { terminal.feed(text: "\u{1B}[?25l") }
        return ControllerScreenCapture.antigravityScreen(of: terminal, cursorVisible: delegate.cursorVisible)
    }

    /// agy versteckt den Cursor in Dialogen und bei jedem Neuzeichnen. „Arbeitet“
    /// bleibt ablesbar, sonst ließe sich der Start nach dem Enter nie bestätigen.
    func testFieldNeedsAVisibleCursor() {
        for screen in [Fixture.empty, Fixture.emptyWithSuggestion, Fixture.autoStart, Fixture.draft, Fixture.threeLines] {
            XCTAssertTrue(readThroughTerminal(screen).fieldHasFocus, screen.text)
            XCTAssertEqual(readThroughTerminal(screen, hideCursor: true), .redrawing, screen.text)
        }
        XCTAssertEqual(readThroughTerminal(Fixture.working, hideCursor: true), .busy(fieldEmpty: true))
        XCTAssertEqual(readThroughTerminal(Fixture.model, hideCursor: true), .dialog)
        XCTAssertEqual(readThroughTerminal(Fixture.suggestions, hideCursor: true), .suggestions)
    }

    func testScreenIsNotReadWhileTheProgramRedraws() {
        XCTAssertEqual(readThroughTerminal(Fixture.empty, redrawing: true), .redrawing)
    }

    func testReadingThroughARealTerminal() {
        XCTAssertEqual(readThroughTerminal(Fixture.empty), .empty)
        XCTAssertEqual(readThroughTerminal(Fixture.smallEmpty), .empty)
        XCTAssertEqual(readThroughTerminal(Fixture.threeLines), Fixture.threeLines.reading)
        XCTAssertEqual(readThroughTerminal(Fixture.suggestions), .suggestions)
        XCTAssertEqual(readThroughTerminal(Fixture.model), .dialog)
        XCTAssertEqual(readThroughTerminal(Fixture.skills), .dialog)
        XCTAssertEqual(readThroughTerminal(Fixture.question), .dialog)
    }

    func testWideCharactersMatch() {
        var screen = Fixture.draft
        let text = "日本語 und 🙂 Text"
        screen.text = screen.text.replacingOccurrences(of: "> entwurf eins", with: "> " + text)
        screen.cursor.col = 2 + 6 + 5 + 2 + 5  // breite Zeichen belegen zwei Spalten
        guard case .text(let field) = readThroughTerminal(screen) else { return XCTFail("\(readThroughTerminal(screen))") }
        XCTAssertTrue(AntigravityInputScreen.shows(text, in: field), "\(field)")
        XCTAssertFalse(AntigravityInputScreen.shows(text + "!", in: field))
        // Vor „Text“ statt dahinter: breite Zeichen belegen zwei Spalten.
        screen.cursor.col -= 4
        guard case .text(let moved) = readThroughTerminal(screen) else { return XCTFail("kein Feld") }
        XCTAssertFalse(moved.cursorAtEnd)
    }

    // MARK: Text

    func testStatusLineDecidesBeforeTheScreen() {
        typealias C = AgentTerminalController
        var reads = 0
        func problem(_ screen: Fixture.Screen) -> () -> AntigravityFieldProblem? {
            { reads += 1; return AntigravityFieldProblem(screen.reading, version: "1.5.20") }
        }
        XCTAssertEqual(C.antigravityTextBlock(status: .stillWorking, problem: problem(Fixture.empty)), .stillWorking)
        XCTAssertEqual(reads, 0)
        XCTAssertNil(C.antigravityTextBlock(status: nil, problem: problem(Fixture.empty)), "ruht, Feld frei und leer")
        XCTAssertEqual(C.antigravityTextBlock(status: nil, problem: problem(Fixture.model)), .fieldNotFree(.dialog))
        XCTAssertEqual(C.antigravityTextBlock(status: nil, problem: problem(Fixture.draft)), .fieldNotFree(.draft))
        XCTAssertEqual(reads, 3)
    }

    /// Diktat und Board-Chat bei „idle“ mit offenem Dialog: Zwischenablage,
    /// Grund und Ausweg, kein ⌘V-Tipp.
    func testDictationWithAnOpenDialogStaysOnTheClipboard() {
        let state = DictationChatState.fieldNotFree(.dialog)
        for target in [DictationDeliveryTarget.agentChat(sessionID: id), .boardChat(sessionID: id)] {
            let decision = DictationDeliveryRouter.decide(
                delivery: DictationDelivery(target: target, submit: true), text: "hallo", chatState: { _ in state })
            XCTAssertEqual(decision, .clipboardOnly(.chatFieldNotFree(.dialog)))
        }
        for problem in [AntigravityFieldProblem.dialog, .draft, .suggestions, .layoutUnknown(version: "9.9")] {
            let reason = DictationChatState.fieldNotFree(problem).clipboardReason
            XCTAssertTrue(RecordingCoordinator.clipboardOnlyMessage(for: reason).contains(problem.message))
            XCTAssertFalse(RecordingCoordinator.clipboardOnlyPillHint(for: reason).contains("⌘V"))
            XCTAssertTrue(BoardChatInputRules.message(.fieldNotFree(problem), chatName: "Board").contains(problem.message))
            XCTAssertTrue(AntigravityPasteGuard.message(for: .fieldNotFree(problem))
                .contains(problem.message))
        }
        XCTAssertEqual(BoardChatInputRules.refusal(state: state, approvalPending: false), .fieldNotFree(.dialog))
    }

    // MARK: Nachsehen

    /// Uhr, die nur beim Warten weiterläuft.
    private final class FakeClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 0)
        func sleep(_ seconds: TimeInterval) { now += seconds }
    }

    private func verdict(_ probe: @escaping @MainActor (Int) -> (AntigravityInputScreen, Bool)) async
        -> (AntigravityStartCheck.Verdict, TimeInterval) {
        let clock = FakeClock()
        var calls = 0
        let result = await AgentControlRequestHandler.antigravityStartVerdict(
            id, since: .distantPast,
            probe: { _, _ in calls += 1; let seen = probe(calls); return (screen: seen.0, working: seen.1) },
            sleep: { clock.sleep($0) }, clock: { clock.now })
        return (result, clock.now.timeIntervalSince1970)
    }

    func testDeliveredOnlyAfterEmptyFieldAndWork() async {
        let started = await verdict { $0 < 3 ? (Fixture.draft.reading, false) : (.busy(fieldEmpty: true), true) }
        XCTAssertEqual(started.0, .started)
        XCTAssertLessThan(started.1, 1)
        // Der beobachtete Fall: Text und Enter gingen in /model, der Chat blieb idle.
        let dialog = await verdict { _ in (Fixture.model.reading, false) }
        XCTAssertEqual(dialog.0, .unconfirmed)
        XCTAssertEqual(dialog.1, AntigravityStartCheck.windowSeconds, accuracy: 0.3)
        let idle = await verdict { _ in (.empty, false) }
        XCTAssertEqual(idle.0, .unconfirmed, "Feld leer, aber kein Turn")
        let stuck = await verdict { _ in (Fixture.draft.reading, true) }
        XCTAssertEqual(stuck.0, .unconfirmed, "Arbeit, aber der Text steht noch da")
    }

    func testWithoutEnterTheTextMustBeVisible() async {
        func landed(_ screen: AntigravityInputScreen) async -> Bool {
            let clock = FakeClock()
            return await AgentControlRequestHandler.antigravityTextLanded(
                id, text: "entwurf eins", screen: { _ in screen }, sleep: { clock.sleep($0) }, clock: { clock.now })
        }
        let visible = await landed(Fixture.draft.reading)
        let dialog = await landed(Fixture.model.reading)
        let empty = await landed(.empty)
        XCTAssertEqual([visible, dialog, empty], [true, false, false])
    }

    /// Senden, Landeprüfung und Nachsehen bleiben unter der Frist des Handlers.
    func testWaitingFitsIntoTheRequestDeadline() {
        let longest = AntigravityEnterCheck.maxWaitSeconds + AntigravityStartCheck.windowSeconds + 1
        XCTAssertLessThanOrEqual(longest, AgentControlRequestHandler.enqueueSettleSeconds)
        XCTAssertLessThan(longest, TimeInterval(ChatsControlProtocol.handlerTimeoutSeconds(for: "session.send")))
        // Unter Last braucht das Nachsehen länger; sonst hieße „zugestellt“ „unklar“.
        XCTAssertGreaterThanOrEqual(AgentControlRequestHandler.enqueueSettleSeconds, longest + 2)
        XCTAssertGreaterThanOrEqual(TimeInterval(ChatsControlProtocol.handlerTimeoutSeconds(for: "queue.enqueue")),
                                    AgentControlRequestHandler.enqueueSettleSeconds + 3)
    }

    // MARK: CLI und Warteschlange

    func testUnconfirmedHasItsOwnExitCodeAndIsNeverRepeated() {
        let code = ChatsControlErrorCode.unconfirmed
        XCTAssertEqual(code.exitCode, ChatsCLIExit.outcomeUnknown)
        XCTAssertFalse(code.isRetryable)
        XCTAssertNil(code.alternative)
        for explicit in [false, true] {
            XCTAssertFalse(ChatsSendCommand.shouldEnqueue(code: code, withheld: false, explicitQueue: explicit,
                                                          autoQueue: true, ifStatusGiven: false))
        }
    }

    /// Nie „Enter wurde gesendet“, wenn keins hinausging; auch per `--json`.
    func testUnconfirmedSaysWhetherEnterWasSent() throws {
        typealias Reason = AgentControlRequestHandler.AntigravityUnconfirmed
        let expected: [(Reason, Bool?)] = [(.enterWithheld(.ended), false), (.enterWithheld(.dialog), false),
                                           (.notVisible, false), (.notStarted, true), (.open, nil)]
        for (reason, enterSent) in expected {
            let response = AgentControlRequestHandler.antigravityUnconfirmedResponse(requestID: "r", reason: reason)
            XCTAssertFalse(response.ok)
            XCTAssertEqual(response.error?.code, "unconfirmed")
            let payload = try XCTUnwrap(ChatsLiveSupport.unconfirmedPayload(response))
            XCTAssertEqual(payload["outcome"] as? String, "unconfirmed")
            XCTAssertEqual(payload["ok"] as? Bool, false)
            XCTAssertEqual(payload["resend"] as? Bool, false)
            XCTAssertEqual(payload["enterSent"] as? Bool, enterSent, "\(reason)")
        }
        XCTAssertEqual(Set(expected.map(\.0.message)).count, expected.count)
        XCTAssertTrue(Reason.enterWithheld(.dialog).message.contains(AntigravityFieldProblem.dialog.message))
        let other = ChatsControlResponse.failure(requestID: "r", code: .notReady, message: "x")
        XCTAssertNil(ChatsLiveSupport.unconfirmedPayload(other))
    }

    // MARK: Ausgang je Einfügung

    func testOutcomeBelongsToItsOwnPaste() async {
        typealias C = AgentTerminalController
        let first = C.AntigravityPaste(sessionID: id, pastedAt: Date())
        let second = C.AntigravityPaste(sessionID: id, pastedAt: first.pastedAt.addingTimeInterval(1))
        let sentAt = Date()
        C.noteAntigravityEnter(.withheld(.touched), for: first)
        C.noteAntigravityEnter(.sent(sentAt), for: second)
        let secondOutcome = await C.antigravityEnterOutcome(second)
        let firstOutcome = await C.antigravityEnterOutcome(first)
        XCTAssertEqual(firstOutcome, .withheld(.touched))
        XCTAssertEqual(secondOutcome, .sent(sentAt))
        XCTAssertNil(C.antigravityEnterOutcomes[first], "abgeholt")
    }

    /// Kein Vermerk in der Frist heißt „nicht gesendet“.
    func testMissingOutcomeMeansNotSent() async {
        typealias C = AgentTerminalController
        let clock = FakeClock()
        let paste = C.AntigravityPaste(sessionID: id, pastedAt: clock.now)
        C.pendingEnterSince[id] = paste.pastedAt
        let outcome = await C.antigravityEnterOutcome(paste, sleep: { clock.sleep($0) }, clock: { clock.now })
        XCTAssertEqual(outcome, .withheld(.tooLate))
        XCTAssertNil(C.pendingEnterSince[id], "sperrt keine spätere Zustellung")
        let none = await C.antigravityEnterOutcome(nil)
        XCTAssertEqual(none, .withheld(.tooLate))
        let delivery = await AgentControlRequestHandler.antigravityDelivery(nil)
        XCTAssertEqual(delivery, .enterWithheld(.tooLate))
    }

    /// Als Beleg zählt nur Arbeit nach dem Enter.
    func testStartIsCheckedAgainstTheMomentOfTheEnter() async {
        let sentAt = Date(timeIntervalSince1970: 1_000)
        let clock = FakeClock()
        var asked: Date?
        _ = await AgentControlRequestHandler.antigravityStartVerdict(
            id, since: sentAt, probe: { _, since in asked = since; return (screen: .empty, working: false) },
            sleep: { clock.sleep($0) }, clock: { clock.now })
        XCTAssertEqual(asked, sentAt)
        let coordinator = AgentSessionStatusCoordinator.shared
        let before = coordinator.antigravityLastWorkAt[id]
        defer { coordinator.antigravityLastWorkAt[id] = before }
        coordinator.antigravityLastWorkAt[id] = sentAt.addingTimeInterval(-1)
        XCTAssertFalse(AgentControlRequestHandler.liveStartProbe(id, since: sentAt).working, "Arbeit von vor dem Enter")
        coordinator.antigravityLastWorkAt[id] = sentAt.addingTimeInterval(1)
        XCTAssertTrue(AgentControlRequestHandler.liveStartProbe(id, since: sentAt).working)
    }

    func testUnconfirmedQueueEntryIsNeitherOpenNorDelivered() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agy-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = AgentPromptQueueStore(fileURL: file)
        let entry = try store.enqueue(sessionID: id, prompt: "Auftrag", by: "Test", verified: true)
        XCTAssertEqual(store.reserveNext(for: id)?.id, entry.id)
        store.markUnknown(id: entry.id, error: "unklar", enterSent: true)
        // Die CLI und die App nach einem Neustart lesen von der Platte.
        func onDisk() throws -> QueuedPrompt { try XCTUnwrap(AgentPromptQueueStore(fileURL: file).all().first) }
        XCTAssertEqual(try onDisk().enterSent, true)
        XCTAssertNil(try onDisk().reviewed)
        let stored = try XCTUnwrap(store.all().first)
        XCTAssertEqual(stored.state, .unknown)
        XCTAssertTrue(stored.needsReview)
        XCTAssertNil(stored.deliveredAt)
        XCTAssertEqual(stored.lastError, "unklar")
        XCTAssertEqual(stored.enterSent, true)
        XCTAssertTrue(store.openPrompts(for: id).isEmpty)
        XCTAssertNil(store.reserveNext(for: id), "nie ein zweites Mal")
        // Entfernen nur mit der ID, nie mit --all oder einer Nummer.
        XCTAssertTrue(store.cancel(sessionID: id).isEmpty)
        let short = String(entry.id.uuidString.prefix(8))
        XCTAssertEqual(try ChatsQueueSupport.resolveSelectors([short], open: [], review: store.all()).get(), [entry.id])
        XCTAssertThrowsError(try ChatsQueueSupport.resolveSelectors(["1"], open: [], review: store.all()).get())
        XCTAssertEqual(store.cancel(sessionID: id, ids: [entry.id]).map(\.id), [entry.id])
        let removed = try XCTUnwrap(store.all().first)
        XCTAssertEqual(removed.state, .cancelled)
        XCTAssertEqual(removed.reviewed, true)
        XCTAssertEqual(try onDisk().reviewed, true)
        XCTAssertEqual(try onDisk().enterSent, true)
        for entry in [removed, try onDisk()] {
            XCTAssertFalse(ChatsQueueSupport.line(for: entry, position: nil, now: Date()).contains("storniert"))
        }
        XCTAssertTrue(AgentPromptQueueDelivery.unconfirmedNotice(targetTitle: "Ziel", targetID: id)
            .contains("Nicht noch einmal senden"))
    }

    func testQueueNoticeNamesTheField() {
        for count in [1, 3] {
            let notice = QueueHoldNotices.Notice(count: count, reason: .fieldNotFree, fieldReadable: true)
            XCTAssertFalse(QueueHoldNotices.text(for: notice).contains("Claude"))
            XCTAssertFalse(QueueHoldNotices.shortText(for: notice).isEmpty)
            XCTAssertFalse(QueueHoldNotices.hint(for: notice).contains("Claude"))
        }
    }

    /// Das Feld sieht leer aus: Der Rat, es zu leeren, hülfe nicht.
    func testQueueNoticeForUnseenTextNamesTheWayOut() {
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityHoldReason(.insertUnseen), .insertUnseen)
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityHoldReason(.exitHint), .exitHint)
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityHoldReason(.draft), .fieldNotFree)
        XCTAssertEqual(AgentPromptQueueDelivery.antigravityWait(.exitHint), .hold)
        typealias Q = AgentPromptQueueDelivery
        for reason in [QueueHoldNotices.Reason.insertUnseen, .exitHint, .fieldNotFree] {
            XCTAssertEqual(Q.shownReason(reason, profile: .antigravityChat), reason, "\(reason)")
        }
        for reason in [QueueHoldNotices.Reason.textInField, .viewOpen] {
            XCTAssertEqual(Q.shownReason(reason, profile: .antigravityChat), .fieldNotFree, "\(reason)")
            XCTAssertEqual(Q.shownReason(reason, profile: .claudeCodeChat), reason, "\(reason)")
        }
        for count in [1, 3] {
            let notices = [QueueHoldNotices.Reason.insertUnseen, .exitHint, .fieldNotFree]
                .map { QueueHoldNotices.Notice(count: count, reason: $0) }
            XCTAssertEqual(Set(notices.map { QueueHoldNotices.text(for: $0) }).count, 3)
            XCTAssertEqual(Set(notices.map { QueueHoldNotices.shortText(for: $0) }).count, 3)
            XCTAssertEqual(Set(notices.map { QueueHoldNotices.hint(for: $0) }).count, 3)
        }
    }

    func testDequeueDoesNotCallAnUnclearOutcomeCancelled() {
        XCTAssertEqual(ChatsQueueSupport.dequeueLine(cancelled: 2, reviewed: 0, remaining: 1),
                       "✓ 2 Auftrag/Aufträge storniert (offen: 1)")
        XCTAssertFalse(ChatsQueueSupport.dequeueLine(cancelled: 1, reviewed: 1, remaining: 0).contains("storniert"))
        XCTAssertTrue(ChatsQueueSupport.dequeueLine(cancelled: 2, reviewed: 1, remaining: 0).contains("1 Auftrag/Aufträge storniert, 1 mit"))
    }

    func testHowTheQueueWaitsForTheField() {
        typealias Q = AgentPromptQueueDelivery
        XCTAssertEqual(Q.antigravityWait(.busy), .turnEnd)
        XCTAssertEqual(Q.antigravityWait(.recentInput), .retrySoon)
        XCTAssertEqual(Q.antigravityWait(.insertPending), .retrySoon)
        XCTAssertEqual(Q.antigravityWait(.redrawing), .retrySoon)
        for problem in [AntigravityFieldProblem.dialog, .draft, .suggestions, .scrolledBack, .layoutUnknown(version: nil)] {
            XCTAssertEqual(Q.antigravityWait(problem), .hold)
        }
    }

    func testRefusedFilesNameTheReason() {
        XCTAssertTrue(AntigravityPasteGuard.dropMessage(for: .fieldNotFree(.draft))
            .contains(AntigravityFieldProblem.draft.message))
        XCTAssertNotEqual(AntigravityPasteGuard.dropMessage(for: .stillWorking),
                          AntigravityPasteGuard.dropMessage(for: .fieldNotFree(.draft)))
    }

    func testStatusLineCarriesTheVersion() {
        let line = AntigravityStatusLine.parse(Data(#"{"agent_state":"idle","version":"1.5.20"}"#.utf8))
        XCTAssertEqual(line?.version, "1.5.20")
        XCTAssertNil(AntigravityStatusLine.parse(Data(#"{"agent_state":"idle","version":7}"#.utf8))?.version)
    }
}
