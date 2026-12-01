import Foundation
import Observation

/// Sichtbarer Hinweis am Chat, wenn Meldungen aus der Warteschlange warten,
/// weil Text im Eingabefeld steht oder eine Ansicht von Claude offen ist
/// (WM8-123). Sonst stand eine Schlange still, ohne dass es jemand merkte.
///
/// Nur Speicher, kein I/O. Gesetzt und gelöscht von der Warteschlange
/// (`AgentPromptQueueDelivery`); gelesen nur von `QueueHoldStrip` über dem
/// Terminal des Chats. Die Seitenleiste liest es nicht, die Status-Punkte
/// bleiben unberührt.
@MainActor
@Observable
final class QueueHoldNotices {
    static let shared = QueueHoldNotices()

    enum Reason: Equatable {
        /// Getippter oder eingefügter, nicht abgeschickter Text im Feld.
        case textInField
        /// Transkript, `/tasks`, Agent-Liste, `/config` und Ähnliches.
        case viewOpen
        /// agys Eingabefeld ist nicht frei und leer (Dialog, Entwurf,
        /// hochgescrollt, unbekannter Aufbau; WM8-142).
        case fieldNotFree
        /// agy: Ein eingefügter Text war nie zu sehen. Das Feld sieht leer aus;
        /// frei macht es erst eine Taste oder ein Klick im Terminal.
        case insertUnseen
        /// agy zeigt „press ctrl+c again to exit“. Ein Buchstabe und die
        /// Rücktaste im Terminal nehmen das zurück.
        case exitHint
        /// agy hat seit dem Neustart der App nichts gemeldet (Übernahme ohne
        /// Spur). Ein ruhender agy meldet sich nach einer Taste im Terminal.
        case awaitingStatusAfterRestart
    }

    struct Notice: Equatable {
        var count: Int
        var reason: Reason
        /// Liest die App das Feld dieses Chats am Bildschirm ab? Nur bei
        /// Claude. Bei Codex (und Shell-Tabs) gibt allein Enter, Ctrl+C oder
        /// ein Absenden frei; ein von Hand gelöschtes Feld sieht die App dort
        /// nicht, deshalb ein eigener zweiter Satz.
        var fieldReadable: Bool = true
    }

    private(set) var notices: [UUID: Notice] = [:]

    func set(_ notice: Notice?, for sessionID: UUID) {
        let value = notice.flatMap { $0.count > 0 ? $0 : nil }
        // Nur bei echter Änderung schreiben: Jede Zuweisung weckt die Pille.
        guard notices[sessionID] != value else { return }
        notices[sessionID] = value
    }

    func clear(_ sessionID: UUID) {
        set(nil, for: sessionID)
    }

    /// Pur: Hinweis, nachdem sich die Zahl offener Meldungen geändert hat
    /// (etwa per `chats dequeue`). Nichts mehr offen heißt: keine Pille.
    /// Ohne bisherigen Hinweis bleibt es dabei; ob neu gewartet wird,
    /// entscheidet erst der nächste Zustellversuch.
    nonisolated static func notice(_ current: Notice?, afterOpenCount openCount: Int) -> Notice? {
        guard var current, openCount > 0 else { return nil }
        current.count = openCount
        return current
    }

    /// Text der Pille, z. B. „1 Meldung wartet: Text im Eingabefeld“.
    nonisolated static func text(for notice: Notice) -> String {
        switch (notice.reason, notice.count == 1) {
        case (.textInField, true):
            return String(localized: "1 message waiting: text in input field")
        case (.textInField, false):
            return String(localized: "\(notice.count) messages waiting: text in input field")
        case (.viewOpen, true):
            return String(localized: "1 message waiting: a Claude view is open")
        case (.viewOpen, false):
            return String(localized: "\(notice.count) messages waiting: a Claude view is open")
        case (.fieldNotFree, true):
            return String(localized: "1 message waiting: input field not free")
        case (.fieldNotFree, false):
            return String(localized: "\(notice.count) messages waiting: input field not free")
        case (.insertUnseen, true):
            return String(localized: "1 message waiting: inserted text never showed up")
        case (.insertUnseen, false):
            return String(localized: "\(notice.count) messages waiting: inserted text never showed up")
        case (.exitHint, true):
            return String(localized: "1 message waiting: agy shows its quit hint. No Ctrl+C: type a letter, then delete it")
        case (.exitHint, false):
            return String(localized: "\(notice.count) messages waiting: agy shows its quit hint. No Ctrl+C: type a letter, then delete it")
        case (.awaitingStatusAfterRestart, true):
            return String(localized: "1 message waiting: no word from agy since the restart. If it rests with an empty field, type a letter and delete it")
        case (.awaitingStatusAfterRestart, false):
            return String(localized: "\(notice.count) messages waiting: no word from agy since the restart. If it rests with an empty field, type a letter and delete it")
        }
    }

