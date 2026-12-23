import XCTest
@testable import WhisperM8

@MainActor
final class SaySpeechCalloutTests: XCTestCase {
    private final class Native: SelectableCalloutVoice {
        var onFinish: (() -> Void)?
        var identifier: String?
        var spoken = [String]()
        var stopped = 0
        func speak(_ text: String) { spoken.append(text) }
        func stop() { stopped += 1 }
    }

    private var choice: String? = "macos-system"
    private let native = Native()
    private var finished = 0
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func fake(_ script: String) throws -> SaySpeechCalloutEngine {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let executable = folder.appendingPathComponent("silent")
        try ("#!/bin/sh\n" + script).write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let engine = SaySpeechCalloutEngine(native: native, selection: { [unowned self] in choice },
                                            resolve: { (executable, ["PATH": "/usr/bin:/bin"]) })
        engine.onFinish = { [weak self] in self?.finished += 1 }
        addTeardownBlock { [folder] in try? FileManager.default.removeItem(at: folder) }
        return engine
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<300 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Testprozess meldet sich nicht")
        throw CocoaError(.executableNotLoadable)
    }

    func testRecoveryOnlyStopsRecordedOrphanWithExactIdentity() throws {
        let suite = "SayRecovery.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var start: UInt64? = 1_234_567
        var parent: Int32? = 42
        var path: String? = "/usr/bin/say"
        var stopped = [Int32]()
        let recovery = SayChildRecovery(defaults: defaults, owner: 42, parent: { _ in parent },
                                        executable: { _ in path }, started: { _ in start }, stop: { stopped.append($0) })
        recovery.remember(101)
        recovery.recover() // Der Elternprozess ist noch da.
        recovery.remember(101)
        parent = 1
        start = 1_234_568
        recovery.recover() // Wiederverwendete Prozessnummer.
        parent = 42
        recovery.remember(101)
        parent = 1
        path = "/test/other"
        recovery.recover()
        path = "/usr/bin/say"
        recovery.remember(102) // Schon beim Start kein eigenes Kind.
        recovery.recover()
        parent = 42
        recovery.remember(103)
        recovery.finished(103)
        parent = 1
        recovery.recover()
        XCTAssertTrue(stopped.isEmpty)
        parent = 42
        recovery.remember(104)
        recovery.finished(103)
        parent = 1
        recovery.recover()
        recovery.recover()
        XCTAssertEqual(stopped, [104])
    }

