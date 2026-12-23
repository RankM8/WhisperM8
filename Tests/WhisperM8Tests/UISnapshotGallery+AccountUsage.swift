import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    static func accountUsageFixtures() -> [Fixture] {
        let root = URL(fileURLWithPath: "/demo")
        let now = Date()
        let soon = now.addingTimeInterval(4200)
        let later = now.addingTimeInterval(250000)
        var sample = AccountUsageSnapshot(
            claude: [
                ClaudeAccountProfile(name: "main", configDir: root, emailAddress: "north@example.invalid", organizationName: "Atlas", planDisplayName: "Max 5×"),
                ClaudeAccountProfile(name: "Studio", configDir: root, emailAddress: "studio@example.invalid", planDisplayName: "Pro")
            ],
            gpt: [GPTAccountProfile(name: "Desk", configDir: root, accountID: "example", emailAddress: "desk@example.invalid", planType: "pro")],
            backendEnabled: true, activeClaude: "main", activeGPT: "Desk")
        sample.claudeUsage["main"] = ClaudeAccountUsage(fiveHourPercent: 0, fiveHourResetsAt: soon,
            sevenDayPercent: 64, sevenDayResetsAt: later, modelWeeklyPercent: 100, modelWeeklyResetsAt: later,
            modelWeeklyLabel: "Fable", fetchedAt: now, isLive: true)
        sample.claudeUsage["Studio"] = ClaudeAccountUsage(sevenDayPercent: 26, sevenDayResetsAt: later,
                                                         fetchedAt: now, isLive: true)
        let live = CodexUsage(primary: .init(usedPercent: 32, windowMinutes: 10080, resetsAt: later),
                              planType: "pro", emailAddress: "desk@example.invalid", capturedAt: now,
                              isLive: true, accountID: "example", reportedAccountID: "example", extraResetCount: 2)
        sample.codexUsage[.backend("Desk")] = live
        sample.codexUsage[.cli] = live
        var separate = sample
        separate.claude.removeLast()
        separate.codexUsage[.cli] = CodexUsage(primary: .init(usedPercent: 85, windowMinutes: 300, resetsAt: soon),
            scopedLimits: [.init(name: "Long model name for a separate limit", window: .init(usedPercent: 100, windowMinutes: 10080, resetsAt: later))],
            planType: "plus", emailAddress: "other@example.invalid", isLimitReached: true, capturedAt: now,
            isLive: true, accountID: "other")
        var stale = sample
        stale.claude.removeFirst()
        stale.claudeUsage["Studio"] = ClaudeAccountUsage(sevenDayPercent: 42, sevenDayResetsAt: later,
            fetchedAt: now.addingTimeInterval(-600), isLive: false, liveFetchProblem: .network)
        stale.codexUsage[.backend("Desk")] = nil
        stale.codexUsage[.cli] = CodexUsage(primary: .init(usedPercent: 8, windowMinutes: 300, resetsAt: soon),
                                             capturedAt: now.addingTimeInterval(-7200))
        var many = sample
        for i in 1...20 {
            let name = "Studio-\(i)-Extended-Account-Name"
            many.claude.append(ClaudeAccountProfile(name: name, configDir: root,
                emailAddress: "demo-\(i)-long-address-for-layout@example.invalid", planDisplayName: "Team Premium"))
            many.claudeUsage[name] = sample.claudeUsage["main"]
        }
        var gemini = sample
        gemini.claude.removeLast()
        gemini.gemini = GeminiUsageState(email: "sky@example.invalid", usage: GeminiUsage(groups: [
            .init(name: "Gemini Models", buckets: [
                .init(window: "weekly", remainingFraction: nil, resetsAt: later),
                .init(window: "5h", remainingFraction: 0.65, resetsAt: soon)]),
            .init(name: "Claude and GPT models", buckets: [
                .init(window: "5h", remainingFraction: 1, resetsAt: nil),
                .init(window: "weekly", remainingFraction: 0.22, resetsAt: later)])
        ], fetchedAt: now))
        var oldGemini = gemini
        oldGemini.claude = []
        oldGemini.gemini?.usage?.fetchedAt = now.addingTimeInterval(-1450)
        oldGemini.gemini?.problem = .failed
        var signedOut = gemini
        signedOut.gemini = GeminiUsageState(problem: .notSignedIn)
        var comparison = gemini
        comparison.claude = []
        comparison.activeClaude = "Workshop"
        let grants = ClaudeLimitResets(eligible: true, ineligibleReason: nil, atLimit: false,
            grants: [
                .init(id: "short", label: "", kind: .fiveHour, resetsLeft: 1, resetsTotal: 1,
                      endsAt: soon, usableNow: true, useRequiresLimit: false, paused: false),
                .init(id: "week", label: "", kind: .weekly, resetsLeft: 1, resetsTotal: 1,
                      endsAt: later, usableNow: false, useRequiresLimit: true, paused: false)
            ])
        for (i, name) in ["Primary", "Studio", "Team North", "Workshop", "Concept", "Development"].enumerated() {
            comparison.claude.append(.init(name: name, configDir: root, emailAddress: "demo-\(i)@example.invalid",
                                           planDisplayName: i == 3 ? "Max 5×" : "Max 20×"))
            var usage = ClaudeAccountUsage(fiveHourPercent: [nil, nil, 0, 28, nil, 7][i],
                fiveHourResetsAt: i == 3 || i == 5 ? soon : nil, sevenDayPercent: [77,76,0,34,42,19][i],
                sevenDayResetsAt: later, modelWeeklyPercent: [100,100,0,48,79,12][i], modelWeeklyResetsAt: later,
                modelWeeklyLabel: "Fable", fetchedAt: now, isLive: true)
            if [0,3,4,5].contains(i) { usage.limitResets = grants }
            if i == 4 { usage.limitResets?.grants.removeFirst() }
            if i == 5 { usage.limitResets?.grants[0].resetsLeft = 2 }
            if i == 2 {
                usage.fetchedAt = now.addingTimeInterval(-7200)
                usage.liveFetchProblem = .tokenExpired
                usage.isLive = false
            }
            comparison.claudeUsage[name] = usage
        }
        comparison.gpt.insert(.init(name: "Private", configDir: root, accountID: "second", planType: "pro"), at: 0)
        comparison.codexUsage[.backend("Private")] = CodexUsage(primary: .init(usedPercent: 0, windowMinutes: 10080,
            resetsAt: soon), emailAddress: "personal@example.invalid", capturedAt: now, isLive: true, accountID: "second")
        func fixture(_ name: String, _ snapshot: AccountUsageSnapshot, warning: Bool = false, compact: Bool = false,
                     remaining: Bool = false, expanded: AccountLimitComparison.Row.ID? = nil) -> Fixture {
            Fixture(name: "kontolimits-" + name, size: CGSize(width: compact ? 460 : 612, height: compact ? 520 : 680)) {
                AnyView(AccountUsagePanel(snapshot: snapshot,
                    expiries: warning ? ["Studio": ClaudeLoginExpiry(hasRefreshToken: true, endsAt: soon)] : [:],
                    compact: compact, remaining: remaining, expanded: expanded, now: now,
                    moveChats: {}, refresh: {}, showAccounts: {}).background(AppTheme.panel))
            }
        }
        var resetExample = separate
        resetExample.claudeUsage["main"]?.limitResets = grants
        resetExample.gpt.append(.init(name: "North", configDir: root, accountID: "north"))
        resetExample.codexUsage[.backend("North")] = .init(primary: .init(usedPercent: 81, windowMinutes: 10080, resetsAt: later),
            emailAddress: "north@example.invalid", capturedAt: now, isLive: true, accountID: "north", reportedAccountID: "north", extraResetCount: 0)
        let desk = sample.gpt[0]
        let example = ExtraResetReview.Profile.gpt(desk)
        func review(_ name: String, _ profile: ExtraResetReview.Profile, _ reading: ExtraResetReview.Reading?,
                    _ stage: ExtraResetReview.Stage, canContinue: Bool = false) -> Fixture {
            Fixture(name: "extra-reset-" + name, size: CGSize(width: 530, height: 534)) {
                AnyView(ExtraResetPanel(profile: profile, reading: reading, stage: stage, busy: false,
                    canContinue: canContinue, cancel: {}, unused: {}, check: { _ in }))
            }
        }
        let column = Fixture(name: "extra-reset-settings", size: CGSize(width: 420, height: 310)) {
            AnyView(VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "ChatGPT · Desk").bold()
                GPTResetLine(usage: live, profile: desk)
                ExtraResetButton(profile: example) { _ in }
                Divider()
                Text(verbatim: "Claude · main").bold()
                ClaudeAccountUsageColumn(usage: resetExample.claudeUsage["main"], isLoading: false, now: now)
                ExtraResetButton(profile: .claude(sample.claude[0])) { _ in }
            }.padding().background(AppTheme.panel))
        }
        var updated = live
        updated.extraResetCount = 1
        updated.primary?.usedPercent = 0
        return [column, fixture("extra-reset", resetExample, expanded: .chatGPT(.backend("Desk"))),
                fixture("extra-reset-compact", resetExample, compact: true),
                review("gpt", example, .gpt(live), .preview, canContinue: true),
                review("guide", example, .gpt(live), .guide),
                review("changed", .claude(sample.claude[0]), resetExample.claudeUsage["main"].map(ExtraResetReview.Reading.claude), .changed, canContinue: true),
                review("uncertain", example, nil, .uncertain),
                review("fewer", example, .gpt(updated), .fewer),
                review("unavailable", example, nil, .unavailable),
                fixture("shared", sample), fixture("separate", separate),
                fixture("stale", stale, warning: true), fixture("many", many),
                fixture("gemini", gemini), fixture("gemini-old", oldGemini), fixture("gemini-out", signedOut),
                fixture("vergleich", comparison), fixture("vergleich-klein", comparison, compact: true),
                fixture("vergleich-reset", comparison, expanded: .claude("Workshop")),
                fixture("vergleich-frei", comparison, compact: true, remaining: true, expanded: .claude("Workshop")),
                fixture("vergleich-alt", comparison, expanded: .claude("Team North"))]
    }
}
