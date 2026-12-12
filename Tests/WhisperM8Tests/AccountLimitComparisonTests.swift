import XCTest
@testable import WhisperM8

final class AccountLimitComparisonTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func usage() -> ClaudeAccountUsage {
        var resets = ClaudeLimitResets(eligible: true, atLimit: false, grants: [])
        func grant(_ id: String, left: Int, endsIn: TimeInterval?, ready: Bool) -> ClaudeLimitResets.Grant {
            .init(id: id, label: "", kind: .weekly, resetsLeft: left, resetsTotal: left,
                  endsAt: endsIn.map { now.addingTimeInterval($0) }, usableNow: ready,
                  useRequiresLimit: !ready, paused: false)
        }
        resets.grants = [grant("later", left: 1, endsIn: nil, ready: false),
                         grant("expired", left: 2, endsIn: 0, ready: true),
                         grant("soon", left: 2, endsIn: 300, ready: true),
                         grant("spent", left: 0, endsIn: 20, ready: true)]
        return ClaudeAccountUsage(fetchedAt: now, isLive: true, limitResets: resets)
    }

    func testExtraResetsCountOnlyUnspentUnexpiredGrantsByExpiry() throws {
        let summary = try XCTUnwrap(ExtraResetSummary(usage(), now: now))
        XCTAssertEqual(summary.items.map(\.id), ["soon", "later"])
        XCTAssertEqual(summary.total, 3)
        XCTAssertEqual(summary.usable, 2)
        XCTAssertEqual(ExtraResetSummary(usage(), now: now.addingTimeInterval(300))?.total, 1)
    }

    func testPausedFutureAndCoolingDownAreNotUsable() {
        var source = usage()
        source.limitResets?.grants[2].paused = true
        XCTAssertEqual(ExtraResetSummary(source, now: now)?.usable, 0)
        source = usage()
        source.limitResets?.grants[2].startsAt = now.addingTimeInterval(10)
        XCTAssertEqual(ExtraResetSummary(source, now: now)?.usable, 0)
        source = usage()
        source.limitResets?.cooldownUntil = now.addingTimeInterval(60)
        XCTAssertEqual(ExtraResetSummary(source, now: now)?.usable, 0)
    }

    func testCacheDoesNotPromiseUsabilityAndExpiredLoginHidesCounts() throws {
        var source = usage()
        let older = now.addingTimeInterval(-700)
        source.limitResetsFetchedAt = older
        let summary = try XCTUnwrap(ExtraResetSummary(source, now: now))
        XCTAssertEqual(summary.olderStateAt, older)
        XCTAssertEqual(summary.usable, 0)
        XCTAssertEqual(summary.total, 3)
        XCTAssertFalse(summary.items.contains(where: \.usable))
        for problem in [ClaudeUsageFetchProblem.loginExpired, .noCredentials] {
            source.liveFetchProblem = problem
            XCTAssertNil(ExtraResetSummary(source, now: now))
        }
        XCTAssertNil(ExtraResetSummary(usage(), now: now, expired: true))
    }

    func testUnavailableIsNotEmpty() {
        var source = usage()
        source.limitResets?.grants = []
        XCTAssertEqual(ExtraResetSummary(source, now: now)?.total, 0)
        source.limitResets?.eligible = false
        XCTAssertNil(ExtraResetSummary(source, now: now))
        source.limitResets = nil
        XCTAssertNil(ExtraResetSummary(source, now: now))
    }

    func testRemainingIsComplementOnlyForKnownFreshValues() {
        for (used, free): (Double?, Double?) in [(nil,nil), (0,100), (100,0), (110,0), (32,68), (.nan,nil), (-1,nil)] {
            let cell = UsageGaugeLine(label: "Test", percent: used, resetsAt: now)
            XCTAssertEqual(cell.value(remaining: true), free)
        }
        let stale = UsageGaugeLine(label: "Test", percent: 0, resetsAt: nil, stale: true)
        XCTAssertEqual(stale.value(remaining: false), 0)
        XCTAssertNil(stale.value(remaining: true))
    }

    func testColumnsMatchPeriodsNotOrderAndPreserveAllExtraWindows() throws {
        let short = CodexUsage.Window(usedPercent: 31, windowMinutes: 300)
        let week = CodexUsage.Window(usedPercent: 65, windowMinutes: 10080)
        let first = GPTAccountProfile(name: "one", configDir: URL(fileURLWithPath: "/demo"))
        let second = GPTAccountProfile(name: "two", configDir: URL(fileURLWithPath: "/demo"))
        var snapshot = AccountUsageSnapshot(gpt: [first, second], backendEnabled: true)
        snapshot.codexUsage[.backend("one")] = CodexUsage(primary: week, isLive: true)
        snapshot.codexUsage[.backend("two")] = CodexUsage(primary: week, secondary: short,
            scopedLimits: [.init(name: "Scope A", window: short), .init(name: "Scope B", window: week)], isLive: true)
        let model = AccountLimitComparison(snapshot: snapshot, expiries: [:], now: now)
        let group = try XCTUnwrap(model.groups.first { $0.rows.count == 2 })
        XCTAssertEqual(group.columns.count, 3)
        XCTAssertEqual(group.rows[0].split(columns: group.columns).cells.map(\.percent), [nil, 65, nil])
        let split = group.rows[1].split(columns: group.columns)
        XCTAssertEqual(split.cells.map(\.percent), [31, 65, 31])
        XCTAssertEqual(split.extra.map(\.percent), [65])
        XCTAssertTrue(split.extra[0].label.contains("Scope B"))
    }

    func testOneAccountCanHaveResetsWithoutUsageAndOthersNeverInheritThem() throws {
        let profile = ClaudeAccountProfile(name: "work", configDir: URL(fileURLWithPath: "/demo"))
        var snapshot = AccountUsageSnapshot(claude: [profile], activeClaude: "work")
        snapshot.claudeUsage[profile.name] = usage()
        let rows = AccountLimitComparison(snapshot: snapshot, expiries: [:], now: now).groups.flatMap(\.rows)
        XCTAssertEqual(rows.first?.resets?.total, 3)
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0.resets == nil })
    }
}
