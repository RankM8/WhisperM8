import XCTest
@testable import WhisperM8

// MARK: - Login-Frist

final class ClaudeLoginExpiryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func secret(refresh: String = "rt", endsIn days: Double?, loginEnded: String? = nil) -> String {
        var oauth: [String: Any] = ["accessToken": refresh.isEmpty ? "" : "at", "refreshToken": refresh]
        if let days { oauth["refreshTokenExpiresAt"] = (now.timeIntervalSince1970 + days * 86_400) * 1000 }
        if let loginEnded { oauth["loginEnded"] = loginEnded }
        let data = try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth, "mcpOAuth": [:]])
        return String(data: data, encoding: .utf8)!
    }

    func testActiveLoginReportsFullDaysLeft() throws {
        let expiry = try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 20.4)))
        XCTAssertEqual(expiry.status(now: now), .active(daysLeft: 20))
        XCTAssertEqual(expiry.urgency(now: now), .none)
    }

    func testUrgencyThresholds() throws {
        XCTAssertEqual(try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 7.5))).urgency(now: now), .none)
        XCTAssertEqual(try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 6.9))).urgency(now: now), .soon)
        XCTAssertEqual(try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 3.1))).urgency(now: now), .soon)
        XCTAssertEqual(try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 2.9))).urgency(now: now), .urgent)
        XCTAssertEqual(try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: 0.2))).urgency(now: now), .urgent)
    }

    func testClearedTokensMeanEndedEvenWithFutureDate() throws {
        // So hinterlässt Claude einen Login nach dem Zeitlimit.
        let expiry = try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(refresh: "", endsIn: 5, loginEnded: "time_limit")))
        XCTAssertEqual(expiry.status(now: now), .ended)
        XCTAssertTrue(expiry.endedByTimeLimit)
        XCTAssertEqual(expiry.urgency(now: now), .ended)
    }

    func testPassedDeadlineCountsAsEndedBeforeClaudeClearsTheTokens() throws {
        let expiry = try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: -1)))
        XCTAssertEqual(expiry.status(now: now), .ended)
    }

    func testOldEntryWithoutDeadlineStaysQuiet() throws {
        let expiry = try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: nil)))
        XCTAssertEqual(expiry.status(now: now), .active(daysLeft: nil))
        XCTAssertEqual(expiry.urgency(now: now), .none)
        XCTAssertEqual(expiry.summary(now: now), "")
    }

    func testForeignItemWithoutOauthIsNotALogin() {
        XCTAssertNil(ClaudeLoginExpiry.parse(secret: #"{"mcpOAuth":{}}"#))
        XCTAssertNil(ClaudeLoginExpiry.parse(secret: "not json"))
    }

    func testSummaryHasTextForEveryKnownState() throws {
        for days in [20.0, 5.0, 1.5, 0.3, -2.0] {
            let expiry = try XCTUnwrap(ClaudeLoginExpiry.parse(secret: secret(endsIn: days)))
            XCTAssertFalse(expiry.summary(now: now).isEmpty, "\(days) Tage")
        }
    }

    func testKeychainServiceHashesTheConfigDirVerbatim() {
        // Nachgemessen an Claude Code 2.1.322: Leerzeichen, Umlaute und ein
        // Schrägstrich am Ende gehen unverändert in den Hash ein.
        XCTAssertEqual(
            ClaudeAccountProfiles.keychainService(forConfigDirPath: "/tmp/Application Support/stage ä"),
            ClaudeAccountProfiles.keychainService(forConfigDirPath: "/tmp/Application Support/stage ä")
        )
        XCTAssertNotEqual(
            ClaudeAccountProfiles.keychainService(forConfigDirPath: "/tmp/stage"),
            ClaudeAccountProfiles.keychainService(forConfigDirPath: "/tmp/stage/")
        )
        XCTAssertTrue(ClaudeAccountProfiles.keychainService(forConfigDirPath: "/tmp/stage").hasPrefix("Claude Code-credentials-"))
    }
}

// MARK: - Vorwarnung

final class ClaudeLoginExpiryWarningPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func expiry(days: Double, hasToken: Bool = true) -> ClaudeLoginExpiry {
        ClaudeLoginExpiry(hasRefreshToken: hasToken, endsAt: now.addingTimeInterval(days * 86_400))
    }

    func testWarnsOncePerDeadlineAndStage() {
        let entries = ["a": expiry(days: 2), "b": expiry(days: 20), "c": expiry(days: -1)]
        let first = ClaudeLoginExpiryWarningPlanner.plan(entries: entries, now: now, notified: [:])
        XCTAssertEqual(first.warning?.endingSoon, ["a"])
        XCTAssertEqual(first.warning?.ended, ["c"])
        XCTAssertNil(first.markers["b"], "ein Login mit viel Restzeit bekommt keinen Merker")

        let second = ClaudeLoginExpiryWarningPlanner.plan(entries: entries, now: now, notified: first.markers)
        XCTAssertNil(second.warning, "dieselbe Frist wird nicht zweimal gemeldet")
        XCTAssertEqual(second.markers, first.markers)
    }

    func testEndedIsANewStageAfterTheEarlyWarning() {
        let soon = ["a": expiry(days: 2)]
        let first = ClaudeLoginExpiryWarningPlanner.plan(entries: soon, now: now, notified: [:])
        let later = now.addingTimeInterval(3 * 86_400)
        let second = ClaudeLoginExpiryWarningPlanner.plan(entries: soon, now: later, notified: first.markers)
        XCTAssertEqual(second.warning?.ended, ["a"])
        XCTAssertEqual(second.warning?.endingSoon, [])
    }

    func testRenewedLoginWarnsAgainForItsNewDeadline() {
        let first = ClaudeLoginExpiryWarningPlanner.plan(entries: ["a": expiry(days: 2)], now: now, notified: [:])
        // Erneuert: 30 Tage Rest, der Merker verschwindet.
        let renewed = ClaudeLoginExpiryWarningPlanner.plan(entries: ["a": expiry(days: 30)], now: now, notified: first.markers)
        XCTAssertNil(renewed.warning)
        XCTAssertTrue(renewed.markers.isEmpty)
        // 28 Tage später ist die neue Frist knapp.
        let later = now.addingTimeInterval(28 * 86_400)
        let again = ClaudeLoginExpiryWarningPlanner.plan(entries: ["a": expiry(days: 30)], now: later, notified: renewed.markers)
        XCTAssertEqual(again.warning?.endingSoon, ["a"])
    }

    func testUnreadableAccountKeepsItsMarker() {
        let first = ClaudeLoginExpiryWarningPlanner.plan(entries: ["a": expiry(days: 2)], now: now, notified: [:])
        // Einmal nicht lesbar: der Eintrag fehlt, der Merker darf nicht verschwinden.
        let blind = ClaudeLoginExpiryWarningPlanner.plan(entries: [:], now: now, notified: first.markers, unreadable: ["a"])
        XCTAssertNil(blind.warning)
        XCTAssertEqual(blind.markers, first.markers)
        let back = ClaudeLoginExpiryWarningPlanner.plan(entries: ["a": expiry(days: 2)], now: now, notified: blind.markers)
        XCTAssertNil(back.warning, "dieselbe Frist wird nach dem Lesefehler nicht erneut gemeldet")
    }

    func testEndedIsReportedOnceEvenWhenClaudeDropsTheDeadline() {
        // Frist vorbei, Tokens noch da.
        let passed = ["a": expiry(days: -1)]
        let first = ClaudeLoginExpiryWarningPlanner.plan(entries: passed, now: now, notified: [:])
        XCTAssertEqual(first.warning?.ended, ["a"])
        // Claude leert die Tokens und lässt das Datum weg.
        let cleared = ["a": ClaudeLoginExpiry(hasRefreshToken: false, endsAt: nil, endedByTimeLimit: true)]
        let second = ClaudeLoginExpiryWarningPlanner.plan(entries: cleared, now: now, notified: first.markers)
        XCTAssertNil(second.warning)
    }

    func testWarningTextNamesTheAccounts() {
        let warning = ClaudeLoginExpiryWarningPlanner.Warning(endingSoon: ["RankM8"], ended: ["main"])
        XCTAssertTrue(warning.body.contains("RankM8"))
        XCTAssertTrue(warning.body.contains("main"))
    }
}

