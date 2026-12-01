import SwiftUI

/// Claude-Konto des Chats im Chat- und Kachelkopf: so breit wie der Name,
/// höchstens 88 pt Text. Gelb bleibt „wartet auf dich“, Zusatzkonten haben nur
/// mehr Kontrast als `main`.
struct AgentAccountBadge: View {
    static let maximumTextWidth: CGFloat = 88

    let session: AgentChatSession

    var body: some View {
        if let name = Self.profileName(for: session) {
            AgentKindBadge(text: name, color: Self.color(for: session), maximumTextWidth: Self.maximumTextWidth)
                .help("Claude account profile of this session")
        }
    }

    /// `nil` = kein Claude-Konto. Terminals tragen `provider: .claude` nur als
    /// Platzhalter.
    static func profileName(for session: AgentChatSession) -> String? {
        guard session.provider == .claude, !session.isTerminal else { return nil }
        return session.claudeProfileName ?? ClaudeAccountProfiles.mainProfileName
    }

    static func color(for session: AgentChatSession) -> Color {
        session.claudeProfileName == nil ? AgentTheme.textTertiary : AgentTheme.textSecondary
    }
}

/// Kleine Marke mit getöntem Grund: Konto, BG, VIEW, TERM, Zustand eines Jobs.
struct AgentKindBadge: View {
    let text: String
    let color: Color
    /// `nil` = nie kürzen. Sonst darf die Marke schmaler werden.
    var maximumTextWidth: CGFloat?

    var body: some View {
        CappedWidth(maximum: maximumTextWidth ?? .infinity) {
            Text(text)
                .font(.system(size: 11, weight: .bold))
                .tracking(0.04)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
        .overlay(
            RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.30), lineWidth: 0.5)
        )
        .fixedSize(horizontal: maximumTextWidth == nil, vertical: true)
    }
}

/// So breit wie der Inhalt, höchstens `maximum`. `frame(maxWidth:)` nähme
/// dagegen immer so viel Platz ein, wie es bekommt.
private struct CappedWidth: Layout {
    let maximum: CGFloat

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        // Ohne Grenze bleibt ein offener Vorschlag offen (Wunschbreite).
        guard maximum.isFinite else { return proposal }
        return ProposedViewSize(width: min(proposal.width ?? maximum, maximum), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: capped(proposal))
    }
}
