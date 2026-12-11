import XCTest
@testable import WhisperM8

// Login-Erneuerung: was nach dem Schreiben in den Eintrag des Profils geprüft wird,
// und was passiert, wenn das Schreiben scheitert.

final class ClaudeLoginRenewerWriteTests: ClaudeLoginRenewerTestCase {
    // MARK: Abgleich nach dem Schreiben

    private let takenOut = ClaudeLoginRenewer.Outcome.failed(String(localized: "The account of this profile changed while the new login was being saved. The new login was removed again. Open a chat with this account; if Claude asks you to sign in, log in there (/login)."))
    private let leftInPlace = ClaudeLoginRenewer.Outcome.failed(String(localized: "The account of this profile changed while the new login was being saved. The login now in the profile was left in place."))
    private let notRemoved = ClaudeLoginRenewer.Outcome.failed(String(localized: "The account of this profile changed while the new login was being saved, and the new login could not be removed again. Open a chat with this account and log in there again (/login)."))
    private let overwritten = ClaudeLoginRenewer.Outcome.failed(String(localized: "Another Claude process overwrote the new login. Renew this account again."))
    private let unchecked = ClaudeLoginRenewer.Outcome.failed(String(localized: "The new login was saved, but the Keychain entry of this account could not be read afterwards to check it. Open a chat with this account; if Claude asks you to sign in, renew this account again."))