    /// Kurzfassung für enge Stellen (Board-Spalte, schmale Kachel), z. B.
    /// „1 wartet · Text im Feld“: Der Grund bleibt lesbar.
    nonisolated static func shortText(for notice: Notice) -> String {
        switch (notice.reason, notice.count == 1) {
        case (.textInField, true):
            return String(localized: "1 waiting · text in field")
        case (.textInField, false):
            return String(localized: "\(notice.count) waiting · text in field")
        case (.viewOpen, true):
            return String(localized: "1 waiting · view open")
        case (.viewOpen, false):
            return String(localized: "\(notice.count) waiting · view open")
        case (.fieldNotFree, true):
            return String(localized: "1 waiting · field not free")
        case (.fieldNotFree, false):
            return String(localized: "\(notice.count) waiting · field not free")
        case (.insertUnseen, true):
            return String(localized: "1 waiting · check chat")
        case (.insertUnseen, false):
            return String(localized: "\(notice.count) waiting · check chat")
        case (.exitHint, true):
            return String(localized: "1 waiting · no Ctrl+C, type and delete a letter")
        case (.exitHint, false):
            return String(localized: "\(notice.count) waiting · no Ctrl+C, type and delete a letter")
        case (.awaitingStatusAfterRestart, true):
            return String(localized: "1 waiting · after restart: if the field is empty, type+delete a letter")
        case (.awaitingStatusAfterRestart, false):
            return String(localized: "\(notice.count) waiting · after restart: if the field is empty, type+delete a letter")
        }
    }

    /// Schmalste Stufe für Gründe mit einem Ausweg im Chat: beginnt mit der
    /// Handlung, damit sie nie abgeschnitten im Tooltip verschwindet. `nil` =
    /// die Kurzfassung reicht.
    nonisolated static func tinyText(for notice: Notice) -> String? {
        switch (notice.reason, notice.count == 1) {
        case (.exitHint, true):
            return String(localized: "1 · no Ctrl+C: type+delete a letter")
        case (.exitHint, false):
            return String(localized: "\(notice.count) · no Ctrl+C: type+delete a letter")
        case (.awaitingStatusAfterRestart, true):
            return String(localized: "1 · after restart, empty field: type+delete a letter")
        case (.awaitingStatusAfterRestart, false):
            return String(localized: "\(notice.count) · after restart, empty field: type+delete a letter")
        case (.textInField, _), (.viewOpen, _), (.fieldNotFree, _), (.insertUnseen, _):
            return nil
        }
    }

    /// Was ein Klick auf die Pille tut (Tooltip und Bedienungshilfe).
    nonisolated static var clickHint: String {
        String(localized: "Click to jump to the end of the terminal.")
    }

    /// Zweite Zeile: was die Meldung frei macht.
    nonisolated static func hint(for notice: Notice) -> String {
        switch (notice.reason, notice.fieldReadable) {
        case (.textInField, true):
            return String(localized: "Sent once the text is submitted or cleared and the terminal is scrolled to the bottom.")
        case (.textInField, false):
            return String(localized: "Sent once you press Enter or Ctrl+C in the terminal. The input field can't be read here, so deleting the text by hand doesn't count.")
        case (.viewOpen, _):
            return String(localized: "Sent once the view is closed.")
        case (.fieldNotFree, _):
            return String(localized: "Sent once the chat's input field is empty and free: close dialogs, send or delete your draft, and scroll to the bottom.")
        case (.insertUnseen, _):
            return String(localized: "Check whether the text is missing or still on its way. Then click or type in the terminal; messages are sent after that.")
        case (.exitHint, _):
            return String(localized: "In the terminal, type a letter and delete it with Backspace. Messages are sent once the input field is empty. Don't press Ctrl+C or Enter.")
        case (.awaitingStatusAfterRestart, _):
            return String(localized: "A resting agy reports nothing on its own. If agy rests with an empty input field, type a letter in the terminal and delete it with Backspace; messages are sent after that. Don't press Ctrl+C or Enter.")
        }
    }
}
