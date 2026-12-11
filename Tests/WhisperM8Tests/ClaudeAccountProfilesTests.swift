import XCTest
@testable import WhisperM8

/// Tests fuer die Claude-Account-Profile (Multi-Account via CLAUDE_CONFIG_DIR).
/// Alles laeuft gegen ein temporaeres Home-Verzeichnis — die echten
/// `~/.claude`/`~/.claude-profiles` des Users werden nie beruehrt.
final class ClaudeAccountProfilesTests: XCTestCase {
    private var home: URL!
    private var service: ClaudeAccountProfiles!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        service = ClaudeAccountProfiles(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func makeProfileDir(_ name: String) throws -> URL {
        let dir = home.appendingPathComponent(".claude-profiles/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeClaudeJSON(email: String, org: String, to url: URL) throws {
        let json = """
        {"oauthAccount": {"emailAddress": "\(email)", "organizationName": "\(org)", "displayName": "Test"}}
        """
        try json.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Discovery

    func testProfilesAlwaysContainMainFirst() throws {
        _ = try makeProfileDir("zeta")
        _ = try makeProfileDir("alpha")

        let names = service.profiles().map(\.name)

        XCTAssertEqual(names, ["main", "alpha", "zeta"])
    }

    /// Claudes Refresh-Lock `<config-dir>.lock` liegt neben dem Profil und
    /// darf nie als eigenes Profil erscheinen (Vorfall 2026-10-10).
    func testProfilesIgnoreRefreshLockAndInvalidNames() throws {
        _ = try makeProfileDir("PowerUser")
        _ = try makeProfileDir("PowerUser.lock")
        _ = try makeProfileDir("mein konto")
        _ = try makeProfileDir("main")

        let names = service.profiles().map(\.name)

        XCTAssertEqual(names, ["main", "PowerUser"])
    }

    func testProfileReadsAccountInfoFromClaudeJSON() throws {
        let dir = try makeProfileDir("firma")
        try writeClaudeJSON(email: "a@b.de", org: "ACME", to: dir.appendingPathComponent(".claude.json"))
        // main liest historisch aus $HOME/.claude.json, nicht aus dem Config-Dir
        try writeClaudeJSON(email: "main@b.de", org: "Home", to: home.appendingPathComponent(".claude.json"))

        let profiles = service.profiles()

        XCTAssertEqual(profiles.first?.emailAddress, "main@b.de")
        XCTAssertEqual(profiles.last?.emailAddress, "a@b.de")
        XCTAssertTrue(profiles.last?.isLoggedIn ?? false)
    }

    func testProfileWithoutLoginIsNotLoggedIn() throws {
        _ = try makeProfileDir("frisch")

        let profile = service.profile(named: "frisch")

        XCTAssertFalse(profile.isLoggedIn)
    }

    /// Die `oauthAccount`-Metadaten laufen ueber einen (mtime, size)-Cache
    /// (CPU-Befund 2026-08-23: `.contextMenu` parste die JSONs bei jedem
    /// Render neu). Eine umgeschriebene `.claude.json` (Login-Wechsel) muss
    /// den Cache sofort invalidieren, eine geloeschte den Login-Zustand
    /// zuruecksetzen.
    func testAccountInfoCacheRefreshesOnFileChange() throws {
        let dir = try makeProfileDir("firma")
        let json = dir.appendingPathComponent(".claude.json")
        try writeClaudeJSON(email: "alt@b.de", org: "ACME", to: json)
        XCTAssertEqual(service.profile(named: "firma").emailAddress, "alt@b.de")

        // Cache ist jetzt warm — der neue Inhalt muss trotzdem sofort greifen.
        try writeClaudeJSON(email: "neu@b.de", org: "ACME", to: json)
        XCTAssertEqual(service.profile(named: "firma").emailAddress, "neu@b.de")

        try FileManager.default.removeItem(at: json)
        XCTAssertFalse(service.profile(named: "firma").isLoggedIn)
    }

    // MARK: - Aktives Profil

    func testActiveProfileDefaultsToMain() {
        XCTAssertEqual(service.activeProfileName(), "main")
        XCTAssertNil(service.activeProfileNameOrNil())
    }

    func testSetActiveProfileRoundtrip() throws {
        _ = try makeProfileDir("firma")

        try service.setActiveProfile("firma")

        XCTAssertEqual(service.activeProfileName(), "firma")
        XCTAssertEqual(service.activeProfileNameOrNil(), "firma")
    }

    func testActiveProfileFallsBackToMainWhenDirMissing() throws {
        _ = try makeProfileDir("firma")
        try service.setActiveProfile("firma")
        try FileManager.default.removeItem(at: service.configDir(forProfile: "firma"))

        XCTAssertEqual(service.activeProfileName(), "main")
    }

    // MARK: - Env-Injektion

    func testEnvironmentOverridesForMainAndNilAreEmpty() throws {
        XCTAssertTrue(service.environmentOverrides(forProfile: nil).isEmpty)
        XCTAssertTrue(service.environmentOverrides(forProfile: "main").isEmpty)
    }

    func testEnvironmentOverridesForProfileSetConfigDir() throws {
        let dir = try makeProfileDir("firma")

        let env = service.environmentOverrides(forProfile: "firma")

        XCTAssertEqual(env, ["CLAUDE_CONFIG_DIR": dir.path])
    }

    func testEnvironmentOverridesForMissingProfileFallBackToEmpty() {
        XCTAssertTrue(service.environmentOverrides(forProfile: "geloescht").isEmpty)
    }

    // MARK: - Transcript-Roots

    func testClaudeProjectsRootsContainMainAndProfiles() throws {
        _ = try makeProfileDir("firma")

        let roots = service.claudeProjectsRoots().map(\.path)

        XCTAssertEqual(roots, [
            home.appendingPathComponent(".claude/projects").path,
            home.appendingPathComponent(".claude-profiles/firma/projects").path,
        ])
    }

    func testProfileNameForTranscriptPath() {
        XCTAssertEqual(
            ClaudeAccountProfiles.profileName(
                forTranscriptPath: "/Users/x/.claude-profiles/firma/projects/-repo/abc.jsonl"
            ),
            "firma"
        )
        XCTAssertNil(
            ClaudeAccountProfiles.profileName(
                forTranscriptPath: "/Users/x/.claude/projects/-repo/abc.jsonl"
            )
        )
    }

    // MARK: - Profil anlegen

    func testCreateProfileCreatesDirAndSymlinks() throws {
        let mainDir = home.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)
        try "{}".write(to: mainDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let profile = try service.createProfile(named: "firma")

        XCTAssertTrue(FileManager.default.fileExists(atPath: profile.configDir.path))
        let link = profile.configDir.appendingPathComponent("settings.json").path
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: link),
            mainDir.appendingPathComponent("settings.json").path
        )
    }

    func testCreateProfileRejectsInvalidNames() {
        XCTAssertThrowsError(try service.createProfile(named: "main"))
        XCTAssertThrowsError(try service.createProfile(named: ""))
        XCTAssertThrowsError(try service.createProfile(named: "hat spaces"))
        XCTAssertThrowsError(try service.createProfile(named: "../evil"))
    }

    func testCreateProfileRejectsDuplicates() throws {
        _ = try service.createProfile(named: "firma")

        XCTAssertThrowsError(try service.createProfile(named: "firma")) { error in
            XCTAssertEqual(error as? ClaudeAccountProfiles.CreateError, .alreadyExists("firma"))
        }
    }
}

// MARK: - Move to Account (Transcript-Umzug)

extension ClaudeAccountProfilesTests {
    private func makeTranscript(inRoot root: URL, cwd: String, sessionID: String, withSubagents: Bool = false) throws -> URL {
        let encoded = AgentTranscriptLocator.encodeClaudeCwd(cwd)
        let dir = root.appendingPathComponent(encoded, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(sessionID).jsonl")
        try "{\"sessionId\": \"\(sessionID)\"}\n".write(to: file, atomically: true, encoding: .utf8)
        if withSubagents {
            let subagents = dir.appendingPathComponent(sessionID, isDirectory: true)
                .appendingPathComponent("subagents", isDirectory: true)
            try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
            try "{}".write(to: subagents.appendingPathComponent("agent-1.jsonl"), atomically: true, encoding: .utf8)
        }
        return file
    }

    private var mainProjectsRoot: URL {
        home.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    func testMoveTranscriptFromMainToProfile() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")
        let cwd = "/Users/x/repos/demo"
        let source = try makeTranscript(inRoot: mainProjectsRoot, cwd: cwd, sessionID: "abc-123", withSubagents: true)

        let moved = try service.moveTranscript(externalSessionID: "abc-123", cwd: cwd, toProfile: "firma")

        XCTAssertTrue(moved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let encoded = AgentTranscriptLocator.encodeClaudeCwd(cwd)
        let targetDir = home.appendingPathComponent(".claude-profiles/firma/projects/\(encoded)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("abc-123.jsonl").path))
        // Subagent-Ordner wandert mit
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: targetDir.appendingPathComponent("abc-123/subagents/agent-1.jsonl").path
        ))
    }

    /// Analyse 11.10.2026: Weicht Claudes Ordnername von unserer Kodierung ab,
    /// fand der Umzug „kein Transcript", die Session wurde trotzdem umgestempelt
    /// und `--resume` scheiterte. Jetzt: Glob-Rückfall, Zielordner = Claudes Name.
    func testMoveTranscriptFindsFileInUnexpectedFolderAndKeepsItsName() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")
        let cwd = "/Users/x/repos/demo"
        let oddDir = mainProjectsRoot.appendingPathComponent("-claude-schrieb-es-so", isDirectory: true)
        try FileManager.default.createDirectory(at: oddDir, withIntermediateDirectories: true)
        try #"{"type":"user","cwd":"/Users/x/repos/demo"}"#.appending("\n")
            .write(to: oddDir.appendingPathComponent("odd-1.jsonl"), atomically: true, encoding: .utf8)

        XCTAssertFalse(service.transcriptConflictExists(externalSessionID: "odd-1", cwd: cwd, toProfile: "firma"))
        let moved = try service.moveTranscript(externalSessionID: "odd-1", cwd: cwd, toProfile: "firma")

        XCTAssertTrue(moved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(
            ".claude-profiles/firma/projects/-claude-schrieb-es-so/odd-1.jsonl").path))
    }

