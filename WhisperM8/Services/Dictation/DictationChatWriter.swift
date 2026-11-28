import Foundation

/// Schreibt ein fertiges Diktat direkt in das Terminal eines Agent-Chats.
/// Der Coordinator bekommt es injiziert, Tests reichen einen Spy ein.
@MainActor
protocol DictationChatWriting: AnyObject {
    func state(of sessionID: UUID) -> DictationChatState
    /// `false`, wenn nichts geschrieben wurde (kein laufendes Terminal).
    func write(_ text: String, to sessionID: UUID, submit: Bool) -> Bool
    /// In Claudes offene Frage, ohne Enter. `false`, wenn die Frage inzwischen
    /// nicht mehr als solche erkannt wird.
    func writeToQuestion(_ text: String, to sessionID: UUID) -> Bool
}

/// Echte Fassung über die Terminal-Registry. Fasst die Singletons erst beim
/// Aufruf an, nicht beim Erzeugen — ein Coordinator im Test bleibt so frei davon.
@MainActor
final class LiveDictationChatWriter: DictationChatWriting {
    func state(of sessionID: UUID) -> DictationChatState {
        guard let controller = AgentTerminalRegistry.shared.controller(for: sessionID),
              controller.isRunning else {
            return .notRunning
        }
        let statusCoordinator = AgentSessionStatusCoordinator.shared
        // agy (WM8-142): Der allgemeine Status steht nach dem Sicherheitsnetz
        // oder einem unbekannten Zustand auf „ruht“, auch wenn agy einen
        // Dialog zeigt. Text nur bei sicherem „ruht“ oder nachweislicher Arbeit.
        if controller.command.keyboardProfile == .antigravityChat,
           let blocked = statusCoordinator.antigravityDictationBlock(sessionID) {
            return blocked
        }
        if statusCoordinator.statusStore.status(for: sessionID) == .awaitingInput {
            return controller.questionAcceptsText() ? .questionAcceptsText : .awaitingInput
        }
        // Codex meldet Freigaben nicht: Der Status bleibt „arbeitet“, unten
        // steht der Dialog. Ein Diktat mit Senden wählte dort „1. Yes, proceed“,
        // gleich was gesagt wurde (WM8-67). Hochgescrollt nicht ablesbar.
        if controller.codexApprovalOnScreen() {
            return .awaitingInput
        }
        // Dieselbe Bereitschaftsprüfung wie `chats send`: Eine TUI, die noch
        // hochfährt, verschluckt den Paste oder liefert ihn später doppelt.
        if case .notReady = ChatsSendReadinessGuard.decide(
            lifecycle: statusCoordinator.lifecycleState(for: sessionID),
            inputPending: statusCoordinator.startupInputPending(sessionID)
        ) {
            return .starting
        }
        if AgentWorkspaceUIModel.shared.workspace.sessions.first(where: { $0.id == sessionID })?
            .activeUsageLimit() != nil {
            return .usageLimited
        }
        // Offene Ansicht von Claude (WM8-123): dieselbe Ablesung wie die
        // Sendeprüfung, auch hochgescrollt. Zuletzt, weil sie den Bildschirm
        // liest; einmal je Diktat oder Klick, nie im Body. Codex und Shell:
        // nicht ablesbar, also nie „offen“.
        if controller.composerFieldForSendCheck().openView != nil {
            return .viewOpen
        }
        return .ready
    }

    func write(_ text: String, to sessionID: UUID, submit: Bool) -> Bool {
        guard let controller = AgentTerminalRegistry.shared.controller(for: sessionID),
              controller.isRunning else {
            return false
        }
        // agy: unmittelbar vor dem Einfügen noch einmal prüfen; sonst landet
        // das Diktat in der Zwischenablage (`writeFailed`).
        if controller.command.keyboardProfile == .antigravityChat,
           AgentSessionStatusCoordinator.shared.antigravityDictationBlock(sessionID) != nil {
            return false
        }
        // Bewusst ohne `PromptDeliveryGate`: Der Nutzer diktiert selbst in
        // seinen sichtbaren Chat und darf an einen vorhandenen Entwurf
        // anhängen. Bracketed Paste, ein Block, Return nur mit `submit`.
        let effectiveSubmit = Self.submits(
            requested: submit, profile: controller.command.keyboardProfile,
            antigravityAcceptsInput: AgentSessionStatusCoordinator.shared.antigravityAcceptsInput(sessionID))
        controller.sendPrompt(text, submit: effectiveSubmit)
        controller.noteControllerDraftInput(submitted: effectiveSubmit)
        return true
    }

    /// agy: Enter nur, wenn agys Statuszeile sicher „ruht“ meldet; sonst nur
    /// einfügen, das Enter gibt der Nutzer selbst (sonst bestätigte es einen
    /// Dialog, WM8-75).
    nonisolated static func submits(requested: Bool, profile: TerminalKeyboardProfile,
                                    antigravityAcceptsInput: Bool) -> Bool {
        guard requested else { return false }
        return profile != .antigravityChat || antigravityAcceptsInput
    }

    func writeToQuestion(_ text: String, to sessionID: UUID) -> Bool {
        AgentTerminalRegistry.shared.controller(for: sessionID)?.sendQuestionText(text) ?? false
    }
}
