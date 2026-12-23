import Foundation

/// Verlauf der CLI: der Modelltext allein enthält keinen Herkunftsnachweis.
enum CalloutTranscriptFixture {
    static func plugin(_ prompt: String, name: String = "whisperm8", kind: String = "plugin") throws -> String {
        let text = "The whisperm8 plugin sent a message:\n\(prompt)\n\nThis is how Claude Code surfaces a prompt a plugin submits between turns — it starts this turn in the user's place. Address the message above."
        let row: [String: Any] = ["type": "user", "origin": ["kind": kind, "name": name], "promptSource": "system",
                                  "message": ["role": "user", "content": text]]
        return String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
    }

    static let input = #"{"type":"attachment","attachment":{"type":"queued_command","commandMode":"prompt","prompt":"Bitte weiterarbeiten","origin":{"kind":"human"},"humanTurn":true}}"#
    static let peer = #"{"type":"attachment","attachment":{"type":"queued_command","commandMode":"prompt","prompt":"Bitte prüfen","origin":{"kind":"peer"}}}"#
    static let wake = "[Ansagen] Eigene Hintergrundarbeit läuft. Stand jetzt ansagen. Kurz mit speak berichten, keine neue Arbeit starten."
    static let board = "[Board] „Nord“ (demo): fertig – prüfen\nStand prüfen und das Board nachführen."
}