    func testMoveTranscriptBackToMain() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")
        let cwd = "/Users/x/repos/demo"
        let profileRoot = home.appendingPathComponent(".claude-profiles/firma/projects", isDirectory: true)
        _ = try makeTranscript(inRoot: profileRoot, cwd: cwd, sessionID: "abc-123")

        let moved = try service.moveTranscript(externalSessionID: "abc-123", cwd: cwd, toProfile: nil)

        XCTAssertTrue(moved)
        let encoded = AgentTranscriptLocator.encodeClaudeCwd(cwd)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: mainProjectsRoot.appendingPathComponent("\(encoded)/abc-123.jsonl").path
        ))
    }

    func testMoveTranscriptWithoutFileReturnsFalse() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")

        XCTAssertFalse(try service.moveTranscript(externalSessionID: "fehlt", cwd: "/x", toProfile: "firma"))
    }

    func testMoveTranscriptToMissingProfileThrows() {
        let service = ClaudeAccountProfiles(homeDirectory: home)

        XCTAssertThrowsError(
            try service.moveTranscript(externalSessionID: "abc", cwd: "/x", toProfile: "geloescht")
        ) { error in
            XCTAssertEqual(
                error as? ClaudeAccountProfiles.MoveError,
                .targetProfileMissing("geloescht")
            )
        }
    }

    func testMoveTranscriptRefusesToOverwriteTarget() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")
        let cwd = "/Users/x/repos/demo"
        _ = try makeTranscript(inRoot: mainProjectsRoot, cwd: cwd, sessionID: "abc-123")
        let profileRoot = home.appendingPathComponent(".claude-profiles/firma/projects", isDirectory: true)
        _ = try makeTranscript(inRoot: profileRoot, cwd: cwd, sessionID: "abc-123")

        // Gleiche Session-ID existiert im Ziel → niemals ueberschreiben.
        // (Quelle main → Ziel firma; der Locator findet main zuerst.)
        XCTAssertThrowsError(
            try service.moveTranscript(externalSessionID: "abc-123", cwd: cwd, toProfile: "firma")
        )
    }

    func testMoveTranscriptAlreadyInTargetIsNoOp() throws {
        let service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "firma")
        let cwd = "/Users/x/repos/demo"
        let profileRoot = home.appendingPathComponent(".claude-profiles/firma/projects", isDirectory: true)
        let file = try makeTranscript(inRoot: profileRoot, cwd: cwd, sessionID: "abc-123")

        XCTAssertFalse(try service.moveTranscript(externalSessionID: "abc-123", cwd: cwd, toProfile: "firma"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}

// MARK: - Keychain-Service & Rename

extension ClaudeAccountProfilesTests {
    func testKeychainServiceUsesVerifiedSHA256Suffix() {
        // Ground truth vom echten System (claude v2.1.207, 2026-07-12):
        // ~/.claude-profiles/PowerUser → Eintrag "…-7aab1f41".
        let service = ClaudeAccountProfiles(
            homeDirectory: URL(fileURLWithPath: "/Users/giulianocosta")
        )
        XCTAssertEqual(
            service.keychainService(forProfile: "PowerUser"),
            "Claude Code-credentials-7aab1f41"
        )
        XCTAssertEqual(service.keychainService(forProfile: "main"), "Claude Code-credentials")
    }

    func testCreateProfileWritesKeychainServiceMarker() throws {
        let profile = try service.createProfile(named: "firma")

        let marker = profile.configDir.appendingPathComponent(".keychain-service")
        let content = try String(contentsOf: marker, encoding: .utf8)
        XCTAssertEqual(content, service.keychainService(forProfile: "firma"))
    }

    func testRenameProfileMovesDirAndKeychain() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "alt")
        try service.setActiveProfile("alt")
        var securityCalls: [[String]] = []
        var writes: [(service: String, account: String, secret: String)] = []
        service.securityRunner = { arguments in
            securityCalls.append(arguments)
            if arguments.first == "find-generic-password" { return (0, "{\"claudeAiOauth\":{}}") }
            return (0, "")
        }
        service.keychainWriter = { svc, account, secret in
            writes.append((svc, account, secret))
            return 0
        }

        try service.renameProfile(from: "alt", to: "neu")

        XCTAssertFalse(FileManager.default.fileExists(atPath: service.configDir(forProfile: "alt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.configDir(forProfile: "neu").path))
        // Keychain: gelesen (alter Service), angelegt (neuer), alter geloescht
        let oldService = service.keychainService(forProfile: "alt")
        let newService = service.keychainService(forProfile: "neu")
        XCTAssertTrue(securityCalls.contains { $0.first == "find-generic-password" && $0.contains(oldService) })
        XCTAssertTrue(writes.contains { $0.service == newService && $0.secret == "{\"claudeAiOauth\":{}}" })
        // LR-KO-001: das Secret darf nie als Prozessargument den Weg nehmen.
        XCTAssertFalse(securityCalls.contains { $0.first == "add-generic-password" || $0.contains("-w") && $0.first != "find-generic-password" })
        XCTAssertTrue(securityCalls.contains { $0.first == "delete-generic-password" && $0.contains(oldService) })
        // .active zieht mit, Marker aktualisiert
        XCTAssertEqual(service.activeProfileName(), "neu")
        XCTAssertEqual(
            try String(contentsOf: service.configDir(forProfile: "neu").appendingPathComponent(".keychain-service"), encoding: .utf8),
            newService
        )
    }

    /// Review W1: `security -i` kürzte lange Zeilen still — lange Secrets
    /// passen nicht in eine interaktive Zeile.
    func testLongSecretDoesNotFitInteractiveLine() {
        let short = ClaudeAccountProfiles.keychainWriteCommand(service: "s", account: "a", secret: String(repeating: "x", count: 1000))
        let long = ClaudeAccountProfiles.keychainWriteCommand(service: "s", account: "a", secret: String(repeating: "x", count: 6000))
        XCTAssertTrue(ClaudeAccountProfiles.fitsInteractiveLine(short))
        XCTAssertFalse(ClaudeAccountProfiles.fitsInteractiveLine(long))
    }

    /// Schreibt der Writer etwas anderes (z. B. gekürzt), bricht das Umbenennen
    /// ab und rollt zurück, statt den alten Eintrag zu löschen.
    func testRenameRollsBackWhenKeychainReadBackDiffers() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "alt")
        var stored: [String: String] = [service.keychainService(forProfile: "alt"): "{\"claudeAiOauth\":{\"x\":1}}"]
        var deleted: [String] = []
        service.securityRunner = { arguments in
            guard let i = arguments.firstIndex(of: "-s") else { return (1, "") }
            let svc = arguments[i + 1]
            switch arguments.first {
            case "find-generic-password": return stored[svc].map { (0, $0) } ?? (44, "")
            case "delete-generic-password": deleted.append(svc); stored[svc] = nil; return (0, "")
            default: return (1, "")
            }
        }
        service.keychainWriter = { svc, _, secret in
            stored[svc] = String(secret.prefix(5)) // gekürzt geschrieben
            return 0
        }
        XCTAssertThrowsError(try service.renameProfile(from: "alt", to: "neu"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.configDir(forProfile: "alt").path))
        XCTAssertFalse(deleted.contains(service.keychainService(forProfile: "alt")), "alter Login bleibt")
    }

    func testRenameProfileRollsBackWhenKeychainAddFails() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "alt")
        service.securityRunner = { arguments in
            if arguments.first == "find-generic-password" { return (0, "{\"claudeAiOauth\":{}}") }
            return (0, "")
        }
        service.keychainWriter = { _, _, _ in 1 }

        XCTAssertThrowsError(try service.renameProfile(from: "alt", to: "neu"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: service.configDir(forProfile: "alt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.configDir(forProfile: "neu").path))
    }

    func testKeychainWriteCommandKeepsSecretOutOfPlainTextAndIsQuotedSafely() {
        let secret = #"{"claudeAiOauth":{"refreshToken":"sk-ant-SECRET"}}"#
        let line = ClaudeAccountProfiles.keychainWriteCommand(
            service: "Claude Code-credentials-ab12", account: "gi\"u", secret: secret
        )
        // Secret nur als Hex (kein Quoting-Problem mit " und \), Anführungszeichen escaped.
        XCTAssertFalse(line.contains("SECRET"))
        XCTAssertFalse(line.contains("-w"))
        XCTAssertTrue(line.contains(secret.utf8.map { String(format: "%02x", $0) }.joined()))
        XCTAssertTrue(line.contains(#"-a "gi\"u""#))
        XCTAssertTrue(line.hasPrefix("add-generic-password "))
        XCTAssertFalse(line.contains("\n"))
    }

    func testRenameProfileWithoutLoginSkipsKeychainOps() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        _ = try service.createProfile(named: "alt")
        var mutatingCalls: [String] = []
        service.securityRunner = { arguments in
            if arguments.first != "find-generic-password" { mutatingCalls.append(arguments.first ?? "") }
            return (44, "")  // errSecItemNotFound-artiger Fehler beim Lesen
        }

        try service.renameProfile(from: "alt", to: "neu")

        XCTAssertTrue(mutatingCalls.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.configDir(forProfile: "neu").path))
    }

    func testRenameProfileGuards() throws {
        _ = try service.createProfile(named: "alt")
        _ = try service.createProfile(named: "belegt")

        XCTAssertThrowsError(try service.renameProfile(from: "main", to: "x"))
        XCTAssertThrowsError(try service.renameProfile(from: "fehlt", to: "x"))
        XCTAssertThrowsError(try service.renameProfile(from: "alt", to: "belegt"))
        XCTAssertThrowsError(try service.renameProfile(from: "alt", to: "böse name"))
    }
}

// MARK: - Usage-Parsing

final class ClaudeAccountUsageFetcherTests: XCTestCase {
    func testParseUsageEndpointShape() throws {
        let json = """
        {"five_hour": {"utilization": 24.4, "resets_at": "2026-07-12T18:00:00.123456+00:00"},
         "seven_day": {"utilization": 6.0, "resets_at": "2026-07-17T17:00:00Z"}}
        """
        let usage = try XCTUnwrap(
            ClaudeAccountUsageFetcher.parseUsage(Data(json.utf8), fetchedAt: Date(), isLive: true)
        )
        XCTAssertEqual(usage.fiveHourPercent, 24.4)
        XCTAssertEqual(usage.sevenDayPercent, 6.0)
        XCTAssertNotNil(usage.fiveHourResetsAt)
        XCTAssertNotNil(usage.sevenDayResetsAt)
        XCTAssertTrue(usage.isLive)
    }

    func testParseUsageStatuslineStdinShape() throws {
        // Offizielles rate_limits-Format: used_percentage + Epoch-Sekunden
        let json = """
        {"five_hour": {"used_percentage": 12, "resets_at": 1784000000}}
        """
        let usage = try XCTUnwrap(
            ClaudeAccountUsageFetcher.parseUsage(Data(json.utf8), fetchedAt: Date(), isLive: false)
        )
        XCTAssertEqual(usage.fiveHourPercent, 12)
        XCTAssertEqual(usage.fiveHourResetsAt, Date(timeIntervalSince1970: 1_784_000_000))
        XCTAssertNil(usage.sevenDayPercent)
    }

    func testParseUsageRejectsGarbage() {
        XCTAssertNil(ClaudeAccountUsageFetcher.parseUsage(Data("{}".utf8), fetchedAt: Date(), isLive: true))
        XCTAssertNil(ClaudeAccountUsageFetcher.parseUsage(Data("kaputt".utf8), fetchedAt: Date(), isLive: true))
    }
}

extension ClaudeAccountUsageFetcherTests {
    func testParseUsageExtractsModelScopedWeeklyLimit() throws {
        // Reale Antwort-Form des oauth/usage-Endpoints (verifiziert 2026-07-12):
        // limits[] enthaelt session, weekly_all und weekly_scoped (Fable).
        let json = """
        {"five_hour": {"utilization": 18.0, "resets_at": "2026-07-12T20:09:59.933524+00:00"},
         "seven_day": {"utilization": 10.0, "resets_at": "2026-07-18T15:59:59.933546+00:00"},
         "limits": [
           {"kind": "session", "group": "session", "percent": 18, "resets_at": "2026-07-12T20:09:59.933524+00:00", "scope": null},
           {"kind": "weekly_all", "group": "weekly", "percent": 10, "resets_at": "2026-07-18T15:59:59.933546+00:00", "scope": null},
           {"kind": "weekly_scoped", "group": "weekly", "percent": 18, "resets_at": "2026-07-18T15:59:59.933828+00:00",
            "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null}}
         ]}
        """
        let usage = try XCTUnwrap(
            ClaudeAccountUsageFetcher.parseUsage(Data(json.utf8), fetchedAt: Date(), isLive: true)
        )
        XCTAssertEqual(usage.modelWeeklyPercent, 18)
        XCTAssertEqual(usage.modelWeeklyLabel, "Fable")
        XCTAssertNotNil(usage.modelWeeklyResetsAt)
        // Die Basis-Fenster bleiben unangetastet
        XCTAssertEqual(usage.fiveHourPercent, 18.0)
        XCTAssertEqual(usage.sevenDayPercent, 10.0)
    }

    func testParseUsageWithoutLimitsArrayHasNoModelWeekly() throws {
        let json = """
        {"five_hour": {"utilization": 5.0, "resets_at": "2026-07-12T20:00:00Z"}}
        """
        let usage = try XCTUnwrap(
            ClaudeAccountUsageFetcher.parseUsage(Data(json.utf8), fetchedAt: Date(), isLive: true)
        )
        XCTAssertNil(usage.modelWeeklyPercent)
        XCTAssertNil(usage.modelWeeklyLabel)
    }
}

// MARK: - Passiver Live-Fetch (Token-Rotation macht ausschliesslich der
// CLI-Ping, siehe ClaudeAccountLimitPingerTests)

extension ClaudeAccountUsageFetcherTests {
    private static let usageJSON = """
    {"five_hour": {"utilization": 7.0, "resets_at": "2026-07-23T20:00:00Z"},
     "seven_day": {"utilization": 41.0, "resets_at": "2026-07-25T19:00:00Z"}}
    """

    /// Sammelt Keychain- und HTTP-Aufrufe der injizierten Fakes.
    private final class Recorder: @unchecked Sendable {
        var securityCalls: [[String]] = []
        var requests: [URLRequest] = []
    }

    /// Fetcher mit Fake-Keychain und Fake-Usage-Endpoint, der nur
    /// `validTokens` akzeptiert (sonst 401).
    private func makeFetcher(
        secretJSON: String?,
        validTokens: Set<String>,
        busy: Set<String> = [],
        recorder: Recorder
    ) throws -> ClaudeAccountUsageFetcher {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-fetcher-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        var profiles = ClaudeAccountProfiles()
        profiles.securityRunner = { args in
            recorder.securityCalls.append(args)
            if args.first == "find-generic-password" {
                guard let secretJSON else { return (1, "") }
                return (0, secretJSON)
            }
            return (0, "")
        }

        var fetcher = ClaudeAccountUsageFetcher(profiles: profiles)
        fetcher.temporaryDirectory = tmp.path
        fetcher.busyProfileNames = { busy }
        // Nie die echte Ablage der Limit-Zurücksetzungen (Profile mit echtem Home).
        fetcher.limitResetsFileOverride = ClaudeLimitResetsFile(url: tmp.appendingPathComponent("claude-limit-resets.json"))
        // Frischer Cooldown-Store pro Test — nie das prozessweite Singleton,
        // sonst koppeln Tests ueber Profilnamen aneinander.
        fetcher.refreshThrottle = ClaudeTokenRefreshThrottle()
        fetcher.httpResponse = { request in
            recorder.requests.append(request)
            let token = (request.value(forHTTPHeaderField: "Authorization") ?? "")
                .replacingOccurrences(of: "Bearer ", with: "")
            guard validTokens.contains(token) else { return (Data("{}".utf8), 401) }
            return (Data(Self.usageJSON.utf8), 200)
        }
        return fetcher
    }

    private var expiredSecret: String {
        #"{"claudeAiOauth":{"accessToken":"a1","refreshToken":"r1","expiresAt":1000,"subscriptionType":"team","scopes":["user:inference"]},"mcpOAuth":{"server":"x"}}"#
    }

    private var validSecret: String {
        // expiresAt weit in der Zukunft (Jahr ~2096)
        #"{"claudeAiOauth":{"accessToken":"a1","refreshToken":"r1","expiresAt":4000000000000}}"#
    }

    func testValidTokenFetchesLiveUsageAndWritesCache() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: validSecret, validTokens: ["a1"], recorder: recorder)

        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertTrue(usage.isLive)
        XCTAssertNil(usage.liveFetchProblem)
        XCTAssertEqual(usage.fiveHourPercent, 7.0)
        XCTAssertEqual(recorder.requests.count, 1)

        // Frische Antwort landet im TMPDIR-Cache.
        let cachePath = (fetcher.temporaryDirectory as NSString)
            .appendingPathComponent("claude-usage-cache-acc.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachePath))
    }

    func testExpiredTokenNeverIssuesARequestAndFallsBackToCache() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: expiredSecret, validTokens: [], recorder: recorder)
        let cachePath = (fetcher.temporaryDirectory as NSString)
            .appendingPathComponent("claude-usage-cache-acc.json")
        try #"{"five_hour": {"utilization": 63.0}}"#.write(toFile: cachePath, atomically: true, encoding: .utf8)

        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertTrue(recorder.requests.isEmpty, "abgelaufen → nicht mal ein Usage-GET")
        XCTAssertFalse(usage.isLive)
        XCTAssertEqual(usage.liveFetchProblem, .tokenExpired)
        XCTAssertEqual(usage.fiveHourPercent, 63.0)
        // Der Fetcher rotiert NIE — kein Keychain-Write-back-Versuch.
        XCTAssertNil(recorder.securityCalls.first { $0.first == "add-generic-password" })
    }

    func testExpiredTokenWithRunningSessionReportsSessionWillRefresh() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(
            secretJSON: expiredSecret,
            validTokens: [],
            busy: ["acc"],
            recorder: recorder
        )

        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertEqual(usage.liveFetchProblem, .refreshBlockedBySession)
        XCTAssertFalse(usage.hasLimitData)
    }

    func testUnauthorizedDespiteValidStampReportsTokenExpired() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: validSecret, validTokens: [], recorder: recorder)

        // 401 trotz gueltigem Stempel (vorzeitig entwertet): gleiche Auskunft
        // wie „abgelaufen" — der Update-Ping hilft auch hier.
        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(usage.liveFetchProblem, .tokenExpired)
    }

    func testMissingKeychainSecretWithoutCacheReportsNoCredentials() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: nil, validTokens: [], recorder: recorder)
        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertFalse(usage.hasLimitData)
        XCTAssertEqual(usage.liveFetchProblem, .noCredentials)
    }

    func testCacheFallbackReadsLegacyTmpPath() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: nil, validTokens: [], recorder: recorder)
        // Alt-Pfad frueherer App-Versionen: literal /tmp statt $TMPDIR.
        let profile = "legacy-\(UUID().uuidString.prefix(8))"
        let legacyPath = "/tmp/claude-usage-cache-\(profile).json"
        try #"{"five_hour": {"utilization": 12.0}}"#.write(toFile: legacyPath, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: legacyPath) }

        let fetched = await fetcher.fetchUsage(forProfile: profile)
        let usage = try XCTUnwrap(fetched)
        XCTAssertFalse(usage.isLive)
        XCTAssertEqual(usage.fiveHourPercent, 12.0)
        XCTAssertEqual(usage.liveFetchProblem, .noCredentials)
    }

    func testThrottleEntryFromPingSurfacesPreciseProblemOnPassiveFetch() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: expiredSecret, validTokens: [], recorder: recorder)

        // Der letzte Ping meldete einen toten Login — passive Folge-Fetches
        // (Popover erneut geoeffnet) zeigen den praezisen Grund statt
        // „Update druecken".
        fetcher.refreshThrottle.record(
            profile: "acc",
            nextAllowedAt: Date().addingTimeInterval(600),
            problem: .loginExpired
        )
        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertEqual(usage.liveFetchProblem, .loginExpired)
    }

    func testThrottleEntryWithoutProblemShowsCooldownWindow() async throws {
        let recorder = Recorder()
        let fetcher = try makeFetcher(secretJSON: expiredSecret, validTokens: [], recorder: recorder)

        let until = Date().addingTimeInterval(300)
        fetcher.refreshThrottle.record(profile: "acc", nextAllowedAt: until, problem: nil)
        let fetched = await fetcher.fetchUsage(forProfile: "acc")
        let usage = try XCTUnwrap(fetched)
        XCTAssertEqual(usage.liveFetchProblem, .refreshCoolingDown(until: until))
    }
}

