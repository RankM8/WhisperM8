import SwiftUI

/// Aktionen am Chat für den Controller (Options-Menü, Kreuz und R3 auf einem
/// gestoppten Chat): Angaben über einen Chat und das Starten. Alles ruft
/// dieselben Funktionen wie das Kontextmenü und der Kopf des Chats.
extension AgentChatsView {
    /// Kopf der Einzelansicht mit Anker für die Menü-Karte des Controllers
    /// (sie hängt rechts darunter, `ControllerMenuCard.swift`).
    var anchoredChatStatusRow: some View {
        activeChatStatusRow
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .controllerMenuAnchor(.header, sessionID: selectedSessionID)
    }

    /// Angaben für das Menü. Nur im Ereignis-Pfad aufrufen: Die Kontenlisten
    /// kommen aus dem kurzlebigen Cache des Kontextmenüs.
    func controllerChatActionInfo(for sessionID: UUID) -> ControllerChatActionInfo? {
        guard let session = workspaceModel.session(id: sessionID) else { return nil }
        // Dieselben Ziele wie im Kontextmenü: „Zu Account verschieben“ für
        // Claude-Chats, „GPT-Konto“ zusätzlich bei aktivem GPT-Backend.
        var accounts: [ControllerAccountChoice] = []
        if canMoveToAccount(session) {
            let current = session.claudeProfileName ?? ClaudeAccountProfiles.mainProfileName
            accounts += AccountProfileStore.shared.claudeProfiles.map { profile in
                ControllerAccountChoice(
                    kind: .claude, name: profile.name, label: moveTargetLabel(profile),
                    isCurrent: profile.name == current, isLoggedIn: profile.isLoggedIn)
            }
        }
        if canSwitchGPTAccount(session) {
            let current = session.gptProfileName ?? GPTAccountProfiles.mainProfileName
            accounts += AccountProfileStore.shared.gptProfiles.map { profile in
                ControllerAccountChoice(
                    kind: .gpt, name: profile.name, label: gptAccountLabel(profile),
                    isCurrent: profile.name == current, isLoggedIn: profile.isLoggedIn)
            }
        }
        var info = ControllerChatActionInfo(
            title: session.title,
            isPinned: pinnedSessionIDs.contains(session.id),
            isArchived: session.status == .archived,
            isTerminal: session.isTerminal,
            canFork: session.isForkable,
            accounts: accounts
        )
        addControllerHeadActions(to: &info, session: session)
        info.usageAccount = controllerUsageAccount(of: session)
        return info
    }

    /// Auch bei R3 auf einer Zeile zuerst das Besitzerfenster bestimmen.
    func startChatFromCommand(_ sessionID: UUID) -> Bool {
        routeRuntimeAction(sessionID, kind: .start)
    }
}