// MARK: - Erneuerung

/// Schlüsselbund im Speicher: Service → Secret.
private final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    var failWritesFor: Set<String> = []
    /// Lesen scheitert mit Status 1 (z. B. Schlüsselbund gesperrt).
    var unreadable: Set<String> = []
    /// Schreiben „gelingt“, legt aber etwas anderes ab (Rücklesen weicht ab).
    var corruptWritesFor: Set<String> = []
    /// Läuft nach jedem erfolgreichen Schreiben.
    var afterWrite: ((String) -> Void)?
    /// Läuft vor jedem Lesen mit der laufenden Nummer je Service — für
    /// Überschreiber von außen zu einem bestimmten Zeitpunkt.
    var beforeRead: ((String, Int) -> Void)?
    private var readCounts: [String: Int] = [:]
    private(set) var deleted: [String] = []
    /// Jeder Schreibversuch, auch ein gescheiterter.
    private(set) var writeAttempts: [String] = []

    /// Zählt das Lesen wieder ab 1 — für Tests, die mehrere Läufe machen.
    func resetReadCounts() {
        lock.lock(); readCounts = [:]; lock.unlock()
    }

    subscript(service: String) -> String? {
        get { lock.lock(); defer { lock.unlock() }; return items[service] }
        set { lock.lock(); defer { lock.unlock() }; items[service] = newValue }
    }

    func install(in profiles: inout ClaudeAccountProfiles) {
        profiles.securityRunner = { [self] arguments in
            guard let index = arguments.firstIndex(of: "-s"), index + 1 < arguments.count else { return (1, "") }
            let service = arguments[index + 1]
            switch arguments.first {
            case "find-generic-password":
                lock.lock()
                let count = (readCounts[service] ?? 0) + 1
                readCounts[service] = count
                lock.unlock()
                beforeRead?(service, count)
                guard !unreadable.contains(service) else { return (1, "") }
                guard let secret = self[service] else { return (44, "") }
                return (0, secret + "\n")
            case "delete-generic-password":
                lock.lock(); deleted.append(service); lock.unlock()
                self[service] = nil
                return (0, "")
            default:
                return (1, "")
            }
        }
        profiles.keychainWriter = { [self] service, _, secret in
            lock.lock(); writeAttempts.append(service); lock.unlock()
            guard !failWritesFor.contains(service) else { return 1 }
            self[service] = corruptWritesFor.contains(service) ? String(secret.prefix(9)) : secret
            afterWrite?(service)
            return 0
        }
    }
}

/// Spielt `claude auth login`: schreibt Kontodaten und Secret in den Zwischenordner.
private struct FakeLoginRunner: ClaudeLoginProcessRunning {
    var keychain: FakeKeychain
    var signedInAccount: [String: Any]?
    var stagedSecret: String?
    var result = ClaudeLoginProcessResult(end: .exited, exitCode: 0, output: "Login successful.\n")
    var recorder = Recorder()
    /// Etwas, das passiert, während der Browser offen ist.
    var duringLogin: (() -> Void)?

    final class Recorder: @unchecked Sendable {
        var arguments: [String] = []
        var stagingDir: String?
    }

    func run(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        workingDirectory: String,
        timeout: TimeInterval,
        control: ClaudeLoginProcessControl,
        onLoginURL: @escaping @Sendable (URL) -> Void
    ) async -> ClaudeLoginProcessResult {
        recorder.arguments = arguments
        let dir = environmentOverrides["CLAUDE_CONFIG_DIR"] ?? ""
        recorder.stagingDir = dir
        if let signedInAccount {
            let data = try! JSONSerialization.data(withJSONObject: ["oauthAccount": signedInAccount])
            try! data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(".claude.json"))
        }
        if let stagedSecret {
            keychain[ClaudeAccountProfiles.keychainService(forConfigDirPath: dir)] = stagedSecret
        }
        onLoginURL(URL(string: "https://claude.com/cai/oauth/authorize?code=true")!)
        duringLogin?()
        return result
    }
}

final class ClaudeLoginRenewerTests: XCTestCase {
    private var home: URL!
    private var keychain: FakeKeychain!
    private var profiles: ClaudeAccountProfiles!

