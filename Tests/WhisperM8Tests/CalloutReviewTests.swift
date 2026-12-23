import AVFoundation
import Combine
import XCTest
@testable import WhisperM8

@MainActor
final class CalloutReviewTests: XCTestCase {
    private final class Voice: SpeechCalloutEngine {
        var onFinish: (() -> Void)?
        var texts = [String]()
        var stops = 0
        func speak(_ text: String) { texts.append(text) }
        func stop() { stops += 1 }
    }

    @MainActor private final class World {
        let chat = UUID(), owner = UUID()
        let voice = Voice()
        let suite = "CalloutReview.\(UUID())"
        lazy var defaults = UserDefaults(suiteName: suite)!
        var time = Date(timeIntervalSince1970: 10_000)
        var blocked = false
        var timers: [(Date, @MainActor () -> Void)] = []
        lazy var center = SpeechCalloutCenter(engine: voice, dependencies: .init(
            isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in },
            isBlocked: { [unowned self] in blocked }, now: { [unowned self] in time },
            schedule: { [unowned self] delay, action in timers.append((time.addingTimeInterval(delay), action)) }))
        lazy var calls = ChatCallouts(defaults: defaults, center: center, source: .firstPage) { [unowned self] in $0 == owner ? "Leitung" : "Nord" }
        func advance(_ seconds: TimeInterval) {
            time.addTimeInterval(seconds)
            let ready = timers.filter { $0.0 <= time }
            timers.removeAll { $0.0 <= time }
            for (_, action) in ready { action() }
        }
        func step(_ from: AgentSessionLifecycleState, _ to: AgentSessionLifecycleState) {
            calls.transition(chat, from: from, to: to, at: time, backgroundWork: false)
        }
        func result(_ text: String) {
            calls.observe(.reply(text: text, id: UUID(), date: time), in: chat, now: time)
            step(.working, .turnDone)
        }
        func put(_ text: String, id: UUID? = nil, question: Bool = false) {
            center.enqueueAutomatic(chat: id ?? chat, speaker: "Nord", texts: [text], question: question)
        }
        func cleanup() { defaults.removePersistentDomain(forName: suite) }
    }

    private func reply(_ text: String) throws -> CalloutReply {
        guard case .reply(let reply) = CalloutObservation.reply(text: text, id: UUID(), date: Date()) else {
            XCTFail("Fehlende Antwort")
            throw CocoaError(.coderValueNotFound)
        }
        return reply
    }

    func testRhetoricalHeadingIsNotARequest() throws {
        XCTAssertFalse(try reply("Wie funktioniert das?\nDie App prüft lokal.\nWarum?\nDas ist schneller.").question)
        XCTAssertFalse(try reply("Der Test ist fertig. Warum war er rot?\nHier folgt die Erklärung.").question)
        XCTAssertTrue(try reply("Soll ich die Liste öffnen?").question)
        XCTAssertTrue(try reply("Welche Ansicht bevorzugst du?\nA) Liste\nB) Raster").question)
    }

    func testFreeQuestionKeepsOptionsAndRecommendationNotReport() throws {
        let long = String(repeating: "Beispiel ", count: 200)
        let r = try reply("Frage: Farbe?\n1. Rot \(long)\n2. Blau\nEmpfehlung: Blau.\n\nAnhang: privat\nFrage: Form?\n- Kreis\n- Quadrat\nBericht: privat")
        XCTAssertEqual(r.parts.count, 2)
        XCTAssertTrue(r.parts.allSatisfy { $0.count <= 600 && !$0.contains("privat") })
        XCTAssertTrue(r.parts.first?.contains("2. Blau Empfehlung: Blau.") == true)
        XCTAssertTrue(r.parts.last?.contains("Quadrat") == true)
    }

    func testStructuredQuestionBoundedAndLastOptionSurvives() throws {
        let long = String(repeating: "Wort ", count: 300)
        let options = ["Rot", "Blau", "Gelb", "Grün (Recommended)"].map { ["label": $0, "description": long] }
        let q: [String: Any] = ["question": "Farbe? " + long, "options": options]
        let block: [String: Any] = ["type": "tool_use", "name": "AskUserQuestion", "id": "test", "input": ["questions": [q, q]]]
        let data = try JSONSerialization.data(withJSONObject: ["type": "assistant", "message": ["content": [block]]])
        guard case .question(let question) = CalloutObservation.read(String(decoding: data, as: UTF8.self), event: nil, replyID: nil) else { return XCTFail() }
        XCTAssertEqual(question.parts.count, 2)
        XCTAssertTrue(question.parts.allSatisfy { $0.count <= 600 && $0.contains("Grün, empfohlen") && $0.contains("Rot") })
        let w = World(); defer { w.cleanup() }
        w.put(long, question: true)
        XCTAssertLessThanOrEqual(try XCTUnwrap(w.voice.texts.first).count, 640)
    }

    func testSecretsAndQuotedPathsAreNotRead() throws {
        for t in ["Das Passwort lautet ProbeWert", "Token ist ProbeWert", "password is ProbeWert", "API-Key: ProbeWert", "sk-ProbeWert", "ghp_ProbeWert", "github_pat_ProbeWert", "xoxb-ProbeWert", "AKIAProbeWert", "„/tmp/ProbeWert mit Leerzeichen“", "\"~/ProbeWert\"", "'./ProbeWert'", "“C:\\Ordner\\ProbeWert”"] {
            XCTAssertFalse(try reply("Frage: Weiter?\n1. \(t)\n2. Später").parts.joined().contains("ProbeWert"), t)
            XCTAssertFalse(try reply("Fertig. \(t)").parts.joined().contains("ProbeWert"), t)
        }
    }

    func testNewestResultSurvivesAutomaticWork() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.blocked = true
        w.put("Alt")
        w.put("Neu")
        XCTAssertEqual(w.center.pending.map(\.utterance), ["Nord: Neu"])
        w.step(.turnDone, .working)
        w.calls.observe(.clear, in: w.chat, now: w.time)
        XCTAssertEqual(w.center.pending.map(\.utterance), ["Nord: Neu"])
    }

    func testLongDictationExpiresResultsButNotQuestions() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        for _ in 0..<10 { w.put("Alt", id: UUID()) }
        XCTAssertLessThanOrEqual(w.center.pending.count, 4)
        w.put("Offen?", question: true)
        w.blocked = false
        w.advance(90)
        XCTAssertEqual(w.voice.texts, ["Nord: Offen?"])
        w.voice.onFinish?()
        XCTAssertNil(w.center.current)
    }

    func testStuckVoiceCannotBlockLaterQuestionsOrStopTheirSuccessors() {
        let w = World(); defer { w.cleanup() }
        w.put("Erste?", question: true)
        w.put("Zweite?", id: UUID(), question: true)
        w.advance(120)
        XCTAssertEqual(w.voice.stops, 1)
        XCTAssertEqual(w.voice.texts.last, "Nord: Zweite?")
        w.advance(1)
        w.voice.onFinish?()
        w.advance(1)
        w.put("Dritte?", question: true)
        w.advance(1)
        XCTAssertEqual(w.center.current?.utterance, "Nord: Dritte?")
    }

    func testPermissionDoesNotForgetLongWorkOrManualAnnouncement() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.important, for: w.chat)
        w.step(.ready, .working)
        w.advance(130)
        w.step(.working, .awaitingInput(.permission))
        w.step(.awaitingInput(.permission), .working)
        w.result("Erledigt.")
        XCTAssertEqual(w.voice.texts, ["Nord: Erledigt."])
        w.voice.onFinish?()
        w.calls.set(.always, for: w.chat)
        w.step(.turnDone, .working)
        w.calls.manual(w.chat)
        w.step(.working, .awaitingInput(.planApproval))
        w.step(.awaitingInput(.planApproval), .working)
        w.result("Doppelt.")
        XCTAssertFalse(w.voice.texts.contains("Nord: Doppelt."))
    }

    func testUnusablePremiumFallsThroughAndMissingSelectionIsVisible() {
        let voices = [("siri", "de-DE", 3), ("premium", "de-DE", 3), ("local", "de-DE", 2)]
        XCTAssertEqual(SystemSpeechCalloutEngine.bestVoiceIdentifier(language: "de", voices: voices, canLoad: { $0 == "local" }), "local")
        XCTAssertNil(SystemSpeechCalloutEngine.bestVoiceIdentifier(language: "de", voices: voices, canLoad: { _ in false }))
        XCTAssertEqual(SystemSpeechCalloutEngine.bestVoiceIdentifier(language: "de", voices: voices, canLoad: { $0 != "siri" }), "premium")
        let selected = JarvisCalloutsSettingsPage.availableSelection("siri", choices: [.init(id: "local", name: "Lokal")])
        XCTAssertEqual(selected, "")
    }

    func testBoardSpeaksOnceForSilentChatAndNeverSpeaksPermissionContent() {
        let w = World(); defer { w.cleanup() }
        let owner = w.owner
        w.calls.supervisors = { _ in [owner, owner] }
        w.calls.set(.always, for: owner)
        w.step(.working, .awaitingInput(.question))
        w.advance(3)
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich."])
        w.step(.awaitingInput(.question), .working)
        XCTAssertNil(w.center.current)
        w.calls.set(.always, for: w.chat)
        w.step(.working, .awaitingInput(.permission))
        w.step(.awaitingInput(.permission), .awaitingInput(.planApproval))
        w.calls.observe(.clear, in: w.chat, now: w.time)
        w.advance(3)
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich.", "Nord wartet auf dich."])
        w.step(.awaitingInput(.planApproval), .working)
        w.step(.working, .awaitingInput(.question))
        w.calls.observe(.question(.init(id: "id", parts: ["Weiter?"])), in: w.chat, now: w.time)
        w.advance(3)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich.", "Nord wartet auf dich.", "Nord: Weiter?"])
        w.step(.awaitingInput(.question), .working)
        w.calls.set(.off, for: owner)
        w.step(.working, .awaitingInput(.planApproval))
        w.advance(3)
        XCTAssertNil(w.center.current)
    }

    func testBoardFallbackRemovedBeforePlaybackAndWhenMuted() {
        let w = World(); defer { w.cleanup() }
        let owner = w.owner
        w.calls.supervisors = { _ in [owner] }
        w.calls.set(.always, for: owner)
        w.blocked = true
        w.step(.working, .awaitingInput(.permission))
        w.advance(3)
        XCTAssertEqual(w.center.pending.count, 1)
        w.calls.set(.off, for: owner)
        XCTAssertTrue(w.center.pending.isEmpty)
        w.calls.set(.always, for: owner)
        w.step(.awaitingInput(.permission), .working)
        w.step(.working, .awaitingInput(.question))
        w.step(.awaitingInput(.question), .working)
        w.blocked = false
        w.advance(5)
        XCTAssertTrue(w.voice.texts.isEmpty)
    }

    func testCleanupRemovesMarkersButPreservesArchivedOff() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.step(.ready, .working)
        w.result("Antwort.")
        w.calls.set(.off, for: w.owner)
        w.defaults.set("früher", forKey: "chatCallouts.question.\(w.owner)")
        w.calls.prune { $0 == w.owner ? .archived : nil }
        XCTAssertNil(w.defaults.string(forKey: "chatCallouts.reply.\(w.chat)"))
        XCTAssertNil(w.defaults.string(forKey: "chatCallouts.question.\(w.owner)"))
        XCTAssertEqual(w.calls.mode(w.owner), .off)
        XCTAssertEqual(w.calls.mode(w.chat), .requested)
        XCTAssertEqual(w.center.current?.utterance, "Nord: Antwort.")
        w.voice.onFinish?()
        XCTAssertNil(w.center.current)
    }

    func testRhetoricalListAndTrailingReportDoNotTriggerQuestions() throws {
        XCTAssertFalse(try reply("Warum ist das so?\n- Grund eins\n- Grund zwei").question)
        XCTAssertTrue(try reply("Wie soll ich fortfahren?").question)
        let question = try reply("Frage: Welche Farbe?\n1. Rot\n2. Blau\n\n- Ein langer Anhang")
        XCTAssertEqual(question.parts, ["Frage: Welche Farbe? 1. Rot 2. Blau"])
    }

    func testRunningResultFinishesBeforeQuestionAndOldTimeoutDoesNotFire() {
        let w = World(); defer { w.cleanup() }
        w.put("Alt")
        w.advance(10)
        w.put("Offen?", id: w.owner, question: true)
        w.put("Stand")
        XCTAssertEqual(w.center.current?.utterance, "Nord: Alt")
        XCTAssertEqual(w.voice.stops, 0)
        w.voice.onFinish?()
        w.advance(8)
        XCTAssertEqual(w.center.current?.utterance, "Nord: Offen?")
        w.voice.onFinish?()
        XCTAssertEqual(w.center.current?.utterance, "Nord: Stand")
    }

    func testActiveBoardNotNotesControlsAnnouncements() {
        let w = World(); defer { w.cleanup() }
        let notes = JarvisNotesStore()
        let status = CurrentValueSubject<AgentSessionRuntimeStatus?, Never>(.idle)
        var board = JarvisBoard(owner: w.owner, isActive: true, updatedAt: w.time,
                                entries: [.init(sessionID: w.chat, light: .running, updatedAt: w.time)])
        notes.start(ownerStatus: { _ in status.eraseToAnyPublisher() },
                    loadFile: { JarvisBoardFile(boards: [board]) }, isEnabled: { false })
        XCTAssertEqual(notes.calloutOwners(for: w.chat), [w.owner])
        board.entries[0].light = .parked
        notes.reload()
        XCTAssertEqual(notes.calloutOwners(for: w.chat), [])
        board.entries[0].light = .running
        notes.reload()
        status.send(.stopped)
        XCTAssertEqual(notes.calloutOwners(for: w.chat), [])
    }

    func testBoardOwnerHearsRealAnswerDespiteBackgroundWork() {
        let w = World(); defer { w.cleanup() }
        let owner = w.owner
        w.calls.supervisors = { _ in [owner] }
        w.calls.set(.always, for: owner)
        w.calls.transition(owner, from: .ready, to: .working, at: w.time, backgroundWork: false)
        w.calls.observe(.reply(text: "Wichtig: Die Prüfung ist fertig.", id: UUID(), date: w.time), in: owner, now: w.time)
        w.calls.transition(owner, from: .working, to: .turnDone, at: w.time, backgroundWork: true)
        XCTAssertEqual(w.voice.texts, ["Leitung: Wichtig: Die Prüfung ist fertig."])
    }

    func testSingleAutomaticChatAnnouncesPermissionButNeverItsContents() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.step(.ready, .working)
        w.step(.working, .awaitingInput(.permission))
        w.advance(2)
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich."])
        w.step(.awaitingInput(.permission), .working)
        XCTAssertNil(w.center.current)
    }

    func testLateQuestionReplacesQueuedBoardHintOnlyOnce() {
        let w = World(); defer { w.cleanup() }
        let owner = w.owner
        w.calls.supervisors = { _ in [owner] }
        w.calls.set(.always, for: owner)
        w.calls.set(.questions, for: w.chat)
        w.blocked = true
        w.step(.working, .awaitingInput(.question))
        w.advance(3)
        w.calls.observe(.question(.init(id: "a", parts: ["Farbe?", "Form?"])), in: w.chat, now: w.time)
        w.blocked = false
        w.advance(1)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts, ["Nord: Farbe?"])
        XCTAssertNil(w.center.current, "Ohne Seitenwechsel keine Folgefrage")
    }

    private var wake: String { "[Board] „Beispiel“ (eins): ruht\nStand prüfen und das Board nachführen." }

    private func turn(_ prompt: String, _ response: String) throws -> CalloutObservation {
        let user: [String: Any] = ["type": "user", "message": ["role": "user", "content": prompt]]
        let assistant: [String: Any] = ["type": "assistant", "message": ["role": "assistant", "content": [["type":"text", "text":response]], "stop_reason":"end_turn"]]
        let first = try prompt == wake ? CalloutTranscriptFixture.plugin(prompt) : String(decoding: JSONSerialization.data(withJSONObject: user), as: UTF8.self)
        let tail = first + "\n" + String(decoding: try JSONSerialization.data(withJSONObject: assistant), as: UTF8.self)
        return CalloutObservation.read(tail, event: .assistantMessageStopped(timestamp: Date(), stopReason: "end_turn"), replyID: UUID())
    }

    func testBoardWakeSkipsOnlyRoutineNotRealAnswer() throws {
        XCTAssertEqual(try turn(wake, "Board abgeglichen."), .clear)
        for text in ["Board aktualisiert.", "Nichts Neues.", "Keine Änderungen.", "Board abgeglichen!", "Board abgeglichen", "Der Test ist fertig."] {
            guard case .reply(let reply) = try turn(wake, text) else { XCTFail(text); continue }
            XCTAssertEqual(reply.parts, [text])
        }
        for (prompt, text) in [("Was ist passiert?", "Board aktualisiert."), (wake, "Ergebnis: Alles fertig."), (wake, "Wichtig: Freigabe fehlt."), (wake, "Frage: Weiter?"), (wake, "Die Datei wurde erstellt.")] {
            guard case .reply = try turn(prompt, text) else { return XCTFail(text) }
        }
    }
}

