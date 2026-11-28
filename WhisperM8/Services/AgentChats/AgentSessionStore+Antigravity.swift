import Foundation

extension AgentSessionStore {
    /// Bindet die Konversation, die agys Statuszeile im Tab dieses Chats meldet.
    /// Nur Antigravity-Chats; schreibt nur bei einer Änderung (die Vorprüfung
    /// spart die Normalisierung des ganzen Workspace bei jedem Zustandswechsel).
    /// Trägt ein anderer Antigravity-Chat dieselbe Konversation (in diesem Tab
    /// per agys `/resume` gewählt), verliert er sie: Nie starten zwei Chats
    /// dieselbe Konversation. Rückgabe: der Chat, wenn sich etwas geändert hat.
    @discardableResult
    func bindAntigravityConversation(localSessionID: UUID, conversationID rawID: String) throws -> AgentChatSession? {
        guard let conversationID = AntigravityConversationID.validated(rawID) else { return nil }
        let current = loadWorkspace().sessions.first { $0.id == localSessionID }
        guard let current, current.provider == .antigravity, !current.isTerminal,
              current.externalSessionID != conversationID else { return nil }
        let bound: AgentChatSession? = try mutateWorkspace { workspace in
            guard let index = workspace.sessions.firstIndex(where: { $0.id == localSessionID }),
                  workspace.sessions[index].provider == .antigravity,
                  !workspace.sessions[index].isTerminal,
                  workspace.sessions[index].externalSessionID != conversationID else { return nil }
            for other in workspace.sessions.indices where other != index
                && workspace.sessions[other].provider == .antigravity
                && workspace.sessions[other].externalSessionID == conversationID {
                workspace.sessions[other].externalSessionID = nil
            }
            workspace.sessions[index].externalSessionID = conversationID
            return workspace.sessions[index]
        }
        if bound != nil { flushNow(reason: "binding") }
        return bound
    }
}
