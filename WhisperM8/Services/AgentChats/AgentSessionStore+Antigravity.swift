import Foundation

extension AgentSessionStore {
    /// Bindet die Konversation, die agys Statuszeile im Tab dieses Chats meldet.
    /// Nur Antigravity-Chats; schreibt nur bei einer Änderung. Rückgabe: der
    /// Chat, wenn sich etwas geändert hat.
    @discardableResult
    func bindAntigravityConversation(localSessionID: UUID, conversationID: String) throws -> AgentChatSession? {
        let bound: AgentChatSession? = try mutateWorkspace { workspace in
            guard let index = workspace.sessions.firstIndex(where: { $0.id == localSessionID }),
                  workspace.sessions[index].provider == .antigravity,
                  !workspace.sessions[index].isTerminal,
                  workspace.sessions[index].externalSessionID != conversationID else { return nil }
            workspace.sessions[index].externalSessionID = conversationID
            return workspace.sessions[index]
        }
        if bound != nil { flushNow(reason: "binding") }
        return bound
    }
}