// MARK: - Plan-Ableitung

extension ClaudeAccountProfilesTests {
    func testPlanLabelMapsObservedCombinations() {
        // Reale Kombinationen vom 2026-07-12 (vier eingeloggte Accounts)
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_max", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: "default_claude_max_20x"
            ),
            "Max 20×"
        )
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_max", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: "default_claude_max_5x"
            ),
            "Max 5×"
        )
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_team", seatTier: "team_tier_1",
                userRateLimitTier: "default_claude_max_5x", organizationRateLimitTier: "default_raven"
            ),
            "Team Premium"
        )
    }

    func testPlanLabelHandlesFurtherPlans() {
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_pro", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: nil
            ),
            "Pro"
        )
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_team", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: nil
            ),
            "Team"
        )
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_enterprise", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: nil
            ),
            "Enterprise"
        )
        // Unbekannte Typen lesbar durchreichen, nie verschlucken
        XCTAssertEqual(
            ClaudeAccountProfiles.planLabel(
                organizationType: "claude_free", seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: nil
            ),
            "Free"
        )
        XCTAssertNil(
            ClaudeAccountProfiles.planLabel(
                organizationType: nil, seatTier: nil,
                userRateLimitTier: nil, organizationRateLimitTier: nil
            )
        )
    }

    func testProfileCarriesPlanFromClaudeJSON() throws {
        let dir = try makeProfileDir("firma")
        let json = """
        {"oauthAccount": {"emailAddress": "a@b.de", "organizationType": "claude_max",
         "organizationRateLimitTier": "default_claude_max_20x"}}
        """
        try json.write(to: dir.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(service.profile(named: "firma").planDisplayName, "Max 20×")
    }
}

