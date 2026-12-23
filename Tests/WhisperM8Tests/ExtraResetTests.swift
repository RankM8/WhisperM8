import XCTest
@testable import WhisperM8

@MainActor
final class ExtraResetTests: XCTestCase {
    typealias Review = ExtraResetReview
    private let profile = GPTAccountProfile(name: "Studio", configDir: URL(fileURLWithPath: "/demo"),
                                            accountID: "space", emailAddress: "desk@example.invalid")
    private let claude = ClaudeAccountProfile(name: "Atlas", configDir: URL(fileURLWithPath: "/demo"),
                                              emailAddress: "atlas@example.invalid", organizationName: "North")

    private func body(_ count: String, account: String = "space") -> Data {
        Data("""
        {"account_id":"\(account)","user_id":"member","email":"desk@example.invalid",
         "rate_limit":{"primary_window":{"used_percent":86,"limit_window_seconds":18000,"reset_at":1940000000},
                       "secondary_window":{"used_percent":0,"limit_window_seconds":604800}},
         "additional_rate_limits":[{"limit_name":"Example","rate_limit":{
             "primary_window":{"used_percent":32,"limit_window_seconds":18000},
             "secondary_window":{"used_percent":95,"limit_window_seconds":604800}}}],
         "credits":{"has_credits":true,"balance":"18.00","available_count":42},
         "rate_limit_reset_credits":{"available_count":\(count)}}
        """.utf8)
    }

    private func usage(_ count: String = "2") throws -> CodexUsage {
        var value = try XCTUnwrap(CodexUsageFetcher.parseWhamUsage(body(count), fetchedAt: Date()))
        value.accountID = profile.accountID
        return value
    }

    func testOnlyExplicitNonnegativeWholeCountNotBalanceOrResetTime() throws {
        for bad in ["true", "false", "null", "-1", "1.5", "2147483648", "\"2\"", "{}"] {
            XCTAssertNil(try usage(bad).verifiedResetCount)
        }
        let zero = try usage("0")
        XCTAssertEqual(zero.verifiedResetCount, 0)
        XCTAssertEqual(try usage().verifiedResetCount, 2)
        XCTAssertEqual(Review.Reading.gpt(zero).windows.map(\.percent), [86, 0, 32, 95])
        let missing = String(decoding: body("2"), as: UTF8.self).replacingOccurrences(of: "rate_limit_reset_credits", with: "other")
        let value = try XCTUnwrap(CodexUsageFetcher.parseWhamUsage(Data(missing.utf8), fetchedAt: Date()))
        XCTAssertNil(value.extraResetCount)
        XCTAssertNotNil(value.primary?.resetsAt)
    }

    func testAccountAndMemberMustMatchNoUnverifiedOrLocalCounts() throws {
        let live = try usage()
        var snapshot = AccountUsageSnapshot(gpt: [profile], backendEnabled: true)
        snapshot.codexUsage[.backend(profile.name)] = live
        snapshot.codexUsage[.cli] = live
        func rows() -> [AccountLimitComparison.Row] {
            AccountLimitComparison(snapshot: snapshot, expiries: [:], now: Date()).groups.flatMap(\.rows)
        }
        XCTAssertEqual(rows().compactMap { $0.resets?.total }, [2])
        snapshot.codexUsage[.cli] = nil
        for change: (inout CodexUsage) -> Void in [ { $0.emailAddress = "other@example.invalid" },
            { $0.reportedAccountID = nil }, { $0.reportedAccountID = "other" }, { $0.accountID = nil },
            { $0.isLive = false }, { $0.emailAddress = nil } ] {
            var bad = live
            change(&bad)
            snapshot.codexUsage[.backend(profile.name)] = bad
            XCTAssertTrue(rows().allSatisfy { $0.resets == nil })
            XCTAssertFalse(Review.Reading.gpt(bad).accepts(.gpt(profile), now: Date()))
        }
    }

