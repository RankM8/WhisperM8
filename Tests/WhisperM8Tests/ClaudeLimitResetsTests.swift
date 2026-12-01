import XCTest
@testable import WhisperM8

/// Limit-Zurücksetzungen (WM8-161): Parsen des inoffiziellen Blocks
/// `cedar_ember`, Abruf mit `?cedar_ember=1`, Ablage des letzten Live-Stands
/// und die CLI-Ausgabe. Fixtures in der Form, die Claude Code 2.1.333 liest;
/// Namen und IDs sind erfunden.
final class ClaudeLimitResetsTests: XCTestCase {
    private let now = ClaudeAccountUsageFetcher.parseResetDate("2026-12-01T12:00:00Z")!

    // MARK: - Fixtures

    /// Zwei Zurücksetzungen wie auf claude.ai: Fable (gibt das Wochen-Limit
    /// zurück) und eine wöchentliche, die erst am Limit greift.
    static let withResets = """
    {"eligible": true, "ineligible_reason": null, "at_limit": false,
     "grants": [
       {"id": "weekly_dec", "label": "Weekly reset", "resets_total": 1, "resets_left": 1,
        "starts_at": "2026-11-28T00:00:00Z", "ends_at": "2026-12-14T08:00:00Z", "type": "weekly",
        "clears": ["seven_day"], "usable_now": false, "use_requires_limit": true,
        "gives_back_weekly": false, "paused": false, "unavailable_reason": "needs_limit",
        "blocking": [], "percent_used": {"seven_day": 66}},
       {"id": "fable_dec", "label": "Fable reset", "resets_total": 1, "resets_left": 1,
        "starts_at": "2026-11-28T00:00:00Z", "ends_at": "2026-12-10T08:00:00.123Z", "type": "full",
        "clears": ["seven_day_overage_included"], "usable_now": true, "use_requires_limit": false,
        "gives_back_weekly": true, "paused": false, "unavailable_reason": null, "blocking": []}
     ],
     "next_grant_id": "fable_dec", "weekly_resets_at": "2026-12-02T10:00:00Z", "cooldown_until": null,
     "event_props": {"surface": "claude_code_cli", "tier": "claude_max_20x"}}
    """

    static let noneLeft = """
    {"eligible": true, "at_limit": false,
     "grants": [{"id": "weekly_nov", "resets_total": 1, "resets_left": 0, "ends_at": "2026-12-20T00:00:00Z",
                 "type": "weekly", "usable_now": false}]}
    """

    static let ineligible = #"{"eligible": false, "ineligible_reason": "tier", "grants": []}"#

    static let surfaceIneligible = """
    {"eligible": false, "ineligible_reason": "surface", "at_limit": false, "grants": [],
     "next_grant_id": null, "weekly_resets_at": null, "cooldown_until": null}
    """