// MARK: - Codex-Usage (JSONL + wham/usage)

final class CodexUsageTests: XCTestCase {
    func testParseRateLimitsLineFromSessionJSONL() throws {
        // Reale Event-Form aus ~/.codex/sessions (verifiziert 2026-07-12)
        let line = """
        {"timestamp":"2026-07-12T21:55:10.123Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":4.0,"window_minutes":10080,"resets_at":1784488204},"secondary":null,"credits":null,"individual_limit":null,"plan_type":"pro","rate_limit_reached_type":null}}}
        """
        let usage = try XCTUnwrap(CodexUsageReader.parseRateLimitsLine(line))
        XCTAssertEqual(usage.primary?.usedPercent, 4.0)
        XCTAssertEqual(usage.primary?.windowMinutes, 10080)
        XCTAssertEqual(usage.primary?.label, "wk")
        XCTAssertEqual(usage.primary?.resetsAt, Date(timeIntervalSince1970: 1_784_488_204))
        XCTAssertEqual(usage.planType, "pro")
        XCTAssertNil(usage.secondary)
        XCTAssertFalse(usage.isLive)
        XCTAssertNotNil(usage.capturedAt)
    }

    func testParseRateLimitsLineRejectsEventsWithoutWindows() {
        XCTAssertNil(CodexUsageReader.parseRateLimitsLine(
            #"{"timestamp":"2026-07-12T21:55:10Z","payload":{"type":"token_count","rate_limits":{"primary":null,"secondary":null}}}"#
        ))
        XCTAssertNil(CodexUsageReader.parseRateLimitsLine("kaputt"))
    }