    func testProxyReaderNeverFallsBackAndRejectsWrongWorkspaceOrRotatedProfile() async {
        let response = body("3", account: "other")
        var calls = 0
        var credentials = CodexUsageFetcher.Credentials(accessToken: "demo", accountID: "elsewhere")
        var reader = CodexUsageFetcher(proxyAuthFile: URL(fileURLWithPath: "/demo/none"), httpBody: { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-ID"), "space")
            calls += 1
            return response
        })
        reader.credentialsResolver = { credentials }
        var result = await reader.fetchLiveUsage(matching: profile)
        XCTAssertNil(result)
        XCTAssertEqual(calls, 0)
        credentials.accountID = profile.accountID
        result = await reader.fetchLiveUsage(matching: profile)
        XCTAssertNil(result)
        XCTAssertEqual(calls, 1)
        let right = body("2")
        reader.httpBody = { _ in credentials.accountID = "changed"; return right }
        result = await reader.fetchLiveUsage(matching: profile)
        XCTAssertNil(result)
    }

    /// Die gewöhnliche Limitanzeige gehört zum Login im Store: Ein neues Mitglied
    /// im selben Arbeitsbereich oder eine anders gemeldete ID blendet sie nicht aus.
    func testPlainLimitsSurviveNewMemberAndForeignReportedID() async {
        for response in [body("2"), body("2", account: "user-1")] {
            var reader = CodexUsageFetcher(proxyAuthFile: URL(fileURLWithPath: "/demo/none"), httpBody: { _ in response })
            reader.credentialsResolver = { .init(accessToken: "demo", accountID: "space") }
            var former = profile
            former.emailAddress = "former@example.invalid"
            let plain = await reader.fetchLiveUsage()
            XCTAssertEqual(plain?.primary?.usedPercent, 86)
            XCTAssertEqual(plain?.emailAddress, "desk@example.invalid")
            let strict = await reader.fetchLiveUsage(matching: former)
            XCTAssertNil(strict)
        }
        var foreign = CodexUsageFetcher.parseWhamUsage(body("2", account: "user-1"), fetchedAt: Date())
        foreign?.accountID = "space"
        XCTAssertNil(foreign?.verifiedResetCount)
    }

    func testClaudeMalformedGrantListIsNotZeroEvenAfterStorage() throws {
        for block: [String: Any] in [["eligible": true], ["eligible": true, "grants": "x"],
                                      ["eligible": true, "grants": [["id": "x", "resets_left": false]]]] {
            let value = try XCTUnwrap(ClaudeLimitResets.parse(block))
            XCTAssertFalse(value.countReliable)
            XCTAssertNil(ClaudeLimitResetsText.hint(value, now: Date()))
            XCTAssertEqual(ClaudeLimitResets.parse(value.storageBlock)?.countReliable, false)
            XCTAssertTrue(ChatsAccountsCommand.resetsJSON(value, fetchedAt: Date(), now: Date())["available"] is NSNull)
        }
    }

    func testClaudeShowsAllReportedWindowsAndRejectsCache() throws {
        let body = Data("""
        {"five_hour":{"utilization":false},"seven_day":{"utilization":23},"seven_day_opus":{"utilization":47},
         "limits":[{"kind":"weekly_scoped","percent":81},{"kind":"weekly_scoped","percent":87}]}
        """.utf8)
        var value = try XCTUnwrap(ClaudeAccountUsageFetcher.parseUsage(body, fetchedAt: Date(), isLive: true))
        XCTAssertEqual(Review.Reading.claude(value).windows.map(\.percent), [nil, 23, 81, 87, 47])
        value.limitResetsFetchedAt = .distantPast
        XCTAssertFalse(Review.Reading.claude(value).accepts(.claude(claude), now: Date()))
        value.limitResetsFetchedAt = nil
        value.isLive = false
        XCTAssertFalse(Review.Reading.claude(value).accepts(.claude(claude), now: Date()))
    }

