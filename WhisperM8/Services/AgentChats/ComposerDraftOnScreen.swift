import Foundation

/// Steht vielleicht ein nicht abgeschickter Entwurf im Feld, nach Schätzung
/// und Bildschirm zusammen (WM8-123)? Für den Kontowechsel nach dem Turn und
/// `move-account`: Vorher fragten sie nur die Schätzung, und ein Diktat ohne
/// Senden, das Giuliano mit der Rücktaste wieder gelöscht hatte, hielt den
/// Wechsel bis zum nächsten Enter auf (die Rücktaste ändert die Schätzung
/// nicht). Dieselbe Zuordnung wie Board-Chat und Warteschlange: sichtbar leer
/// gibt frei (nur, wenn die Ansicht unten steht), sichtbarer Text hält (auch
/// hochgescrollt). Eine offene Ansicht sperrt den Wechsel unabhängig von der
/// Schätzung. Sonst entscheidet bei unbekanntem Feld die Schätzung.
enum ComposerDraftOnScreen {
    static func mayHaveUnsentInput(estimate: Bool, field: BoardChatFieldVisibility) -> Bool {
        switch field {
        case .empty: return false
        case .hasText: return true
        case .unknown: return estimate
        }
    }

    /// Eine offene Ansicht sperrt den Kontowechsel bereits vor der Feldprüfung
    /// (`fieldObscured`). Ihr eigenes Feld, etwa das der Agent-Liste, liefert
    /// auch für sich genommen keinen Beleg für ein leeres Eingabefeld.
    static func field(reading: ComposerFieldReading, profile: TerminalKeyboardProfile,
                      clearsBeforeSubmit: Bool) -> BoardChatFieldVisibility {
        guard reading.openView == nil else { return .unknown }
        return BoardChatFieldVisibility(reading: reading, profile: profile, clearsBeforeSubmit: clearsBeforeSubmit)
    }

    /// Nur bei diesen Status liest der Kontowechsel den Entwurf überhaupt
    /// (`AccountSwitchPlanner.waitReason`); sonst wartet er ohnehin aufs
    /// Turn-Ende, und der Bildschirm muss nicht gelesen werden.
    static func readsScreen(status: AgentSessionRuntimeStatus?) -> Bool {
        switch status {
        case .idle?, .stopped?, .errored?: return true
        default: return false
        }
    }
}

extension AgentTerminalController {
    /// Entwurf im Feld für den Kontowechsel: Schätzung plus Bildschirm
    /// (`composerFieldForSendCheck`, wie die Warteschlange). Kosten: bei einem
    /// ruhenden Claude-Chat eine Ablesung der untersten 16 Zeilen je Prüfung,
    /// also höchstens alle 2 s je vorgemerktem Chat; sonst nur die Schätzung.
    func mayHaveUnsentInputForAccountSwitch(status: AgentSessionRuntimeStatus?, now: Date = Date()) -> Bool {
        let estimate = composerDraft.mayHaveUnsentInput
        guard ComposerDraftOnScreen.readsScreen(status: status) else { return estimate }
        if Self.enterPending(for: sessionID, now: now) { return true }
        let reading = composerFieldForSendCheck(now: now)
        // Anders als beim Senden folgt beim Wechsel keine weitere Prüfung vor
        // dem Stoppen. Ein sichtbarer Dialog zählt auch vor der Statusmeldung.
        if reading.fieldObscured || reading.inputMayBeLoading { return true }
        let field = ComposerDraftOnScreen.field(
            reading: reading, profile: command.keyboardProfile,
            clearsBeforeSubmit: composerDraft.shouldClearBeforeSubmit)
        return ComposerDraftOnScreen.mayHaveUnsentInput(estimate: estimate, field: field)
    }
}