    func testWindowLabels() {
        XCTAssertEqual(CodexUsage.Window(usedPercent: 0, windowMinutes: 300, resetsAt: nil).label, "5h")
        XCTAssertEqual(CodexUsage.Window(usedPercent: 0, windowMinutes: 10080, resetsAt: nil).label, "wk")
        XCTAssertEqual(CodexUsage.Window(usedPercent: 0, windowMinutes: 1440, resetsAt: nil).label, "24h")
    }

    func testParseWhamUsageResponse() throws {
        // Reale Antwort-Form von chatgpt.com/backend-api/wham/usage
        // (live verifiziert 2026-07-13)
        let json = """
        {"plan_type": "pro", "email": "a@b.de",
         "rate_limit": {"allowed": true, "limit_reached": false,
           "primary_window": {"used_percent": 4, "limit_window_seconds": 604800, "reset_after_seconds": 598182, "reset_at": 1784488204},
           "secondary_window": null},
         "additional_rate_limits": [
           {"limit_name": "GPT-5.3-Codex-Spark", "metered_feature": "codex_bengalfox",
            "rate_limit": {"primary_window": {"used_percent": 12, "limit_window_seconds": 604800, "reset_at": 1784494823}}}
         ]}
        """
        let usage = try XCTUnwrap(CodexUsageFetcher.parseWhamUsage(Data(json.utf8), fetchedAt: Date()))
        XCTAssertEqual(usage.planType, "pro")
        XCTAssertEqual(usage.emailAddress, "a@b.de")
        XCTAssertEqual(usage.primary?.usedPercent, 4)
        XCTAssertEqual(usage.primary?.windowMinutes, 10080)
        XCTAssertNil(usage.secondary)
        XCTAssertEqual(usage.scopedLimits.count, 1)
        XCTAssertEqual(usage.scopedLimits.first?.name, "GPT-5.3-Codex-Spark")
        XCTAssertEqual(usage.scopedLimits.first?.window.usedPercent, 12)
        XCTAssertTrue(usage.isLive)
    }

    func testLatestUsageReadsTailOfSessionFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rollout-test.jsonl")
        let older = #"{"timestamp":"2026-07-12T20:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":1.0,"window_minutes":10080,"resets_at":1784488204},"plan_type":"pro"}}}"#
        let newer = #"{"timestamp":"2026-07-12T21:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":9.0,"window_minutes":10080,"resets_at":1784488204},"plan_type":"pro"}}}"#
        try ([older, newer].joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

        let usage = try XCTUnwrap(CodexUsageReader(sessionsRoot: dir).latestUsage())

        // Das JÜNGSTE Event gewinnt
        XCTAssertEqual(usage.primary?.usedPercent, 9.0)
    }
}

// MARK: - Als Hauptkonto übernehmen

extension ClaudeAccountProfilesTests {
    /// Keychain-Attrappe: Service-Name → Secret.
    private func fakeKeychain(_ items: [String: String], failAdd: Bool = false) -> (box: KeychainBox, runner: ([String]) -> (Int32, String), writer: (String, String, String) -> Int32) {
        let box = KeychainBox(items: items)
        let runner: ([String]) -> (Int32, String) = { arguments in
            guard let serviceIndex = arguments.firstIndex(of: "-s") else { return (1, "") }
            let service = arguments[serviceIndex + 1]
            switch arguments.first {
            case "find-generic-password":
                guard let secret = box.items[service] else { return (44, "") }
                return (0, secret + "\n")
            case "add-generic-password":
                // LR-KO-001: Schreiben läuft nie über security-argv.
                box.argvWriteAttempts += 1
                return (1, "")
            case "delete-generic-password":
                box.items[service] = nil
                return (0, "")
            default:
                return (1, "")
            }
        }
        let writer: (String, String, String) -> Int32 = { service, _, secret in
            if failAdd { return 1 }
            box.items[service] = secret
            return 0
        }
        return (box, runner, writer)
    }

