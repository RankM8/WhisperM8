import XCTest
@testable import WhisperM8

@MainActor
final class SmartCalloutTests: XCTestCase {
    func testBothModesAlwaysReadQuestionsAndFallBackAfterLongWork() throws {
        let question = CalloutReply(id: UUID().uuidString, date: Date(), parts: ["Weiter?"], question: true, important: false)
        let result = CalloutReply(id: "done", date: Date(), parts: ["Fertig"], question: false, important: false)
        for name in ["smart", "status"] {
            let mode = try XCTUnwrap(ChatCalloutMode(rawValue: name))
            XCTAssertTrue(mode.automatic)
            XCTAssertTrue(mode.reads(question, longTurn: false))
            XCTAssertFalse(mode.reads(result, longTurn: false))
            XCTAssertTrue(mode.reads(result, longTurn: true))
        }
    }

    private final class Voice: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        var texts = [String]()
        func speak(_ text: String) { texts.append(text) }
        func stop() {}
    }

    func testConfigurationSurvivesClearAndReopeningWithoutCrossingChats() throws {
        let suite = "Smart.\(UUID())", id = UUID(), other = UUID()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let voice = Voice()
        let center = SpeechCalloutCenter(engine: voice, dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false }, now: Date.init, schedule: { _, _ in }))
        func load() -> ChatCallouts { ChatCallouts(defaults: defaults, center: center) { _ in "Nord" } }
        let calls = load()
        XCTAssertEqual(calls.settings(id).minutes, 10)
        calls.set(.off, for: other)
        calls.configure(.status, for: id, minutes: 7, wish: "Nur Tests\n" + String(repeating: "x", count: 340))
        calls.reset(id)
        let next = load()
        XCTAssertEqual(next.mode(id), .status)
        XCTAssertEqual(next.settings(id).minutes, 7)
        XCTAssertEqual(next.settings(id).wish.count, 300)
        XCTAssertFalse(next.settings(id).wish.contains("\n"))
        XCTAssertEqual(next.mode(other), .off)
        XCTAssertEqual(next.settings(other).wish, "")
        XCTAssertFalse(next.configure(.smart, for: id, minutes: 61, wish: "ungültig"))
        XCTAssertEqual(next.mode(id), .status)
        next.prune(workspaceEmpty: false) { _ in nil }
        XCTAssertEqual(load().settings(id).wish, "")
    }

    func testOnePulseForToolOrOwnBackgroundButNeverWhenHeldOrIdle() {
        let start = Date(timeIntervalSince1970: 500)
        var clock = CalloutCadence()
        func poll(_ time: Double, active: Bool = true, blocked: Bool = false) -> Bool {
            clock.claim(at: start.addingTimeInterval(time), minutes: 2, active: active, blocked: blocked)
        }
        XCTAssertFalse(poll(0))
        XCTAssertFalse(poll(119))
        XCTAssertFalse(poll(120, blocked: true))
        XCTAssertTrue(poll(122))
        XCTAssertFalse(poll(122))
        XCTAssertTrue(poll(900))
        XCTAssertFalse(poll(901))
        XCTAssertFalse(poll(1020, active: false))
        XCTAssertFalse(poll(2000))
    }

    func testRealGatesAndFallbackForBothNewModes() throws {
        let suite = "SmartGates.\(UUID())", id = UUID()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let voice = Voice()
        var bell = false, dictating = false
        let center = SpeechCalloutCenter(engine: voice, dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { dictating }, now: Date.init, schedule: { _, _ in }, isSilenced: { bell }))
        let calls = ChatCallouts(defaults: defaults, center: center) { _ in "Nord" }
        let start = Date()
        calls.configure(.status, for: id, minutes: 2)
        func poll(_ offset: Double, active: Bool = true, hold: Bool = false) -> Bool {
            calls.configuration(id, at: start.addingTimeInterval(offset), active: active, hold: hold, claim: true)["due"] as? Bool == true
        }
        XCTAssertFalse(poll(0))
        center.setMuted(true); XCTAssertFalse(poll(125)); center.setMuted(false)
        bell = true; XCTAssertFalse(poll(130)); bell = false
        dictating = true; XCTAssertFalse(poll(135)); dictating = false
        XCTAssertFalse(poll(140, hold: true))
        XCTAssertTrue(poll(141)); XCTAssertFalse(poll(142))
        XCTAssertFalse(poll(300, active: false)); XCTAssertFalse(poll(600))
        for mode in [ChatCalloutMode.smart, .status] {
            calls.set(mode, for: id)
            calls.transition(id, from: .ready, to: .working, at: start, backgroundWork: false)
            calls.manual(id)
            calls.transition(id, from: .working, to: .awaitingInput(.question), at: start, backgroundWork: false)
            calls.observe(.question(.init(id: mode.rawValue, parts: ["Farbe?"])), in: id, now: start)
            XCTAssertEqual(center.current?.utterance, "Nord: Farbe?")
            calls.observe(.clear, in: id, now: start)
            calls.transition(id, from: .awaitingInput(.question), to: .working, at: start, backgroundWork: false)
            let end = start.addingTimeInterval(145)
            calls.observe(.reply(text: "Fertig.", id: UUID(), date: end), in: id, now: end)
            calls.transition(id, from: .working, to: .turnDone, at: end, backgroundWork: false)
            XCTAssertEqual(center.current?.utterance, "Nord: Fertig.")
            voice.onFinish?()
            calls.transition(id, from: .turnDone, to: .working, at: start, backgroundWork: false)
            calls.manual(id)
            calls.observe(.reply(text: "Doppelt.", id: UUID(), date: end), in: id, now: end)
            calls.transition(id, from: .working, to: .turnDone, at: end, backgroundWork: false)
            XCTAssertNil(center.current)
        }
    }

    func testIdleTimeBeforeFirstTurnDoesNotCreateImmediateUpdate() throws {
        let suite = "SmartStart.\(UUID())", id = UUID()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SpeechCalloutCenter(engine: Voice(), dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false }, now: Date.init, schedule: { _, _ in }))
        let calls = ChatCallouts(defaults: defaults, center: center) { _ in "Nord" }
        calls.configure(.status, for: id, minutes: 2)
        let start = Date().addingTimeInterval(3600)
        calls.transition(id, from: .ready, to: .working, at: start, backgroundWork: false)
        XCTAssertEqual(calls.configuration(id, at: start, active: true, claim: true)["due"] as? Bool, false)
        XCTAssertEqual(calls.configuration(id, at: start.addingTimeInterval(120), active: true, claim: true)["due"] as? Bool, true)
    }

    func testAStaleTaskCannotWakeAChatWhenTheFileGoesAway() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        let line = #"{"type":"user","timestamp":"2026-10-11T13:47:10.000Z","toolUseResult":{"backgroundTaskId":"demo"}}"#
        try Data((line + "\n").utf8).write(to: url)
        let monitor = ClaudeBackgroundTaskMonitor.shared
        defer { monitor.forget(sessionID: id) }
        XCTAssertTrue(monitor.hasCalloutWork(id, url: url, since: .distantPast))
        XCTAssertFalse(monitor.hasCalloutWork(id, url: url, since: .distantFuture))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(monitor.hasCalloutWork(id, url: url, since: .distantPast))
    }

    func testTaskStopClosesTaskWithoutNotification() {
        var tracker = ClaudeBackgroundTaskTracker()
        let lines = [
            #"{"type":"user","timestamp":"2026-10-11T13:47:10.000Z","toolUseResult":{"backgroundTaskId":"demo"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"stop","name":"TaskStop","input":{"task_id":"demo"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"stop"}]},"toolUseResult":{"task_id":"demo","task_type":"local_bash","message":"Stopped"}}"#
        ]
        tracker.consume(Data((lines.joined(separator: "\n") + "\n").utf8))
        XCTAssertTrue(tracker.openTaskIDs().isEmpty)
    }

    func testBoardReceiptWithAttachedCalloutContextStaysQuiet() throws {
        let board = CalloutTranscriptFixture.board
        let user = try CalloutTranscriptFixture.plugin(board)
        let assistant: [String: Any] = ["type": "assistant", "message": ["role": "assistant", "content": [["type": "text", "text": "Board abgeglichen."]], "stop_reason": "end_turn"]]
        let answer = String(decoding: try JSONSerialization.data(withJSONObject: assistant), as: UTF8.self)
        func read(_ lines: String) -> CalloutObservation {
            .read(lines + "\n" + answer, event: .assistantMessageStopped(timestamp: Date(), stopReason: "end_turn"), replyID: UUID())
        }
        XCTAssertEqual(read(user), .clear)
        XCTAssertNotEqual(read(try CalloutTranscriptFixture.plugin(board, name: "other")), .clear)
        XCTAssertNotEqual(read(try CalloutTranscriptFixture.plugin(board, kind: "human")), .clear)
        XCTAssertNotEqual(read(user + "\n" + CalloutTranscriptFixture.input), .clear)
    }

    func testStatusReplyIsNotAnInboxItemAndTaskCompletionIsReal() throws {
        func user(_ text: String) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["content": text]]), as: UTF8.self)
        }
        let wake = try CalloutTranscriptFixture.plugin(CalloutTranscriptFixture.wake)
        XCTAssertFalse(try CalloutWake.isStatusReply(user(CalloutTranscriptFixture.wake)))
        XCTAssertFalse(try CalloutWake.isStatusReply(CalloutTranscriptFixture.plugin(CalloutTranscriptFixture.wake, name: "other")))
        XCTAssertFalse(try CalloutWake.isStatusReply(CalloutTranscriptFixture.plugin(CalloutTranscriptFixture.wake, kind: "human")))
        for attachment in [CalloutTranscriptFixture.input, CalloutTranscriptFixture.peer] {
            XCTAssertFalse(CalloutWake.isStatusReply(wake + "\n" + attachment))
        }
        for (name, command, pure) in [("Edit", "", false), ("Write", "", false), ("Agent", "", false), ("Bash", "pwd", true), ("Bash", "ls > out", false), ("Read", "", true), ("mcp__whisperm8__speak", "", true), ("unbekannt", "", false)] {
            let tool = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"\#(name)","input":{"command":"\#(command)"}}]}}"#
            XCTAssertEqual(CalloutWake.isStatusReply(wake + "\n" + tool), pure, name)
        }
        let background = #"{"type":"user","toolUseResult":{"backgroundTaskId":"demo"},"message":{"content":[{"type":"tool_result","tool_use_id":"demo"}]}}"#
        XCTAssertFalse(CalloutWake.isStatusReply(wake + "\n" + background))
        let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"demo"}]}}"#
        XCTAssertTrue(CalloutWake.isStatusReply(wake + "\n" + result))
        XCTAssertFalse(try CalloutWake.isStatusReply(wake + "\n" + user("<task-notification>Fertig")))
        XCTAssertFalse(try CalloutWake.isStatusReply(user("Beispiel: " + CalloutWake.prefix)))
        XCTAssertTrue(AgentControlRequestHandler.isCalloutCommand(" /voice-callout aus"))
        XCTAssertTrue(AgentControlRequestHandler.isCalloutCommand("/callout smart"))
        XCTAssertFalse(AgentControlRequestHandler.isCalloutCommand("Erkläre /callout smart"))
    }

    func testFinalAfterIntermediateSpeechIsNotDebouncedOrLost() throws {
        let suite = "Final.\(UUID())", id = UUID(), start = Date()
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let voice = Voice()
        let center = SpeechCalloutCenter(engine: voice, dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false }, now: { start }, schedule: { _, _ in }))
        let calls = ChatCallouts(defaults: prefs, center: center) { _ in "Nord" }
        calls.set(.smart, for: id)
        calls.transition(id, from: .ready, to: .working, at: start, backgroundWork: false)
        _ = center.enqueue(sessionID: id, speaker: nil, text: "Läuft")
        calls.manual(id)
        calls.toolContinued(id)
        XCTAssertEqual(center.enqueue(sessionID: id, speaker: nil, text: "Läuft", modelUpdate: true).status, "debounced")
        XCTAssertEqual(center.enqueue(sessionID: id, speaker: nil, text: "Ergebnis", modelUpdate: true), .queued(position: 2))
        calls.manual(id)
        calls.toolContinued(id)
        let end = start.addingTimeInterval(125)
        calls.observe(.reply(text: "Endstand.", id: UUID(), date: end), in: id, now: end)
        calls.transition(id, from: .working, to: .turnDone, at: end, backgroundWork: false)
        voice.onFinish?(); voice.onFinish?()
        XCTAssertEqual(voice.texts, ["Läuft", "Ergebnis", "Nord: Endstand."])
    }

    func testWakeMarkersAreNotRestoredOrLeftAfterRebinding() throws {
        let suite = "StandRestart.\(UUID())", id = UUID(), now = Date()
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let wake = CalloutWake(prefs)
        wake.reserve(id, now: now)
        XCTAssertTrue(wake.handles(id, from: .ready, to: .working, at: now))
        let restored = CalloutWake(prefs)
        XCTAssertFalse(restored.handles(id, from: .working, to: .turnDone, at: now))
        XCTAssertFalse(restored.handles(id, from: .turnDone, to: .working, at: now))
        wake.cancel(id)
        XCTAssertFalse(wake.handles(id, from: .working, to: .turnDone, at: now))
        wake.reserve(id, now: now)
        XCTAssertFalse(wake.handles(id, from: .ready, to: .working, at: now.addingTimeInterval(6)))
    }

    func testSleepAndReloadDoNotResetWakeLimitOrReplayMissedIntervals() throws {
        let suite = "SleepWake.\(UUID())", id = UUID()
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let center = SpeechCalloutCenter(engine: Voice(), dependencies: .init(isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false }, now: Date.init, schedule: { _, _ in }))
        var calls = ChatCallouts(defaults: prefs, center: center) { _ in "Nord" }
        calls.set(.status, for: id)
        let start = Date()
        func claim(_ seconds: Double, tool: Bool = false) -> Bool {
            calls.configuration(id, at: start.addingTimeInterval(seconds), active: true, claim: true, tool: tool)["due"] as? Bool == true
        }
        XCTAssertFalse(claim(0))
        XCTAssertTrue(claim(28_800))
        XCTAssertFalse(claim(28_801))
        XCTAssertTrue(claim(29_400, tool: true))
        XCTAssertTrue(claim(30_000))
        XCTAssertTrue(claim(30_600))
        calls = ChatCallouts(defaults: prefs, center: center) { _ in "Nord" }
        XCTAssertFalse(claim(31_200))
        XCTAssertFalse(claim(31_800))
        calls.userInput(id)
        XCTAssertTrue(claim(32_400))
        calls.wake.fail(id)
        XCTAssertFalse(claim(33_000))
    }

    func testLegacyQueryAndNewConfigurationAreDifferent() throws {
        XCTAssertEqual(try SpeakCLIArguments.parse(["--mode", "status"]), .mode("status"))
        XCTAssertNoThrow(try SpeakCLIArguments.parse(["--mode", "smart"]))
        XCTAssertNoThrow(try SpeakCLIArguments.parse(["--configure", "-"]))
        XCTAssertThrowsError(try SpeakCLIArguments.parse(["--configure", "Text"]))
    }
}
