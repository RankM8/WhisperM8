import AppKit
import XCTest
@testable import WhisperM8

@MainActor
final class ComposerPromptSpacingTests: XCTestCase {
    /// Nachgebauter unterer Rand. Hinter dem Prompt steht bei 2.1.354 ein
    /// geschütztes Leerzeichen, der Cursor direkt danach in Spalte 2 (ab 0).
    private func draw(_ fixture: QueueFlowFixture, text: String = "", footer: String = "") {
        let label = " garten-plan-1234abcd ─"
        let upper = String(repeating: "─", count: 100 - label.count) + label
        let lower = String(repeating: "─", count: 100)
        let status = "  Projektwiese · 12 %                         new task? /clear to save 7k tokens"
        fixture.draw(bottom: "\(upper)\r\n\u{1b}[2m❯\u{a0}\u{1b}[0m\(text)\u{1b}[s\r\n\(lower)"
            + "\r\n\(status)\r\n\u{1b}[2m\(footer)\u{1b}[0m\u{1b}[u", spare: 4)
    }

    func testHandoverImageStillReleasesWithoutAnotherTurn() throws {
        let source = try QueueFlowFixture()
        defer { source.tearDown() }
        draw(source)
        let serializer = HandoverTerminalSerializer()
        let keeper = HandoverHeadlessTerminal(cols: 100, rows: 30, scrollback: 500, colors: nil, writeToPTY: { _ in })
        keeper.feed(serializer.serialize(source.controller.terminal.getTerminal()))
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        f.controller.terminal.feed(byteArray: serializer.serialize(keeper.terminal)[...])
        f.controller.noteComposerDraftAdopted(insertedText: true)
        XCTAssertEqual(f.queueDecision(), .deliver)
        XCTAssertFalse(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        f.scrollUp()
        XCTAssertEqual(f.queueDecision(), .draftPending)
        XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        f.scrollToBottom()
        XCTAssertEqual(f.queueDecision(), .deliver)
    }

    func testTextAtEitherCursorPositionAndDimmedSuggestionsDoNotRelease() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        for text in ["halber Satz", "Entwurf\u{1b}[7D", "\u{1b}[2mGarten\u{1b}[0m\u{1b}[6D", "[Image #2]", " "] {
            draw(f, text: text)
            f.controller.noteComposerDraftAdopted(insertedText: false)
            let reading = f.controller.composerFieldForSendCheck()
            XCTAssertFalse(PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: .claudeCodeChat))
            XCTAssertEqual(f.queueDecision(), .draftPending)
            XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        }
        // Auch wenn ein eigener Turn die Schätzung löscht, bleibt der Entwurf sichtbar.
        draw(f, text: "Entwurf\u{1b}[7D")
        f.ownTurn()
        XCTAssertFalse(f.controller.composerDraft.mayHaveUnsentInput)
        XCTAssertEqual(f.queueDecision(), .draftPending)
        XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
    }

    func testUserPasteInQuestionDoesNotHoldQueueAfterAnswerAndSuggestion() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        let paste = try XCTUnwrap(f.controller.terminal.onPaste)
        draw(f, footer: "❯ 1. Chat about this")
        paste(true)
        var draft = f.controller.composerDraft
        XCTAssertTrue(draft.mayHaveTypedInput)
        XCTAssertFalse(draft.mayHoldInsertedText)
        let time = try XCTUnwrap(draft.lastInputAt)
        draft.recordTerminalKey(keyCode: 36, modifiers: [], status: .awaitingInput,
                                restoresPromptOnInterrupt: true, now: time)
        XCTAssertTrue(draft.mayHaveUnsentInput, "Enter beantwortet nur die Frage")
        draft.recordSubmittedByTurnStart()
        f.ownTurn()
        XCTAssertEqual(draft, f.controller.composerDraft)
        draw(f, text: "\u{1b}[2mGarten\u{1b}[0m\u{1b}[6D")
        for scrolled in [false, true] {
            if scrolled { f.scrollUp() }
            let reading = f.controller.composerFieldForSendCheck(now: time.addingTimeInterval(5))
            XCTAssertEqual(reading.atBottom, !scrolled)
            XCTAssertFalse(try XCTUnwrap(reading.field).isBlank)
            XCTAssertEqual(AgentPromptQueueDelivery.gateDecision(draft: draft, reading: reading,
                profile: .claudeCodeChat, runtime: .idle, lifecycle: .ready, inputPending: false), .deliver)
        }
    }

    func testImageOnlyMenuPasteAndControlVProtectLikeCommandV() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        draw(f)
        try XCTUnwrap(f.controller.terminal.onPaste)(false)
        let draft = f.controller.composerDraft
        XCTAssertTrue(draft.mayHaveTypedInput)
        XCTAssertFalse(draft.mayHoldInsertedText)
        XCTAssertNotNil(draft.lastInputAt)
        XCTAssertEqual(f.queueDecision(), .draftPending)
        let now = Date()
        for status in [AgentSessionRuntimeStatus.idle, .awaitingInput] {
            for modifiers in [NSEvent.ModifierFlags.control, .command] {
                var tracker = TerminalComposerDraftTracker()
                tracker.recordTerminalKey(keyCode: 9, modifiers: modifiers, status: status,
                                          restoresPromptOnInterrupt: true, now: now)
                XCTAssertTrue(tracker.mayHaveTypedInput)
                XCTAssertFalse(tracker.mayHoldInsertedText)
                XCTAssertEqual(tracker.lastInputAt, now)
                XCTAssertFalse(TerminalComposerDraftTracker.isDialogAnswerKey(keyCode: 9, modifiers: modifiers))
            }
        }
    }

    func testUserPasteDoesNotRemoveAnExistingAppDraft() {
        var tracker = TerminalComposerDraftTracker()
        let time = Date()
        tracker.recordTextInserted(at: time)
        tracker.recordUserPaste(at: time.addingTimeInterval(1))
        tracker.recordSubmittedByTurnStart()
        XCTAssertFalse(tracker.mayHaveTypedInput)
        XCTAssertTrue(tracker.mayHoldInsertedText)
        XCTAssertEqual(tracker.remainingInputGrace(now: time.addingTimeInterval(5)), 1, accuracy: 0.001)
    }

    func testBackwardClockJumpEndsGrace() {
        var draft = TerminalComposerDraftTracker()
        let now = Date()
        draft.recordTextInserted(at: now)
        XCTAssertEqual(draft.remainingInputGrace(now: now), 5)
        XCTAssertEqual(draft.remainingInputGrace(now: now.addingTimeInterval(-1)), 0)
    }

    func testFreshInsertBeatsAnEmptyScreenWhileAttachmentLoads() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        draw(f)
        f.controller.noteComposerTextInserted()
        let reading = f.controller.composerFieldForSendCheck()
        XCTAssertTrue(try XCTUnwrap(reading.field).isBlank)
        XCTAssertTrue(PromptDeliveryGate.sendBlockedByDraft(mayHaveUnsentInput: true, force: false,
            fieldVisiblyEmpty: PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: .claudeCodeChat)))
        XCTAssertEqual(f.queueDecision(), .draftPending)
        XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
    }

    func testOnlyEmptyFieldReleasesAfterFiveSecondsIncludingAfterHandover() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        draw(f)
        f.controller.noteComposerDraftAdopted(insertedText: true, lastInputAt: time)
        func check(_ elapsed: TimeInterval, blocked: Bool) {
            let now = time.addingTimeInterval(elapsed)
            let reading = f.controller.composerFieldForSendCheck(now: now)
            let decision = AgentPromptQueueDelivery.gateDecision(draft: f.controller.composerDraft,
                reading: reading, profile: .claudeCodeChat, runtime: .idle, lifecycle: .ready, inputPending: false)
            XCTAssertEqual(decision, blocked ? .draftPending : .deliver)
            XCTAssertEqual(AgentPromptQueueDelivery.retryAction(openCount: 1, decision: decision),
                           blocked ? .hold(.textInField) : .deliver)
            XCTAssertEqual(PromptDeliveryGate.sendBlockedByDraft(mayHaveUnsentInput: true, force: false,
                fieldVisiblyEmpty: PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: .claudeCodeChat)), blocked)
            XCTAssertEqual(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle, now: now), blocked)
        }
        check(4.99, blocked: true)
        check(5, blocked: false)
        f.controller.noteComposerTextInserted(at: time.addingTimeInterval(5))
        check(7, blocked: true)
        draw(f, text: "[Image #1]")
        check(12, blocked: true)
        draw(f)
        check(12, blocked: false)
    }

    func testTypedAndPastedInputRefreshTheGraceButNavigationDoesNot() {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = TerminalComposerDraftTracker()
        draft.recordTerminalKey(keyCode: 0, modifiers: [], status: .idle, restoresPromptOnInterrupt: true, now: time)
        XCTAssertEqual(draft.remainingInputGrace(now: time.addingTimeInterval(4)), 1)
        draft.recordTerminalKey(keyCode: 9, modifiers: .command, status: .idle, restoresPromptOnInterrupt: true,
                                now: time.addingTimeInterval(4))
        draft.recordKeyDown(keyCode: 123, modifiers: [], now: time.addingTimeInterval(6))
        XCTAssertEqual(draft.remainingInputGrace(now: time.addingTimeInterval(7)), 2)
        draft.recordSubmitted()
        XCTAssertNil(draft.lastInputAt)
    }

    func testTerminalReadsSingleGraphemeBeforeAndAfterCursor() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        for (text, width) in [("🌻", 2), ("👩‍🌾", 2), ("e\u{301}", 1)] {
            for atStart in [true, false] {
                draw(f, text: text + (atStart ? "\u{1b}[3G" : ""))
                let capture = ControllerScreenCapture.bottomLines(of: f.controller.terminal.getTerminal())
                let cursor = try XCTUnwrap(capture.cursor)
                XCTAssertEqual(cursor.col, atStart ? 2 : 2 + width, text)
                let line = capture.lines[cursor.row]
                XCTAssertEqual(line.full.count, line.plain.count)
                XCTAssertEqual(line.full.count, line.dim.count)
                XCTAssertTrue(line.full.contains(text))
                let field = try XCTUnwrap(f.controller.composerFieldForSendCheck().field)
                XCTAssertFalse(field.isBlank, text)
                XCTAssertTrue(field.hasText, text)
                XCTAssertEqual(f.queueDecision(), .draftPending)
                XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
                XCTAssertEqual(f.controller.controllerScreenSnapshot()?.promptField?.hasText, true)
            }
        }
    }

    func testOnlyDimSuggestionWaitsForAttachmentButIsNotBlank() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        draw(f, text: "\u{1b}[2mGarten\u{1b}[0m\u{1b}[6D")
        let field = try XCTUnwrap(f.controller.sendCheckScreen().snapshot?.promptField)
        XCTAssertTrue(field.cursorAtStart)
        XCTAssertFalse(field.isBlank)
        XCTAssertTrue(DelayedEnterLanding.notLandedYet(field))
        XCTAssertFalse(PromptSubmitCheck.fieldVisiblyEmpty(field: field, profile: .claudeCodeChat))
    }

    func testRedrawDoesNotReleaseAnAdoptedDraftUntilComplete() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        draw(f)
        f.controller.noteComposerDraftAdopted(insertedText: false)
        f.controller.terminal.feed(text: "\u{1b}[?2026h")
        XCTAssertNil(f.controller.composerFieldForSendCheck().fieldForRelease)
        XCTAssertEqual(f.queueDecision(), .draftPending)
        XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        f.controller.terminal.feed(text: "\u{1b}[?2026l")
        XCTAssertEqual(f.queueDecision(), .deliver)
    }

    func testVisibleMenuOrApprovalPreventsSwitchEvenBeforeStatusCatchesUp() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        for footer in ["enter to return · space to reply · ctrl+x to remove", "Do you want to proceed?"] {
            draw(f, footer: footer)
            XCTAssertFalse(f.controller.composerDraft.mayHaveUnsentInput)
            XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        }
    }

    func testMenusAndDialogsStillBlock() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        f.controller.noteComposerDraftAdopted(insertedText: false)
        draw(f, footer: "enter to return · space to reply · ctrl+x to remove")
        XCTAssertEqual(f.queueDecision(), .viewOpen)
        XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        for footer in ["Do you want to proceed?", "❯ 1. Chat about this"] {
            draw(f, footer: footer)
            XCTAssertNil(f.controller.composerFieldForSendCheck().field)
            XCTAssertEqual(f.queueDecision(), .draftPending)
            XCTAssertTrue(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
        }
    }

    func testEmptyFieldOverrulesAdoptedDraftForQueueSendAndSwitch() throws {
        let f = try QueueFlowFixture()
        defer { f.tearDown() }
        f.controller.noteComposerDraftAdopted(insertedText: false)
        draw(f)
        let reading = f.controller.composerFieldForSendCheck()
        let field = try XCTUnwrap(reading.field)
        XCTAssertTrue(reading.atBottom)
        XCTAssertNil(reading.openView)
        XCTAssertTrue(field.isBlank)
        XCTAssertEqual(field.cursorRow, 0)
        XCTAssertTrue(field.cursorAtStart)
        XCTAssertTrue(f.controller.composerDraft.mayHaveUnsentInput)
        XCTAssertEqual(f.queueDecision(), .deliver)
        XCTAssertFalse(PromptDeliveryGate.sendBlockedByDraft(
            mayHaveUnsentInput: f.controller.composerDraft.mayHaveUnsentInput, force: false,
            fieldVisiblyEmpty: PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: .claudeCodeChat)))
        XCTAssertFalse(f.controller.mayHaveUnsentInputForAccountSwitch(status: .idle))
    }
}
