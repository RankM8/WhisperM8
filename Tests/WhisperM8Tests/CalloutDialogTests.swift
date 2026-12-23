import SwiftTerm
import XCTest
@testable import WhisperM8

extension CalloutDialogSource {
    // In den älteren Ablauftests steht der Dialog bereits auf seiner ersten Seite.
    static var firstPage: Self { .init(read: { _, _ in .visible(0) }, later: { _, action in action() }) }
}

@MainActor
final class CalloutDialogTests: XCTestCase {
    private final class Engine: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        var spoken: [String] = []
        var stops = 0
        func speak(_ text: String) { spoken.append(text) }
        func stop() { stops += 1 }
    }

    private let north = UUID(), south = UUID()
    private let engine = Engine()
    private var screens: [UUID: [String]] = [:]
    private var checks: [@MainActor () -> Void] = []
    private var reads = 0
    private let suite = "QuestionPages.\(UUID())"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var center = SpeechCalloutCenter(engine: engine, dependencies: .init(
        isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
        now: Date.init, schedule: { _, _ in }))
    private lazy var source = CalloutDialogSource(read: { [unowned self] id, question in
        reads += 1
        return CalloutPage.detect(screens[id], question: question)
    }, later: { [unowned self] _, action in checks.append(action) })
    private lazy var calls = ChatCallouts(defaults: defaults, center: center, source: source) { [north] in $0 == north ? "Nord" : "Süd" }
    private let prompts = ["Welche Farbe?", "Welche Tiere?", "Welche Form?"]
    private let footer = "Enter to select · Tab/Arrow keys to navigate · Esc to cancel"
    private var review: [String] { ["← ☒ Farbe ☒ Tiere ☒ Form ✔ Submit →", "Review your answers", "Welche Form?", "❯ 1. Submit answers", footer] }

    private func page(_ i: Int, body: String? = nil, marked: Bool = false) -> [String] {
        let tabs = ["Farbe", "Tiere", "Form"].enumerated().map { ($0.offset < i ? "☒ " : "☐ ") + $0.element }
        return ["← " + tabs.joined(separator: "  ") + "  ✔ Submit →", body ?? prompts[i],
                marked ? "  1. [✔] A" : "❯ 1. [ ] A", "  2. [ ] B", "  3. Type something.", "  4. Chat about this", footer]
    }

    private func begin(_ chat: UUID, tool: String = "test", texts: [String]? = nil) throws {
        let questions: [[String: Any]] = (texts ?? prompts).enumerated().map { ["question": $0.element, "multiSelect": $0.offset == 1,
            "options": [["label": "A (Recommended)"], ["label": "B"]]] }
        let block: [String: Any] = ["type": "tool_use", "name": "AskUserQuestion", "id": tool, "input": ["questions": questions]]
        let row: [String: Any] = ["type": "assistant", "message": ["content": [block]]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
        calls.set(.questions, for: chat)
        calls.observe(CalloutObservation.read(json, event: nil, replyID: nil), in: chat, now: Date())
        calls.transition(chat, from: .working, to: .awaitingInput(.question), at: Date(), backgroundWork: false)
    }

    private func tick() {
        let work = checks
        checks.removeAll()
        work.forEach { $0() }
    }
    private func settle() { tick(); tick(); XCTAssertTrue(checks.isEmpty) }
    private func cleanup() { defaults.removePersistentDomain(forName: suite) }

    private func scrolled(_ lines: [String]) -> [String] {
        let sink = Sink()
        let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 100, rows: 16, scrollback: 500))
        let output = (1...100).map { "Vorher \($0)" } + lines
        terminal.feed(text: output.joined(separator: "\r\n"))
        terminal.buffer.yDisp = 0
        XCTAssertFalse(ControllerScreenCapture.bottomLines(of: terminal).lines.contains { $0.full.contains("Submit") })
        return ControllerScreenCapture.calloutLines(of: terminal).lines.map(\.full)
    }

    func testShortTileCanRecoverOnlyTheCurrentOverflowingDialog() throws {
        defer { cleanup() }
        let sink = Sink()
        let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 100, rows: 5, scrollback: 100))
        func feed(_ lines: [String]) {
            terminal.feed(text: lines.joined(separator: "\r\n"))
            screens[north] = ControllerScreenCapture.calloutLines(of: terminal).lines.map(\.full)
        }
        try begin(north)
        feed(page(1))
        calls.userInput(north); settle()
        XCTAssertTrue(engine.spoken.last?.contains("Welche Tiere?") == true)
        feed(["", "Fertig.", "❯ "])
        calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 2)
        XCTAssertNil(center.current)
    }

    func testSingleScrolledOrClippedReadsImmediatelyAndArrowsNeverStopIt() throws {
        defer { cleanup() }
        let question = "Do you want to choose?\n1. Rot\n2. Blau\n" + String(repeating: "Details ", count: 32) + "Welche Farbe?"
        for (i, first) in [question, "Would you like to proceed with green?"].enumerated() {
            screens[north] = i == 0 ? scrolled(["☐ Farbe", first, "❯ 1. A", footer]) : ["  2. B", footer]
            let initial = reads
            try begin(north, tool: "einzeln\(i)", texts: [first])
            XCTAssertEqual(engine.spoken.count, i + 1)
            XCTAssertTrue(engine.spoken.last?.contains(i == 0 ? "Welche Farbe?" : "proceed with green?") == true)
            XCTAssertTrue(engine.spoken.last?.contains("Option 2: B.") == true)
            settle(); XCTAssertEqual(reads, initial)
            calls.dialogKey(north, escape: false); settle()
            XCTAssertEqual(center.current?.sessionID, north)
            screens[north] = ["❯ "]; calls.userInput(north); settle()
            XCTAssertEqual(engine.spoken.count, i + 1)
            calls.observe(.clear, in: north, now: Date())
            XCTAssertNil(center.current)
        }
    }

    func testDictatedAnswerEndsTheQuestionButNotTheNextOne() throws {
        defer { cleanup() }
        screens[north] = page(0)
        try begin(north)
        XCTAssertEqual(engine.spoken.count, 1)
        // Der Start der Aufnahme unterbricht und stellt die Frage zurück.
        center.holdForRecording()
        calls.dialogText(north)
        XCTAssertNil(center.current)
        XCTAssertTrue(center.pending.isEmpty)
        settle()
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = page(1)
        calls.userInput(north)
        settle()
        XCTAssertTrue(center.pending.contains { $0.utterance.contains("Welche Tiere?") }
            || engine.spoken.last?.contains("Welche Tiere?") == true)
    }

    func testThreeScrolledQuestionsMatchBeforeApprovalWordsAndLists() throws {
        defer { cleanup() }
        let texts = [prompts[0], "Do you want to choose an animal?", "Would you like to proceed?\n1. Kreis\n2. Quadrat\nWelche Form?"]
        screens[north] = scrolled(page(0))
        try begin(north, texts: texts)
        XCTAssertEqual(engine.spoken.count, 1)
        XCTAssertEqual(reads, 0)
        for index in 1...2 {
            screens[north] = scrolled(page(index, body: texts[index]))
            calls.userInput(north); settle()
            XCTAssertEqual(engine.spoken.count, index + 1)
            XCTAssertTrue(engine.spoken.last?.contains(index == 1 ? "animal?" : "Welche Form?") == true)
        }
        screens[north] = nil; calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 3)
    }

    func testEscapeWithDialogStillOpenAndSelectionKeepSpeaking() throws {
        defer { cleanup() }
        screens[north] = page(0); try begin(north); settle()
        calls.dialogKey(north, escape: true); settle()
        XCTAssertTrue(calls.dialogs.isOpen(north))
        calls.dialogKey(north, escape: false); settle()
        XCTAssertEqual(engine.stops, 0)
        screens[north] = page(1); calls.userInput(north); settle()
        XCTAssertTrue(engine.spoken.last?.contains("Welche Tiere?") == true)
        screens[north] = page(1, marked: true); calls.userInput(north); settle()
        XCTAssertEqual(engine.stops, 1)
        XCTAssertNotNil(center.current)
    }

    func testNoHintOnSelectionWithTruncatedFirstPageOrClosedDialog() throws {
        defer { cleanup() }
        try begin(north)
        screens[north] = page(0, body: "… abgeschnitten", marked: true)
        calls.userInput(north); settle()
        XCTAssertEqual(engine.stops, 0)
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = ["❯ "]
        calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 1)
        XCTAssertNil(center.current)
    }

    func testMutedAndInvalidatedChecksNeverReadTerminal() throws {
        defer { cleanup() }
        center.setMuted(true)
        try begin(north); settle()
        calls.userInput(north); settle()
        center.setMuted(false)
        calls.userInput(north); center.setMuted(true); center.setMuted(false); settle()
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(engine.spoken.isEmpty)
    }

    func testThreePagesWithFastAnswerMultiSelectBackAndReview() throws {
        defer { cleanup() }
        screens[north] = page(0)
        try begin(north); settle()
        XCTAssertTrue(engine.spoken.first?.hasPrefix("Nord: Welche Farbe?") == true)
        XCTAssertTrue(engine.spoken.first?.contains("empfohlen") == true)
        XCTAssertTrue(center.pending.isEmpty)
        calls.userInput(north)
        XCTAssertNotNil(center.current, "Eine Taste allein ist keine bestätigte Antwort")
        screens[north] = page(1); settle()
        XCTAssertEqual(engine.stops, 1)
        XCTAssertTrue(engine.spoken.last?.contains("Welche Tiere? Mehrfachauswahl") == true)
        calls.userInput(north); screens[north] = page(1, marked: true); settle()
        calls.userInput(north); screens[north] = page(0); settle()
        calls.userInput(north); screens[north] = page(1); settle()
        XCTAssertEqual(engine.spoken.count, 2)
        calls.userInput(north); screens[north] = page(2); settle()
        XCTAssertTrue(engine.spoken.last?.contains("Welche Form?") == true)
        engine.onFinish?()
        calls.userInput(north); screens[north] = review; settle()
        XCTAssertEqual(engine.spoken.count, 3)
        calls.observe(.clear, in: north, now: Date())
        XCTAssertTrue(calls.dialogs.targets.isEmpty)
    }

    func testFreeTextAndLateRedrawDoNotAdvanceByKeystroke() throws {
        defer { cleanup() }
        screens[north] = page(0); try begin(north); settle()
        let initial = reads
        for _ in 0..<15 { calls.userInput(north) }
        screens[north]?[4] = "❯ 3. Welche Form?"
        settle()
        XCTAssertLessThanOrEqual(reads - initial, 2)
        XCTAssertEqual(engine.spoken.count, 1)
        calls.userInput(north); tick()
        screens[north] = page(1, body: "Welche\nTiere?"); settle()
        XCTAssertEqual(engine.spoken.count, 2)
        XCTAssertTrue(engine.spoken.last?.contains("Welche Tiere?") == true)
    }

    func testUnreadableAndAmbiguousNeverGuessAndNoReplayAfterMute() throws {
        defer { cleanup() }
        try begin(north); settle()
        XCTAssertTrue(engine.spoken.first?.contains("Welche Farbe?") == true)
        calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = page(0); calls.userInput(north); settle()
        XCTAssertTrue(engine.spoken.last?.contains("Farbe?") == true)
        screens[north] = page(1, body: "Abgeschnitten…"); calls.userInput(north); settle()
        XCTAssertTrue(engine.spoken.last?.contains(String(localized: "Next question in chat.")) == true)
        screens[north] = page(1); calls.userInput(north)
        center.setMuted(true); center.setMuted(false); settle()
        XCTAssertEqual(engine.spoken.count, 2)
    }

    func testEscapeAndTwoIndependentMenuTargets() throws {
        defer { cleanup() }
        screens[north] = page(0); screens[south] = page(0)
        try begin(north); try begin(south); settle()
        XCTAssertEqual(Set(calls.dialogs.targets.map(\.id)), [north, south])
        XCTAssertEqual(center.pending.count, 1)
        calls.userInput(north); screens[north] = page(1)
        calls.dialogKey(north, escape: true)
        screens[north] = ["❯ "]
        calls.observe(.clear, in: north, now: Date()); settle()
        XCTAssertEqual(calls.dialogs.targets.map(\.id), [south])
        XCTAssertEqual(center.current?.sessionID, south)
        calls.dialogKey(south, escape: false); screens[south] = page(1); settle()
        XCTAssertTrue(engine.spoken.last?.hasPrefix("Süd: Welche Tiere?") == true)
        XCTAssertFalse(engine.spoken.contains { $0.contains("Nord: Welche Tiere?") })
        calls.transition(south, from: .awaitingInput(.question), to: .working, at: Date(), backgroundWork: false)
        XCTAssertTrue(calls.dialogs.targets.isEmpty)
        XCTAssertNil(center.current)
    }

    func testUnansweredTabsAndReviewAreSilentAndPendingReadExpires() throws {
        defer { cleanup() }
        screens[north] = page(0); try begin(north); settle()
        var preview = page(1)
        preview[0] = "← ☐ Farbe ☐ Tiere ☐ Form ✔ Submit →"
        screens[north] = preview; calls.dialogKey(north, escape: false); settle()
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = review; calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = page(2); calls.userInput(north)
        calls.observe(.clear, in: north, now: Date()); settle()
        XCTAssertEqual(engine.spoken.count, 1)
    }

    func testSelectionCannotLoseAnUnspokenPageBehindAnotherChat() throws {
        defer { cleanup() }
        screens[north] = page(0); screens[south] = page(0)
        try begin(north); try begin(south); settle()
        calls.dialogKey(south, escape: false)
        calls.userInput(south)
        screens[south] = page(0, marked: true)
        settle()
        engine.onFinish?()
        XCTAssertEqual(center.current?.sessionID, south)
        XCTAssertTrue(engine.spoken.last?.hasPrefix("Süd: Welche Farbe?") == true)
        calls.userInput(south); settle()
        XCTAssertEqual(center.current?.sessionID, south)
        XCTAssertEqual(engine.spoken.count, 2)
    }

    func testClippedReviewAndPermissionHaveNoNextQuestionHint() throws {
        defer { cleanup() }
        screens[north] = page(0); try begin(north); settle()
        screens[north] = Array(review.dropFirst()); calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 1)
        screens[north] = ["Do you want to proceed?", "❯ 1. Yes", "  2. No", "Esc to cancel"]
        calls.userInput(north); settle()
        XCTAssertEqual(engine.spoken.count, 1)
    }

    func testSinglePageUsesOnlyMatchedSanitizedText() throws {
        defer { cleanup() }
        let json = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"demo","name":"AskUserQuestion","input":{"questions":[{"question":"Welches Passwort?","options":[{"label":"Beispielwert"}]}]}}]}}"#
        screens[north] = ["☐ Auswahl", "Welches Passwort?", "❯ 1. Beispielwert", "  2. Chat about this", footer]
        calls.set(.always, for: north)
        calls.transition(north, from: .working, to: .awaitingInput(.question), at: Date(), backgroundWork: false)
        calls.observe(CalloutObservation.read(json, event: nil, replyID: nil), in: north, now: Date())
        settle()
        XCTAssertEqual(engine.spoken.count, 1)
        XCTAssertFalse(engine.spoken.joined().contains("Passwort"))
        XCTAssertFalse(engine.spoken.joined().contains("Beispielwert"))
        XCTAssertFalse(engine.spoken.joined().contains(String(localized: "Next question in chat.")))
    }

    func testHandoverKeepsPositionAndNextPageStillWorks() throws {
        defer { cleanup() }
        screens[north] = page(0); try begin(north); settle()
        calls.userInput(north); screens[north] = page(1); settle()
        calls.reset(north)
        calls = ChatCallouts(defaults: defaults, center: center, source: source) { _ in "Nord" }
        try begin(north); settle()
        XCTAssertEqual(engine.spoken.count, 2)
        calls.userInput(north); screens[north] = page(2); settle()
        XCTAssertEqual(engine.spoken.count, 3)
        XCTAssertTrue(engine.spoken.last?.contains("Welche Form?") == true)
    }

    private final class Sink: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    func testSwiftTermReadsLongDialogButNotHiddenText() {
        let sink = Sink()
        let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 100, rows: 30))
        let q = CalloutQuestion(id: "dialog", parts: prompts)
        func read(_ style: Int) -> CalloutPage {
            var lines = page(1, body: "\u{1b}[\(style)mWelche Tiere?\u{1b}[0m")
            lines.insert(contentsOf: Array(repeating: "     Erläuterung", count: 15), at: 3)
            terminal.feed(text: "\u{1b}[2J\u{1b}[H" + lines.joined(separator: "\r\n"))
            let capture = ControllerScreenCapture.calloutLines(of: terminal)
            return CalloutPage.detect(capture.lines.map(\.full), question: q)
        }
        XCTAssertEqual(read(1), .visible(1))
        XCTAssertNotEqual(read(8), .visible(1), "Unsichtbare Zellen sind kein sichtbarer Fragetext")
    }

    func testNoMatchingOnOptionOrHistoryOrDuplicatePrompt() {
        let q = CalloutQuestion(id: "x", parts: prompts)
        XCTAssertEqual(CalloutPage.detect(["Welche Tiere?"] + page(0), question: q), .visible(0))
        XCTAssertEqual(CalloutPage.detect(page(0, body: "Welche Farbe?") + ["Enter to submit"], question: q), .silent)
        let duplicate = CalloutQuestion(id: "x", parts: [prompts[0], prompts[0], prompts[2]])
        XCTAssertEqual(CalloutPage.detect(page(0), question: duplicate), .unknown(answered: 0))
        XCTAssertEqual(CalloutPage.detect(["Welche Farbe?", "❯ 1. Yes", "Esc to cancel · Tab to amend"], question: q), .silent)
    }
}
