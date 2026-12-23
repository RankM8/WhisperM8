import Foundation

extension AgentSessionStore {
    /// Merkt sich, wo ein Chat zuletzt gearbeitet hat (WM8-60). Schreibt nur
    /// bei einer Änderung und ohne den Aktivitäts-Bump von `updateSession`:
    /// Ein Ordner- oder Branchwechsel darf die Sortierung nicht verschieben.
    ///
    /// Alle Chats im selben Ordner teilen sich den Branch-Stand (WM8-73):
    /// Liest einer den Branch neu, ziehen die anderen mit, auch wenn sie
    /// ruhen und deshalb selbst nichts lesen.
    @discardableResult
    func setWorkingCopy(_ copy: AgentWorkingCopy, for id: UUID) throws -> [UUID: AgentWorkingCopy] {
        var shared: [UUID: AgentWorkingCopy] = [:]
        try mutateWorkspaceIfChanged { workspace in
            Self.applyWorkingCopy(copy, for: id, to: &workspace) { shared[$0] = $1 }
        }
        return shared
    }

    /// Pur und testbar; `true`, wenn sich etwas geändert hat.
    static func applyWorkingCopy(
        _ copy: AgentWorkingCopy, for id: UUID, to workspace: inout AgentWorkspace,
        onShared: (UUID, AgentWorkingCopy) -> Void = { _, _ in }
    ) -> Bool {
        guard let index = workspace.sessions.firstIndex(where: { $0.id == id }) else { return false }
        var changed = false
        if workspace.sessions[index].workingCopy != copy {
            workspace.sessions[index].workingCopy = copy
            changed = true
        }
        // Kein unbestätigter Ort und kein Altbestand mit vermischten Wurzeln.
        guard copy.hasConfirmedHead, copy.source != nil else { return changed }
        for other in workspace.sessions.indices where other != index {
            guard let old = workspace.sessions[other].workingCopy, old.path == copy.path,
                  old.branchFromNestedRepo != true, old.kind == .mainFolder || old.hasConfirmedHead else { continue }
            // Dieselbe Wurzel kann im Sammelprojekt ein Kind-Repo und im
            // direkt geöffneten Projekt der Hauptordner sein. Die Quelle
            // eines fremden Schreibvorgangs nie dem ruhenden Chat zuschreiben.
            var shared = copy
            if workspace.sessions[other].projectID != workspace.sessions[index].projectID {
                guard old.source != nil, old.hasConfirmedHead else { continue }
                shared.kind = old.kind
                shared.name = old.name
            }
            shared.source = old.source ?? .shared
            guard shared != old else { continue }
            workspace.sessions[other].workingCopy = shared
            onShared(workspace.sessions[other].id, shared)
            changed = true
        }
        return changed
    }

    /// Merkt sich das Nutzungslimit eines Chats (WM8-69); `nil` hebt es auf.
    /// Nur bei Änderung, ohne Aktivitäts-Bump.
    func setUsageLimit(_ limit: AgentUsageLimit?, for id: UUID) throws {
        try mutateWorkspaceIfChanged { workspace in
            guard let index = workspace.sessions.firstIndex(where: { $0.id == id }),
                  workspace.sessions[index].usageLimit != limit else { return false }
            workspace.sessions[index].usageLimit = limit
            return true
        }
    }
}
