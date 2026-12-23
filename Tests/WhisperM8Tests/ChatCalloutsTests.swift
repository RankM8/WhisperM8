import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class CalloutSnapshotTests: XCTestCase {
    func testCalloutControls() throws {
        let suite = "SpeechSnapshot.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("demo.unavailable", forKey: PreferenceKeys.speechCalloutVoiceIdentifier)
        try render(defaults: defaults, file: "callouts", height: 1240)
        defaults.set(SaySpeechCalloutEngine.systemVoice, forKey: PreferenceKeys.speechCalloutVoiceIdentifier)
        defaults.set(AgentAlertLevel.off.rawValue, forKey: PreferenceKeys.agentAlertLevel)
        try render(defaults: defaults, file: "system", height: 1420)
    }

    private final class Silent: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        func speak(_ text: String) { XCTFail("Keine Ansage im Bildtest") }
        func stop() {}
    }

    private func render(defaults: UserDefaults, file: String, height: CGFloat) throws {
        let center = SpeechCalloutCenter(engine: Silent(), dependencies: .init(
            isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
            now: Date.init, schedule: { _, _ in }))
        let calls = ChatCallouts(defaults: defaults, center: center) { _ in "Nord" }
        let selection = CalloutChatSelection(calls: calls)
        let id = UUID()
        selection.chats = [.init(id: id, name: "Nord: Beispielprojekt")]
        selection.selected = id
        calls.configure(file == "system" ? .status : .smart, for: id, minutes: 10, wish: "Nur neue Testergebnisse und Hindernisse.")
        let output = ProcessInfo.processInfo.environment["WHISPERM8_SNAPSHOT_DIR"]
        for appearance in ViewSnapshotRenderer.Appearance.allCases {
            let view = VStack(spacing: 12) {
                HStack(spacing: 64) {
                    VStack(alignment: .leading) {
                        CalloutMenuActions(muted: .constant(false), playing: true, skip: {}, questions: [
                            .init(id: UUID(), name: "Nord"), .init(id: UUID(), name: "Süd")])
                    }
                    VStack(alignment: .leading) { CalloutMenuActions(muted: .constant(true), playing: false, skip: {}) }
                }
                Divider()
                ForEach(ChatCalloutMode.allCases, id: \.self) { mode in
                    ChatCalloutMenu(mode: .constant(mode)).frame(width: 330)
                }
                Divider()
                JarvisCalloutsSettingsPage(installedVoices: { [] }, chatSelection: selection)
            }.padding(.top, 16).defaultAppStorage(defaults)
            let png = try ViewSnapshotRenderer.pngData(view, size: CGSize(width: 720, height: height + 420),
                                                       appearance: appearance, scale: 1)
            XCTAssertFalse(png.isEmpty)
            if let output, !output.isEmpty {
                let folder = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try png.write(to: folder.appendingPathComponent("\(file)-\(appearance.rawValue).png"))
            }
        }
    }
}