    private let account: [String: Any] = [
        "emailAddress": "ada@example.com", "accountUuid": "acct-1", "organizationUuid": "org-1",
    ]
    private let oldSecret = #"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0,"loginEnded":"time_limit"},"mcpOAuth":{"figma":{"accessToken":"keep-me"}}}"#
    private let freshSecret = #"{"claudeAiOauth":{"accessToken":"new-at","refreshToken":"new-rt","expiresAt":1900000000000,"refreshTokenExpiresAt":1902592000000}}"#

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("login-renew-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        keychain = FakeKeychain()
        profiles = ClaudeAccountProfiles(homeDirectory: home, keychainAccount: "tester")
        keychain.install(in: &profiles)
        _ = try profiles.createProfile(named: "work")
        let data = try JSONSerialization.data(withJSONObject: ["oauthAccount": account, "numStartups": 7])
        try data.write(to: profiles.claudeJSONURL(forProfile: "work"))
        keychain[profiles.keychainService(forProfile: "work")] = oldSecret
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func renewer(_ runner: FakeLoginRunner) -> ClaudeLoginRenewer {
        var renewer = ClaudeLoginRenewer()
        renewer.profiles = profiles
        renewer.commandResolver = { _ in "/usr/local/bin/claude" }
        renewer.processRunner = runner
        renewer.stagingRoot = home.appendingPathComponent("staging")
        renewer.makeStagingName = { "stage01" }
        renewer.settleDelay = 0
        renewer.profileReadRetryDelay = 0
        return renewer
    }

    func testRenewMovesTheFreshLoginIntoTheProfileAndKeepsMCPLogins() async throws {
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .renewed(endsAt: Date(timeIntervalSince1970: 1_902_592_000)))
        XCTAssertEqual(runner.recorder.arguments, ["auth", "login", "--claudeai", "--email", "ada@example.com"])

        let stored = try XCTUnwrap(keychain[profiles.keychainService(forProfile: "work")])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any])
        let oauth = try XCTUnwrap(object["claudeAiOauth"] as? [String: Any])
        XCTAssertEqual(oauth["refreshToken"] as? String, "new-rt")
        XCTAssertNil(oauth["loginEnded"], "der alte Zeitlimit-Vermerk darf nicht überleben")
        let mcp = try XCTUnwrap(object["mcpOAuth"] as? [String: Any])
        XCTAssertEqual((mcp["figma"] as? [String: Any])?["accessToken"] as? String, "keep-me")

        // Verschoben, nicht kopiert: Zwischen-Eintrag und Zwischenordner sind weg.
        let stagingDir = try XCTUnwrap(runner.recorder.stagingDir)
        XCTAssertNil(keychain[ClaudeAccountProfiles.keychainService(forConfigDirPath: stagingDir)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDir))
        // Die Kontodaten des Profils bleiben unberührt.
        let json = try XCTUnwrap(ClaudeAccountProfiles.readJSONObject(at: profiles.claudeJSONURL(forProfile: "work")))
        XCTAssertEqual(json["numStartups"] as? Int, 7)
    }

    func testWrongBrowserAccountLeavesTheProfileUntouched() async throws {
        let other: [String: Any] = ["emailAddress": "bob@example.com", "accountUuid": "acct-2", "organizationUuid": "org-9"]
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: other, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .wrongAccount(signedInAs: "bob@example.com"))
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
        let stagingDir = try XCTUnwrap(runner.recorder.stagingDir)
        XCTAssertNil(keychain[ClaudeAccountProfiles.keychainService(forConfigDirPath: stagingDir)], "fremder Login wird verworfen")
    }

    func testSameEmailInAnotherOrganizationIsReportedAsWrongOrganization() async {
        var other = account
        other["organizationUuid"] = "org-team"
        other["organizationName"] = "Acme"
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: other, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        // Eigener Fall: abmelden hülfe hier nicht, auf der Anmeldeseite ist die andere Organisation zu wählen.
        XCTAssertEqual(outcome, .wrongOrganization(signedInAs: "ada@example.com · Acme"))
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testLoginWithoutOrganizationIsNotAdoptedWhenTheProfileExpectsOne() async throws {
        // Die CLI darf `organizationUuid` weglassen. Wäre das ein Treffer,
        // käme ein Login in der anderen Organisation derselben Person durch.
        var other = account
        other.removeValue(forKey: "organizationUuid")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: other, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .organizationUnverified)
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
        let stagingDir = try XCTUnwrap(runner.recorder.stagingDir)
        XCTAssertNil(keychain[ClaudeAccountProfiles.keychainService(forConfigDirPath: stagingDir)], "ungeprüfter Login wird verworfen")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDir), "auch der Zwischenordner ist weg")
    }

    func testEmptyOrganizationIDCountsAsMissing() async throws {
        // Leere Kennung im Zwischen-Login: nicht „andere Organisation“, sondern „nicht prüfbar“.
        var other = account
        other["organizationUuid"] = ""
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: other, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        XCTAssertEqual(outcome, .organizationUnverified)

        // Leere Kennung im Profil: wie ein altes Profil ohne Organisation, es lässt sich erneuern.
        var legacy = account
        legacy["organizationUuid"] = ""
        let data = try JSONSerialization.data(withJSONObject: ["oauthAccount": legacy])
        try data.write(to: profiles.claudeJSONURL(forProfile: "work"))
        let second = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let renewed = await renewer(second).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .renewed = renewed else { return XCTFail("\(renewed)") }
    }

    func testProfileThatGainedAnOrganizationDuringTheLoginIsComparedAgain() async throws {
        // Beim Start kannte das Profil keine Organisation, inzwischen schon,
        // und der frische Login gehört zu einer anderen.
        var legacy = account
        legacy.removeValue(forKey: "organizationUuid")
        let profileJSON = profiles.claudeJSONURL(forProfile: "work")
        try JSONSerialization.data(withJSONObject: ["oauthAccount": legacy]).write(to: profileJSON)
        var staged = account
        staged["organizationUuid"] = "org-other"
        var runner = FakeLoginRunner(keychain: keychain, signedInAccount: staged, stagedSecret: freshSecret)
        let now = account
        runner.duringLogin = {
            try? JSONSerialization.data(withJSONObject: ["oauthAccount": now]).write(to: profileJSON)
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testProfileWithoutOrganizationStillRenews() async throws {
        // Alte Profile ohne Organisations-ID: dort gibt es nichts zu vergleichen.
        var legacy = account
        legacy.removeValue(forKey: "organizationUuid")
        let data = try JSONSerialization.data(withJSONObject: ["oauthAccount": legacy])
        try data.write(to: profiles.claudeJSONURL(forProfile: "work"))
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
    }

    func testUnverifiableLoginIsNeverAdopted() async {
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: nil, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testCancelAndTimeoutChangeNothing() async {
        for (end, expected) in [
            (ClaudeLoginProcessResult.End.cancelled, ClaudeLoginRenewer.Outcome.cancelled),
            (.timedOut, .timedOut),
        ] {
            var runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
            runner.result = ClaudeLoginProcessResult(end: end, exitCode: 15, output: "")
            let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
            XCTAssertEqual(outcome, expected)
            XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
        }
    }

    func testFailedKeychainWriteLeavesThePreviousLogin() async {
        let service = profiles.keychainService(forProfile: "work")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        keychain.failWritesFor = [service]
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[service], oldSecret)
    }

    func testUnreadableProfileEntryIsNeverReplaced() async {
        // Lesefehler ist nicht „kein Eintrag“: sonst gingen die MCP-Logins verloren.
        let service = profiles.keychainService(forProfile: "work")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        keychain.unreadable = [service]
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[service], oldSecret)
    }

    func testGarbledProfileEntryIsNeverReplaced() async {
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = "7b22636c61756465"  // z. B. Hex-Ausgabe von `security -w`
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[service], "7b22636c61756465")
    }

    func testProfileWithoutKeychainEntryGetsAFreshOne() async throws {
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = nil
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(ClaudeLoginExpiry.parse(secret: try XCTUnwrap(keychain[service]))?.hasRefreshToken, true)
    }

    func testMismatchedWriteRestoresThePreviousLogin() async {
        let service = profiles.keychainService(forProfile: "work")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var writes = 0
        keychain.corruptWritesFor = [service]
        keychain.afterWrite = { [keychain] written in
            // Nur der erste Schreibvorgang landet verstümmelt, die Rücknahme gelingt.
            guard written == service else { return }
            writes += 1
            if writes == 1 { keychain?.corruptWritesFor = [] }
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[service], oldSecret, "der alte Stand steht wieder im Eintrag")
        XCTAssertEqual(writes, 2)
    }

    func testMismatchedWriteWithoutPreviousEntryLeavesNothingBehind() async {
        let service = profiles.keychainService(forProfile: "work")
        keychain[service] = nil
        keychain.corruptWritesFor = [service]
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertNil(keychain[service], "kein verstümmelter Eintrag bleibt liegen")
    }

    func testAccountSwitchDuringTheLoginAbortsTheRenewal() async throws {
        // Während der Browser offen war, wurde das Profil auf ein anderes Konto umgestellt.
        var runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        runner.duringLogin = {
            let other: [String: Any] = ["emailAddress": "eve@example.com", "accountUuid": "acct-3", "organizationUuid": "org-3"]
            try! JSONSerialization.data(withJSONObject: ["oauthAccount": other]).write(to: jsonURL)
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testLoginOverwrittenByAnotherProcessIsWrittenAgain() async throws {
        let service = profiles.keychainService(forProfile: "work")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let staleWithNewMCP = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"},"mcpOAuth":{"slack":{"accessToken":"added-meanwhile"}}}"#
        keychain.beforeRead = { [keychain] read, count in
            // Lesen 1 = Bestand, 2 = Rücklesen nach dem Schreiben, 3 = Nachprüfung.
            // Dazwischen schreibt ein laufender Chat seinen alten Stand zurück.
            guard read == service, count == 3 else { return }
            keychain?[service] = staleWithNewMCP
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(keychain[service]).utf8)) as? [String: Any])
        XCTAssertEqual((object["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
        XCTAssertNotNil((object["mcpOAuth"] as? [String: Any])?["slack"], "was inzwischen dazukam, bleibt erhalten")
    }

    /// Jemand meldet sich im Terminal für dasselbe Profil mit einem anderen
    /// Konto an: Eintrag und Kontodaten stehen ab dem `count`-ten Lesen auf B.
    private func switchProfileToAnotherAccount(atRead count: Int) -> String {
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let otherSecret = #"{"claudeAiOauth":{"accessToken":"b-at","refreshToken":"b-rt","expiresAt":1900000000000}}"#
        keychain.beforeRead = { [keychain] read, number in
            guard read == service, number == count else { return }
            let other: [String: Any] = ["emailAddress": "bob@example.com", "accountUuid": "acct-2", "organizationUuid": "org-9"]
            try? JSONSerialization.data(withJSONObject: ["oauthAccount": other]).write(to: jsonURL)
            keychain?[service] = otherSecret
        }
        return otherSecret
    }

    func testNewLoginOfAnotherAccountDuringTheSettleDelayIsNotOverwritten() async {
        // Lesen 1 = Bestand, 2 = Rücklesen nach dem Schreiben, 3 = Nachprüfung.
        // Vor der Nachprüfung hat sich Konto B im Terminal angemeldet: sein
        // gültiger Login darf nicht mit unserem überschrieben werden.
        let service = profiles.keychainService(forProfile: "work")
        let otherSecret = switchProfileToAnotherAccount(atRead: 3)
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "The account of this profile changed while the new login was being saved. The login now in the profile was left in place.")))
        XCTAssertEqual(keychain[service], otherSecret)
    }

    func testNewLoginOfAnotherAccountBeforeTheFirstWriteIsNotOverwritten() async {
        // Der Abgleich steht hinter dem Lesen des Bestands: was währenddessen
        // passiert (`security` hat keine Frist), wird noch gesehen.
        let service = profiles.keychainService(forProfile: "work")
        let otherSecret = switchProfileToAnotherAccount(atRead: 1)
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "The account of this profile changed during the login. Nothing was changed.")))
        XCTAssertEqual(keychain[service], otherSecret)
    }

    func testOverwrittenLoginIsNotWrittenAgainWhenTheProfileIsUnreadable() async {
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let stale = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"}}"#
        keychain.beforeRead = { [keychain] read, count in
            guard read == service, count == 3 else { return }
            try? FileManager.default.removeItem(at: jsonURL)
            keychain?[service] = stale
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
        XCTAssertEqual(keychain[service], stale, "ohne Abgleich wird nicht nachgeschrieben")
    }

    func testEntryWrittenByAnotherProcessDuringOurWriteIsLeftAlone() async {
        // Zwischen unserem Schreiben und dem Rücklesen schreibt Konto B seinen
        // Login. Das Rücklesen weicht ab, aber der alte Stand darf nicht
        // darüber zurückgeschrieben und der Eintrag nicht gelöscht werden.
        for previous in [oldSecret, nil] {
            let service = profiles.keychainService(forProfile: "work")
            keychain[service] = previous
            let otherSecret = #"{"claudeAiOauth":{"accessToken":"b-at","refreshToken":"b-rt","expiresAt":1900000000000}}"#
            var writes = 0
            keychain.afterWrite = { [keychain] written in
                guard written == service else { return }
                writes += 1
                if writes == 1 { keychain?[service] = otherSecret }
            }
            let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
            let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

            XCTAssertEqual(outcome, .failed(String(localized: "Another Claude process overwrote the new login. Renew this account again.")))
            XCTAssertEqual(keychain[service], otherSecret)
            XCTAssertEqual(writes, 1, "kein Zurückschreiben")
        }
    }

    func testFailedReadBackOfOurOwnWriteStillCountsAsWritten() async throws {
        // Lesen 2 ist das Rücklesen nach dem Schreiben: es scheitert einmal,
        // im Eintrag steht aber unser Login. Das ist kein fremder Überschreiber.
        let service = profiles.keychainService(forProfile: "work")
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            keychain?.unreadable = count == 2 ? [service] : []
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(ClaudeLoginExpiry.parse(secret: try XCTUnwrap(keychain[service]))?.hasRefreshToken, true)
    }

    func testBrieflyUnreadableProfileIsReadOnceMore() async {
        // Ein laufender Chat schreibt die Kontodaten gerade: beim ersten
        // Lesen sind sie kaputt, beim zweiten Versuch wieder da. Lesen 1 =
        // Bestand, Lesen 2 = Bestand noch einmal, direkt vor dem zweiten
        // Blick in die Kontodaten.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let intact = try? Data(contentsOf: jsonURL)
        keychain.beforeRead = { read, count in
            guard read == service else { return }
            if count == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if count == 2 { try? intact?.write(to: jsonURL) }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.profileReadRetryDelay = 0.01
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
    }

    func testEntryIsReadAgainAfterWaitingForTheProfile() async throws {
        // Während der Abgleich auf lesbare Kontodaten wartet, kommt im Eintrag
        // ein MCP-Login dazu. Er darf beim Zusammenführen nicht verloren gehen.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        let intact = try Data(contentsOf: jsonURL)
        let withNewMCP = #"{"claudeAiOauth":{"accessToken":"old-at","refreshToken":"old-rt"},"mcpOAuth":{"slack":{"accessToken":"added-meanwhile"}}}"#
        keychain.beforeRead = { [keychain] read, count in
            guard read == service else { return }
            if count == 1 { try? Data("{ halb".utf8).write(to: jsonURL) }
            if count == 2 {
                try? intact.write(to: jsonURL)
                keychain?[service] = withNewMCP
            }
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        var renewer = renewer(runner)
        renewer.profileReadRetryDelay = 0.01
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        let object = try entry(service)
        XCTAssertEqual((object["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
        XCTAssertNotNil((object["mcpOAuth"] as? [String: Any])?["slack"])
    }

    // MARK: Abgleich nach dem Schreiben

    private func entry(_ service: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(keychain[service]).utf8)) as? [String: Any])
    }

    private func object(_ secret: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(secret.utf8)) as? NSDictionary)
    }

    private let otherAccount: [String: Any] = [
        "emailAddress": "bob@example.com", "accountUuid": "acct-2", "organizationUuid": "org-9",
    ]
    private let otherSecret = #"{"claudeAiOauth":{"accessToken":"b-at","refreshToken":"b-rt","expiresAt":1900000000000},"mcpOAuth":{"linear":{"accessToken":"b-mcp"}}}"#

    private func writeProfileAccount(_ account: [String: Any]) {
        try? JSONSerialization.data(withJSONObject: ["oauthAccount": account])
            .write(to: profiles.claudeJSONURL(forProfile: "work"))
    }

    private let takenOut = ClaudeLoginRenewer.Outcome.failed(String(localized: "The account of this profile changed while the new login was being saved. The new login was removed again. Open a chat with this account; if Claude asks you to sign in, log in there (/login)."))
    private let leftInPlace = ClaudeLoginRenewer.Outcome.failed(String(localized: "The account of this profile changed while the new login was being saved. The login now in the profile was left in place."))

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

    func testProfileUnreadableAfterSavingStillCountsAsRenewed() async throws {
        // Kein Hinweis auf ein anderes Konto: der Abgleich vor dem Schreiben passte.
        let service = profiles.keychainService(forProfile: "work")
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        keychain.beforeRead = { read, count in
            guard read == service, count == 3 else { return }
            try? Data("{ halb".utf8).write(to: jsonURL)
        }
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        guard case .renewed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual((try entry(service)["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String, "new-rt")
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

    func testOrganizationLostDuringTheLoginAbortsTheRenewal() async throws {
        // Am Anfang nannte das Profil seine Organisation, jetzt nicht mehr:
        // ob der frische Login noch hierher gehört, lässt sich nicht sagen.
        var runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        var withoutOrganization = account
        withoutOrganization.removeValue(forKey: "organizationUuid")
        let now = withoutOrganization
        runner.duringLogin = {
            try? JSONSerialization.data(withJSONObject: ["oauthAccount": now]).write(to: jsonURL)
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        XCTAssertEqual(outcome, .failed(String(localized: "The account of this profile changed during the login. Nothing was changed.")))
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testProfileUnreadableAfterTheLoginHasItsOwnText() async throws {
        var runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let jsonURL = profiles.claudeJSONURL(forProfile: "work")
        runner.duringLogin = {
            try? Data("{ kaputt".utf8).write(to: jsonURL)
        }
        let outcome = await renewer(runner).renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }

        // Nicht „das Konto hat sich geändert“: das weiß hier niemand.
        XCTAssertEqual(outcome, .failed(String(localized: "The account data of this profile could not be read after the login. Nothing was changed.")))
        XCTAssertEqual(keychain[profiles.keychainService(forProfile: "work")], oldSecret)
    }

    func testStaleStagingFoldersAreRemovedOnStart() throws {
        let renewer = renewer(FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret))
        let leftover = renewer.stagingRoot.appendingPathComponent("crashed")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let leftoverService = ClaudeAccountProfiles.keychainService(forConfigDirPath: leftover.path)
        keychain[leftoverService] = freshSecret

        renewer.removeStaleStaging()
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.path), "frische Ordner bleiben während eines Laufs stehen")
        renewer.removeStaleStaging(olderThan: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertNil(keychain[leftoverService], "verwaiste Tokens bleiben nicht im Schlüsselbund")
    }

    func testProfileWithoutAccountDataIsNotRenewable() async throws {
        _ = try profiles.createProfile(named: "fresh")
        let runner = FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret)
        let outcome = await renewer(runner).renew(profileNamed: "fresh", control: ClaudeLoginProcessControl()) { _ in }
        XCTAssertEqual(outcome, .notRenewable)
        XCTAssertNil(runner.recorder.stagingDir, "ohne Kontodaten startet kein Login")
    }

    func testMissingCLIIsReported() async {
        var renewer = renewer(FakeLoginRunner(keychain: keychain, signedInAccount: account, stagedSecret: freshSecret))
        renewer.commandResolver = { _ in nil }
        let outcome = await renewer.renew(profileNamed: "work", control: ClaudeLoginProcessControl()) { _ in }
        XCTAssertEqual(outcome, .claudeMissing)
    }

    func testStagedLoginWithoutTokensIsRejected() {
        XCTAssertNil(ClaudeLoginRenewer.mergedSecret(existing: oldSecret, staged: #"{"claudeAiOauth":{"accessToken":"","refreshToken":""}}"#))
        XCTAssertNil(ClaudeLoginRenewer.mergedSecret(existing: oldSecret, staged: "garbage"))
    }

    func testMergeWorksWithoutAnExistingEntry() throws {
        let merged = try XCTUnwrap(ClaudeLoginRenewer.mergedSecret(existing: "", staged: freshSecret))
        XCTAssertEqual(ClaudeLoginExpiry.parse(secret: merged)?.hasRefreshToken, true)
    }

    func testLoginURLIsReadFromTheHyperlinkWrappedOutput() {
        let url = "https://claude.com/cai/oauth/authorize?code=true&state=abc&login_hint=a%40b.com"
        let output = "Opening browser to sign in…\nIf the browser didn't open, visit: \u{1B}]8;;\(url)\u{07}\(url)\u{1B}]8;;\u{07}\nPaste code here if prompted > "
        XCTAssertEqual(ClaudeLoginProcessRunner.extractLoginURL(from: output)?.absoluteString, url)
        XCTAssertNil(ClaudeLoginProcessRunner.extractLoginURL(from: "Opening browser to sign in…"))
    }

    func testFailureTextSkipsTheLoginAddress() {
        let output = "Opening browser to sign in…\nIf the browser didn't open, visit: https://claude.com/x\nPaste code here if prompted > \nLogin failed: organization not allowed\n"
        XCTAssertEqual(ClaudeLoginRenewer.failureText(fromOutput: output, exitCode: 1), "Login failed: organization not allowed")
    }

    func testCancelBeforeAttachStillCancels() {
        let control = ClaudeLoginProcessControl()
        control.cancel()
        var cancelled = false
        control.attach(cancel: { cancelled = true }, submitCode: { _ in })
        XCTAssertTrue(cancelled)
        XCTAssertTrue(control.isCancelled)
    }
}

// MARK: - Prozess-Steuerung

final class ClaudeLoginProcessRunnerTests: XCTestCase {
    private func run(
        _ script: String,
        timeout: TimeInterval = 20,
        control: ClaudeLoginProcessControl = ClaudeLoginProcessControl(),
        onLoginURL: @escaping @Sendable (URL) -> Void = { _ in }
    ) async -> ClaudeLoginProcessResult {
        await ClaudeLoginProcessRunner().run(
            executable: "/bin/sh",
            arguments: ["-c", script],
            environmentOverrides: [:],
            workingDirectory: NSTemporaryDirectory(),
            timeout: timeout,
            control: control,
            onLoginURL: onLoginURL
        )
    }

    func testImmediateExitReportsCodeAndOutput() async {
        let result = await run("echo 'Login failed: nope'; exit 3")
        XCTAssertEqual(result.end, .exited)
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertTrue(result.output.contains("Login failed: nope"))
    }

    func testLoginAddressIsReportedOnceAndCancelStopsTheProcess() async {
        let control = ClaudeLoginProcessControl()
        let seen = Recorded<[URL]>([])
        let started = Date()
        let result = await run(
            "printf 'If the browser did not open, visit: https://claude.com/x?state=1\\nPaste code here if prompted > '; exec sleep 30",
            control: control,
            onLoginURL: { url in
                seen.update { $0.append(url) }
                control.cancel()
            }
        )
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(seen.value.map(\.absoluteString), ["https://claude.com/x?state=1"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testTimeoutEndsAWaitingLogin() async {
        let result = await run("sleep 30", timeout: 0.5)
        XCTAssertEqual(result.end, .timedOut)
    }

    func testProcessIgnoringSIGTERMIsKilled() async {
        // Ohne SIGKILL bliebe der Lauf für immer hängen.
        let control = ClaudeLoginProcessControl()
        let started = Date()
        let result = await run(
            "trap '' TERM; printf 'visit: https://claude.com/y\\nPaste code'; while true; do sleep 1; done",
            control: control,
            onLoginURL: { _ in control.cancel() }
        )
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), ClaudeLoginProcessRunner.killGrace + 6)
    }

    func testFinishedLoginWinsOverALateCancel() async {
        // Abbruch und erfolgreiches Ende fast gleichzeitig: der Login zählt.
        let control = ClaudeLoginProcessControl()
        let result = await run(
            "printf 'visit: https://claude.com/z\\nPaste code\\n'; trap 'echo Login successful.; exit 0' TERM; while true; do sleep 0.1; done",
            control: control,
            onLoginURL: { _ in control.cancel() }
        )
        XCTAssertEqual(result.end, .exited)
        XCTAssertEqual(result.exitCode, 0)
    }

    func testSubmittedCodeReachesTheProcess() async {
        let control = ClaudeLoginProcessControl()
        let result = await run(
            "printf 'visit: https://claude.com/c\\nPaste code here if prompted > '; read code; echo \"got:$code\"",
            control: control,
            onLoginURL: { _ in
                // Die Adresse kann ankommen, bevor der Runner angedockt hat;
                // dann ginge ein einzelner Versuch verloren und `read` wartete.
                DispatchQueue.global().async {
                    for _ in 0..<2_000 {
                        if control.submit(code: "  abc#123 ") { break }
                        usleep(2_000)
                    }
                }
            }
        )
        XCTAssertEqual(result.end, .exited)
        XCTAssertTrue(result.output.contains("got:abc#123"), result.output)
    }

    func testMultiByteOutputSplitAcrossReadsStaysIntact() async {
        // „…“ (3 Bytes) in zwei Schüben geschrieben.
        let result = await run("printf 'Opening\\342\\200'; sleep 0.3; printf '\\246 done\\n'")
        XCTAssertTrue(result.output.contains("Opening… done"), result.output)
    }
}

// MARK: - Store

@MainActor
final class ClaudeLoginExpiryStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(
        readings: Recorded<[String: ClaudeLoginExpiryReading]>,
        posted: Recorded<[ClaudeLoginExpiryWarningPlanner.Warning]>
    ) -> (ClaudeLoginExpiryStore, UserDefaults) {
        let suite = "login-expiry-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = ClaudeLoginExpiryStore()
        let moment = now
        store.now = { moment }
        store.reader = { readings.value }
        store.preferences = { AppPreferences(defaults: defaults) }
        store.postNotification = { warning in posted.update { $0.append(warning) } }
        return (store, defaults)
    }

    private func expiry(_ days: Double) -> ClaudeLoginExpiry {
        ClaudeLoginExpiry(hasRefreshToken: true, endsAt: now.addingTimeInterval(days * 86_400))
    }

    func testWarnsOnceAndKeepsTheStateThroughAReadError() async {
        let readings = Recorded<[String: ClaudeLoginExpiryReading]>(["a": .login(expiry(2)), "b": .login(expiry(20))])
        let posted = Recorded<[ClaudeLoginExpiryWarningPlanner.Warning]>([])
        let (store, _) = makeStore(readings: readings, posted: posted)

        await store.refresh()
        XCTAssertEqual(store.attentionNames, ["a"])
        XCTAssertEqual(posted.value.count, 1)

        // Lesefehler: Frist und Markierung bleiben, keine zweite Warnung danach.
        readings.value = ["a": .unreadable, "b": .login(expiry(20))]
        await store.refresh()
        XCTAssertEqual(store.attentionNames, ["a"])
        readings.value = ["a": .login(expiry(2)), "b": .login(expiry(20))]
        await store.refresh()
        XCTAssertEqual(posted.value.count, 1)
    }

    func testDisabledWarningStaysSilentButRemembers() async {
        let readings = Recorded<[String: ClaudeLoginExpiryReading]>(["a": .login(expiry(2))])
        let posted = Recorded<[ClaudeLoginExpiryWarningPlanner.Warning]>([])
        let (store, defaults) = makeStore(readings: readings, posted: posted)
        AppPreferences(defaults: defaults).isClaudeLoginExpiryWarningEnabled = false

        await store.refresh()
        XCTAssertTrue(posted.value.isEmpty)
        // Wieder eingeschaltet: kein Schwall alter Meldungen.
        AppPreferences(defaults: defaults).isClaudeLoginExpiryWarningEnabled = true
        await store.refresh()
        XCTAssertTrue(posted.value.isEmpty)
    }

    func testAccountWithoutLoginDisappears() async {
        let readings = Recorded<[String: ClaudeLoginExpiryReading]>(["a": .login(expiry(2))])
        let posted = Recorded<[ClaudeLoginExpiryWarningPlanner.Warning]>([])
        let (store, _) = makeStore(readings: readings, posted: posted)
        await store.refresh()
        readings.value = ["a": .noLogin]
        await store.refresh()
        XCTAssertTrue(store.entries.isEmpty)
    }
}

// MARK: - Echte CLI (nur auf Wunsch)

/// Startet die echte Claude-CLI, liest die Login-Adresse und bricht ab — ohne
/// Browser und ohne ein Konto anzufassen. Läuft nur mit
/// `WHISPERM8_LIVE_CLAUDE_LOGIN=1`, weil er eine installierte CLI braucht.
final class ClaudeLoginProcessLiveTests: XCTestCase {
    func testRealCLIPrintsTheLoginAddressAndStopsOnCancel() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERM8_LIVE_CLAUDE_LOGIN"] == "1" else {
            throw XCTSkip("nur mit WHISPERM8_LIVE_CLAUDE_LOGIN=1")
        }
        let claude = try XCTUnwrap(AgentCommandBuilder.commandPath("claude"))
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("login live \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let control = ClaudeLoginProcessControl()
        let seenURL = Recorded<URL?>(nil)
        let started = Date()
        let result = await ClaudeLoginProcessRunner().run(
            executable: claude,
            arguments: ["auth", "login", "--claudeai", "--email", "nobody@example.com"],
            // Kein Browser-Fenster: die CLI ruft stattdessen `true` auf.
            environmentOverrides: ["CLAUDE_CONFIG_DIR": staging.path, "BROWSER": "/usr/bin/true"],
            workingDirectory: staging.path,
            timeout: 30,
            control: control,
            onLoginURL: { url in
                seenURL.value = url
                control.cancel()
            }
        )

        XCTAssertEqual(result.end, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 25, "Abbruch statt Timeout")
        let url = try XCTUnwrap(seenURL.value)
        XCTAssertEqual(url.scheme, "https")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "login_hint" }?.value, "nobody@example.com")
        XCTAssertFalse(result.output.isEmpty)
    }
}

// MARK: - Ablauf im Dialog

/// Sammelt Werte aus dem nebenläufig laufenden Erneuerungs-Closure.
private final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }

    func update(_ change: (inout Value) -> Void) {
        lock.lock(); defer { lock.unlock() }
        change(&stored)
    }
}

