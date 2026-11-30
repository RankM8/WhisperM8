import XCTest
@testable import WhisperM8

/// Der Erneuerungs-Dialog erklärt, wohin ein Code gehört, statt ihn stumm zu
/// schlucken (WM8-149): Prüfung des Code-Felds, Hinweise der CLI, Restzeit.
final class ClaudeLoginCodeInputTests: XCTestCase {
    func testShortDigitCodeIsAVerificationCodeForTheBrowser() {
        for raw in ["123456", " 123 456 ", "123-456", "1234", "1234567890"] {
            XCTAssertEqual(ClaudeLoginCodeInput.classify(raw), .verificationCode, raw)
        }
    }

    func testLongCodeWithHashGoesToTheCLITrimmed() {
        XCTAssertEqual(ClaudeLoginCodeInput.classify("  abc123#state456 \n"), .authorizationCode("abc123#state456"))
        // Ziffern allein machen noch keinen Bestätigungscode, wenn ein # dabei ist.
        XCTAssertEqual(ClaudeLoginCodeInput.classify("123456#789"), .authorizationCode("123456#789"))
    }

    func testAddressesAreNotCodes() {
        XCTAssertEqual(ClaudeLoginCodeInput.classify("http://localhost:54545/callback?code=abc&state=def"), .localAddress)
        XCTAssertEqual(ClaudeLoginCodeInput.classify("HTTP://127.0.0.1:1/callback"), .localAddress)
        XCTAssertEqual(ClaudeLoginCodeInput.classify("https://claude.ai/magic-link#abc"), .webAddress)
        XCTAssertEqual(ClaudeLoginCodeInput.classify("claude.ai/magic-link#abc"), .webAddress)
    }

    func testCodeWithoutBothHalvesIsIncomplete() {
        for raw in ["abcdef", "abc#", "#abc", "12345678901"] {
            XCTAssertEqual(ClaudeLoginCodeInput.classify(raw), .incomplete, raw)
        }
        XCTAssertEqual(ClaudeLoginCodeInput.classify(" \n"), .empty)
    }

    func testOnlyTheLongCodeHasNoProblemText() {
        XCTAssertNil(ClaudeLoginCodeInput.authorizationCode("a#b").problemText)
        for input in [ClaudeLoginCodeInput.empty, .verificationCode, .localAddress, .webAddress, .incomplete] {
            XCTAssertFalse((input.problemText ?? "").isEmpty, "\(input)")
        }
    }

    // MARK: - Hinweise der CLI

    func testAnswerBehindThePromptIsReadable() {
        let output = "Opening browser to sign in…\nIf the browser didn't open, visit: https://claude.com/x?state=1\nPaste code here if prompted > That looks like a verification code. Enter it in your browser.\n"
        XCTAssertEqual(
            ClaudeLoginProcessRunner.readableLines(in: output),
            ["That looks like a verification code. Enter it in your browser."]
        )
    }

    func testAddressesNeverBecomeANotice() {
        let output = "Sign in at: https://claude.com/x\nsee http://localhost:1/callback\nLogin successful.\n\u{1B}[2KCouldn't log in: nope\n"
        XCTAssertEqual(ClaudeLoginProcessRunner.readableLines(in: output), ["[2KCouldn't log in: nope"])
    }

    func testNoticeReachesTheControlWhileTheLoginWaits() async {
        let control = ClaudeLoginProcessControl()
        let notices = Notices()
        control.onNotice { notice in
            notices.append(notice)
            control.cancel()
        }
        let result = await ClaudeLoginProcessRunner().run(
            executable: "/bin/sh",
            arguments: ["-c", "printf 'visit: https://claude.com/n\\nPaste code here if prompted > '; read code; echo 'That looks like a verification code.' 1>&2; sleep 30"],
            environmentOverrides: [:],
            workingDirectory: NSTemporaryDirectory(),
            timeout: 20,
            control: control,
            onLoginURL: { _ in control.submit(code: "123456") }
        )
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(notices.values, ["That looks like a verification code."])
    }

    func testRemainingTimeCountsInMinutes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(ClaudeLoginRenewalSheet.remainingText(until: now.addingTimeInterval(570), now: now).contains("10"))
        XCTAssertTrue(ClaudeLoginRenewalSheet.remainingText(until: now.addingTimeInterval(125), now: now).contains("3"))
        let last = ClaudeLoginRenewalSheet.remainingText(until: now.addingTimeInterval(40), now: now)
        XCTAssertNil(last.rangeOfCharacter(from: .decimalDigits), last)
        XCTAssertEqual(ClaudeLoginRenewalSheet.remainingText(until: now.addingTimeInterval(-5), now: now), last)
    }
}

private final class Notices: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var values: [String] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func append(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        stored.append(value)
    }
}

@MainActor
final class ClaudeLoginRenewalDialogStateTests: XCTestCase {
    private func row(_ name: String) -> ClaudeLoginRenewalSession.Row {
        ClaudeLoginRenewalSession.Row(name: name, email: "\(name)@example.com", expiry: nil, isSelected: true)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Ein Login, der wartet, bis er abgebrochen wird, und mitschreibt, was die CLI bekäme.
    private func waitingSession(_ names: [String], received: Notices) -> ClaudeLoginRenewalSession {
        ClaudeLoginRenewalSession(rows: names.map(row)) { _, control, _ in
            control.attach(cancel: {}, submitCode: { received.append($0) })
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
    }

    func testVerificationCodeNeverReachesTheCLI() async {
        let received = Notices()
        let session = waitingSession(["a"], received: received)
        session.start()
        await waitUntil { session.currentName == "a" }

        XCTAssertFalse(session.submit(code: " 123 456 "))
        XCTAssertEqual(session.codeFeedback, .problem(.verificationCode))
        XCTAssertEqual(received.values, [], "die CLI wartete sonst stumm weiter")

        XCTAssertTrue(session.submit(code: " abc#def "))
        XCTAssertEqual(session.codeFeedback, .accepted)
        XCTAssertEqual(received.values, ["abc#def"])

        session.stop()
        await waitUntil { !session.isRunning }
        XCTAssertNil(session.codeFeedback)
    }

    func testDeadlineAndNoticeBelongToTheWaitingAccount() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let session = ClaudeLoginRenewalSession(rows: [row("a")]) { _, control, _ in
            control.report(notice: "Couldn't start the local listener")
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.now = { start }
        session.timeout = 600
        session.start()
        await waitUntil { session.cliNotice != nil }

        XCTAssertEqual(session.deadline, start.addingTimeInterval(600))
        XCTAssertEqual(session.cliNotice, "Couldn't start the local listener")

        session.stop()
        await waitUntil { !session.isRunning }
        XCTAssertNil(session.deadline)
        XCTAssertNil(session.cliNotice)
    }

    func testWrongOrganizationPausesTheRunLikeAWrongAccount() async {
        let attempts = Notices()
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, _, _ in
            attempts.append(name)
            return name == "a" ? .wrongOrganization(signedInAs: "a@example.com · Acme") : .renewed(endsAt: nil)
        }
        session.start()
        await waitUntil { !session.isRunning }

        XCTAssertEqual(attempts.values, ["a"])
        XCTAssertEqual(session.rows[0].status, .wrongOrganization(signedInAs: "a@example.com · Acme"))
        XCTAssertTrue(session.isPaused)
    }
}