    private func block(_ json: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    private func usageBody(cedar: String) -> String {
        """
        {"five_hour": {"utilization": 12.0, "resets_at": "2026-12-01T15:00:00Z"},
         "seven_day": {"utilization": 66.0, "resets_at": "2026-12-02T10:00:00Z"},
         "cedar_ember": \(cedar)}
        """
    }

    // MARK: - Parsen

    func testParsesGrantsLikeClaudeAI() throws {
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.withResets)))
        XCTAssertTrue(resets.eligible)
        XCTAssertFalse(resets.atLimit)
        XCTAssertEqual(resets.grants.count, 2)
        XCTAssertEqual(resets.availableCount(at: now), 2)
        // Frühester Ablauf zuerst; Sekundenbruchteile werden gelesen.
        let active = resets.activeGrants(at: now)
        XCTAssertEqual(active.map(\.id), ["fable_dec", "weekly_dec"])
        XCTAssertEqual(resets.nextExpiry(at: now), ClaudeAccountUsageFetcher.parseResetDate("2026-12-10T08:00:00.123Z"))
        // gives_back_weekly schlägt type (Regel aus Claude Code).
        XCTAssertEqual(active[0].kind, .fable)
        XCTAssertTrue(active[0].usableNow)
        XCTAssertEqual(active[1].kind, .weekly)
        XCTAssertEqual(active[1].unavailableReason, "needs_limit")
        XCTAssertEqual(resets.weeklyResetsAt, ClaudeAccountUsageFetcher.parseResetDate("2026-12-02T10:00:00Z"))
        XCTAssertNil(resets.cooldownUntil)
    }

    func testNoResetsLeftAndIneligible() throws {
        let spent = try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.noneLeft)))
        XCTAssertEqual(spent.availableCount(at: now), 0)
        XCTAssertNil(spent.nextExpiry(at: now))
        XCTAssertEqual(ClaudeLimitResetsText.hint(spent, now: now), String(localized: "No limit resets left"))
        XCTAssertNil(ClaudeLimitResetsText.summary(spent, now: now))

        let notEligible = try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.ineligible)))
        XCTAssertFalse(notEligible.eligible)
        XCTAssertEqual(notEligible.ineligibleReason, "tier")
        // Nicht berechtigt heißt nicht „keine“: gar keine Zeile in der Karte.
        XCTAssertNil(ClaudeLimitResetsText.hint(notEligible, now: now))
        XCTAssertNil(ClaudeLimitResetsText.summary(notEligible, now: now))

        // Gemessene Antwort an der echten App (alle Konten): surface.
        let surface = try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.surfaceIneligible)))
        XCTAssertEqual(surface.ineligibleReason, "surface")
        XCTAssertNil(ClaudeLimitResetsText.hint(surface, now: now))
        XCTAssertEqual(ChatsAccountsCommand.resetsSummary(surface, now: now), "nicht abrufbar (surface)")
        let json = ChatsAccountsCommand.resetsJSON(surface, fetchedAt: now, now: now)
        XCTAssertTrue(json["available"] is NSNull, "nicht abrufbar ist nie 0")
        XCTAssertTrue(json["nextExpiresAt"] is NSNull)

        // „Keine mehr“ nur bei eligible true und leerer Liste.
        let empty = try XCTUnwrap(ClaudeLimitResets.parse(try block(#"{"eligible": true, "grants": []}"#)))
        XCTAssertEqual(ClaudeLimitResetsText.hint(empty, now: now), String(localized: "No limit resets left"))
        XCTAssertEqual(ChatsAccountsCommand.resetsSummary(empty, now: now), "keine mehr")
    }

    func testBrokenBlockIsNilAndBrokenGrantsAreDropped() throws {
        XCTAssertNil(ClaudeLimitResets.parse(nil))
        XCTAssertNil(ClaudeLimitResets.parse(NSNull()))
        XCTAssertNil(ClaudeLimitResets.parse("kaputt"))
        XCTAssertNil(ClaudeLimitResets.parse(try block(#"{"grants": []}"#)), "eligible fehlt")
        XCTAssertNil(ClaudeLimitResets.parse(try block(#"{"eligible": 1}"#)), "eligible ist kein Bool")

        let mixed = """
        {"eligible": true, "ineligible_reason": "neuer_grund", "at_limit": "ja", "grants": [
          {"id": "ok", "resets_left": 2, "type": "session", "unbekannt": {"x": 1}, "unavailable_reason": "neu"},
          {"id": "", "resets_left": 1},
          {"resets_left": 1},
          {"id": "neg", "resets_left": -1},
          {"id": "frac", "resets_left": 1.5},
          {"id": "bool", "resets_left": true},
          "kein objekt"
        ], "weekly_resets_at": 12345, "cooldown_until": "kein datum"}
        """
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(mixed)))
        XCTAssertEqual(resets.grants.map(\.id), ["ok"])
        XCTAssertEqual(resets.ineligibleReason, "unknown", "unbekannter Grund wird unknown")
        XCTAssertFalse(resets.atLimit)
        let grant = resets.grants[0]
        XCTAssertEqual(grant.kind, .fiveHour)
        XCTAssertNil(grant.unavailableReason)
        XCTAssertTrue(grant.useRequiresLimit, "Vorgabe wie in Claude Code")
        XCTAssertFalse(grant.usableNow)
        XCTAssertEqual(grant.label, "")
        XCTAssertNil(resets.cooldownUntil)

        // grants kein Array → leere Liste, Block bleibt gültig.
        let noArray = try XCTUnwrap(ClaudeLimitResets.parse(try block(#"{"eligible": true, "grants": "x"}"#)))
        XCTAssertTrue(noArray.grants.isEmpty)
    }

    func testKindFallsBackToClears() {
        XCTAssertEqual(ClaudeLimitResets.kind(givesBackWeekly: false, type: nil, clears: ["five_hour"]), .fiveHour)
        XCTAssertEqual(ClaudeLimitResets.kind(givesBackWeekly: false, type: nil, clears: ["seven_day"]), .weekly)
        XCTAssertEqual(ClaudeLimitResets.kind(givesBackWeekly: false, type: nil, clears: ["five_hour", "seven_day"]), .full)
        XCTAssertEqual(ClaudeLimitResets.kind(givesBackWeekly: false, type: nil, clears: []), .full)
        XCTAssertEqual(ClaudeLimitResets.kind(givesBackWeekly: true, type: .weekly, clears: []), .fable)
    }

    func testExpiredAndPausedGrants() throws {
        let json = """
        {"eligible": true, "grants": [
          {"id": "old", "resets_left": 1, "ends_at": "2026-11-30T00:00:00Z", "usable_now": true},
          {"id": "paused", "resets_left": 1, "ends_at": "2026-12-20T00:00:00Z", "paused": true, "usable_now": true}
        ]}
        """
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(json)))
        XCTAssertEqual(resets.availableCount(at: now), 1, "abgelaufene zählen nicht")
        let paused = try XCTUnwrap(resets.activeGrants(at: now).first)
        XCTAssertEqual(ClaudeLimitResetsText.status(paused), String(localized: "paused"))
    }

    // MARK: - Nutzungsantwort

    func testUsageKeepsLimitsWhenBlockIsBrokenOrMissing() throws {
        for cedar in ["null", #""kaputt""#, #"{"grants": 3}"#, "[1, 2]"] {
            let usage = try XCTUnwrap(
                ClaudeAccountUsageFetcher.parseUsage(Data(usageBody(cedar: cedar).utf8), fetchedAt: now, isLive: true),
                "Block \(cedar) darf die Limits nicht kippen")
            XCTAssertEqual(usage.fiveHourPercent, 12)
            XCTAssertEqual(usage.sevenDayPercent, 66)
            XCTAssertNil(usage.limitResets)
        }
        let withResets = try XCTUnwrap(ClaudeAccountUsageFetcher.parseUsage(
            Data(usageBody(cedar: Self.withResets).utf8), fetchedAt: now, isLive: true))
        XCTAssertEqual(withResets.limitResets?.availableCount(at: now), 2)
    }

    // MARK: - Abruf und Ablage

    private final class Recorder: @unchecked Sendable {
        var requests: [URLRequest] = []
        var status = 200
        /// Abweichender Status nur für den Abruf mit `cedar_ember=1`.
        var statusWithResets: Int?
        var body = ""
    }

    private func makeFetcher(_ recorder: Recorder, token: String = "t1",
                             expiresAt: Int = 4_000_000_000_000) throws -> (ClaudeAccountUsageFetcher, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("limit-resets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tmp) }
        var profiles = ClaudeAccountProfiles(homeDirectory: tmp)
        profiles.securityRunner = { args in
            guard args.first == "find-generic-password" else { return (0, "") }
            return (0, #"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(expiresAt)}}"#)
        }
        var fetcher = ClaudeAccountUsageFetcher(profiles: profiles)
        fetcher.temporaryDirectory = tmp.path
        fetcher.busyProfileNames = { [] }
        fetcher.refreshThrottle = ClaudeTokenRefreshThrottle()
        fetcher.now = { self.now }
        fetcher.httpResponse = { request in
            recorder.requests.append(request)
            let withResets = request.url?.query?.contains("cedar_ember=1") == true
            return (Data(recorder.body.utf8), (withResets ? recorder.statusWithResets : nil) ?? recorder.status)
        }
        return (fetcher, tmp)
    }

    func testOneRequestWithCedarEmberAndStateIsKept() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, tmp) = try makeFetcher(recorder)

        let fetched1 = await fetcher.fetchUsage(forProfile: "work")
        let usage = try XCTUnwrap(fetched1)
        XCTAssertEqual(recorder.requests.count, 1, "kein zweiter Abruf für die Zurücksetzungen")
        let request = try XCTUnwrap(recorder.requests.first)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/api/oauth/usage")
        XCTAssertEqual(url.query, "cedar_ember=1&skip_spend=1")
        XCTAssertEqual(usage.limitResets?.availableCount(at: now), 2)
        XCTAssertNil(usage.limitResetsFetchedAt)

        // Ablage unter dem Home der Profile, nie die echte Datei.
        let file = tmp.appendingPathComponent("Library/Application Support/WhisperM8/claude-limit-resets.json")
        XCTAssertEqual(fetcher.limitResetsFile.url, file)
        let entry = try XCTUnwrap(fetcher.limitResetsFile.entry(forProfile: "work"))
        XCTAssertEqual(entry.fetchedAt, now)
        XCTAssertEqual(entry.resets.availableCount(at: now), 2)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testCacheFallbackUsesKeptStateWhenStatuslineDroppedTheBlock() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, tmp) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")

        // Die Statuszeile ersetzt den Cache später ohne cedar_ember.
        let cache = tmp.appendingPathComponent("claude-usage-cache-work.json")
        try usageBody(cedar: "null").write(to: cache, atomically: true, encoding: .utf8)
        let later = now.addingTimeInterval(3_600)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: cache.path)

        recorder.status = 429
        let fetched2 = await fetcher.fetchUsage(forProfile: "work")
        let usage = try XCTUnwrap(fetched2)
        XCTAssertEqual(usage.liveFetchProblem, .httpStatus(429))
        XCTAssertEqual(recorder.requests.count, 2, "429: genau ein Versuch, keine Wiederholung")
        XCTAssertEqual(usage.limitResets?.availableCount(at: now), 2)
        XCTAssertEqual(usage.limitResetsFetchedAt, now, "älterer Stand ist als solcher markiert")
    }

    func testLiveAnswerWithoutBlockForgetsOldStateButBrokenBlockKeepsIt() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, _) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")

        recorder.body = usageBody(cedar: #"{"grants": []}"#)
        let fetched3 = await fetcher.fetchUsage(forProfile: "work")
        let broken = try XCTUnwrap(fetched3)
        XCTAssertEqual(broken.limitResetsFetchedAt, now, "gemerkter Stand, als älter markiert")
        XCTAssertNotNil(fetcher.limitResetsFile.entry(forProfile: "work"), "kaputter Block lässt den alten stehen")

        recorder.body = usageBody(cedar: "null")
        _ = await fetcher.fetchUsage(forProfile: "work")
        XCTAssertNil(fetcher.limitResetsFile.entry(forProfile: "work"))
    }

    func testExpiredTokenSendsNoRequest() async throws {
        let recorder = Recorder()
        let (fetcher, _) = try makeFetcher(recorder, expiresAt: 1_000)
        let fetched4 = await fetcher.fetchUsage(forProfile: "work")
        let usage = try XCTUnwrap(fetched4)
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertEqual(usage.liveFetchProblem, .tokenExpired)
    }

    func testDiscardCacheAlsoForgetsResets() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, _) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        fetcher.discardCache(forProfile: "work")
        XCTAssertNil(fetcher.limitResetsFile.entry(forProfile: "work"))
    }

    // MARK: - CLI

    private func row(_ cedar: String?, name: String = "work", active: Bool = false) throws -> ChatsAccountsCommand.Row {
        var profile = ClaudeAccountProfile(name: name, configDir: URL(fileURLWithPath: "/tmp/\(name)"))
        profile.emailAddress = "demo@example.com"
        profile.planDisplayName = "Max 20×"
        var usage = try XCTUnwrap(ClaudeAccountUsageFetcher.parseUsage(
            Data(usageBody(cedar: cedar ?? "null").utf8), fetchedAt: now.addingTimeInterval(-240), isLive: false))
        usage.limitResetsFetchedAt = nil
        return ChatsAccountsCommand.Row(profile: profile, isActive: active, usage: usage)
    }

    func testCLIJSONCarriesCountAndExpiry() throws {
        let json = ChatsAccountsCommand.accountsJSON([try row(Self.withResets, active: true), try row(nil, name: "main")],
                                                     now: now)
        XCTAssertEqual(json["schema"] as? String, "wm8.accounts/1")
        let accounts = try XCTUnwrap(json["accounts"] as? [[String: Any]])
        let resets = try XCTUnwrap(accounts[0]["limitResets"] as? [String: Any])
        XCTAssertEqual(resets["available"] as? Int, 2)
        XCTAssertEqual(resets["nextExpiresAt"] as? String, "2026-12-10T08:00:00Z")
        let grants = try XCTUnwrap(resets["grants"] as? [[String: Any]])
        XCTAssertEqual(grants.map { $0["kind"] as? String }, ["weekly", "fable"])
        XCTAssertEqual(grants[1]["usableNow"] as? Bool, true)
        XCTAssertTrue(accounts[1]["limitResets"] is NSNull)
        XCTAssertNil(accounts[0]["email"], "keine E-Mail in der Ausgabe")
        // Gültiges JSON.
        XCTAssertNotEqual(ChatsOutput.encodeJSON(json), "{}")
    }

    func testCLITextNamesResetsPerGrant() throws {
        let text = ChatsAccountsCommand.text([try row(Self.withResets, active: true), try row(Self.ineligible, name: "pro")],
                                             now: now, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(text.contains("* work"))
        XCTAssertTrue(text.contains("Zurücksetzungen: 2 · erste gilt bis 10.12."), text)
        XCTAssertTrue(text.contains("Fable-Zurücksetzung · bis 10.12."), text)
        XCTAssertTrue(text.contains("jetzt nutzbar"), text)
        XCTAssertTrue(text.contains("Wochen-Zurücksetzung"), text)
        XCTAssertTrue(text.contains("Zurücksetzungen: nicht abrufbar (tier)"), text)
    }

    // MARK: - Fehlender Cache, kaputter Block, doppelte IDs

    func testRememberedResetsSurviveMissingTmpCache() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, tmp) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        // TMPDIR geleert (Neustart), Live-Abruf scheitert.
        try FileManager.default.removeItem(at: tmp.appendingPathComponent("claude-usage-cache-work.json"))
        XCTAssertNil(fetcher.cachedUsage(forProfile: "work"), "Statistik sieht weiter keinen Stand")
        recorder.status = 429
        let fetched = await fetcher.fetchUsage(forProfile: "work")
        let usage = try XCTUnwrap(fetched)
        XCTAssertFalse(usage.hasLimitData)
        XCTAssertEqual(usage.limitResets?.availableCount(at: now), 2)
        XCTAssertEqual(usage.limitResetsFetchedAt, now)

        var profile = ClaudeAccountProfile(name: "work", configDir: tmp)
        profile.emailAddress = "demo@example.com"
        let row = ChatsAccountsCommand.Row(profile: profile, isActive: false,
                                           usage: fetcher.lastKnownUsage(forProfile: "work"))
        let json = ChatsAccountsCommand.accountJSON(row, now: now)
        XCTAssertTrue(json["limits"] is NSNull)
        XCTAssertEqual((json["limitResets"] as? [String: Any])?["available"] as? Int, 2)
    }

    func testSameFetchIsNotMarkedOlder() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, tmp) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        let cache = tmp.appendingPathComponent("claude-usage-cache-work.json")
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(0.2)], ofItemAtPath: cache.path)
        let usage = try XCTUnwrap(fetcher.cachedUsage(forProfile: "work"))
        XCTAssertNotNil(usage.limitResets)
        XCTAssertNil(usage.limitResetsFetchedAt)
    }

    func testBrokenLiveBlockShowsRememberedState() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, _) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        recorder.body = usageBody(cedar: #"{"grants": []}"#)
        let fetched = await fetcher.fetchUsage(forProfile: "work")
        let usage = try XCTUnwrap(fetched)
        XCTAssertTrue(usage.isLive)
        XCTAssertEqual(usage.limitResets?.availableCount(at: now), 2)
        XCTAssertEqual(usage.limitResetsFetchedAt, now)
    }

    func testDuplicateIDsAndIneligibleCount() throws {
        let json = """
        {"eligible": false, "grants": [{"id": "a", "resets_left": 1}, {"id": "a", "resets_left": 3}]}
        """
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(json)))
        XCTAssertEqual(resets.grants.map(\.resetsLeft), [1])
        XCTAssertEqual(resets.availableCount(at: now), 0, "nicht berechtigt zählt nie")
    }

    // MARK: - Umbenennen, Rechte, unbekannte Fenster

    func testRenameMovesStateAndFileStaysPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resets-file-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = ClaudeLimitResetsFile(url: dir.appendingPathComponent("claude-limit-resets.json"))
        file.save(try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.withResets))), fetchedAt: now, forProfile: "old")
        file.save(try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.ineligible))), fetchedAt: now, forProfile: "new")
        file.rename(profile: "old", to: "new")
        XCTAssertNil(file.entry(forProfile: "old"))
        XCTAssertEqual(file.entry(forProfile: "new")?.resets.availableCount(at: now), 2, "alter Eintrag unter dem neuen Namen fällt weg")
        let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "claude-limit-resets.json" }
        XCTAssertTrue(leftovers.isEmpty, "keine Zwischendateien: \(leftovers)")
    }

    func testUnknownWindowsInClearsAreIgnored() throws {
        let json = #"{"eligible": true, "grants": [{"id": "x", "resets_left": 1, "clears": ["seven_day_neu"]}]}"#
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(json)))
        XCTAssertEqual(resets.grants.first?.kind, .full, "wie Claude Code: Unbekanntes fällt vor der Ableitung weg")
    }

    // MARK: - Kennung des Abrufs

    func testRequestHeadersMatchClaudeCode() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        var (fetcher, _) = try makeFetcher(recorder)

        // Ohne bekannte Version: die, an der die Kennung abgelesen wurde.
        fetcher.installedClaudeVersion = { nil }
        _ = await fetcher.fetchUsage(forProfile: "work")
        let request = try XCTUnwrap(recorder.requests.last)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "claude-cli/2.1.333 (external, cli)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t1")
        XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-version"), "schickt Claude Code hier nicht")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-app"))

        // Neuere installierte Version wird übernommen, ältere nie unterboten.
        fetcher.installedClaudeVersion = { ClaudeCLIVersion(components: [2, 1, 340]) }
        _ = await fetcher.fetchUsage(forProfile: "work")
        XCTAssertEqual(recorder.requests.last?.value(forHTTPHeaderField: "User-Agent"), "claude-cli/2.1.340 (external, cli)")
        fetcher.installedClaudeVersion = { ClaudeCLIVersion(components: [2, 1, 300]) }
        _ = await fetcher.fetchUsage(forProfile: "work")
        XCTAssertEqual(recorder.requests.last?.value(forHTTPHeaderField: "User-Agent"), "claude-cli/2.1.333 (external, cli)")
    }

    // MARK: - Abgelehnter Zusatz, Login weg, jüngerer Stand, Grenzwerte

    func testRejectedQueryFallsBackOnceWithoutResets() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, _) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        XCTAssertNotNil(fetcher.limitResetsFile.entry(forProfile: "work"))

        for rejected in [400, 422] {
            recorder.requests.removeAll()
            recorder.statusWithResets = rejected
            recorder.body = usageBody(cedar: "null")
            let fetched = await fetcher.fetchUsage(forProfile: "work")
            let usage = try XCTUnwrap(fetched)
            XCTAssertEqual(recorder.requests.count, 2, "genau ein zweiter Versuch")
            XCTAssertEqual(recorder.requests.last?.url, ClaudeAccountUsageFetcher.plainUsageURL)
            XCTAssertTrue(usage.isLive)
            XCTAssertEqual(usage.sevenDayPercent, 66, "Balken bleiben live")
            XCTAssertNil(usage.limitResets, "Zurücksetzungen nicht abrufbar")
            XCTAssertNotNil(fetcher.limitResetsFile.entry(forProfile: "work"), "gemerkter Stand bleibt unberührt")
        }

        // Andere Fehler: kein zweiter Versuch.
        recorder.requests.removeAll()
        recorder.statusWithResets = 500
        _ = await fetcher.fetchUsage(forProfile: "work")
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testLoginGoneInvalidatesAccountState() {
        XCTAssertTrue(ClaudeUsageFetchProblem.loginExpired.invalidatesAccountState)
        XCTAssertTrue(ClaudeUsageFetchProblem.noCredentials.invalidatesAccountState)
        XCTAssertFalse(ClaudeUsageFetchProblem.httpStatus(429).invalidatesAccountState)
        XCTAssertFalse(ClaudeUsageFetchProblem.tokenExpired.invalidatesAccountState)
    }

    func testNewerCacheBlockWinsOverOlderEntry() async throws {
        let recorder = Recorder()
        recorder.body = usageBody(cedar: Self.withResets)
        let (fetcher, tmp) = try makeFetcher(recorder)
        _ = await fetcher.fetchUsage(forProfile: "work")
        // Der Cache trägt später einen neueren Block (ein Konto ohne Zurücksetzungen mehr).
        let cache = tmp.appendingPathComponent("claude-usage-cache-work.json")
        try usageBody(cedar: Self.noneLeft).write(to: cache, atomically: true, encoding: .utf8)
        let later = now.addingTimeInterval(7_200)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: cache.path)
        let usage = try XCTUnwrap(fetcher.cachedUsage(forProfile: "work"))
        XCTAssertEqual(usage.limitResets?.availableCount(at: now), 0)
        XCTAssertNil(usage.limitResetsFetchedAt)
    }

    func testHugeCountsSaturateInsteadOfOverflowing() throws {
        let big = Int.max / 2 + 1
        let json = #"{"eligible": true, "grants": [{"id": "a", "resets_left": \#(big)}, {"id": "b", "resets_left": \#(big)}]}"#
        let resets = try XCTUnwrap(ClaudeLimitResets.parse(try block(json)))
        XCTAssertEqual(resets.availableCount(at: now), Int.max)
    }

    func testResetDateRejectsBooleansAndReadsMicroseconds() throws {
        XCTAssertNil(ClaudeAccountUsageFetcher.parseResetDate(NSNumber(value: false)))
        XCTAssertNil(ClaudeAccountUsageFetcher.parseResetDate(NSNumber(value: true)))
        XCTAssertNil(ClaudeAccountUsageFetcher.parseResetDate(Double.infinity))
        let parsed = try block(#"{"a": false, "b": 1800000000}"#) as? [String: Any]
        XCTAssertNil(ClaudeAccountUsageFetcher.parseResetDate(parsed?["a"]))
        XCTAssertEqual(ClaudeAccountUsageFetcher.parseResetDate(parsed?["b"]), Date(timeIntervalSince1970: 1_800_000_000))
        let micro = try XCTUnwrap(ClaudeAccountUsageFetcher.parseResetDate("2026-12-02T10:00:00.123456+00:00"))
        XCTAssertEqual(micro.timeIntervalSince1970, 1_796_205_600.123, accuracy: 0.001)
    }

    func testStoredStateHasOnlyShownFieldsAndRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resets-store-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = ClaudeLimitResetsFile(url: dir.appendingPathComponent("claude-limit-resets.json"))
        let parsed = try XCTUnwrap(ClaudeLimitResets.parse(try block(Self.withResets)))
        file.save(parsed, fetchedAt: now, forProfile: "work")
        let text = try String(contentsOf: file.url, encoding: .utf8)
        XCTAssertFalse(text.contains("event_props"))
        XCTAssertFalse(text.contains("claude_max_20x"))
        XCTAssertFalse(text.contains("percent_used"))
        XCTAssertEqual(file.entry(forProfile: "work")?.resets, parsed)
    }
}
