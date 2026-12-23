import Foundation

extension AgentSessionStore {
    /// Stempelt eine Session auf ein anderes Claude-Account-Profil um
    /// („Move to account"). NUR die Metadaten — das Transcript muss der
    /// Caller vorher via `ClaudeAccountProfiles.moveTranscript` verschieben,
    /// sonst zeigt der Stempel auf einen Root ohne Datei.
    func setClaudeSessionProfile(id: UUID, profileName: String?, movedExternalID: String? = nil) throws {
        try mutateWorkspaceIfChanged { workspace in
            guard let owner = workspace.sessions.first(where: { $0.id == id }) else { return false }
            var changed = false
            for i in workspace.sessions.indices {
                let row = workspace.sessions[i]
                // Nur tatsächliche Datei-Umzüge betreffen weitere Verweise.
                // Gleichnamige Kopien in einem anderen Konto bleiben dort.
                guard row.id == id || (movedExternalID != nil && row.provider == .claude && row.effectiveKind == .chat
                    && row.projectID == owner.projectID
                    && AccountMovePlanner.normalize(row.claudeProfileName) == AccountMovePlanner.normalize(owner.claudeProfileName)
                    && row.externalSessionID?.caseInsensitiveCompare(movedExternalID ?? "") == .orderedSame),
                    row.claudeProfileName != profileName else { continue }
                workspace.sessions[i].claudeProfileName = profileName
                if row.id == id { workspace.sessions[i].lastActivityAt = Date() }
                changed = true
            }
            return changed
        }
    }

    /// Stempelt Sessions auf ein anderes GPT-Konto-Profil um (`nil` = main).
    /// Nur Metadaten — anders als beim Claude-Profil zieht kein Transcript
    /// um; der Router folgt beim naechsten Launch dem neuen Stempel. Eine
    /// Mutation und eine Publikation fuer die ganze Auswahl.
    func setGPTSessionProfile(ids: [UUID], profileName: String?) throws {
        if let profileName, !GPTAccountProfiles.isValidProfileName(profileName) {
            throw GPTAccountProfiles.SelectionError.unknownProfile(profileName)
        }
        let targets = Set(ids)
        try mutateWorkspaceIfChanged { workspace in
            var changed = false
            for index in workspace.sessions.indices
            where targets.contains(workspace.sessions[index].id)
                && workspace.sessions[index].provider == .claude
                && workspace.sessions[index].gptProfileName != profileName {
                workspace.sessions[index].gptProfileName = profileName
                changed = true
            }
            return changed
        }
    }

    /// Zieht nach einem Profil-Rename die Stempel ALLER betroffenen Sessions
    /// nach — die Transcripts sind mit dem Verzeichnis bereits umgezogen,
    /// nur die Metadaten zeigen noch auf den alten Namen. `nil` = main (nach
    /// „Als Hauptkonto übernehmen").
    func renameClaudeSessionProfiles(from oldName: String, to newName: String?) throws {
        try mutateWorkspaceIfChanged { workspace in
            var changed = false
            for index in workspace.sessions.indices
            where workspace.sessions[index].claudeProfileName == oldName {
                workspace.sessions[index].claudeProfileName = newName
                changed = true
            }
            return changed
        }
    }
}