    func testHalfWrittenTerminalLoginOfAnotherAccountGetsItsEntryBack() async throws {
        // Konto B meldet sich im Terminal für dieses Profil an. Sein Eintrag
        // steht schon, die Kontodaten des Profils nennen noch Konto A: der
        // Abgleich vor dem Schreiben passt, unser Login ersetzt den von B.
        // Lesen 1 = Bestand, 2 = Rücklesen, 3 = Nachprüfung. Bis dahin hat
        // der Terminal-Login auch die Kontodaten geschrieben.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        keychain.beforeRead = { [self] read, count in
            guard read == service, count == 3 else { return }
            writeProfileAccount(other)
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret), "der Login von B steht wieder im Eintrag")
    }

    func testTakingTheLoginBackLeavesNoEntryWhereNoneWas() async {
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = nil
        let other = otherAccount
        keychain.beforeRead = { [self] read, count in
            guard read == service, count == 3 else { return }
            writeProfileAccount(other)
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertNil(keychain[service])
    }

    func testTakingBackKeepsWhatElseChangedInTheEntry() async throws {
        // Zwischen Nachprüfung (Lesen 3) und Rücknahme (Lesen 4) kam im
        // Eintrag ein MCP-Login dazu. Getauscht wird nur `claudeAiOauth`.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        keychain.beforeRead = { [self, keychain] read, count in
            guard read == service else { return }
            if count == 3 { writeProfileAccount(other) }
            if count == 4, var now = try? entry(service) {
                now["mcpOAuth"] = ["notion": ["accessToken": "added-late"]]
                keychain?[service] = String(data: try! JSONSerialization.data(withJSONObject: now), encoding: .utf8)
            }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        let now = try entry(service)
        XCTAssertEqual((now["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "b-rt")
        XCTAssertNotNil((now["mcpOAuth"] as? [String: Any])?["notion"])
    }

    func testLoginIsNotTakenBackOnceTheEntryHoldsAnotherOne() async {
        // Vor der Rücknahme (Lesen 4) hat der Terminal-Login seinen Eintrag
        // noch einmal geschrieben. Der bleibt, wie er ist.
        let service = profiles.keychainService(forProfile: "work")
        let other = otherAccount
        let later = #"{"claudeAiOauth":{"accessToken":"b-at-2","refreshToken":"b-rt-2"}}"#
        keychain.beforeRead = { [self, keychain] read, count in
            guard read == service else { return }
            if count == 3 { writeProfileAccount(other) }
            if count == 4 { keychain?[service] = later }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, leftInPlace)
        XCTAssertEqual(keychain[service], later)
    }

    func testUnreadableEntryIsNotTouchedWhenTakingBack() async throws {
        let service = profiles.keychainService(forProfile: "work")
        let other = otherAccount
        var writes = 0
        keychain.afterWrite = { written in if written == service { writes += 1 } }
        keychain.beforeRead = { [self, keychain] read, count in
            guard read == service else { return }
            if count == 3 { writeProfileAccount(other) }
            if count == 4 { keychain?.unreadable = [service] }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "The account of this profile changed while the new login was being saved, and the new login could not be removed again. Open a chat with this account and log in there again (/login).")))
        XCTAssertEqual(writes, 1, "nur das erste Schreiben")
        XCTAssertTrue(keychain.deleted.filter { $0 == service }.isEmpty)
    }

    func testHalfWrittenTerminalLoginIsAlsoCaughtAfterTheSecondWrite() async throws {
        // In der ersten Wartezeit schreibt der Terminal-Login von Konto B
        // seinen Eintrag; die Kontodaten nennen noch A. Die Nachprüfung
        // (Lesen 3) findet unseren Login nicht, der Abgleich passt, also wird
        // neu zusammengeführt und über B geschrieben (Lesen 4 = Bestand,
        // 5 = Rücklesen). Erst in der zweiten Wartezeit schreibt der
        // Terminal-Login auch die Kontodaten. Ohne diese Wartezeit käme der
        // letzte Abgleich zu früh.
        let service = profiles.keychainService(forProfile: "work")
        let other = otherAccount
        let otherEntry = otherSecret
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self, keychain] _ in
            waits += 1
            if waits == 1 { keychain?[service] = otherEntry }
            if waits == 2 { writeProfileAccount(other) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(waits, 2)
        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret), "der Login von B steht wieder im Eintrag")
    }

    func testTakingBackNeverPutsOurOwnLoginBack() async throws {
        // Die Nachprüfung scheitert nur am Lesen (Lesen 3), unser Login steht
        // im Eintrag. Lesen 4 liest ihn als Bestand, es wird noch einmal
        // dasselbe geschrieben. Wechselt danach das Konto des Profils, muss
        // zurückkommen, was vor dem ERSTEN Schreiben im Eintrag stand.
        let service = profiles.keychainService(forProfile: "work")
        let other = otherAccount
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self] _ in
            waits += 1
            if waits == 2 { writeProfileAccount(other) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(oldSecret))
    }

    func testLoginIsTakenBackWhenTheCheckOnlyFailedToRead() async throws {
        // Der Eintrag von Konto B stand schon, wir haben darüber geschrieben.
        // In der Wartezeit nennen die Kontodaten B, und die Nachprüfung
        // (Lesen 3) scheitert nur am Lesen: unser Login steht noch im Eintrag
        // und darf dort nicht bleiben.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 ? [service] : []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self] _ in writeProfileAccount(other) }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret))
    }

    func testLoginIsTakenBackWhenTheSecondCheckOnlyFailedToRead() async throws {
        // Vorher gab es keinen Eintrag. Wartezeit 1: ein laufender Chat
        // schreibt seinen alten Stand, es wird neu zusammengeführt (Lesen 4 =
        // Bestand, 5 = Rücklesen). Wartezeit 2: die Kontodaten nennen Konto B,
        // und die Nachprüfung (Lesen 6) scheitert nur am Lesen.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = nil
        let other = otherAccount
        let stale = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"}}"#
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 6 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self, keychain] _ in
            waits += 1
            if waits == 1 { keychain?[service] = stale }
            if waits == 2 { writeProfileAccount(other) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(stale), "zurück kommt, was das zweite Schreiben ersetzt hat")
    }

    func testLoginOverwrittenAgainAfterTheSecondWriteIsNotWrittenAThirdTime() async {
        let service = profiles.keychainService(forProfile: "work")
        let stale = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"}}"#
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [keychain] _ in
            waits += 1
            keychain?[service] = stale
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
        XCTAssertEqual(keychain[service], stale)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 2)
    }

    // MARK: Rücknahme scheitert oder findet nichts

    func testFailedTakeBackSaysSoAndDoesNotTryAgain() async throws {
        // Die Rücknahme (Lesen 4) will den Login von Konto B zurücksetzen,
        // das Schreiben scheitert: mit Status 1, oder das Rücklesen weicht ab
        // (98). Es bleibt bei dem einen Versuch.
        for corrupt in [false, true] {
            let service = profiles.keychainService(forProfile: "work")
            keychain[service] = otherSecret
            keychain.failWritesFor = []
            keychain.corruptWritesFor = []
            keychain.resetReadCounts()
            writeProfileAccount(account)
            let other = otherAccount
            keychain.beforeRead = { [self, keychain] read, count in
                guard read == service else { return }
                if count == 3 { writeProfileAccount(other) }
                guard count == 4 else { return }
                if corrupt { keychain?.corruptWritesFor = [service] } else { keychain?.failWritesFor = [service] }
            }
            let attempts = keychain.writeAttempts.count
            let deletions = keychain.deleted.count
            let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
            let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

            XCTAssertEqual(outcome, notRemoved)
            XCTAssertEqual(keychain.writeAttempts.dropFirst(attempts).filter { $0 == service }.count, 2, "unser Schreiben und ein Versuch der Rücknahme")
            // Mit Status 1 steht unser Login noch im Eintrag. Mit 98 liegt dort
            // ein verstümmeltes Stück; nachgesehen wird bei der Rücknahme nicht.
            let stored = (try? JSONSerialization.jsonObject(with: Data((keychain[service] ?? "").utf8))) as? [String: Any]
            XCTAssertEqual((stored?["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, corrupt ? nil : "new-rt")
            XCTAssertFalse(keychain.deleted.dropFirst(deletions).contains(service))
        }
    }

    func testEntryGoneBeforeTakingBackIsLeftGone() async {
        // Vor der Rücknahme (Lesen 4) hat sich jemand abgemeldet: der Eintrag
        // fehlt. Er wird weder neu angelegt noch gelöscht.
        let service = profiles.keychainService(forProfile: "work")
        let other = otherAccount
        keychain.beforeRead = { [self, keychain] read, count in
            guard read == service else { return }
            if count == 3 { writeProfileAccount(other) }
            if count == 4 { keychain?[service] = nil }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, leftInPlace)
        XCTAssertNil(keychain[service])
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
        XCTAssertFalse(keychain.deleted.contains(service))
    }

    // MARK: Kontodaten beim letzten Abgleich nicht lesbar

    func testEmptiedAccountDataIsCheckedAgainAfterTheFullDelay() async throws {
        // Konto B meldet sich im Terminal für dieses Profil an. Sein Eintrag
        // steht schon, unser Login ersetzt ihn. In der ersten Wartezeit leert
        // die CLI die Kontodaten: kein Konto, also „nicht lesbar“, auch beim
        // zweiten Versuch kurz darauf. Erst in der vollen Wartezeit danach
        // trägt sie Konto B ein.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        var delays: [TimeInterval] = []
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.settleDelay = 1.5
        renewer.profileReadRetryDelay = 0.2
        renewer.wait = { [self] seconds in
            delays.append(seconds)
            if delays.count == 1 { try? Data(#"{"numStartups":8}"#.utf8).write(to: jsonURL) }
            if delays.count == 3 { writeProfileAccount(other) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(delays, [1.5, 0.2, 1.5], "nach dem Schreiben, zweiter Leseversuch, volle Wartezeit")
        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret), "der Login von B steht wieder im Eintrag")
    }

    func testAccountDataReadableAgainAfterTheFullDelayCountsAsRenewed() async throws {
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let intact = try Data(contentsOf: jsonURL)
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { _ in
            waits += 1
            if waits == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if waits == 2 { try? intact.write(to: jsonURL) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(waits, 2)
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }

    func testProfileStillUnreadableAfterTheFullDelayCountsAsRenewed() async throws {
        // Auch nach der vollen Wartezeit kein Hinweis auf ein anderes Konto:
        // der Abgleich vor dem Schreiben passte, unser Login steht im Eintrag.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { _ in
            waits += 1
            if waits == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(waits, 2, "nach dem Schreiben und die volle Wartezeit vor dem zweiten Abgleich")
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }

    func testLoginGoneDuringTheFullDelayIsNotReportedAsRenewed() async {
        // Kontodaten nicht lesbar, und in der vollen Wartezeit verschwindet
        // unser Login aus dem Eintrag (Abmelden im Terminal).
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [keychain] _ in
            waits += 1
            if waits == 1 { try? Data(#"{"numStartups":8}"#.utf8).write(to: jsonURL) }
            if waits == 2 { keychain?[service] = nil }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, overwritten)
        XCTAssertNil(keychain[service])
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
    }

    func testLoginOverwrittenDuringTheFullDelayIsNotReportedAsRenewed() async throws {
        // Nach der vollen Wartezeit passen die Kontodaten wieder, im Eintrag
        // steht aber der alte Stand eines laufenden Chats.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let intact = try Data(contentsOf: jsonURL)
        let stale = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"}}"#
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [keychain] _ in
            waits += 1
            if waits == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if waits == 2 {
                try? intact.write(to: jsonURL)
                keychain?[service] = stale
            }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, overwritten)
        XCTAssertEqual(keychain[service], stale)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1, "kein Nachschreiben")
    }

    func testEntryUnreadableAfterTheFullDelayIsNotReportedAsRenewed() async {
        // Lesen 4 = Nachsehen nach der vollen Wartezeit.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            if count == 3 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if count == 4 { keychain?.unreadable = [service] }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, unchecked)
    }

    // MARK: Nachprüfung scheitert am Lesen

    func testEntryUnreadableAtTheCheckIsNotCalledOverwritten() async throws {
        // Unser Login ist geschrieben, danach lässt sich der Eintrag nicht
        // mehr lesen (Lesen 3 = Nachprüfung, 4 = Bestand). Ob er noch
        // drinsteht, weiß niemand: der Text behauptet es nicht.
        let service = profiles.keychainService(forProfile: "work")
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 3 else { return }
            keychain?.unreadable = [service]
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, unchecked)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }

    func testUnreadableEntryStillLeadsToTakingBackWhenTheAccountChanged() async throws {
        // Der Eintrag von Konto B stand schon, wir haben darüber geschrieben.
        // In der Wartezeit nennen die Kontodaten B, und der Eintrag lässt
        // sich bei der Nachprüfung (Lesen 3) und beim erneuten Lesen (4)
        // nicht lesen. Nachgeschrieben wird nicht, aber unser Login steht
        // noch darin: die Rücknahme (Lesen 5) holt ihn heraus.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 || count == 4 ? [service] : []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self] _ in writeProfileAccount(other) }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 2, "unser Schreiben und die Rücknahme")
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret), "der Login von B steht wieder im Eintrag")
    }

    func testTakingBackFromAnEntryThatStaysUnreadableSaysSo() async {
        // Wie oben, aber der Eintrag bleibt nicht lesbar. Unser Login steht
        // womöglich noch darin: der Text sagt das, statt nur „nicht
        // nachprüfbar“ zu melden.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 3 else { return }
            keychain?.unreadable = [service]
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self] _ in writeProfileAccount(other) }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, notRemoved)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
    }

    func testEntryThatIsNoLongerJSONAtTheCheckCountsAsOverwritten() async {
        // In der Wartezeit schreibt ein anderer Prozess etwas, das sich nicht
        // als JSON lesen lässt (`security` gibt Sonderzeichen als Hex aus).
        // Lesbar ist der Eintrag, unser Login steht sicher nicht mehr darin.
        let service = profiles.keychainService(forProfile: "work")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [keychain] _ in keychain?[service] = "7b22636c61756465" }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, overwritten)
        XCTAssertEqual(keychain[service], "7b22636c61756465")
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
    }

    func testEmptiedAccountDataAndUnreadableEntryAreNotCalledOverwritten() async {
        // Nachprüfung (Lesen 3) scheitert am Lesen, der Bestand (Lesen 4)
        // lässt sich lesen, die Kontodaten nicht; das Nachsehen (Lesen 5)
        // scheitert wieder.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 || count == 5 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { _ in
            waits += 1
            if waits == 1 { try? Data(#"{"numStartups":8}"#.utf8).write(to: jsonURL) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, unchecked)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
    }

    func testFailedCheckWithBrieflyUnreadableAccountDataStillRenews() async throws {
        // Nachprüfung (Lesen 3) scheitert nur am Lesen, und die Kontodaten
        // sind gerade halb geschrieben. Unser Login steht im Eintrag (Lesen
        // 5); nach der vollen Wartezeit sind die Kontodaten wieder da.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let intact = try Data(contentsOf: jsonURL)
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { _ in
            waits += 1
            if waits == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if waits == 2 { try? intact.write(to: jsonURL) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(waits, 2, "nach dem Schreiben und die volle Wartezeit")
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1)
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }

    func testEntryUnreadableAfterTheSecondWriteIsNotCalledOverwritten() async throws {
        // Wartezeit 1: ein laufender Chat schreibt seinen alten Stand, es wird
        // neu zusammengeführt (Lesen 4 = Bestand, 5 = Rücklesen). Die zweite
        // Nachprüfung (Lesen 6) scheitert am Lesen.
        let service = profiles.keychainService(forProfile: "work")
        let stale = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"}}"#
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 6 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [keychain] _ in
            waits += 1
            if waits == 1 { keychain?[service] = stale }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, unchecked)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 2)
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }

    func testLoginStillInTheEntryIsTakenBackWhenTheAccountDataWereOnlyEmptied() async throws {
        // Der Eintrag von Konto B stand schon, wir haben darüber geschrieben.
        // In der ersten Wartezeit leert die CLI die Kontodaten, und die
        // Nachprüfung (Lesen 3) scheitert nur am Lesen. Nachgeschrieben wird
        // ohne Abgleich nicht, aber unser Login steht noch im Eintrag
        // (Lesen 5): dann entscheidet der letzte Abgleich, und bis dahin
        // nennen die Kontodaten Konto B.
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = otherSecret
        let other = otherAccount
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 3 ? [service] : []
        }
        var waits = 0
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.wait = { [self] _ in
            waits += 1
            if waits == 1 { try? Data(#"{"numStartups":8}"#.utf8).write(to: jsonURL) }
            if waits == 2 { writeProfileAccount(other) }
        }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, takenOut)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 2, "unser Schreiben und die Rücknahme")
        XCTAssertEqual(try object(try XCTUnwrap(keychain[service])), try object(otherSecret))
    }

    // MARK: Gescheitertes Schreiben

    func testFailedWriteDoesNotWriteThePreviousLoginOverAnotherOne() async {
        // Das Schreiben scheitert (Status 1). Lesen 2 = Nachsehen: inzwischen
        // steht der Login von Konto B im Eintrag. Der alte Stand darf nicht
        // darüber zurückgeschrieben werden.
        let service = profiles.keychainService(forProfile: "work")
        keychain.failWritesFor = [service]
        let other = otherSecret
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 2 else { return }
            keychain?[service] = other
            keychain?.failWritesFor = []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
        XCTAssertEqual(keychain[service], otherSecret)
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1, "kein Zurückschreiben")
    }

    func testFailedWriteTouchesNothingWhenTheEntryCannotBeChecked() async {
        // Nach dem gescheiterten Schreiben lässt sich der Eintrag nicht lesen:
        // was darin steht, weiß niemand, also bleibt er, wie er ist.
        for corrupt in [false, true] {
            let service = profiles.keychainService(forProfile: "work")
            keychain[service] = oldSecret
            keychain.unreadable = []
            keychain.resetReadCounts()
            keychain.failWritesFor = corrupt ? [] : [service]
            keychain.corruptWritesFor = corrupt ? [service] : []
            // Ohne Verstümmeln: Lesen 2 ist das Nachsehen. Mit: Lesen 2 ist
            // das Rücklesen (weicht ab, Status 98), Lesen 3 das Nachsehen.
            let look = corrupt ? 3 : 2
            keychain.beforeRead = { [keychain] read, count in
                guard read == service, count == look else { return }
                keychain?.unreadable = [service]
            }
            let attempts = keychain.writeAttempts.count
            let deletions = keychain.deleted.count
            let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
            let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

            XCTAssertEqual(outcome, .failed(String(localized: "Could not save the new login to the Keychain (status \(corrupt ? 98 : 1)), and the entry may be damaged. Open a chat with this account; if Claude asks you to sign in, log in there (/login).")))
            XCTAssertEqual(keychain.writeAttempts.dropFirst(attempts).filter { $0 == service }.count, 1, "kein Zurückschreiben")
            // Gelöscht wird nur der Zwischen-Eintrag.
            XCTAssertFalse(keychain.deleted.dropFirst(deletions).contains(service))
        }
    }

    func testFailedWriteLeavesAnEntryItCannotParseAlone() async {
        // Nach dem gescheiterten Schreiben steht etwas im Eintrag, das weder
        // unser Login noch der alte Stand ist und sich nicht als JSON lesen
        // lässt (`security` gibt Einträge mit Sonderzeichen als Hex aus). Das
        // kann der gültige Login eines anderen Prozesses sein.
        let service = profiles.keychainService(forProfile: "work")
        keychain.failWritesFor = [service]
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 2 else { return }
            keychain?[service] = "7b22636c61756465"
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
        XCTAssertEqual(keychain[service], "7b22636c61756465")
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1, "kein Zurückschreiben")
        XCTAssertFalse(keychain.deleted.contains(service))
    }

    func testOurLoginWithAnMCPLoginAddedMeanwhileCountsAsWritten() async throws {
        // Zwischen unserem Schreiben und dem Rücklesen ergänzt ein laufender
        // Chat einen MCP-Login. Das Rücklesen weicht ab, unser Login steht aber.
        let service = profiles.keychainService(forProfile: "work")
        var writes = 0
        keychain.afterWrite = { [self, keychain] written in
            guard written == service else { return }
            writes += 1
            guard writes == 1, var now = try? entry(service) else { return }
            now["mcpOAuth"] = ["notion": ["accessToken": "added-meanwhile"]]
            keychain?[service] = String(data: try! JSONSerialization.data(withJSONObject: now), encoding: .utf8)
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(writes, 1)
        let now = try entry(service)
        XCTAssertEqual((now["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
        XCTAssertNotNil((now["mcpOAuth"] as? [String: Any])?["notion"])
    }

    func testFailedWriteLeavesAnEmptiedEntryAlone() async {
        // Ein leerer Eintrag ist kein abgeschnittenes Stück unseres Logins:
        // der alte Login kommt nicht zurück.
        let service = profiles.keychainService(forProfile: "work")
        keychain.failWritesFor = [service]
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 2 else { return }
            keychain?[service] = ""
            keychain?.failWritesFor = []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[service], "")
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 1, "kein Zurückschreiben")
    }

    func testFailedRestoreOfAGarbledWriteAdvisesToCheckTheAccount() async {
        // Verstümmelt geschrieben, und auch der alte Stand lässt sich nicht
        // zurückschreiben: der Eintrag ist womöglich beschädigt.
        let service = profiles.keychainService(forProfile: "work")
        keychain.corruptWritesFor = [service]
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "Could not save the new login to the Keychain (status \(98)), and the entry may be damaged. Open a chat with this account; if Claude asks you to sign in, log in there (/login).")))
        XCTAssertEqual(keychain.writeAttempts.filter { $0 == service }.count, 2)
    }

    func testFailedWriteDoesNotBringBackAnEntryThatIsGone() async {
        // Jemand hat sich in der Zwischenzeit abgemeldet: der Eintrag fehlt.
        let service = profiles.keychainService(forProfile: "work")
        keychain.failWritesFor = [service]
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 2 else { return }
            keychain?[service] = nil
            keychain?.failWritesFor = []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertNil(keychain[service])
    }

    func testEntryWithoutALoginWrittenByAnotherProcessIsLeftAlone() async {
        // Zwischen Schreiben und Rücklesen hat ein anderer Prozess den Login
        // aus dem Eintrag genommen (Abmelden). Weder der alte Stand kommt
        // zurück, noch wird der Eintrag gelöscht.
        for previous in [oldSecret, nil] {
            let service = profiles.keychainService(forProfile: "work")
            keychain[service] = previous
            let loggedOut = #"{"mcpOAuth":{"figma":{"accessToken":"keep-me"}}}"#
            var writes = 0
            keychain.afterWrite = { [keychain] written in
                guard written == service else { return }
                writes += 1
                if writes == 1 { keychain?[service] = loggedOut }
            }
            let before = keychain.deleted.count
            let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
            let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

            XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
            XCTAssertEqual(keychain[service], loggedOut)
            XCTAssertEqual(writes, 1, "kein Zurückschreiben")
            XCTAssertFalse(keychain.deleted.dropFirst(before).contains(service))
        }
    }

    func testSameEntryInAnotherKeyOrderCountsAsWritten() async throws {
        // Das Rücklesen liefert denselben Inhalt in anderer Schreibweise.
        let service = profiles.keychainService(forProfile: "work")
        var writes = 0
        keychain.afterWrite = { [keychain] written in
            guard written == service else { return }
            writes += 1
            guard writes == 1, let text = keychain?[service],
                  let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
                  let pretty = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted, .sortedKeys]) else { return }
            keychain?[service] = String(data: pretty, encoding: .utf8)
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
    }
}