@MainActor
final class ChatCalloutsTests: XCTestCase {
    private final class Engine: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        var texts = [String]()
        var stops = 0
        func speak(_ text: String) { texts.append(text) }
        func stop() { stops += 1 }
    }

    private let id = UUID()
    private let date = Date(timeIntervalSince1970: 1_000)
    private let ask = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion","id":"abc","input":{"questions":[{"question":"Welche Ansicht?","options":[{"label":"Liste (Recommended)","description":"Alle Einträge."},{"label":"Raster"}]},{"question":"Welche Farbe?","multiSelect":true,"options":[{"label":"Blau"},{"label":"Grün"}]}]}}]}}"#

    private func fixture(_ body: (ChatCallouts, SpeechCalloutCenter, Engine, UserDefaults) -> Void) {
        let suite = "SpeechTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = Engine()
        let center = SpeechCalloutCenter(engine: engine, dependencies: .init(
            isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
            now: Date.init, schedule: { _, _ in }))
        body(ChatCallouts(defaults: defaults, center: center, source: .firstPage) { _ in "Demo" }, center, engine, defaults)
    }

    func testLateWorkingDoesNotStopFollowUp() async {
        for separateResult in [true, false] {
            fixture { calls, center, engine, _ in
                calls.set(.questions, for: id)
                let wait = AgentSessionLifecycleState.awaitingInput(.question)
                let next = CalloutObservation.question(.init(id: "b", parts: ["Zwei?", "Zusatz?"]))
                calls.transition(id, from: .ready, to: .working, at: date, backgroundWork: false)
                calls.observe(.question(.init(id: "a", parts: ["Eins?"])), in: id, now: date)
                calls.transition(id, from: .working, to: wait, at: date, backgroundWork: false)
                engine.onFinish?()
                if separateResult { calls.observe(.clear, in: id, now: date) }
                calls.observe(next, in: id, now: date)
                calls.transition(id, from: wait, to: .working, at: date, backgroundWork: false)
                calls.transition(id, from: .working, to: wait, at: date, backgroundWork: false)
                calls.observe(next, in: id, now: date)
                XCTAssertEqual(center.current?.utterance, "Demo: Zwei?")
                XCTAssertTrue(center.pending.isEmpty, "Der zweite Reiter ist noch nicht sichtbar")
                XCTAssertEqual(engine.stops, 0)
                XCTAssertEqual(engine.texts, ["Demo: Eins?", "Demo: Zwei?"])
                calls.transition(id, from: wait, to: .working, at: date, backgroundWork: false)
                XCTAssertNil(center.current)
                XCTAssertTrue(center.pending.isEmpty)
            }
        }
    }

    func testBacktickChoicesSurviveButCodePathsAndIDsDoNot() throws {
        let text = "Frage: Welche Farbe?\n1. `Rot`\n2. `Blau`\nEmpfehlung: `Blau`.\n`print(1)` `git status` `/tmp/privat` `src/main.swift` `a1b2c3d4` `tool_123` `deadbeef`"
        guard case .reply(let r) = CalloutObservation.reply(text: text, id: id, date: date) else { return XCTFail() }
        XCTAssertEqual(r.parts, ["Frage: Welche Farbe? 1. Rot 2. Blau Empfehlung: Blau."])
        let structured = ask.replacingOccurrences(of: "Liste", with: "`Kurze Liste`")
            .replacingOccurrences(of: "Raster", with: "`Raster`")
            .replacingOccurrences(of: "Alle Einträge.", with: "`doWork()` `src/file` `abc12345`")
        guard case .question(let q) = CalloutObservation.read(structured, event: nil, replyID: nil) else { return XCTFail() }
        XCTAssertTrue(q.parts[0].contains("Option 1: Kurze Liste"))
        XCTAssertTrue(q.parts[0].contains("Option 2: Raster"))
        for value in ["`", "doWork", "src", "abc12345"] { XCTAssertFalse(q.parts[0].contains(value)) }
    }

    func testInlineChoicesDoNotExposeOtherInlineCode() throws {
        let text = "Frage: `Hell` oder `Dunkel`?\n1. `Rot` mit `git status` und `fooBar`\n2. `Blau`\n3. `deadbeef`\n4. `src/main.swift`\n5. `abc123`"
        guard case .reply(let r) = CalloutObservation.reply(text: text, id: id, date: date) else { return XCTFail() }
        XCTAssertEqual(r.parts, ["Frage: Hell oder Dunkel? 1. Rot mit und 2. Blau 3. 4. 5."])
        guard case .reply(let result) = CalloutObservation.reply(text: "Ausgabe: `Rot` und `ls`", id: id, date: date) else { return XCTFail() }
        XCTAssertEqual(result.parts, ["Ausgabe: und"])
    }

    func testCodeSampleDoesNotBecomeAQuestionAndIdentifiersStaySilent() throws {
        let text = """
        ```swift
        let value: String?
        ```
        Frage: Welche Farbe?
        1. `Rot` (src/privat.swift) 9ea1b2c3
        2. `Blau` ./intern/tool toolu_0123456789
        """
        guard case .reply(let reply) = CalloutObservation.reply(text: text, id: id, date: date) else { return XCTFail() }
        XCTAssertEqual(reply.parts, ["Frage: Welche Farbe? 1. Rot 2. Blau"])
        let example = "```\nFrage: `Rot` oder `Blau`?\nlet hidden = true\n```"
        guard case .reply(let code) = CalloutObservation.reply(text: example, id: id, date: date) else { return XCTFail() }
        XCTAssertFalse(code.question)
        XCTAssertFalse(code.parts.joined().contains("hidden"))
    }

    func testTwoChatsWithDictationAndLateWorkingWhileQueued() async {
        let suite = "SpeechTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = UUID(), engine = Engine()
        var time = date, recording = false
        var retry: (@MainActor () -> Void)?
        let center = SpeechCalloutCenter(engine: engine, dependencies: .init(
            isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { recording },
            now: { time }, schedule: { _, action in retry = action }))
        let calls = ChatCallouts(defaults: defaults, center: center, source: .firstPage) { $0 == other ? "Süd" : "Nord" }
        let wait = AgentSessionLifecycleState.awaitingInput(.question)
        for chat in [id, other] {
            calls.set(.questions, for: chat)
            calls.transition(chat, from: .working, to: wait, at: time, backgroundWork: false)
            calls.observe(.question(.init(id: "eins", parts: ["Farbe?"])), in: chat, now: time)
        }
        recording = true
        center.holdForRecording()
        time.addTimeInterval(10)
        retry?()
        XCTAssertNil(center.current)
        XCTAssertEqual(center.pending.count, 2)
        calls.observe(.clear, in: id, now: time)
        calls.observe(.question(.init(id: "zwei", parts: ["Größe?"])), in: id, now: time)
        calls.transition(id, from: wait, to: .working, at: time, backgroundWork: false)
        calls.transition(id, from: .working, to: wait, at: time, backgroundWork: false)
        recording = false
        retry?()
        XCTAssertEqual(center.current?.sessionID, other)
        engine.onFinish?()
        XCTAssertEqual(engine.texts, ["Nord: Farbe?", "Süd: Farbe?", "Nord: Größe?"])
        center.setMuted(true)
        XCTAssertNil(center.current)
        XCTAssertTrue(center.pending.isEmpty)
        center.setMuted(false)
        retry?()
        XCTAssertNil(center.current)
    }

    func testHandoverRestoresModeButDoesNotReplayOpenQuestion() throws {
        let manifest = HandoverManifest(chatID: id.uuidString, kind: "claude", pid: 42, cols: 80, rows: 24,
                                        sendsInterruptOnStop: true)
        let received = try JSONDecoder().decode(HandoverManifest.self, from: JSONEncoder().encode(manifest))
        let adopted = try XCTUnwrap(UUID(uuidString: received.chatID))
        fixture { calls, _, engine, defaults in
            let wait = AgentSessionLifecycleState.awaitingInput(.question)
            let event = CalloutObservation.read(ask, event: nil, replyID: nil)
            calls.set(.questions, for: id)
            calls.transition(id, from: .working, to: wait, at: date, backgroundWork: false)
            calls.observe(event, in: id, now: date)
            XCTAssertEqual(engine.texts.count, 1)
            calls.reset(id)
            let fresh = Engine()
            let center = SpeechCalloutCenter(engine: fresh, dependencies: .init(
                isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
                now: Date.init, schedule: { _, _ in }))
            let resumed = ChatCallouts(defaults: defaults, center: center, source: .firstPage) { _ in "Demo" }
            XCTAssertEqual(resumed.mode(adopted), .questions)
            resumed.observe(event, in: adopted, now: date)
            resumed.transition(adopted, from: .launching, to: wait, at: date, backgroundWork: false)
            XCTAssertTrue(fresh.texts.isEmpty)
            XCTAssertTrue(center.pending.isEmpty)
            resumed.observe(.clear, in: adopted, now: date)
            resumed.observe(.question(.init(id: "neu", parts: ["Weiter?"])), in: adopted, now: date)
            XCTAssertEqual(fresh.texts, ["Demo: Weiter?"])
        }
    }

    func testJarvisDefaultCannotUndoExplicitOffAcrossResume() throws {
        XCTAssertEqual(try SpeakCLIArguments.parse(["--mode", "fragen"]), .mode("fragen"))
        XCTAssertThrowsError(try SpeakCLIArguments.parse(["--mode", "fremd"]))
        fixture { calls, center, _, defaults in
            XCTAssertEqual(calls.mode(id), .requested)
            calls.set(.always, for: id, onlyIfUnset: true)
            XCTAssertEqual(calls.mode(id), .always)
            calls.set(.off, for: id)
            let resumed = ChatCallouts(defaults: defaults, center: center, source: .firstPage) { _ in "Demo" }
            resumed.set(.always, for: id, onlyIfUnset: true)
            XCTAssertEqual(resumed.mode(id), .off)
            XCTAssertEqual(resumed.mode(UUID()), .requested)
        }
    }

    func testOpenQuestionAndMatchingAnswer() throws {
        guard case .question(let q) = CalloutObservation.read(ask, event: nil, replyID: nil) else { return XCTFail() }
        XCTAssertEqual(q.parts.count, 2)
        XCTAssertTrue(q.parts[0].contains("empfohlen"))
        XCTAssertTrue(q.parts[0].contains("Option 2: Raster"))
        XCTAssertTrue(q.parts[1].contains("Mehrfachauswahl"))
        let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"abc"}]}}"#
        XCTAssertEqual(CalloutObservation.read(ask + "\n" + result, event: nil, replyID: nil), .clear)
        XCTAssertEqual(CalloutObservation.read(ask + "\n" + result.replacingOccurrences(of: "abc", with: "other"), event: nil, replyID: nil), .question(q))
    }

    func testBothSignalOrdersFastFollowUpAndCancellation() async {
        fixture { calls, center, engine, defaults in
            calls.set(.questions, for: id)
            let event = CalloutObservation.read(ask, event: nil, replyID: nil)
            calls.transition(id, from: .ready, to: .working, at: date, backgroundWork: false)
            calls.observe(event, in: id, now: date)
            XCTAssertTrue(engine.texts.isEmpty)
            calls.transition(id, from: .working, to: .awaitingInput(.question), at: date, backgroundWork: false)
            calls.observe(event, in: id, now: date)
            XCTAssertTrue(center.pending.isEmpty)
            engine.onFinish?()
            XCTAssertEqual(engine.texts.count, 1, "Das Sprachende ist keine Antwort")
            calls.transition(id, from: .awaitingInput(.question), to: .working, at: date, backgroundWork: false)
            XCTAssertEqual(engine.stops, 0)
            calls.transition(id, from: .working, to: .awaitingInput(.question), at: date, backgroundWork: false)
            calls.observe(.question(.init(id: "def", parts: ["Neue Frage?"])), in: id, now: date)
            XCTAssertEqual(engine.texts.last, "Demo: Neue Frage?")
            center.holdForRecording()
            calls.observe(.clear, in: id, now: date)
            XCTAssertTrue(center.pending.isEmpty)
            let resumed = ChatCallouts(defaults: defaults, center: center, source: .firstPage) { _ in "Demo" }
            resumed.transition(id, from: .launching, to: .awaitingInput(.question), at: date, backgroundWork: false)
            resumed.observe(.question(.init(id: "def", parts: ["Neue Frage?"])), in: id, now: date)
            XCTAssertTrue(center.pending.isEmpty)
        }
    }

    func testTurnOnlyOnceAndNeverForAbortedOrManualTurn() async {
        fixture { calls, _, engine, _ in
            calls.set(.always, for: id)
            let reply = CalloutObservation.reply(text: "Fertig.", id: UUID(), date: date)
            calls.transition(id, from: .ready, to: .working, at: date, backgroundWork: false)
            calls.transition(id, from: .working, to: .turnDone, at: date, backgroundWork: false)
            calls.observe(reply, in: id, now: date)
            calls.observe(reply, in: id, now: date)
            engine.onFinish?()
            calls.transition(id, from: .turnDone, to: .working, at: date, backgroundWork: false)
            calls.manual(id)
            calls.observe(.reply(.init(id: "2", date: date, parts: ["Test"], question: false, important: false)), in: id, now: date)
            calls.transition(id, from: .working, to: .turnDone, at: date, backgroundWork: false)
            calls.transition(id, from: .turnDone, to: .working, at: date, backgroundWork: false)
            calls.observe(reply, in: id, now: date)
            calls.transition(id, from: .working, to: .ready, at: date, backgroundWork: false)
            XCTAssertEqual(engine.texts, ["Demo: Fertig."])
        }
    }

    func testModeFilterAndPrivateText() throws {
        guard case .reply(let reply) = CalloutObservation.reply(text: "Frage: Welche Farbe?\nEmpfehlung: Blau.\nFrage: Welche Größe?", id: id, date: date) else { return XCTFail() }
        XCTAssertEqual(reply.parts.count, 2)
        XCTAssertTrue(reply.parts[0].contains("Empfehlung"))
        XCTAssertEqual(ChatCalloutMode.allCases.filter { $0.reads(reply, longTurn: false) }, [.always, .questions, .important, .smart, .status])
        guard case .reply(let regular) = CalloutObservation.reply(text: "Fertig. Passwort: Beispiel", id: id, date: date) else { return XCTFail() }
        XCTAssertFalse(regular.parts[0].contains("Beispiel"))
        XCTAssertEqual(ChatCalloutMode.allCases.filter { $0.reads(regular, longTurn: false) }, [.always])
        XCTAssertTrue(ChatCalloutMode.important.reads(regular, longTurn: true))
    }

    func testWatcherUsesTheSameTailAndKeepsAllOptions() throws {
        let path = URL(fileURLWithPath: "/example")
        let entry = WatchedSession(id: id, provider: .claude, cwd: "/", externalSessionID: "abc",
                                   transcriptURL: path, lastTurnFinishedAt: nil)
        func read(_ tail: String, enabled: Bool = true) -> CalloutObservation? {
            let stamp = AgentTranscriptFileStat(mtime: date, size: tail.utf8.count)
            return AgentSessionRuntimeWatcher.pollSnapshot(for: entry, readCallouts: enabled, now: date,
                statProvider: { _ in stamp }, tailProvider: { _, _ in tail }, urlResolver: { _ in nil }).callout
        }
        let long = ask.replacingOccurrences(of: "Alle Einträge.", with: String(repeating: "Beispiel ", count: 45))
        XCTAssertNil(read(long, enabled: false))
        guard case .question(let q) = read(long) else { return XCTFail() }
        XCTAssertTrue(q.parts[0].contains("Option 2: Raster"))
        let result = #"{"type":"assistant","timestamp":"2026-01-01T00:00:02.000Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Wichtig: Beispiel."}]}}"#
        guard case .reply(let reply) = read(result) else { return XCTFail() }
        XCTAssertTrue(reply.important)
        XCTAssertEqual(reply.parts, ["Wichtig: Beispiel."])
    }

    func testQuestionMayPrecedeWorkingAndSameWaitingStateMayCoverTwoQuestions() async {
        fixture { calls, center, engine, _ in
            calls.set(.always, for: id)
            calls.observe(.question(.init(id: "1", parts: ["Alt?", "Zweiter Reiter?"])), in: id, now: date)
            calls.transition(id, from: .ready, to: .working, at: date, backgroundWork: false)
            calls.transition(id, from: .working, to: .awaitingInput(.question), at: date, backgroundWork: false)
            calls.observe(.question(.init(id: "2", parts: ["Neu?"])), in: id, now: date)
            XCTAssertEqual(engine.texts, ["Demo: Alt?", "Demo: Neu?"])
            XCTAssertTrue(center.pending.isEmpty)
            calls.transition(id, from: .awaitingInput(.question), to: .awaitingInput(.permission), at: date, backgroundWork: false)
            XCTAssertNil(center.current)
            calls.observe(.question(.init(id: "3", parts: ["Falsch?"])), in: id, now: date)
            XCTAssertNil(center.current)
        }
    }

    func testNoLossAcrossChatsAndNoReplayAfterMuteOrAnswer() async {
        fixture { calls, center, engine, _ in
            let chats = (0..<7).map { _ in UUID() }
            for (i, chat) in chats.enumerated() {
                calls.set(.questions, for: chat)
                calls.transition(chat, from: .working, to: .awaitingInput(.question), at: date, backgroundWork: false)
                calls.observe(.question(.init(id: "q", parts: ["Frage \(i)?"])), in: chat, now: date)
            }
            XCTAssertEqual(center.pending.count, 6)
            calls.observe(.clear, in: chats[1], now: date)
            calls.set(.off, for: chats[2])
            engine.onFinish?()
            XCTAssertEqual(engine.texts.count, 2)
            // Die erste Frage ist vorgelesen, aber noch nicht beantwortet.
            XCTAssertTrue(engine.texts.last?.contains("5") == true)
            engine.onFinish?()
            XCTAssertEqual(engine.texts.last, "Demo: Frage 3?")
            center.setMuted(true)
            center.setMuted(false)
            calls.observe(.question(.init(id: "q", parts: ["Frage 5?"])), in: chats[5], now: date)
            XCTAssertNil(center.current)
            XCTAssertTrue(center.pending.isEmpty)
        }
    }
}
