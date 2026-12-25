import XCTest
@testable import WhisperM8

/// `chats send` in einen arbeitenden Claude-Chat: wann erlaubt, und was als
/// Quittung zählt. Die Zeilen sind an Claude Code 2.1.358 abgelesen, Inhalte erfunden.
final class MidTurnDeliveryTests: XCTestCase {
    private let marked = "[via whisperm8 chats · von Projekt/Anna · 23:40]\nBitte Zeile 3 prüfen."

    private func field(text: String = "", blank: Bool = true) -> ControllerPromptField {
        ControllerPromptField(rows: 1, cursorRow: 0, cursorAtStart: true, isEmpty: true, isBlank: blank, text: text)
    }

    private func allowed(
        prompt: String = "Bitte prüfen", submit: Bool = true, explicitStatus: Bool = false,
        profile: TerminalKeyboardProfile = .claudeCodeChat, runtime: AgentSessionRuntimeStatus? = .working,
        reading: ComposerFieldReading? = nil, mayHaveUnsentInput: Bool = false, sinceInput: TimeInterval? = nil,
        hasReceiptSource: Bool = true, senderAlreadyQueued: Bool = false
    ) -> Bool {
        MidTurnDelivery.allowed(
            prompt: prompt, submit: submit, explicitStatus: explicitStatus, profile: profile, runtime: runtime,
            reading: reading ?? ComposerFieldReading(field: field(), atBottom: true),
            mayHaveUnsentInput: mayHaveUnsentInput, secondsSinceUserInput: sinceInput, hasReceiptSource: hasReceiptSource,
            senderAlreadyQueued: senderAlreadyQueued)
    }

    private func line(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func queueLine(_ operation: String, _ content: String, reason: String? = nil) -> String {
        var object: [String: Any] = ["type": "queue-operation", "operation": operation, "content": content]
        if let reason { object["reason"] = reason }
        return line(object)
    }

    // MARK: Erlaubt?

    func testWorkingChatWithFreeFieldTakesTheMessage() {
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(mayHaveUnsentInput: true), "Das Bild kann hinter einem getippten Entwurf herhinken")
    }

    /// Hält der Chat an, während die Sendung wartet, endet der Sofortversuch, auch
    /// mit `--force`: Der gewöhnliche Weg nähme einen neuen Entwurf mit.
    func testAChatThatStopsMeanwhileEndsTheAttempt() {
        for runtime in [AgentSessionRuntimeStatus.idle, .awaitingInput, nil] {
            XCTAssertTrue(MidTurnDelivery.stoppedWhileWaiting(midTurnOn: true, wasWorking: true, runtime: runtime))
        }
        XCTAssertFalse(MidTurnDelivery.stoppedWhileWaiting(midTurnOn: true, wasWorking: true, runtime: .working))
        XCTAssertFalse(MidTurnDelivery.stoppedWhileWaiting(midTurnOn: true, wasWorking: false, runtime: .idle))
        XCTAssertFalse(MidTurnDelivery.stoppedWhileWaiting(midTurnOn: false, wasWorking: true, runtime: .idle))
    }

    func testOnlyWhileWorking() {
        XCTAssertFalse(allowed(runtime: .awaitingInput), "Offene Rückfrage nie")
        XCTAssertFalse(allowed(runtime: .idle), "Ruhend gilt der normale Weg")
        XCTAssertFalse(allowed(runtime: nil))
    }

    func testDraftDialogOrViewKeepsTheMessageOut() {
        let draft = ControllerPromptField(rows: 1, cursorRow: 0, cursorAtStart: false, isEmpty: false,
                                          isBlank: false, text: "halber Satz")
        XCTAssertFalse(allowed(reading: ComposerFieldReading(field: draft, atBottom: true)))
        XCTAssertFalse(allowed(reading: .unreadable))
        XCTAssertFalse(allowed(reading: ComposerFieldReading(field: field(), atBottom: false)))
        XCTAssertFalse(allowed(reading: ComposerFieldReading(field: field(), atBottom: true, openView: "transcript")))
        XCTAssertFalse(allowed(reading: ComposerFieldReading(field: field(), atBottom: true, dialogVisible: true)))
    }

    func testClaudesQueuedHintCountsAsFreeOnlyWithoutTypingTraces() {
        let hint = ComposerFieldReading(field: field(text: MidTurnDelivery.queuedHint, blank: false), atBottom: true)
        XCTAssertTrue(allowed(reading: hint))
        XCTAssertFalse(allowed(reading: hint, mayHaveUnsentInput: true))
        let suggestion = ComposerFieldReading(field: field(text: "führ das nochmal aus", blank: false), atBottom: true)
        XCTAssertFalse(allowed(reading: suggestion), "Ein anderer grauer Text gibt nicht frei")
    }

    func testOtherReasonsToWait() {
        XCTAssertFalse(allowed(prompt: "/compact"))
        XCTAssertFalse(allowed(prompt: "Schau /tmp/Entwurf.PNG an"), "Bildpfade gehen über die Warteschlange")
        XCTAssertTrue(allowed(prompt: "Schau Sources/Bild.swift an"))
        XCTAssertFalse(allowed(submit: false))
        XCTAssertFalse(allowed(sinceInput: 0.2), "Der Nutzer bedient gerade das Feld")
        XCTAssertTrue(allowed(sinceInput: 5))
        XCTAssertFalse(allowed(explicitStatus: true), "--if-status gilt wörtlich")
        XCTAssertFalse(allowed(profile: .codexChat))
        XCTAssertFalse(allowed(hasReceiptSource: false))
        XCTAssertFalse(allowed(senderAlreadyQueued: true), "Reihenfolge je Absender bleibt")
    }

