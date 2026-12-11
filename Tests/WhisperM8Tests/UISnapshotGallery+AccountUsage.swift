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
                ClaudeAccountProfile(name: "main", configDir: root, emailAddress: "north@example.invalid", planDisplayName: "Max 5×"),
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
                              isLive: true, accountID: "example")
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
        func fixture(_ name: String, _ snapshot: AccountUsageSnapshot, warning: Bool = false) -> Fixture {
            Fixture(name: "kontolimits-" + name, size: CGSize(width: 460, height: 520)) {
                AnyView(AccountUsagePanel(snapshot: snapshot,
                    expiries: warning ? ["Studio": ClaudeLoginExpiry(hasRefreshToken: true, endsAt: soon)] : [:],
                    refresh: {}, showAccounts: {}).background(AppTheme.panel))
            }
        }
        return [fixture("shared", sample), fixture("separate", separate),
                fixture("stale", stale, warning: true), fixture("many", many),
                fixture("gemini", gemini), fixture("gemini-old", oldGemini), fixture("gemini-out", signedOut)]
    }
}