    func testProfileChangedDuringReadBlocksAndNoOtherSourceIsUsed() async throws {
        let live = try usage()
        var current = Review.Profile.gpt(profile)
        var requests = 0
        let source = Review.Source(current: { _ in current }, load: { requested in
            XCTAssertEqual(requested, current)
            requests += 1
            current = .claude(self.claude)
            return .gpt(live)
        })
        let review = Review(.gpt(profile), source: source, gate: .init())
        await review.check()
        XCTAssertNil(review.reading)
        XCTAssertEqual(review.stage, .unavailable)
        await review.check()
        XCTAssertEqual(requests, 1)
    }

    func testChangesToWindowCountMemberOrGrantRequireAnotherCheck() async throws {
        var live = try usage()
        let source = Review.Source(current: { $0 }, load: { _ in .gpt(live) })
        let review = Review(.gpt(profile), source: source, gate: .init())
        await review.check()
        XCTAssertEqual(review.stage, .preview)
        live.secondary?.resetsAt = Date().addingTimeInterval(3600)
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .changed)
        live.extraResetCount = 1
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .changed)
        live.scopedLimits[1].window.usedPercent = 96
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .changed)
        live.capturedAt = Date()
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .guide)
        let before = Review.Reading.gpt(live)
        live.memberID = "new"
        XCTAssertFalse(Review.Reading.gpt(live).sameTerms(as: before))
    }

    func testNoGuidanceForZeroUnknownExpiredOrPaused() async throws {
        for raw in ["0", "null"] {
            let live = try usage(raw)
            let review = Review(.gpt(profile), source: .init(current: { $0 }, load: { _ in .gpt(live) }), gate: .init())
            await review.check()
            XCTAssertFalse(review.canContinue)
        }
        var value = ClaudeAccountUsage(fiveHourPercent: 100, fetchedAt: Date(), isLive: true,
            limitResets: .init(eligible: true, atLimit: true, grants: [
                .init(id: "demo", label: "", kind: .weekly, resetsLeft: 1, resetsTotal: 1,
                      endsAt: .distantPast, usableNow: true, useRequiresLimit: false, paused: false)]))
        let review = Review(.claude(claude), source: .init(current: { $0 }, load: { _ in .claude(value) }), gate: .init())
        await review.check()
        XCTAssertFalse(review.canContinue)
        value.limitResets?.grants[0].paused = true
        value.limitResets?.grants[0].endsAt = .distantFuture
        await review.check()
        XCTAssertFalse(review.canContinue)
        value.limitResets?.grants[0].paused = false
        await review.check()
        XCTAssertTrue(review.canContinue)
        value.limitResets?.grants[0].endsAt = Date().addingTimeInterval(60)
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .changed)
        await review.check(confirm: true)
        XCTAssertEqual(review.stage, .guide)
        review.didNotRedeem()
        XCTAssertNil(review.reading)
    }

    func testConcurrentWindowsDoubleClickCancellationAndUnclearOutcome() async throws {
        let gate = Review.Gate()
        var live: CodexUsage? = try usage()
        var calls = 0
        let source = Review.Source(current: { $0 }, load: { _ in
            calls += 1
            await Task.yield()
            return live.map(Review.Reading.gpt)
        })
        let first = Review(.gpt(profile), source: source, gate: gate)
        var alias = profile
        alias.name = "Alias"
        let second = Review(.gpt(alias), source: source, gate: gate)
        await first.check()
        await second.check()
        XCTAssertEqual(second.stage, .occupied)
        XCTAssertEqual(calls, 1)
        first.close()
        XCTAssertTrue(gate.outstanding.isEmpty)
        await second.check()
        async let one: Void = second.check(confirm: true)
        async let two: Void = second.check(confirm: true)
        _ = await (one, two)
        XCTAssertEqual(second.stage, .guide)
        XCTAssertEqual(calls, 3)
        second.close()
        live = nil
        await first.check()
        XCTAssertEqual(first.stage, .uncertain)
        XCTAssertFalse(first.canContinue)
        live = try usage()
        await first.check()
        XCTAssertEqual(first.stage, .uncertain)
        live?.extraResetCount = 1
        await first.check()
        XCTAssertEqual(first.stage, .fewer)
        XCTAssertEqual(first.reading?.summary(now: Date())?.total, 1)
        XCTAssertTrue(gate.outstanding.isEmpty)
    }
    func testAnotherMemberWithSameAddressCannotCompleteOutstandingReview() async throws {
        var live = try usage()
        let gate = Review.Gate()
        let source = Review.Source(current: { $0 }, load: { _ in .gpt(live) })
        let first = Review(.gpt(profile), source: source, gate: gate)
        await first.check()
        await first.check(confirm: true)
        first.close()
        live.memberID = "different"
        live.extraResetCount = 1
        let second = Review(.gpt(profile), source: source, gate: gate)
        await second.check()
        XCTAssertEqual(second.stage, .uncertain)
        XCTAssertNil(second.reading)
        XCTAssertFalse(second.canContinue)
        XCTAssertFalse(gate.outstanding.isEmpty)
    }

    func testCountWithoutUsageDoesNotInventAWindowOrEnableConfirmation() async throws {
        let data = Data(#"{"account_id":"space","email":"desk@example.invalid","rate_limit_reset_credits":{"available_count":4}}"#.utf8)
        var live = try XCTUnwrap(CodexUsageFetcher.parseWhamUsage(data, fetchedAt: Date()))
        live.accountID = profile.accountID
        XCTAssertEqual(live.verifiedResetCount, 4)
        let review = Review(.gpt(profile), source: .init(current: { $0 }, load: { _ in .gpt(live) }), gate: .init())
        await review.check()
        XCTAssertTrue(review.reading?.windows.isEmpty == true)
        XCTAssertFalse(review.canContinue)
    }

    func testMissingIdentityNeverLoadsUsageOrChoosesMain() async {
        var missing = profile
        missing.emailAddress = nil
        let review = Review(.gpt(missing), source: .init(current: { $0 }, load: { _ in
            XCTFail("Ohne eindeutiges Profil darf keine Prüfung starten")
            return nil
        }), gate: .init())
        await review.check()
        XCTAssertEqual(review.stage, .unavailable)
        XCTAssertFalse(review.canContinue)
    }

    func testClaudeReadChecksTheSelectedLoginAgainBeforeWritingCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var profiles = ClaudeAccountProfiles(homeDirectory: root)
        let name = "Atlas"
        let directory = profiles.configDir(forProfile: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata = #"{"oauthAccount":{"emailAddress":"demo@example.invalid","organizationName":"Atlas"}}"#
        try Data(metadata.utf8).write(to: profiles.claudeJSONURL(forProfile: name))
        let account = profiles.profile(named: name)
        let selected = profiles.keychainService(forProfile: name)
        var reads = 0
        profiles.securityRunner = { arguments in
            XCTAssertEqual(arguments.first, "find-generic-password")
            XCTAssertTrue(arguments.contains(selected))
            reads += 1
            let marker = reads == 1 ? "first" : "second"
            return (0, #"{"claudeAiOauth":{"accessToken":"\#(marker)"}}"#)
        }
        var fetcher = ClaudeAccountUsageFetcher(profiles: profiles)
        fetcher.temporaryDirectory = root.path
        fetcher.installedClaudeVersion = { nil }
        fetcher.httpResponse = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let json = #"{"five_hour":{"utilization":85},"cedar_ember":{"eligible":true,"grants":[]}}"#
            return (Data(json.utf8), 200)
        }
        let result = await fetcher.fetchForResetReview(account)
        XCTAssertNil(result)
        XCTAssertEqual(reads, 2)
        XCTAssertNil(fetcher.limitResetsFile.entry(forProfile: name))
    }

}
