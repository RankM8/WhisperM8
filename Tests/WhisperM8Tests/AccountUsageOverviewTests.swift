import AppKit
import SwiftUI
import XCTest
@testable import WhisperM8

final class AccountUsageOverviewTests: XCTestCase {
    private let main = GPTAccountProfile(name: "main", configDir: URL(fileURLWithPath: "/demo"), accountID: "a")
    private let live = CodexUsage(primary: .init(usedPercent: 21, windowMinutes: 10080),
                                  emailAddress: "demo@example.invalid", capturedAt: Date(), isLive: true, accountID: "a")

    func testSharedQuotaKeepsAllRolesAndNewestNumbers() throws {
        var alias = main
        alias.name = "studio"
        var snapshot = AccountUsageSnapshot(gpt: [main, alias], backendEnabled: true)
        snapshot.codexUsage[.backend("main")] = live
        snapshot.codexUsage[.backend("studio")] = live
        var newer = live
        newer.emailAddress = "DEMO@example.invalid"
        newer.capturedAt = live.capturedAt?.addingTimeInterval(1)
        newer.primary?.usedPercent = 27
        snapshot.codexUsage[.cli] = newer
        XCTAssertEqual(snapshot.chatGPTAccounts.count, 1)
        let row = try XCTUnwrap(snapshot.chatGPTAccounts.first)
        XCTAssertEqual(row.profiles.map(\.name), ["main", "studio"])
        XCTAssertTrue(row.includesCLI)
        XCTAssertEqual(row.usage?.primary?.usedPercent, 27)
    }

    func testAnotherWorkspaceAnotherMemberSnapshotOrFailureNeverMerge() {
        var snapshot = AccountUsageSnapshot(gpt: [main], backendEnabled: true)
        snapshot.codexUsage[.backend("main")] = live
        for change in [ { (x: inout CodexUsage) in x.accountID = "b" },
                        { $0.emailAddress = "other@example.invalid" },
                        { $0.accountID = nil }, { $0.emailAddress = "" }, { $0.isLive = false } ] {
            var value = live
            change(&value)
            snapshot.codexUsage[.cli] = value
            XCTAssertEqual(snapshot.chatGPTAccounts.map(\.id), [.backend("main"), .cli])
        }
        snapshot.codexUsage[.backend("main")] = nil
        snapshot.codexUsage[.cli] = live
        XCTAssertNil(snapshot.chatGPTAccounts.first?.usage)
        XCTAssertEqual(snapshot.chatGPTAccounts.last?.usage, live)
    }

    func testNoLoginOrDisabledProfileIsNotARequestTarget() {
        let missing = GPTAccountProfile(name: "empty", configDir: main.configDir)
        let shown = CodexUsagePopoverTargets.displayedProfiles(backendEnabled: true, profilesEnabled: false,
            all: { XCTFail("Zusatzprofile sind aus"); return [self.main] }, main: { nil })
        XCTAssertTrue(shown.isEmpty)
        XCTAssertEqual(CodexUsagePopoverTargets.fetchTargets([missing, main]), [main])
    }

    @MainActor func testOneRequestPerSourceEvenWhenTwoWindowsOpenAndNoStaleResultsAfterFailure() async {
        let store = AccountLimitsStore()
        let calls = Calls()
        let value = live
        let model = AccountUsageOverview(dependencies: .init(selection: {
            AccountUsageSnapshot(claude: [ClaudeAccountProfile(name: "team", configDir: self.main.configDir,
                emailAddress: "team@example.invalid")], gpt: [self.main], backendEnabled: true)
        }, context: { _ in
            .init(activeClaude: "team", activeGPT: "hidden", cliLoginModified: .distantPast)
        }, claude: { names, renew, receive in
            XCTAssertEqual(names, ["team"])
            await calls.add(renew)
            receive("team", ClaudeAccountUsage(fiveHourPercent: 0, fetchedAt: Date(), isLive: true))
        }, codex: { source in
            let first = await calls.first(source)
            return first || source == .cli ? value : nil
        }, gemini: {
            XCTFail("Ohne Labs-Schalter darf agy nicht laufen")
            return GeminiUsageState()
        }, limits: store))
        async let first: Void = model.load(renewExpired: false)
        async let second: Void = model.load(renewExpired: false)
        _ = await (first, second)
        await model.load(renewExpired: false) // Sofort wieder geöffnet: kein zweiter Abruf.
        let counts = await calls.counts
        XCTAssertEqual(counts, [.backend("main"): 1, .cli: 1])
        XCTAssertEqual(store.claude["team"]?.fiveHour, 0)
        XCTAssertEqual(store.gpt["main"]?.week, 21)
        XCTAssertEqual(model.snapshot.activeClaude, "team")
        XCTAssertEqual(model.snapshot.activeGPT, "main")
        XCTAssertFalse(model.snapshot.isLoading)
        XCTAssertTrue(model.snapshot.pending.isEmpty)
        await model.load(renewExpired: true)
        let modes = await calls.modes
        XCTAssertEqual(modes, [false, true])
        XCTAssertEqual(store.gpt["main"]?.problem, .gptFetchFailed)
        XCTAssertNil(model.snapshot.codexUsage[.backend("main")])
        XCTAssertNotNil(model.snapshot.codexUsage[.cli])
    }

    private actor Calls {
        var counts: [AccountUsageSnapshot.Source: Int] = [:]
        var modes: [Bool] = []
        func add(_ renew: Bool) { modes.append(renew) }
        func first(_ source: AccountUsageSnapshot.Source) -> Bool {
            counts[source, default: 0] += 1
            return counts[source] == 1
        }
    }

    @MainActor func testUnknownAndZeroHaveDistinctVisibleAndSpokenValues() {
        let unknown = UsageGaugeLine(label: "Demo", percent: nil, resetsAt: nil)
        let zero = UsageGaugeLine(label: "Demo", percent: 0, resetsAt: nil)
        XCTAssertNil(unknown.valueText)
        XCTAssertNotNil(zero.valueText)
        XCTAssertNotEqual(unknown.spokenValue, zero.spokenValue)
        XCTAssertTrue(unknown.spokenValue.contains(String(localized: "Unknown")))
        XCTAssertNil(UsageGaugeLine(label: "Demo", percent: .nan, resetsAt: nil).valueText)
        let scoped = UsageGaugeLine(window: .init(usedPercent: 10, windowMinutes: 90), model: "Studio")
        XCTAssertTrue(scoped.label.contains("90"))
        XCTAssertTrue(scoped.label.contains("Studio"))
    }
}
