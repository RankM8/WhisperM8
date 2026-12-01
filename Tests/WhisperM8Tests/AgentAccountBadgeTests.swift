import SwiftUI
import XCTest
@testable import WhisperM8

/// Konto-Marke im Chat- und Kachelkopf.
@MainActor
final class AgentAccountBadgeTests: XCTestCase {
    private func session(_ provider: AgentProvider = .claude, kind: AgentSessionKind? = nil,
                         profile: String? = nil) -> AgentChatSession {
        var session = AgentChatSession(provider: provider, projectID: UUID(), title: "Chat")
        session.kind = kind
        session.claudeProfileName = profile
        return session
    }

    private func width(_ text: String, proposal: CGFloat? = nil) -> CGFloat {
        let badge = AgentKindBadge(text: text, color: .primary, maximumTextWidth: AgentAccountBadge.maximumTextWidth)
        guard let proposal else { return NSHostingView(rootView: badge).fittingSize.width }
        // Der Nachbar lässt der Marke `proposal`, gemessen wird, was sie davon nimmt.
        final class Seen { var width: CGFloat = -1 }
        let seen = Seen()
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            badge.onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { seen.width = $0 }
            Spacer(minLength: 0)
        }.frame(width: proposal, height: 28))
        host.frame = CGRect(x: 0, y: 0, width: proposal, height: 28)
        host.layoutSubtreeIfNeeded()
        // Bis die Breite gemeldet ist, unter Last auch länger, höchstens 2 s.
        for _ in 0..<200 where seen.width < 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return seen.width
    }

    func testOnlyClaudeChatsShowAnAccount() {
        XCTAssertEqual(AgentAccountBadge.profileName(for: session()), "main")
        XCTAssertEqual(AgentAccountBadge.profileName(for: session(profile: "team")), "team")
        XCTAssertEqual(AgentAccountBadge.profileName(for: session(kind: .backgroundChat, profile: "team")), "team")
        XCTAssertNil(AgentAccountBadge.profileName(for: session(.codex)))
        XCTAssertNil(AgentAccountBadge.profileName(for: session(.antigravity)))
        XCTAssertNil(AgentAccountBadge.profileName(for: session(kind: .terminal)),
                     "Terminals tragen Claude nur als Platzhalter")
        XCTAssertNil(AgentAccountBadge.profileName(for: session(kind: .terminal, profile: "team")))
    }

    func testNoAccountUsesTheColorOfWaiting() {
        for profile in [nil, "team"] {
            XCTAssertNotEqual(AgentAccountBadge.color(for: session(profile: profile)), AgentTheme.statusAwaiting)
        }
        XCTAssertNotEqual(AgentAccountBadge.color(for: session()), AgentAccountBadge.color(for: session(profile: "team")),
                          "Zusatzkonten heben sich weiter von main ab")
    }

    func testTheBadgeIsAsWideAsItsName() {
        let short = width("abc")
        XCTAssertLessThan(short, 40)
        XCTAssertEqual(width("abc", proposal: 300), short, accuracy: 1, "Auch mit viel Platz nicht breiter")
        XCTAssertGreaterThan(width("firmenkonto"), short)
        let limit = AgentAccountBadge.maximumTextWidth + 8
        XCTAssertLessThanOrEqual(width("ein-sehr-langer-profilname-ohne-ende"), limit + 1)
        XCTAssertLessThanOrEqual(width("ein-sehr-langer-profilname-ohne-ende", proposal: 300), limit + 1)
    }

    /// In einer engen Kachel gibt die Marke weiter nach.
    func testTheBadgeStillShrinks() {
        let shrunk = width("firmenkonto", proposal: 40)
        XCTAssertGreaterThan(shrunk, 0, "gemessen")
        XCTAssertLessThanOrEqual(shrunk, 41)
    }
}
