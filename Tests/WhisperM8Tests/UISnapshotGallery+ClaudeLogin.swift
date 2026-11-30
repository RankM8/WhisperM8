import CoreGraphics
import SwiftUI
@testable import WhisperM8

/// Fixtures für den Dialog „Claude-Logins erneuern“ — feste Zwischenstände,
/// ohne Keychain, Browser oder CLI.
extension UISnapshotGallery {
    @MainActor
    static func claudeLoginFixtures() -> [Fixture] {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func expiry(_ days: Double, token: Bool = true) -> ClaudeLoginExpiry {
            ClaudeLoginExpiry(hasRefreshToken: token, endsAt: now.addingTimeInterval(days * 86_400))
        }
        func row(
            _ name: String,
            days: Double,
            token: Bool = true,
            selected: Bool = true,
            status: ClaudeLoginRenewalSession.Status = .pending
        ) -> ClaudeLoginRenewalSession.Row {
            ClaudeLoginRenewalSession.Row(
                name: name,
                email: "\(name.lowercased())@example.com",
                expiry: expiry(days, token: token),
                isSelected: selected,
                status: status
            )
        }
        let size = CGSize(width: 620, height: 560)
        let tallSize = CGSize(width: 620, height: 700)
        let loginURL = URL(string: "https://claude.com/cai/oauth/authorize?code=true")

        return [
            Fixture(name: "konten-login-erneuern-auswahl", size: size) {
                AnyView(ClaudeLoginRenewalSheet(
                    session: .preview(
                        rows: [
                            row("main", days: -8, token: false),
                            row("RankM8", days: 4.4),
                            row("PowerUser", days: 20),
                            row("ai2", days: 29.6, selected: false),
                        ],
                        currentName: nil,
                        loginURL: nil
                    ),
                    openURL: { _ in },
                    now: now
                ))
            },
            Fixture(name: "konten-login-erneuern-laeuft", size: tallSize) {
                AnyView(ClaudeLoginRenewalSheet(
                    session: .preview(
                        rows: [
                            row("main", days: -8, token: false, status: .renewed(endsAt: now.addingTimeInterval(30 * 86_400))),
                            row("RankM8", days: 4.4, status: .waitingForBrowser),
                            row("PowerUser", days: 20),
                            row("ai2", days: 29.6, selected: false),
                        ],
                        currentName: "RankM8",
                        loginURL: loginURL,
                        deadline: now.addingTimeInterval(9.4 * 60)
                    ),
                    openURL: { _ in },
                    copyLink: { _ in },
                    now: now,
                    liveClock: false
                ))
            },
            // Jemand hat den Bestätigungscode von claude.ai ins Feld getippt:
            // er bleibt stehen, und der Dialog sagt, wohin er gehört.
            Fixture(name: "konten-login-erneuern-falscher-code", size: tallSize) {
                AnyView(ClaudeLoginRenewalSheet(
                    session: .preview(
                        rows: [
                            row("RankM8", days: 4.4, status: .waitingForBrowser),
                            row("PowerUser", days: 20),
                        ],
                        currentName: "RankM8",
                        loginURL: loginURL,
                        deadline: now.addingTimeInterval(40),
                        cliNotice: "Couldn't start the local listener",
                        codeFeedback: .problem(.verificationCode)
                    ),
                    openURL: { _ in },
                    copyLink: { _ in },
                    now: now,
                    liveClock: false,
                    initialCode: "123456"
                ))
            },
            Fixture(name: "konten-login-erneuern-falsches-konto", size: tallSize) {
                AnyView(ClaudeLoginRenewalSheet(
                    session: .preview(
                        rows: [
                            row("main", days: -8, token: false, status: .renewed(endsAt: now.addingTimeInterval(30 * 86_400))),
                            row("RankM8", days: 4.4, status: .wrongAccount(signedInAs: "main@example.com")),
                            row("PowerUser", days: 20, status: .failed("Login failed: organization not allowed")),
                            row("ai2", days: 29.6, selected: false, status: .skipped),
                            row("Team", days: 2, status: .wrongOrganization(signedInAs: "team@example.com · Acme")),
                            row("Lab", days: 1, status: .timedOut),
                        ],
                        currentName: nil,
                        loginURL: nil
                    ),
                    openURL: { _ in },
                    now: now
                ))
            },
        ]
    }
}