    final class KeychainBox {
        var argvWriteAttempts = 0
        var items: [String: String]
        init(items: [String: String]) { self.items = items }
    }

    func testPromoteToMainMovesLoginAccountAndChats() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        let profile = try service.createProfile(named: "ai3")
        try service.setActiveProfile("ai3")
        // main: totes Konto + weitere Schluessel, die erhalten bleiben muessen
        try """
        {"oauthAccount": {"emailAddress": "office@b.de"}, "numStartups": 42, "projects": {"/x": {}}}
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try writeClaudeJSON(email: "ai3@b.de", org: "ACME", to: profile.configDir.appendingPathComponent(".claude.json"))
        let mainService = service.keychainService(forProfile: "main")
        let profileService = service.keychainService(forProfile: "ai3")
        let keychain = fakeKeychain([mainService: "old-secret", profileService: "ai3-secret"])
        service.securityRunner = keychain.runner
        service.keychainWriter = keychain.writer

        // Gleicher Projekt-Ordner auf beiden Seiten, unterschiedliche Chats;
        // memory/MEMORY.md existiert in beiden → Konflikt, nie ueberschreiben.
        let cwd = "/Users/x/repos/demo"
        let profileRoot = profile.configDir.appendingPathComponent("projects", isDirectory: true)
        _ = try makeTranscript(inRoot: mainProjectsRoot, cwd: cwd, sessionID: "main-chat")
        _ = try makeTranscript(inRoot: profileRoot, cwd: cwd, sessionID: "ai3-chat", withSubagents: true)
        let encoded = AgentTranscriptLocator.encodeClaudeCwd(cwd)
        for root in [mainProjectsRoot, profileRoot] {
            let memory = root.appendingPathComponent("\(encoded)/memory", isDirectory: true)
            try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
            try root.path.write(to: memory.appendingPathComponent("MEMORY.md"), atomically: true, encoding: .utf8)
        }
        let checkpoint = profile.configDir.appendingPathComponent("file-history/ai3-chat", isDirectory: true)
        try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: true)
        try "v1".write(to: checkpoint.appendingPathComponent("a@v1"), atomically: true, encoding: .utf8)

        var trashed: [URL] = []
        let result = try service.promoteToMain("ai3", trashItem: { trashed.append($0) })

        // Login: Secret nach main verschoben, Profil-Item weg
        XCTAssertEqual(keychain.box.items[mainService], "ai3-secret")
        XCTAssertEqual(keychain.box.argvWriteAttempts, 0)
        XCTAssertNil(keychain.box.items[profileService])
        // oauthAccount ersetzt, Rest von ~/.claude.json unangetastet
        XCTAssertEqual(service.profile(named: "main").emailAddress, "ai3@b.de")
        let mainJSON = try JSONSerialization.jsonObject(
            with: Data(contentsOf: home.appendingPathComponent(".claude.json"))
        ) as? [String: Any]
        XCTAssertEqual(mainJSON?["numStartups"] as? Int, 42)
        XCTAssertNotNil(mainJSON?["projects"])
        // Chats + Subagents + Checkpoints in main, main-Chat unberuehrt
        let mainProject = mainProjectsRoot.appendingPathComponent(encoded, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainProject.appendingPathComponent("ai3-chat.jsonl").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainProject.appendingPathComponent("ai3-chat/subagents/agent-1.jsonl").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainProject.appendingPathComponent("main-chat.jsonl").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: home.appendingPathComponent(".claude/file-history/ai3-chat/a@v1").path
        ))
        // Konflikt gemeldet, main-Version behalten
        XCTAssertEqual(result.conflicts, ["projects/\(encoded)/memory/MEMORY.md"])
        XCTAssertEqual(
            try String(contentsOf: mainProject.appendingPathComponent("memory/MEMORY.md"), encoding: .utf8),
            mainProjectsRoot.path
        )
        // Profil-Ordner in den Papierkorb, .active zurueck auf main
        XCTAssertEqual(trashed.map(\.standardizedFileURL.path), [profile.configDir.standardizedFileURL.path])
        XCTAssertEqual(service.activeProfileName(), "main")
    }

    func testPromoteToMainWithoutKeychainLoginChangesNothing() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        let profile = try service.createProfile(named: "halb")
        try writeClaudeJSON(email: "halb@b.de", org: "X", to: profile.configDir.appendingPathComponent(".claude.json"))
        try writeClaudeJSON(email: "office@b.de", org: "Y", to: home.appendingPathComponent(".claude.json"))
        let keychain = fakeKeychain([service.keychainService(forProfile: "main"): "old-secret"])
        service.securityRunner = keychain.runner
        service.keychainWriter = keychain.writer

        XCTAssertThrowsError(try service.promoteToMain("halb", trashItem: { _ in XCTFail("nichts loeschen") })) { error in
            XCTAssertEqual(error as? ClaudeAccountProfiles.PromoteError, .notLoggedIn("halb"))
        }
        XCTAssertEqual(service.profile(named: "main").emailAddress, "office@b.de")
        XCTAssertEqual(keychain.box.items[service.keychainService(forProfile: "main")], "old-secret")
    }

    func testPromoteToMainKeychainFailureLeavesMainAndProfileIntact() throws {
        var service = ClaudeAccountProfiles(homeDirectory: home)
        let profile = try service.createProfile(named: "ai3")
        try writeClaudeJSON(email: "ai3@b.de", org: "X", to: profile.configDir.appendingPathComponent(".claude.json"))
        try writeClaudeJSON(email: "office@b.de", org: "Y", to: home.appendingPathComponent(".claude.json"))
        let profileRoot = profile.configDir.appendingPathComponent("projects", isDirectory: true)
        let transcript = try makeTranscript(inRoot: profileRoot, cwd: "/x", sessionID: "s1")
        let keychain = fakeKeychain([service.keychainService(forProfile: "ai3"): "ai3-secret"], failAdd: true)
        service.securityRunner = keychain.runner
        service.keychainWriter = keychain.writer

        XCTAssertThrowsError(try service.promoteToMain("ai3", trashItem: { _ in XCTFail("nichts loeschen") }))

        XCTAssertEqual(service.profile(named: "main").emailAddress, "office@b.de")
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcript.path))
        XCTAssertEqual(keychain.box.items[service.keychainService(forProfile: "ai3")], "ai3-secret")
    }

    func testPromoteToMainRefusesMainAndUnknown() {
        XCTAssertThrowsError(try service.promoteToMain("main")) { error in
            XCTAssertEqual(error as? ClaudeAccountProfiles.PromoteError, .cannotPromoteMain)
        }
        XCTAssertThrowsError(try service.promoteToMain("fehlt")) { error in
            XCTAssertEqual(error as? ClaudeAccountProfiles.PromoteError, .profileMissing("fehlt"))
        }
    }
}