    func testEveryOpeningBracketIsNeutralized() async throws {
        let engine = try fake(#"/bin/cat > "$0.input""#)
        engine.speak("Test [[[slnc 50]] und [[[[text]]")
        try await until { finished == 1 }
        let input = try String(contentsOf: folder.appendingPathComponent("silent.input"))
        XCTAssertFalse(input.contains("[["))
        XCTAssertTrue(input.contains("text"))
    }

    func testOnlyStdinAndSingleFinish() async throws {
        let engine = try fake(#"""
        printf '%s\n' "$@" > "$0.args"
        /bin/cat > "$0.input"
        """#)
        let message = "-v Test mit Ümläuten und 'Anführungszeichen'"
        engine.speak(message)
        try await until { finished == 1 }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("silent.args")), "--progress\n")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("silent.input")), message)
        XCTAssertEqual(finished, 1)
        XCTAssertTrue(native.spoken.isEmpty)
    }

    func testEarlyErrorUsesAutomaticOnceEvenIfSelectionChanges() async throws {
        let engine = try fake("/bin/cat >/dev/null\nexit 2")
        engine.speak("Eins")
        choice = "demo.voice"
        try await until { !native.spoken.isEmpty }
        XCTAssertNil(native.identifier)
        XCTAssertEqual(finished, 0)
        let late = native.onFinish
        late?()
        engine.speak("Zwei")
        late?()
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(native.spoken, ["Eins", "Zwei"])
        XCTAssertEqual(native.identifier, "demo.voice")
        native.onFinish?()
        XCTAssertEqual(finished, 2)
        choice = nil
        engine.speak("Drei")
        XCTAssertNil(native.identifier)
        engine.stop()
        XCTAssertEqual(native.stopped, 1)
    }

    func testLaunchFailureAndCancelledLaunch() async throws {
        let engine = try fake("exit 0")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("silent"))
        engine.speak("Abbruch")
        engine.stop()
        engine.speak("Ersatz")
        try await until { !native.spoken.isEmpty }
        XCTAssertEqual(native.spoken, ["Ersatz"])
        XCTAssertNil(native.identifier)
        engine.stop()
        native.onFinish?()
        XCTAssertEqual(finished, 0)
    }

    func testErrorAfterProgressNeverRepeats() async throws {
        let engine = try fake("/bin/cat >/dev/null\nprintf ' 12%%\\r' >&2\nexit 1")
        engine.speak("Einmal")
        try await until { finished == 1 }
        XCTAssertTrue(native.spoken.isEmpty)
    }

    func testMuteRecordingOffAnswerAndTimeoutKillOnlyTheirChild() async throws {
        let engine = try fake(#"""
        printf '%s' "$$" > "$0.pid"
        exec /bin/sleep 20
        """#)
        let suite = "SayTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pidURL = folder.appendingPathComponent("silent.pid")
        func pid() -> Int32? { (try? String(contentsOf: pidURL)).flatMap(Int32.init) }
        for reason in ["mute", "record", "off", "answer", "timeout"] {
            var timeout: (@MainActor () -> Void)?
            let center = SpeechCalloutCenter(engine: engine, dependencies: .init(
                isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
                now: Date.init, schedule: { delay, action in if delay >= 15 { timeout = action } }))
            defer { center.shutdown() }
            let chat = UUID(), last = pid()
            let calls = ChatCallouts(defaults: defaults, center: center) { _ in "Nord" }
            calls.set(.always, for: chat)
            center.enqueueAutomatic(chat: chat, speaker: "Nord", texts: ["Weiter?"], question: true, dialog: true)
            try await until { pid() != nil && pid() != last }
            let child = try XCTUnwrap(pid())
            switch reason {
            case "mute": center.setMuted(true)
            case "record": center.holdForRecording()
            case "off": calls.set(.off, for: chat)
            case "answer": center.cancelDialog(chat: chat)
            default: try XCTUnwrap(timeout)()
            }
            try await until { kill(child, 0) == -1 }
            XCTAssertNil(center.current, reason)
            XCTAssertEqual(center.pending.count, reason == "record" ? 1 : 0, reason)
            XCTAssertTrue(native.spoken.isEmpty, reason)
        }
    }

    func testSkipStopsChildBeforeNextVoiceAndShutdownStopsWithoutFallback() async throws {
        let engine = try fake(#"""
        printf '%s' "$$" > "$0.pid"
        exec /bin/sleep 20
        """#)
        let pidURL = folder.appendingPathComponent("silent.pid")
        func pid() -> Int32? { (try? String(contentsOf: pidURL)).flatMap(Int32.init) }
        let center = SpeechCalloutCenter(engine: engine, dependencies: .init(
            isEnabled: { true }, loadMuted: { false }, storeMuted: { _ in }, isBlocked: { false },
            now: Date.init, schedule: { _, _ in }))
        defer { center.shutdown() }
        center.enqueueAutomatic(chat: UUID(), speaker: "Nord", texts: ["Eins?", "Zwei?"], question: true)
        try await until { pid() != nil }
        let first = try XCTUnwrap(pid())
        choice = nil
        center.skipCurrent()
        try await until { !native.spoken.isEmpty }
        XCTAssertEqual(kill(first, 0), -1)
        XCTAssertEqual(native.spoken, ["Nord: Zwei?"])
        native.onFinish?()
        choice = "macos-system"
        center.enqueueAutomatic(chat: UUID(), speaker: "Süd", texts: ["Drei?"], question: true)
        try await until { pid() != nil && pid() != first }
        let last = try XCTUnwrap(pid())
        center.shutdown()
        center.enqueueAutomatic(chat: UUID(), speaker: "Süd", texts: ["Vier?"], question: true)
        try await until { kill(last, 0) == -1 }
        XCTAssertNil(center.current)
        XCTAssertEqual(native.spoken.count, 1)
    }
}