    // MARK: Quittung

    func testReceiptStages() {
        let queued = queueLine("enqueue", marked)
        XCTAssertEqual(MidTurnDelivery.receipt(in: queued, expected: marked), .queued)
        let absorbed = queued + "\n" + queueLine("remove", marked, reason: "absorbed_mid_turn")
        XCTAssertEqual(MidTurnDelivery.receipt(in: absorbed, expected: marked), .absorbed)
        let turn = line(["type": "user", "message": ["role": "user", "content": marked]])
        XCTAssertEqual(MidTurnDelivery.receipt(in: turn, expected: marked), .startedTurn)
    }

    func testLongPasteIsWrappedByClaude() {
        let wrapped = "<pasted_content id=\"66b9\">\n\(marked)\n</pasted_content id=\"66b9\">"
        XCTAssertEqual(MidTurnDelivery.receipt(in: queueLine("enqueue", wrapped), expected: marked), .queued)
    }

    /// Zwei gleiche Nachrichten in derselben Minute: Was Claude zur ersten noch
    /// schreibt, quittiert die zweite nicht, die Kennung unterscheidet sie.
    func testEqualTextsAreToldApartByTheirDeliveryID() {
        let first = AgentControlRequestHandler.markedPrompt("Weiter", actor: "Anna", deliveryID: "aaaa1111")
        let second = AgentControlRequestHandler.markedPrompt("Weiter", actor: "Anna", deliveryID: "bbbb2222")
        for late in [queueLine("enqueue", first), queueLine("remove", first, reason: "absorbed_mid_turn"),
                     line(["type": "user", "message": ["role": "user", "content": first]])] {
            XCTAssertNil(MidTurnDelivery.receipt(in: late, expected: second))
            XCTAssertNotNil(MidTurnDelivery.receipt(in: late, expected: first))
        }
        XCTAssertNotEqual(MidTurnDelivery.newDeliveryID(), MidTurnDelivery.newDeliveryID())
        XCTAssertFalse(AgentControlRequestHandler.markedPrompt("Weiter", actor: "Anna").contains("#"),
                       "Der normale Weg behält seine Markerzeile")
    }

    func testMergedMessagesAreNoReceipt() {
        XCTAssertNil(MidTurnDelivery.receipt(in: queueLine("enqueue", "Entwurf " + marked), expected: marked))
        XCTAssertNil(MidTurnDelivery.receipt(in: queueLine("enqueue", marked + "\nnoch eine"), expected: marked))
    }

    @MainActor
    func testOnlyOneSendingAtATimeUntilTheReceipt() {
        let id = UUID(), start = Date(timeIntervalSince1970: 100)
        MidTurnDelivery.beginReceipt(id, id: "a", now: start)
        XCTAssertTrue(MidTurnDelivery.isAwaitingReceipt(id, now: start + 3))
        XCTAssertFalse(MidTurnDelivery.isAwaitingReceipt(id, now: start + 60), "Eine vergessene Sperre läuft ab")
        MidTurnDelivery.endReceipt(id, id: "aeltere")
        XCTAssertTrue(MidTurnDelivery.isAwaitingReceipt(id, now: start + 1), "Fremde Sperren bleiben")
        MidTurnDelivery.endReceipt(id, id: "a")
        XCTAssertFalse(MidTurnDelivery.isAwaitingReceipt(id, now: start + 1))
    }

    @MainActor
    func testWaitsThroughARedrawButNotForever() async {
        var looks = 0, slept = 0.0
        await MidTurnDelivery.waitForOpening(isBusy: { false }, isReadable: { looks += 1; return looks == 3 },
                                             sleep: { slept += $0 })
        XCTAssertEqual(looks, 3)
        slept = 0
        await MidTurnDelivery.waitForOpening(isBusy: { true }, isReadable: { false }, sleep: { slept += $0 })
        XCTAssertLessThan(slept, 4)
    }

    func testForeignOrIncompleteLinesAreNoReceipt() {
        XCTAssertNil(MidTurnDelivery.receipt(in: queueLine("enqueue", "etwas anderes"), expected: marked))
        XCTAssertNil(MidTurnDelivery.receipt(in: String(queueLine("enqueue", marked).dropLast(5)), expected: marked))
        XCTAssertNil(MidTurnDelivery.receipt(in: queueLine("remove", marked), expected: marked),
                     "Vom Nutzer zurückgeholt ist nicht gelesen")
        let toolResult = line(["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "content": marked],
        ]]])
        XCTAssertNil(MidTurnDelivery.receipt(in: toolResult, expected: marked))
        XCTAssertNil(MidTurnDelivery.receipt(in: "", expected: marked))
    }

    func testOnlyLinesAfterThePasteCount() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("midturn-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try (queueLine("enqueue", marked) + "\n").write(to: url, atomically: true, encoding: .utf8)
        let source = try XCTUnwrap(MidTurnDelivery.source(url: url))
        var now = Date(timeIntervalSince1970: 0)
        let old = await MidTurnDelivery.waitForReceipt(
            source: source, expected: marked, sleep: { now += $0 }, clock: { now })
        XCTAssertNil(old, "Derselbe Text von vorhin ist keine Quittung")

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((queueLine("enqueue", marked) + "\n").utf8))
        try handle.close()
        let fresh = await MidTurnDelivery.waitForReceipt(
            source: source, expected: marked, sleep: { now += $0 }, clock: { now })
        XCTAssertEqual(fresh, .queued)
    }
}