@MainActor
final class ClaudeLoginRenewalSessionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ name: String, selected: Bool = true) -> ClaudeLoginRenewalSession.Row {
        ClaudeLoginRenewalSession.Row(name: name, email: "\(name)@example.com", expiry: nil, isSelected: selected)
    }

    private func waitUntilIdle(_ session: ClaudeLoginRenewalSession) async {
        for _ in 0..<1_000 where session.isRunning {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testRunsSelectedAccountsOneAfterAnother() async {
        let order = Recorded<[String]>([])
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b", selected: false), row("c")]) { name, _, _ in
            order.update { $0.append(name) }
            return .renewed(endsAt: nil)
        }
        var renewed: [String] = []
        session.onRenewed = { renewed.append($0) }
        session.start()
        await waitUntilIdle(session)

        XCTAssertEqual(order.value, ["a", "c"])
        XCTAssertEqual(renewed, ["a", "c"])
        XCTAssertEqual(session.rows.map(\.status), [.renewed(endsAt: nil), .pending, .renewed(endsAt: nil)])
        XCTAssertEqual(session.renewedCount, 2)
        XCTAssertEqual(session.selectedCount, 0)
    }

    func testWrongAccountPausesTheRunUntilContinued() async {
        let attempts = Recorded<[String]>([])
        let browserFixed = Recorded(false)
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, _, _ in
            attempts.update { $0.append(name) }
            if name == "a", !browserFixed.value {
                return .wrongAccount(signedInAs: "other@example.com")
            }
            return .renewed(endsAt: nil)
        }
        session.start()
        await waitUntilIdle(session)
        XCTAssertEqual(attempts.value, ["a"], "das nächste Konto träfe dieselbe Browser-Sitzung")
        XCTAssertEqual(session.rows[0].status, .wrongAccount(signedInAs: "other@example.com"))
        XCTAssertEqual(session.rows[1].status, .pending)

        browserFixed.value = true
        session.start()
        await waitUntilIdle(session)
        XCTAssertEqual(attempts.value, ["a", "a", "b"])
        XCTAssertEqual(session.renewedCount, 2)
    }

    func testSkipContinuesWithTheNextAccount() async {
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, control, _ in
            guard name == "a" else { return .renewed(endsAt: nil) }
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        for _ in 0..<2_500 where session.currentName != "a" { try? await Task.sleep(nanoseconds: 2_000_000) }
        session.skipCurrent()
        await waitUntilIdle(session)
        XCTAssertEqual(session.rows.map(\.status), [.skipped, .renewed(endsAt: nil)])
    }

    func testStopEndsTheWholeRun() async {
        let attempts = Recorded<[String]>([])
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { name, control, _ in
            attempts.update { $0.append(name) }
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        for _ in 0..<2_500 where session.currentName != "a" { try? await Task.sleep(nanoseconds: 2_000_000) }
        session.stop()
        await waitUntilIdle(session)
        XCTAssertEqual(attempts.value, ["a"])
        XCTAssertFalse(session.isRunning)
    }

    func testMissingCLIStopsFurtherAttempts() async {
        let attempts = Recorded(0)
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { _, _, _ in
            attempts.update { $0 += 1 }
            return .claudeMissing
        }
        session.start()
        await waitUntilIdle(session)
        XCTAssertEqual(attempts.value, 1)
        XCTAssertTrue(session.claudeMissing)
        session.start()
        XCTAssertFalse(session.isRunning)
    }

    func testStartingASecondRunStopsTheFirst() async {
        let waiting: ClaudeLoginRenewalSession.Renew = { _, control, _ in
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        let first = ClaudeLoginRenewalSession(rows: [row("a")], renew: waiting)
        first.start()
        for _ in 0..<2_500 where first.currentName != "a" { try? await Task.sleep(nanoseconds: 2_000_000) }

        let second = ClaudeLoginRenewalSession(rows: [row("b")]) { _, _, _ in .renewed(endsAt: nil) }
        second.start()
        await waitUntilIdle(first)
        await waitUntilIdle(second)
        XCTAssertEqual(first.rows[0].status, .skipped, "es läuft nie mehr als ein Login")
        XCTAssertEqual(second.renewedCount, 1)
    }

    func testStopActiveEndsTheRunningLogin() async {
        let session = ClaudeLoginRenewalSession(rows: [row("a"), row("b")]) { _, control, _ in
            while !control.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .cancelled
        }
        session.start()
        for _ in 0..<2_500 where session.currentName != "a" { try? await Task.sleep(nanoseconds: 2_000_000) }
        ClaudeLoginRenewalSession.stopActive()
        await waitUntilIdle(session)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.rows.map(\.status), [.skipped, .pending])
    }

    func testRowsPreselectEverythingExceptFreshLogins() {
        func profile(_ name: String, email: String?) -> ClaudeAccountProfile {
            ClaudeAccountProfile(name: name, configDir: URL(fileURLWithPath: "/tmp/\(name)"), emailAddress: email)
        }
        func expiry(_ days: Double, token: Bool = true) -> ClaudeLoginExpiry {
            ClaudeLoginExpiry(hasRefreshToken: token, endsAt: now.addingTimeInterval(days * 86_400))
        }
        let rows = ClaudeLoginRenewalSession.makeRows(
            profiles: [
                profile("main", email: "m@example.com"),
                profile("fresh", email: "f@example.com"),
                profile("soon", email: "s@example.com"),
                profile("unknown", email: "u@example.com"),
                profile("nologin", email: nil),
            ],
            expiries: ["main": expiry(-3, token: false), "fresh": expiry(29.5), "soon": expiry(4)],
            now: now
        )
        XCTAssertEqual(rows.map(\.name), ["main", "fresh", "soon", "unknown"], "ohne Adresse kein Erneuern")
        XCTAssertEqual(rows.map(\.isSelected), [true, false, true, true])

        let single = ClaudeLoginRenewalSession.makeRows(
            profiles: [profile("main", email: "m@example.com"), profile("soon", email: "s@example.com")],
            expiries: [:],
            preselected: ["soon"],
            now: now
        )
        XCTAssertEqual(single.map(\.isSelected), [false, true])
    }
}

