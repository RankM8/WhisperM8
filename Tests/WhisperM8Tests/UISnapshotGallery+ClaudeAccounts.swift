import CoreGraphics
import SwiftUI
@testable import WhisperM8

/// Fixture für die Limit-Spalte in Einstellungen → Claude-Konten mit den
/// kostenlosen Limit-Zurücksetzungen (WM8-161): verfügbar, älterer Stand aus
/// der Ablage, alle verbraucht, nicht berechtigt. Feste Werte, ohne Keychain
/// oder Netz.
extension UISnapshotGallery {
    @MainActor
    static func claudeAccountsFixtures() -> [Fixture] {
        let now = ClaudeAccountUsageFetcher.parseResetDate("2026-12-01T12:00:00Z")!
        func date(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3_600) }
        func grant(_ id: String, _ kind: ClaudeLimitResets.Kind, endsInDays days: Double, usable: Bool,
                   reason: String? = nil, left: Int = 1) -> ClaudeLimitResets.Grant {
            ClaudeLimitResets.Grant(
                id: id, label: "", kind: kind, resetsLeft: left, resetsTotal: left,
                startsAt: date(-72), endsAt: date(days * 24), usableNow: usable,
                useRequiresLimit: !usable, paused: false, unavailableReason: reason)
        }
        func usage(_ five: Double?, _ week: Double, fable: Double? = nil, live: Bool = true,
                   resets: ClaudeLimitResets?, resetsAge: Double? = nil) -> ClaudeAccountUsage {
            ClaudeAccountUsage(
                fiveHourPercent: five, fiveHourResetsAt: five == nil ? nil : date(3),
                sevenDayPercent: week, sevenDayResetsAt: date(22),
                modelWeeklyPercent: fable, modelWeeklyResetsAt: fable == nil ? nil : date(22),
                modelWeeklyLabel: fable == nil ? nil : "Fable",
                fetchedAt: live ? now : date(-0.5), isLive: live,
                limitResets: resets, limitResetsFetchedAt: resetsAge.map { date(-$0) })
        }
        let available = ClaudeLimitResets(
            eligible: true, ineligibleReason: nil, atLimit: false,
            grants: [
                grant("fable_dec", .fable, endsInDays: 9, usable: true),
                grant("weekly_dec", .weekly, endsInDays: 13, usable: false, reason: "needs_limit"),
            ],
            weeklyResetsAt: date(22), cooldownUntil: nil)
        let atLimit = ClaudeLimitResets(
            eligible: true, ineligibleReason: nil, atLimit: true,
            grants: [grant("session_dec", .fiveHour, endsInDays: 0.4, usable: true, left: 2)],
            weeklyResetsAt: date(30), cooldownUntil: nil)
        let spent = ClaudeLimitResets(
            eligible: true, ineligibleReason: nil, atLimit: false,
            grants: [ClaudeLimitResets.Grant(
                id: "weekly_nov", label: "", kind: .weekly, resetsLeft: 0, resetsTotal: 1,
                startsAt: nil, endsAt: date(200), usableNow: false, useRequiresLimit: true,
                paused: false, unavailableReason: nil)],
            weeklyResetsAt: nil, cooldownUntil: nil)
        let ineligible = ClaudeLimitResets(
            eligible: false, ineligibleReason: "tier", atLimit: false, grants: [],
            weeklyResetsAt: nil, cooldownUntil: nil)

        let rows: [(String, String, ClaudeAccountUsage)] = [
            ("main", "Max 20×", usage(12, 66, fable: 50, resets: available)),
            ("work", "Max 20×", usage(100, 81, live: false, resets: atLimit, resetsAge: 26)),
            ("team", "Team Premium", usage(4, 30, resets: spent, resetsAge: 3)),
            ("pro", "Pro", usage(nil, 12, resets: ineligible)),
            ("old", "Max 5×", usage(20, 40, resets: nil)),
        ]

        return [
            Fixture(name: "konten-zuruecksetzungen", size: CGSize(width: 600, height: 660)) {
                AnyView(VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.0) { name, plan, usage in
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: name)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(verbatim: plan)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AppTheme.textTertiary)
                            }
                            .frame(width: 230, alignment: .leading)
                            ClaudeAccountUsageColumn(usage: usage, isLoading: false, now: now)
                                .frame(minWidth: 215, alignment: .leading)
                            Spacer(minLength: 8)
                            // Platz des ⋯-Menüs wie in der echten Zeile.
                            Color.clear.frame(width: 26, height: 22)
                        }
                        .padding(.vertical, 11)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(AppTheme.border).frame(height: 1)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppTheme.background))
            },
        ]
    }
}
