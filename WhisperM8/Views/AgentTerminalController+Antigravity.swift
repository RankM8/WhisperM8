import Foundation
import os

/// agy-Teile des Terminal-Controllers (WM8-142): Was in einen
/// Antigravity-Tab gehen darf und wie er endet.
extension AgentTerminalController {
    enum StopStep: Equatable {
        case bytes([UInt8])
        case wait(useconds_t)
    }

    /// Pur: Tasten beim Beenden eines laufenden Tabs. agy bekommt erst Esc
    /// (bricht einen Turn ab), sonst beendete das zweite Ctrl+C es nicht.
    nonisolated static func stopSequence(profile: TerminalKeyboardProfile) -> [StopStep] {
        let interrupt: [StopStep] = [.bytes([0x03]), .wait(80_000), .bytes([0x03]), .wait(180_000)]
        guard profile == .antigravityChat else { return interrupt }
        return [.bytes([0x1B]), .wait(150_000)] + interrupt
    }

    /// Tasten, die nur den Text im Feld ändern. In einem Dialog ist ihre
    /// Wirkung nicht gemessen, deshalb gilt auch für sie die Feldprüfung.
    nonisolated static let antigravityEditingKeys: Set<TerminalControlKey> =
        [.backspace, .deleteWord, .killLineStart, .lineEnd, .wordLeft, .wordRight]

    /// Pur: Darf diese Controller-Taste in einen agy-Tab? Tasten, die etwas
    /// bestätigen, wählen, schreiben oder löschen oder den Modus wechseln, nur
    /// bei sicher „ruht“ und mit dem Cursor im Feld. Pfeile, Tab und Esc immer.
    nonisolated static func antigravityKeyAllowed(
        _ key: TerminalControlKey, profile: TerminalKeyboardProfile, acceptsInput: () -> Bool
    ) -> Bool {
        guard profile == .antigravityChat,
              antigravityEditingKeys.contains(key)
                || [.enter, .sendNow, .backTab, .newline, .space, .imagePaste].contains(key) else { return true }
        return acceptsInput()
    }

    enum DropDelivery: Equatable { case typed, pasteBlock, refused }

    /// Pur: Wie abgelegte Dateien ins Terminal kommen. agy nur bei sicher
    /// „ruht“ und als ein Block: Getippt träfe eine Ziffer im Pfad einen
    /// offenen Dialog.
    nonisolated static func dropDelivery(
        profile: TerminalKeyboardProfile?, antigravityAcceptsInput: () -> Bool
    ) -> DropDelivery {
        guard profile == .antigravityChat else { return .typed }
        return antigravityAcceptsInput() ? .pasteBlock : .refused
    }

    /// Ein Enter der App geht in diesen Tab: Bei agy gilt der Chat bis zu agys
    /// nächster Statusmeldung nicht als bereit (Auflage D, Review).
    func noteAntigravityEnterSent() {
        guard command.keyboardProfile == .antigravityChat else { return }
        AgentSessionStatusCoordinator.shared.antigravityInputSent(sessionID)
    }

    /// Bericht eines Subagent-Jobs oder abgelegte Dateien in einen agy-Tab:
    /// Einzeln getippte Zeichen (`1`, `y`, ein `\r` im Text) träfen eine offene
    /// Freigabe. Deshalb nur bei sicher „ruht“ und als ein Einfüge-Block, ohne Enter.
    /// - Returns: `true`, wenn der Text eingefügt wurde.
    func sendUserTextToAntigravity(_ text: String) -> Bool {
        guard antigravityTextBlock() == nil else {
            Logger.agentStore.notice("agy_user_text_withheld session=\(self.sessionID.uuidString, privacy: .public)")
            return false
        }
        noteAntigravityInsert()
        terminal.send(txt: TerminalPasteSanitizer.bracketedPastePayload(text))
        return true
    }
}