/// WM8-63: Die Test-App nimmt für `main` einen eigenen Dienstnamen; im
/// Normalbetrieb bleibt der blanke Name des Hauptkontos.
final class TestInstanceKeychainServiceTests: XCTestCase {
    func testMainServiceIsUnchangedOutsideTheTestInstance() {
        XCTAssertEqual(ClaudeAccountProfiles.mainKeychainService(testRoot: nil), "Claude Code-credentials")
        XCTAssertEqual(ClaudeAccountProfiles().keychainService(forProfile: ClaudeAccountProfiles.mainProfileName),
                       "Claude Code-credentials", "swift test läuft als Produktiv-Instanz")
    }

    /// Gleicher Wert wie `scripts/test-instance.sh login-service`
    /// (nachgerechnet 14.11.2026); nie der blanke Name des echten Logins.
    func testMainServiceOfTheTestInstanceIsItsOwn() {
        let root = URL(fileURLWithPath: "/Users/giulianocosta/.whisperm8-test-instance", isDirectory: true)
        XCTAssertEqual(ClaudeAccountProfiles.mainKeychainService(testRoot: root), "Claude Code-credentials-38a46618")
        XCTAssertEqual(ClaudeAccountProfiles.mainKeychainService(testRoot: root),
                       ClaudeAccountProfiles.keychainService(
                           forConfigDirPath: AppInstance.testClaudeConfigDirectory(testRoot: root).path))
    }
}

/// Vic, WM8-63: Skript (`test-instance.sh login-service`, Python-Normalisierung)
/// und App (`standardizedFileURL`) müssen für dieselbe Wurzel denselben
/// Dienstnamen rechnen, sonst verfehlt `reset` den Test-Eintrag.
final class TestInstanceScriptKeychainServiceTests: XCTestCase {
    private static var script: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/test-instance.sh")
    }

    private func scriptService(root: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script.path, "login-service"]
        process.environment = ProcessInfo.processInfo.environment.merging(["WHISPERM8_TEST_ROOT": root]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testScriptAndAppComputeTheSameService() throws {
        for root in ["/Users/x/.whisperm8-test-instance", "/Users/x/.whisperm8-test-instance/", "/Users/x/./a/../.whisperm8-test-instance"] {
            let appRoot = try XCTUnwrap(AppInstance.resolveTestRoot([AppInstance.rootEnvironmentKey: root]))
            XCTAssertEqual(try scriptService(root: root), ClaudeAccountProfiles.mainKeychainService(testRoot: appRoot), root)
        }
        XCTAssertEqual(try scriptService(root: "/Users/giulianocosta/.whisperm8-test-instance"),
                       "Claude Code-credentials-38a46618")
    }
}
