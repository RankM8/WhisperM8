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

    func testCodeWithInnerWhitespaceIsRejected() {
        // Die CLI liest zeilenweise und nähme nur die erste Zeile.
        for raw in ["abc#def\nand more text", "abc #def", "abc#def\tx"] {
            XCTAssertEqual(ClaudeLoginCodeInput.classify(raw), .incomplete, raw)
        }
    }

    func testOnlyASCIIDigitsCountAsAVerificationCode() {
        XCTAssertEqual(ClaudeLoginCodeInput.classify("１２３４５６"), .incomplete)
        XCTAssertEqual(ClaudeLoginCodeInput.classify("١٢٣٤٥٦"), .incomplete)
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
        let output = [
            "Sign in at: https://claude.com/x",
            "see HTTPS://Claude.com/x",
            "see http://localhost:1/callback",
            "callback on LocalHost:54545 failed",
            "listening on 127.0.0.1:54545",
            "open claude.ai/oauth/authorize?state=abc",
            "Login successful.",
            "Couldn't log in: nope",
        ].joined(separator: "\n")
        // Die Adresse wird geschwärzt, der Rest der Zeile bleibt lesbar.
        XCTAssertEqual(ClaudeLoginProcessRunner.readableLines(in: output), [
            "see […]",
            "see […]",
            "callback on […] failed",
            "listening on […]",
            "open […]",
            "Couldn't log in: nope",
        ])
    }

    func testNetworkErrorsKeepTheirUsefulPart() {
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: "connect ECONNREFUSED 127.0.0.1:54545"),
            "connect ECONNREFUSED […]"
        )
        // Ein nackter Rechnername verrät nichts und erklärt den Fehler.
        let dns = "getaddrinfo ENOTFOUND api.anthropic.com"
        XCTAssertEqual(ClaudeLoginProcessRunner.redactingAddresses(in: dns), dns)
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: "request to platform.claude.com/v1/oauth/token failed"),
            "request to […] failed"
        )
        // Auch ein Tabulator trennt Wörter.
        XCTAssertEqual(ClaudeLoginProcessRunner.redactingAddresses(in: "failed\thttps://claude.com/x?state=1 now"), "failed […] now")
        XCTAssertEqual(ClaudeLoginProcessRunner.redactingAddresses(in: "nothing to hide here"), "nothing to hide here")
    }

    func testVeryLongLineWithoutACodeIsCheckedQuickly() {
        let line = String(repeating: "a", count: 200_000) + " and " + String(repeating: "b.", count: 100_000)
        let started = Date()
        // Der lange Lauf wird geschwärzt, das Wort aus kurzen Stücken bleibt.
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: line),
            "[…] and " + String(repeating: "b.", count: 100_000)
        )
        // Gemessen rund 0,25 s. Die Grenze ist großzügig: es geht um
        // quadratisches Verhalten, und unter Last wackelte eine knappe.
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testControlSequencesAreRemovedWhole() {
        // Zeile löschen, Farbe, Hyperlink (OSC 8) und ein C1-Zeichen.
        let raw = "\u{1B}[2K\u{1B}[1;31mCouldn't\u{1B}[0m log in\u{90}: \u{1B}]8;;https://claude.com/x\u{07}nope\u{1B}]8;;\u{07}"
        XCTAssertEqual(ClaudeLoginProcessRunner.strippingControlSequences(raw), "Couldn't log in: nope")
        XCTAssertEqual(ClaudeLoginProcessRunner.readableLines(in: raw + "\n"), ["Couldn't log in: nope"])
        // Cursor sichern, Zeichensatz wählen, CSI als C1-Zeichen, OSC mit ESC \ als Ende.
        let more = "\u{1B}7\u{1B}(B\u{9B}2Knope\u{1B}]0;title\u{1B}\\ again\u{1B}8"
        XCTAssertEqual(ClaudeLoginProcessRunner.strippingControlSequences(more), "nope again")
    }

    func testPartsOfAnAddressOrACodeAreRedacted() {
        let output = [
            "&state=abc123&code_challenge=xyz",
            "see platform.Anthropic.com for details",
            "Invalid code: abcdefghijklmnopqrstuvwxyz#state",
            "redirect_uri mismatch",
            "Signing in failed: organization not allowed",
        ].joined(separator: "\n")
        // Der Rest einer umbrochenen Adresse verschwindet ganz, ein wiederholter
        // Code wird geschwärzt. „Signing in failed“ ist ein echter Fehler und
        // kein fester Ablauftext.
        XCTAssertEqual(ClaudeLoginProcessRunner.readableLines(in: output), [
            "see platform.Anthropic.com for details",
            "Invalid code: […]",
            "redirect_uri mismatch",
            "Signing in failed: organization not allowed",
        ])
    }

    func testRealShapeOfTheCLIOutputLeavesNoNotice() {
        // Die CLI schreibt die Adresse als Terminal-Hyperlink auf eine eigene Zeile.
        let url = "https://claude.com/cai/oauth/authorize?code=true&state=s"
        let output = "Opening browser to sign in…\nIf the browser didn't open, visit:\n\u{1B}]8;;\(url)\u{07}\(url)\u{1B}]8;;\u{07}\nPaste code here if prompted > "
        XCTAssertEqual(ClaudeLoginProcessRunner.readableLines(in: output), [])
    }

    func testSecretsOutsideAnAddressAreRedactedToo() {
        let body = #"POST https://platform.claude.com/v1/oauth/token {"grant_type":"authorization_code", "code":"XYZ", "code_verifier":"abc"}"#
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: body),
            #"POST […] {"grant_type":"authorization_code", […] […]"#
        )
        // Code ohne #, Token, zweites # im Wort.
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: "Invalid code: " + String(repeating: "Ab1_", count: 11)),
            "Invalid code: […]"
        )
        XCTAssertEqual(ClaudeLoginProcessRunner.redactingAddresses(in: "token sk-ant-oat01-x rejected"), "token […] rejected")
        XCTAssertEqual(
            ClaudeLoginProcessRunner.redactingAddresses(in: "bad x#1/abcdefghijklmnopqrstuvwx#state"),
            "bad […]"
        )
        // Gewöhnliche Fehlertexte bleiben, wie sie sind.
        let plain = "Token exchange failed (400): Bad Request"
        XCTAssertEqual(ClaudeLoginProcessRunner.redactingAddresses(in: plain), plain)
    }

    func testValueBehindAFieldNameIsRedactedEvenInTheNextWord() {
        func redacted(_ line: String) -> String? { ClaudeLoginProcessRunner.redactingAddresses(in: line) }
        // Feldname und Wert durch ein Leerzeichen getrennt. Alle Werte sind erfunden.
        XCTAssertEqual(redacted(#"body "code": "made-up-value-1", rejected"#), "body […] […] rejected")
        XCTAssertEqual(redacted("Invalid code: made-up-1"), "Invalid code: […]")
        XCTAssertEqual(redacted("bad state = made-up-2 here"), "bad state = […] here")
        XCTAssertEqual(redacted("got token:made-up-3"), "got […]")
        XCTAssertEqual(redacted("Authorization: Bearer made-up-4 refused"), "Authorization: Bearer […] refused")
        XCTAssertEqual(redacted("code: { made-up-5 }"), "code: { […] }")
        // Trenner allein, ein zweiter Feldname und ein geschütztes Leerzeichen sind noch kein Wert.
        XCTAssertEqual(redacted("code := made-up-7"), "code := […]")
        XCTAssertEqual(redacted("token = = made-up-11"), "token = = […]")
        XCTAssertEqual(redacted("code: 401: made-up-12"), "code: 401: […]")
        XCTAssertEqual(redacted("code: state: made-up-8"), "code: state: […]")
        XCTAssertEqual(redacted("bad code:\u{A0}made-up-9 here"), "bad code: […] here")
        XCTAssertEqual(redacted("accessToken: made-up-10"), "accessToken: […]")
        XCTAssertEqual(redacted(#"at https:\/\/example.invalid\/cb now"#), "at […] now")
        // Kein Geheimnis: Statuszahl und Fehlername bleiben lesbar.
        for plain in [
            "Request failed with status code: 401",
            "Error code: ENOTFOUND",
            "errorCode: made-up-6",
            "Couldn't log in: code expired",
            "The state of the request is unknown",
        ] {
            XCTAssertEqual(redacted(plain), plain)
        }
    }

    func testEncodedAndInvisibleSeparatorsDoNotHideAnAddress() {
        func redacted(_ line: String) -> String? { ClaudeLoginProcessRunner.redactingAddresses(in: line) }
        // Prozentkodierte Trennzeichen, einfach und doppelt.
        XCTAssertEqual(redacted("open https%3A%2F%2Fexample.invalid%2Fcb now"), "open […] now")
        XCTAssertEqual(redacted("see claude.ai%2Foauth%3Fx%3D1 again"), "see […] again")
        XCTAssertEqual(redacted("got code%3Dmade-up-1 back"), "got […] back")
        XCTAssertEqual(redacted("via https%253A%252F%252Fexample.invalid once"), "via […] once")
        XCTAssertEqual(redacted("with code%3A%20made-up-2 inside"), "with […] inside")
        // Unsichtbare Formatzeichen mitten im Muster.
        XCTAssertEqual(redacted("got co\u{200B}de=made-up-3 back"), "got […] back")
        XCTAssertEqual(redacted("on local\u{200D}host:1 now"), "on […] now")
        XCTAssertEqual(redacted("key sk-\u{AD}ant-made-up-4 seen"), "key […] seen")
        XCTAssertEqual(redacted("Invalid co\u{2060}de: made-up-5"), "Invalid co\u{2060}de: […]")
        // Ein einzelnes Prozentzeichen ist keine Kodierung.
        XCTAssertEqual(redacted("100% done"), "100% done")
    }

    func testErrorNamesInCapitalsAreNotALongCode() {
        func redacted(_ line: String) -> String? { ClaudeLoginProcessRunner.redactingAddresses(in: line) }
        let certificate = "request failed, reason: UNABLE_TO_GET_ISSUER_CERT_LOCALLY"
        XCTAssertEqual(redacted(certificate), certificate)
        // Sobald etwas anderes dazukommt, gilt die Längenregel wieder.
        XCTAssertEqual(redacted("got UNABLE_TO_GET_ISSUER_CERT_LOCALLY_x1 back"), "got […] back")
        XCTAssertEqual(redacted("got " + String(repeating: "MADEUP_a", count: 4) + " back"), "got […] back")
        // Die anderen Regeln bleiben: ein Fehlername schützt keine Adresse.
        XCTAssertEqual(redacted("at LOCALHOST:1 UNABLE_TO_VERIFY"), "at […] UNABLE_TO_VERIFY")
    }

    func testComposedFieldNamesAndQuotesInsideAWordAreRecognized() {
        func redacted(_ line: String) -> String? { ClaudeLoginProcessRunner.redactingAddresses(in: line) }
        // Mit `_` zusammengesetzte Feldnamen. Alle Werte sind erfunden.
        XCTAssertEqual(redacted("bad authorization_code: made-up-1 here"), "bad authorization_code: […] here")
        XCTAssertEqual(redacted("got oauth_token=made-up-2 back"), "got […] back")
        XCTAssertEqual(redacted("session_token : made-up-3"), "session_token : […]")
        XCTAssertEqual(redacted("the oauth_state = made-up-4 here"), "the oauth_state = […] here")
        XCTAssertEqual(redacted("oauth_redirect_uri : made-up-9"), "oauth_redirect_uri : […]")
        // Ein Anführungszeichen trennt den Feldnamen vom Zeichen davor.
        XCTAssertEqual(redacted("sent x'token':'made-up-5' twice"), "sent […] twice")
        XCTAssertEqual(redacted("sent x“token”: made-up-6"), "sent x“token”: […]")
        XCTAssertEqual(redacted(#"with 'session_token' : "made-up-7" inside"#), #"with 'session_token' : […] inside"#)
        XCTAssertEqual(redacted(#"sent {""token"":""made-up-10""} twice"#), "sent […] twice")
        // Weiter kein Feld: Namen in Binnenmajuskeln, und harmlose Werte bleiben lesbar.
        for plain in [
            "errorCode: made-up-8",
            "failed with status_code: 401",
            "exit_code: 1",
            "error_code: ENOTFOUND",
            #"{"grant_type":"authorization_code"} rejected"#,
        ] {
            XCTAssertEqual(redacted(plain), plain)
        }
    }

    func testFailureTextReadsAnAnswerBehindThePrompt() {
        let output = "Opening browser to sign in…\nPaste code here if prompted > Couldn't log in: code expired\n"
        XCTAssertEqual(ClaudeLoginRenewer.failureText(fromOutput: output, exitCode: 1), "Couldn't log in: code expired")
    }

    func testNoticeSplitAcrossTwoReadsArrivesOnce() async {
        let control = ClaudeLoginProcessControl()
        let notices = Notices()
        control.onNotice { notice in
            notices.append(notice)
            control.cancel()
        }
        let result = await ClaudeLoginProcessRunner().run(
            executable: "/bin/sh",
            arguments: ["-c", "printf 'Paste code here if prompted > That looks'; sleep 0.3; printf ' fine.\\n'; exec sleep 30"],
            environmentOverrides: [:],
            workingDirectory: NSTemporaryDirectory(),
            timeout: 20,
            control: control,
            onLoginURL: { _ in }
        )
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(notices.values, ["That looks fine."])
    }

    func testCodeWithoutAListeningCLIIsNotDelivered() {
        let control = ClaudeLoginProcessControl()
        XCTAssertFalse(control.submit(code: "abc#def"), "noch nicht angedockt")
        control.attach(cancel: {}, submitCode: { _ in })
        XCTAssertTrue(control.submit(code: "abc#def"))
        control.detach()
        XCTAssertFalse(control.submit(code: "abc#def"), "CLI schon beendet")
    }

    func testSameAddressInAnotherOrganizationWithoutAccountIDs() {
        let mine = ClaudeLoginRenewer.Identity(email: "ada@example.com", accountUUID: nil, organizationUUID: "org-1", organizationName: nil)
        var theirs = mine
        theirs.email = "ADA@example.com"
        XCTAssertNil(mine.mismatch(with: theirs))
        theirs.organizationUUID = "org-2"
        XCTAssertEqual(mine.mismatch(with: theirs), .organization)
        theirs.email = "bob@example.com"
        XCTAssertEqual(mine.mismatch(with: theirs), .account)
    }

    func testMissingOrganizationOnTheOtherSideIsNotAMatch() {
        let mine = ClaudeLoginRenewer.Identity(email: "ada@example.com", accountUUID: "acct-1", organizationUUID: "org-1", organizationName: nil)
        var theirs = mine
        theirs.organizationUUID = nil
        // Die CLI darf das Feld weglassen; „keine Angabe“ ist nicht „dieselbe“.
        XCTAssertEqual(mine.mismatch(with: theirs), .organizationUnknown)
        XCTAssertFalse(mine.matches(theirs))
        // Kennt das erwartete Konto selbst keine Organisation, gibt es nichts zu vergleichen.
        XCTAssertNil(theirs.mismatch(with: mine))
        // Ein falsches Konto bleibt ein falsches Konto, auch ohne Organisation.
        theirs.accountUUID = "acct-2"
        XCTAssertEqual(mine.mismatch(with: theirs), .account)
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
            arguments: ["-c", "printf 'If the browser did not open, visit: https://claude.com/n\\nPaste code here if prompted > '; read code; echo 'That looks like a verification code.' 1>&2; exec sleep 30"],
            environmentOverrides: [:],
            workingDirectory: NSTemporaryDirectory(),
            timeout: 20,
            control: control,
            onLoginURL: { _ in
                // Die Adresse kann ankommen, bevor der Runner angedockt hat.
                DispatchQueue.global().async {
                    for _ in 0..<2_000 {
                        if control.submit(code: "123456") { break }
                        usleep(2_000)
                    }
                }
            }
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
        // Bei null ein eigener Text, nicht mehr „weniger als eine Minute“.
        let over = ClaudeLoginRenewalSheet.remainingText(until: now.addingTimeInterval(-5), now: now)
        XCTAssertNotEqual(over, last)
        XCTAssertEqual(ClaudeLoginRenewalSheet.remainingText(until: now, now: now), over)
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

/// Reicht den Griff auf den laufenden Login aus dem Erneuerungs-Closure heraus.
private final class ControlBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ClaudeLoginProcessControl?

    var value: ClaudeLoginProcessControl? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

@MainActor
final class ClaudeLoginRenewalDialogStateTests: XCTestCase {
    private func row(_ name: String) -> ClaudeLoginRenewalSession.Row {
        ClaudeLoginRenewalSession.Row(name: name, email: "\(name)@example.com", expiry: nil, isSelected: true)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        // Bis zu fünf Sekunden: auf einem ausgelasteten Rechner reichen zwei nicht immer.
        for _ in 0..<1_000 where !condition() {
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

    func testNoticeAfterAnAcceptedCodeReplacesTheConfirmation() async {
        let controls = Notices()
        let waiting = ControlBox()
        let session = ClaudeLoginRenewalSession(rows: [row("a")]) { _, control, _ in
            control.attach(cancel: {}, submitCode: { controls.append($0) })
            waiting.value = control
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        await waitUntil { waiting.value != nil }

        // Ein Hinweis von vorher darf nicht wie die Antwort auf den Code wirken.
        waiting.value?.report(notice: "earlier hint")
        await waitUntil { session.cliNotice != nil }
        XCTAssertTrue(session.submit(code: "abc#def"))
        XCTAssertEqual(session.codeFeedback, .accepted)
        XCTAssertNil(session.cliNotice)

        // Meldet sich die CLI danach, steht nicht länger „übergeben“ daneben.
        waiting.value?.report(notice: "That code is not from this sign-in.")
        await waitUntil { session.cliNotice != nil }
        XCTAssertEqual(session.cliNotice, "That code is not from this sign-in.")
        XCTAssertNil(session.codeFeedback)

        session.stop()
        await waitUntil { !session.isRunning }
    }

    func testLateNoticeOfThePreviousAccountIsIgnored() async {
        let first = ControlBox()
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, control, _ in
            if name == "a" {
                first.value = control
                return .renewed(endsAt: nil)
            }
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        await waitUntil { session.currentName == "b" }

        first.value?.report(notice: "late line of account a")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(session.cliNotice)

        session.stop()
        await waitUntil { !session.isRunning }
    }

    func testCodeBeforeTheCLIListensIsReportedHonestly() async {
        // Die CLI ist gestartet, hat aber noch nicht angedockt.
        let session = ClaudeLoginRenewalSession(rows: [row("a")]) { _, control, _ in
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        await waitUntil { session.currentName == "a" }

        XCTAssertFalse(session.submit(code: "abc#def"))
        XCTAssertEqual(session.codeFeedback, .notDelivered)

        session.stop()
        await waitUntil { !session.isRunning }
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

    func testUnverifiableOrganizationStopsTheRun() async {
        let attempts = Notices()
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, _, _ in
            attempts.append(name)
            return .organizationUnverified
        }
        session.start()
        await waitUntil { !session.isRunning }

        // Wer weitermacht, soll den Fehler vorher gesehen haben.
        XCTAssertEqual(attempts.values, ["a"])
        XCTAssertEqual(session.rows[0].status, .failed(String(localized: "The login finished, but its organization could not be verified. Nothing was changed. Try again. If it happens again, update Claude Code, or uncheck this account to renew the others.")))
        XCTAssertEqual(session.rows[1].status, .pending)
    }

    func testUnverifiableOrganizationOfTheOnlyAccountDoesNotMentionOthers() async {
        // Beim einzigen oder letzten Konto gibt es keine anderen zu erneuern.
        var done = row("b")
        done.status = .renewed(endsAt: nil)
        let session = ClaudeLoginRenewalSession(rows: [row("a"), done]) { _, _, _ in .organizationUnverified }
        session.start()
        await waitUntil { !session.isRunning }

        XCTAssertEqual(session.rows[0].status, .failed(String(localized: "The login finished, but its organization could not be verified. Nothing was changed. Try again. If it happens again, update Claude Code.")))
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