@MainActor
extension CalloutReviewTests {
    func testVoiceListIsCachedOffMainAndRefreshed() async {
        let catalog = CalloutVoiceCatalog {
            XCTAssertFalse(Thread.isMainThread)
            return [(UUID().uuidString, "de-DE", 2)]
        }
        let now = Date()
        let first = await catalog.voices(at: now).first?.0
        let next = await catalog.voices(at: now.addingTimeInterval(30)).first?.0
        let later = await catalog.voices(at: now.addingTimeInterval(600)).first?.0
        XCTAssertNotNil(first)
        XCTAssertEqual(first, next)
        XCTAssertNotEqual(first, later)
    }

    func testOnlyActualInputInSameChatOvertakesSpeech() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.step(.ready, .working)
        w.result("Fertig.")
        w.step(.turnDone, .working)
        w.calls.userInput(w.owner)
        XCTAssertEqual(w.voice.stops, 0)
        w.calls.userInput(w.chat)
        XCTAssertEqual(w.voice.stops, 1)
        w.blocked = true
        w.put("Neu")
        w.calls.userInput(w.chat)
        XCTAssertTrue(w.center.pending.isEmpty)
        XCTAssertFalse(ChatCallouts.isTyping(keyCode: 8, modifiers: .command, characters: "c"))
        XCTAssertFalse(ChatCallouts.isTyping(keyCode: 125, modifiers: [], characters: ""))
        XCTAssertTrue(ChatCallouts.isTyping(keyCode: 36, modifiers: [], characters: "\r"))
        XCTAssertTrue(ChatCallouts.isTyping(keyCode: 0, modifiers: [], characters: "a"))
    }

    func testDialogStillEndsAfterSwitchToOnRequest() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.questions, for: w.chat)
        w.step(.working, .awaitingInput(.question))
        w.calls.observe(.question(.init(id: "r", parts: ["Weiter?"])), in: w.chat, now: w.time)
        w.calls.set(.requested, for: w.chat)
        XCTAssertEqual(w.center.current?.utterance, "Nord: Weiter?")
        w.step(.awaitingInput(.question), .working)
        XCTAssertNil(w.center.current)
    }

    func testWaitHintDoesNotInterruptAndLateQuestionFollowsIt() {
        let w = World(); defer { w.cleanup() }
        let jarvis = w.owner
        w.calls.supervisors = { _ in [jarvis] }
        w.calls.set(.always, for: jarvis)
        w.calls.set(.questions, for: w.chat)
        w.put("Ergebnis", id: UUID())
        w.step(.working, .awaitingInput(.question))
        w.advance(2)
        XCTAssertEqual(w.voice.texts, ["Nord: Ergebnis"])
        w.voice.onFinish?()
        w.calls.observe(.question(.init(id: "eins", parts: ["Weiter?"])), in: w.chat, now: w.time)
        XCTAssertEqual(w.voice.stops, 0)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts, ["Nord: Ergebnis", "Nord wartet auf dich.", "Nord: Weiter?"])
    }

    func testInterruptedJarvisRestartsAfterOpenQuestions() {
        let w = World(); defer { w.cleanup() }
        let jarvis = w.owner
        w.calls.supervisors = { _ in [jarvis] }
        w.calls.set(.always, for: jarvis)
        w.calls.transition(jarvis, from: .ready, to: .working, at: w.time, backgroundWork: false)
        w.calls.observe(.reply(text: "Antwort.", id: UUID(), date: w.time), in: jarvis, now: w.time)
        w.calls.transition(jarvis, from: .working, to: .turnDone, at: w.time, backgroundWork: false)
        w.put("Frage?", question: true)
        w.center.holdForRecording()
        w.advance(120)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts, ["Leitung: Antwort.", "Nord: Frage?", "Leitung: Antwort."])
    }

    func testTwoMinuteDictationThenQuestionJarvisAndFreshResult() throws {
        let w = World(); defer { w.cleanup() }
        let jarvis = w.owner
        w.calls.supervisors = { _ in [jarvis] }
        w.calls.set(.always, for: jarvis)
        w.calls.set(.questions, for: w.chat)
        w.blocked = true
        w.center.holdForRecording()
        w.calls.transition(jarvis, from: .ready, to: .working, at: w.time, backgroundWork: false)
        w.calls.observe(.reply(text: "Antwort.", id: UUID(), date: w.time), in: jarvis, now: w.time)
        w.calls.transition(jarvis, from: .working, to: .turnDone, at: w.time, backgroundWork: false)
        w.advance(1)
        w.calls.transition(jarvis, from: .turnDone, to: .working, at: w.time, backgroundWork: false)
        w.calls.observe(try turn(wake, "Board abgeglichen."), in: jarvis, now: w.time)
        w.calls.transition(jarvis, from: .working, to: .turnDone, at: w.time, backgroundWork: false)
        w.advance(9)
        w.put("Alt eins", id: UUID())
        w.step(.working, .awaitingInput(.question))
        w.calls.observe(.question(.init(id: "a", parts: ["Weiter?"])), in: w.chat, now: w.time)
        w.advance(50)
        w.put("Alt zwei", id: UUID())
        w.advance(50)
        w.put("Frisch", id: UUID())
        XCTAssertTrue(w.voice.texts.isEmpty)
        w.blocked = false
        w.advance(10)
        for _ in 0..<3 { w.voice.onFinish?() }
        XCTAssertEqual(w.voice.texts, ["Nord: Weiter?", "Leitung: Antwort.", "Nord: Frisch"])
        XCTAssertNil(w.center.current)
    }

    func testJarvisCannotBeEvictedAndOnlyLatestQueuedAnswerRemains() {
        let w = World(); defer { w.cleanup() }
        let id = w.owner
        w.calls.supervisors = { _ in [id] }
        w.calls.set(.always, for: id)
        w.blocked = true
        for text in ["Alt", "Neu"] {
            w.calls.transition(id, from: .turnDone, to: .working, at: w.time, backgroundWork: false)
            w.calls.observe(.reply(text: text, id: UUID(), date: w.time), in: id, now: w.time)
            w.calls.transition(id, from: .working, to: .turnDone, at: w.time, backgroundWork: false)
        }
        for _ in 0..<10 { w.put("Routine", id: UUID()) }
        XCTAssertEqual(w.center.pending.first?.utterance, "Leitung: Neu")
        XCTAssertEqual(w.center.pending.count, 5)
        w.blocked = false
        w.advance(120)
        XCTAssertEqual(w.voice.texts, ["Leitung: Neu"])
    }

    func testAutomaticWakeAndModeChangeDoNotStopFreeQuestion() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.step(.ready, .working)
        w.result("Frage: Weiter?")
        w.step(.turnDone, .working)
        w.calls.observe(.clear, in: w.chat, now: w.time)
        w.calls.set(.questions, for: w.chat)
        XCTAssertEqual(w.center.current?.utterance, "Nord: Frage: Weiter?")
        XCTAssertEqual(w.voice.stops, 0)
        w.calls.set(.off, for: w.chat)
        XCTAssertNil(w.center.current)
    }

    func testLateDetailsAfterSpokenWaitAndExplicitOff() {
        let w = World(); defer { w.cleanup() }
        let jarvis = w.owner
        w.calls.supervisors = { _ in [jarvis] }
        w.calls.set(.always, for: jarvis)
        w.calls.set(.questions, for: w.chat)
        w.step(.working, .awaitingInput(.question))
        w.advance(3)
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich."])
        w.voice.onFinish?()
        for _ in 0..<2 { w.calls.observe(.question(.init(id: "a", parts: ["Farbe?"])), in: w.chat, now: w.time) }
        XCTAssertEqual(w.voice.texts, ["Nord wartet auf dich.", "Nord: Farbe?"])
        w.step(.awaitingInput(.question), .working)
        w.calls.set(.off, for: w.chat)
        w.step(.working, .awaitingInput(.permission))
        w.advance(3)
        XCTAssertNil(w.center.current)
    }

    func testManualAnnouncementDoesNotHideFreeQuestion() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.always, for: w.chat)
        w.step(.ready, .working)
        w.calls.manual(w.chat)
        w.result("Alles grün. Soll ich mergen?")
        XCTAssertEqual(w.voice.texts, ["Nord: Soll ich mergen?"])
    }

    func testQuestionsAreSentencesNotEveryMentionOfYou() throws {
        let r = try reply("Alles grün. Soll ich mergen? Gibst du den Merge frei?")
        XCTAssertTrue(r.question)
        XCTAssertEqual(r.parts, ["Soll ich mergen?", "Gibst du den Merge frei?"])
        XCTAssertFalse(try reply("Was macht der Dienst, wenn du schläfst?").question)
        let many = try reply(String(repeating: "Frage: Weiter?\n", count: 40))
        XCTAssertEqual(many.parts.count, 4)
    }

    private func structured(_ question: String, options: [String]) throws -> String {
        let q: [String: Any] = ["question": question, "options": options.map { ["label": $0] }]
        let block: [String: Any] = ["type": "tool_use", "name": "AskUserQuestion", "id": "test", "input": ["questions": [q]]]
        let data = try JSONSerialization.data(withJSONObject: ["type": "assistant", "message": ["content": [block]]])
        guard case .question(let value) = CalloutObservation.read(String(decoding: data, as: UTF8.self), event: nil, replyID: nil) else { return "" }
        return try XCTUnwrap(value.parts.first)
    }

    func testQuestionUsesSpareBudgetPreservingLastSentence() throws {
        let end = "Soll ich stattdessen die zweite Ansicht öffnen?"
        for count in [28, 500] {
            let text = String(repeating: "Beispiel ", count: count) + ". " + end
            let spoken = try structured(text, options: ["Ja", "Nein"])
            XCTAssertTrue(spoken.contains(end))
            XCTAssertTrue(spoken.contains("Option 2: Nein"))
            XCTAssertLessThanOrEqual(spoken.count, 600)
            if count == 28 { XCTAssertTrue(spoken.hasPrefix(text)) }
        }
    }

    func testConfidentialDecisionIsRedactedAsAWholeButTokenCountsAreSafe() throws {
        for secret in ["Welches Passwort?", "Welcher Schlüssel?", "Passwörter", "Tokens lauten", "PIN ist"] {
            let value = try structured(secret, options: ["Beispielwert", "Anderer Wert"])
            XCTAssertFalse(value.contains("Beispielwert"), secret)
            let free = try reply("Frage: \(secret)\n1. Beispielwert\n2. Anderer Wert\nFrage: Weiter?")
            XCTAssertFalse(free.parts.joined().contains("Beispielwert"), secret)
            XCTAssertTrue(free.parts.last?.contains("Weiter?") == true)
        }
        XCTAssertFalse(try structured("Welche Farbe?", options: ["Beispielwert", "PIN ist 1234"]).contains("Beispielwert"))
        let normal = "Token-Limit: 2.000 Token und/oder mehr."
        XCTAssertEqual(try reply(normal).parts, [normal])
    }

    func testResultBeforeToolSurvivesBoardReceipt() throws {
        let plugin = try CalloutTranscriptFixture.plugin(wake)
        let tail = #"""
        \#(plugin)
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Ergebnis: Die Prüfung ist fertig."},{"type":"tool_use","id":"x","name":"board"}],"stop_reason":"tool_use"}}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"Nicht sprechen"}]}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Board abgeglichen."}],"stop_reason":"end_turn"}}
        """#
        let event = AgentTranscriptEvent.assistantMessageStopped(timestamp: Date(), stopReason: "end_turn")
        guard case .reply(let r) = CalloutObservation.read(tail, event: event, replyID: UUID()) else { return XCTFail() }
        XCTAssertEqual(r.parts, ["Ergebnis: Die Prüfung ist fertig."])
        // Ein Arbeitssatz vor dem Werkzeug ist kein Ergebnis. Nach einer Nutzerfrage bleibt er hörbar.
        let working = tail.replacingOccurrences(of: "Ergebnis: Die Prüfung ist fertig.", with: "Ich sehe kurz nach.")
        XCTAssertEqual(CalloutObservation.read(working, event: event, replyID: UUID()), .clear)
        let asked = working.replacingOccurrences(of: plugin, with: #"{"type":"user","message":{"role":"user","content":"Wie ist der Stand?"}}"#)
        guard case .reply(let direct) = CalloutObservation.read(asked, event: event, replyID: UUID()) else { return XCTFail() }
        XCTAssertEqual(direct.parts, ["Ich sehe kurz nach."])
    }

    func testEmptyWorkspaceDoesNotEraseChoices() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.off, for: w.chat)
        w.calls.set(.always, for: w.owner)
        w.calls.prune { _ in nil }
        XCTAssertEqual(w.calls.mode(w.chat), .off)
        XCTAssertEqual(w.calls.mode(w.owner), .always)
    }
}

@MainActor
extension CalloutReviewTests {
    func testNewFreeQuestionSupersedesResultAndFreeQuestionsNotToolRound() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        func put(_ texts: [String], question: Bool = true, dialog: Bool = false) {
            w.center.enqueueAutomatic(chat: w.owner, speaker: "Leitung", texts: texts, question: question,
                                      dialog: dialog, priorityReply: true)
        }
        put(["Alt"], question: false)
        put(["Alt eins?", "Alt zwei?"])
        XCTAssertEqual(w.center.pending.map(\.utterance), ["Leitung: Alt eins?", "Leitung: Alt zwei?"])
        put(["Dialog eins?", "Dialog zwei?"], dialog: true)
        put(["Neu?"])
        XCTAssertEqual(w.center.pending.map(\.utterance), ["Leitung: Dialog eins?", "Leitung: Dialog zwei?", "Leitung: Neu?"])
        put(["Stand"], question: false)
        put(["Dialog drei?"], dialog: true)
        XCTAssertFalse(w.center.pending.contains(where: { $0.utterance.contains("Stand") }))
    }

    func testDefaultVoiceStillSubmitsTheUtterance() {
        let example = AVSpeechUtterance(string: "Beispiel")
        var submitted = [String]()
        SystemSpeechCalloutEngine.play(example, voice: nil) { submitted.append($0.speechString) }
        XCTAssertEqual(submitted, ["Beispiel"])
    }

    func testSkipOnlyAdvancesOnePartWithoutChangingMuteOrMode() {
        let w = World(); defer { w.cleanup() }
        w.calls.set(.questions, for: w.chat)
        w.center.enqueueAutomatic(chat: w.chat, speaker: "Nord", texts: ["Eins?", "Zwei?"], question: true, dialog: true)
        w.put("Ergebnis", id: w.owner)
        w.center.skipCurrent()
        XCTAssertEqual(w.voice.stops, 1)
        XCTAssertEqual(w.voice.texts, ["Nord: Eins?", "Nord: Zwei?"])
        XCTAssertEqual(w.center.pending.map(\.utterance), ["Nord: Ergebnis"])
        XCTAssertFalse(w.center.isMuted)
        XCTAssertEqual(w.calls.mode(w.chat), .questions)
        w.voice.onFinish?()
        w.voice.onFinish?()
        w.center.skipCurrent()
        XCTAssertEqual(w.voice.stops, 1)
    }

    func testEmptyCatalogIsRetriedSoon() async {
        let start = Date()
        let lock = NSLock()
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let catalog = CalloutVoiceCatalog {
            lock.withLock {
                reads.count += 1
                return reads.count == 1 ? [] : [("lokal", "de-DE", 2)]
            }
        }
        let first = await catalog.voices(at: start)
        let second = await catalog.voices(at: start.addingTimeInterval(5))
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(second.first?.0, "lokal")
    }

    func testQuestionWinsOverBackgroundForEitherSignalOrder() {
        for textFirst in [true, false] {
            for text in ["Merge freigeben?", "Frage: Weiter?", "Blockiert: Der Zugang fehlt.", "Zwischenstand."] {
                let w = World(); defer { w.cleanup() }
                w.calls.set(.always, for: w.chat)
                w.step(.ready, .working)
                let answer = CalloutObservation.reply(text: text, id: UUID(), date: w.time)
                if textFirst { w.calls.observe(answer, in: w.chat, now: w.time) }
                w.calls.transition(w.chat, from: .working, to: .turnDone, at: w.time, backgroundWork: true)
                if !textFirst { w.calls.observe(answer, in: w.chat, now: w.time) }
                XCTAssertEqual(w.voice.texts.count, text == "Zwischenstand." ? 0 : 1, text)
            }
        }
    }

    func testCrowdAnnouncesOwnersFirstThenNamesOnceThenAllDetails() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        let names = ["Nord", "Süd", "Ost", "West"]
        for name in names {
            w.center.enqueueAutomatic(chat: UUID(), speaker: name, texts: ["Erste?", "Zweite?"], question: true, dialog: true)
        }
        w.center.enqueueAutomatic(chat: w.owner, speaker: "Leitung", texts: ["Antwort"], question: false, priorityReply: true)
        w.center.enqueueAutomatic(chat: UUID(), speaker: "Leitung zwei", texts: ["Wichtig?"], question: true, dialog: true, priorityReply: true)
        w.blocked = false
        w.advance(2)
        for _ in 0..<14 where w.center.current != nil { w.voice.onFinish?() }
        XCTAssertEqual(Array(w.voice.texts.prefix(2)), ["Leitung zwei: Wichtig?", "Leitung: Antwort"])
        let summary = w.voice.texts.dropFirst(2).first ?? ""
        XCTAssertTrue(summary.contains("4") && names.allSatisfy { summary.contains($0) }, summary)
        XCTAssertEqual(Array(w.voice.texts.dropFirst(3)), names.flatMap { ["\($0): Erste?", "\($0): Zweite?"] })
        XCTAssertEqual(w.voice.stops, 0)
    }

    func testCrowdStillCountsOpenDialogAfterPriorityReply() {
        let w = World(); defer { w.cleanup() }
        for name in ["Nord", "Süd", "Ost", "West"] {
            w.center.enqueueAutomatic(chat: UUID(), speaker: name, texts: ["Weiter?"], question: true, dialog: true)
        }
        w.center.enqueueAutomatic(chat: w.owner, speaker: "Leitung", texts: ["Antwort"], question: false, priorityReply: true)
        w.voice.onFinish?()
        XCTAssertEqual(w.center.current?.utterance, "Leitung: Antwort")
        w.voice.onFinish?()
        XCTAssertTrue(w.center.current?.utterance.contains("4") == true)
        w.voice.onFinish?()
        XCTAssertEqual(w.center.current?.utterance, "Süd: Weiter?")
    }

    func testFourOverlappingQuestionsCountFirstStillOpenDialog() {
        let w = World(); defer { w.cleanup() }
        let names = ["Nord", "Süd", "Ost", "West"]
        for name in names {
            w.center.enqueueAutomatic(chat: UUID(), speaker: name, texts: ["Weiter?"], question: true, dialog: true)
        }
        XCTAssertEqual(w.voice.texts, ["Nord: Weiter?"])
        w.voice.onFinish?()
        let notice = w.voice.texts.last ?? ""
        XCTAssertTrue(notice.contains("4") && names.allSatisfy { notice.contains($0) })
        w.center.skipCurrent()
        XCTAssertEqual(w.center.current?.utterance, "Süd: Weiter?")
    }

    func testRepeatedPartsDoNotTriggerGroupAndAnsweredWaitDoesNotCount() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        let gone = UUID()
        w.center.enqueueWait(chat: gone, owner: w.owner, name: "Alt")
        for name in ["Nord", "Süd", "Ost"] {
            w.center.enqueueAutomatic(chat: UUID(), speaker: name, texts: ["Erste?", "Zweite?"], question: true, dialog: true)
        }
        w.center.cancelWait(chat: gone)
        w.blocked = false
        w.advance(2)
        XCTAssertEqual(w.voice.texts, ["Nord: Erste?"])
    }

    func testSystemVoiceDoesNotRequireCatalogEntry() {
        XCTAssertEqual(JarvisCalloutsSettingsPage.availableSelection("macos-system", choices: []), "macos-system")
        XCTAssertEqual(JarvisCalloutsSettingsPage.availableSelection("unknown", choices: []), "")
    }

    func testDictationRecountsCrowdAndKeepsUnansweredHints() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        w.center.enqueueWait(chat: w.chat, owner: w.owner, name: "West")
        for name in ["Nord", "Süd", "Ost", "Mitte"] {
            w.center.enqueueWait(chat: UUID(), owner: w.owner, name: name)
        }
        w.blocked = false
        w.advance(2)
        XCTAssertTrue(w.voice.texts.last?.contains("5 ") == true)
        w.center.holdForRecording()
        w.center.cancelDialog(chat: w.chat)
        w.advance(2)
        XCTAssertTrue(w.voice.texts.last?.contains("4 ") == true)
        XCTAssertFalse(w.voice.texts.last?.contains("West") == true)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts.count, 2)
    }

    func testDictationDropsCrowdBelowThreshold() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        for id in [w.chat, UUID(), UUID(), UUID()] { w.put("Weiter?", id: id, question: true) }
        w.blocked = false
        w.advance(2)
        XCTAssertTrue(w.voice.texts.last?.contains("4 ") == true)
        w.center.holdForRecording()
        w.center.cancel(chat: w.chat)
        w.advance(2)
        XCTAssertEqual(w.voice.texts.last, "Nord: Weiter?")
    }

    func testFourWaitHintsBecomeOneAndDoNotRepeat() {
        let w = World(); defer { w.cleanup() }
        w.blocked = true
        for name in ["Nord", "Süd", "Ost", "West"] {
            w.center.enqueueWait(chat: UUID(), owner: w.owner, name: name)
        }
        w.blocked = false
        w.advance(2)
        w.voice.onFinish?()
        XCTAssertEqual(w.voice.texts.count, 1)
        XCTAssertTrue(w.voice.texts.first?.contains("West") == true)
        XCTAssertNil(w.center.current)
    }

    func testFinalQuestionsVersusExplanations() throws {
        for question in ["Merge freigeben?", "Okay, soll ich mergen?", "Welche Variante nehmen wir?", "Ist das okay so?", "Fertig. Weiter mit Blau?"] {
            XCTAssertTrue(try reply(question).question, question)
        }
        for heading in ["Was passiert bei Stromausfall oder Absturz?", "Was macht der Dienst, wenn du schläfst?", "Wie läuft das?\nDas erkläre ich jetzt."] {
            XCTAssertFalse(try reply(heading).question, heading)
        }
    }

    func testCredentialsArePrivateButTokenCompoundsAreSpoken() throws {
        for phrase in ["Wert des Passworts", "Wert des Passwortes", "Ende des Kennwortes", "Zugangscode", "Passphrase", "Zugangsdaten:"] {
            XCTAssertFalse(try reply("Frage: \(phrase)\n1. Geheimbeispiel").parts.joined().contains("Geheimbeispiel"), phrase)
            XCTAssertFalse(try reply("\(phrase) Geheimbeispiel").parts.joined().contains("Geheimbeispiel"), phrase)
        }
        for text in ["Token-Verbrauch: 2.000 Token", "Token-Kosten und Token-Budget", "Token-Zähler", "Token-Limit"] {
            XCTAssertEqual(try reply(text).parts, [text])
        }
        XCTAssertFalse(try reply("Token-Wert: Geheimbeispiel").parts.joined().contains("Geheimbeispiel"))
    }
}
