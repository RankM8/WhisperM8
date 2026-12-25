import Foundation

/// Markerzeile vor Prompts, die `chats send` und die Warteschlange zustellen
/// (Kennzeichnung + Ein-Hop-Regel für Claude- und Codex-Chats).
extension AgentControlRequestHandler {
    /// Präfix der Markerzeile — die einzige Quelle dieser Zeile ist die App.
    static let markerPrefix = "[via whisperm8 chats"

    /// Beginnt ein Text wie eine Markerzeile? Verglichen werden eine Klammer und
    /// danach nur lateinische Buchstaben und Ziffern, unsichtbare Zeichen helfen
    /// also nicht.
    static func imitatesMarker(_ prompt: String) -> Bool {
        let isLetter: (Unicode.Scalar) -> Bool = { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
        let head = prompt.unicodeScalars.prefix(400)
        guard head.prefix(while: { !isLetter($0) }).contains(where: { "[［【〔❲⟦".unicodeScalars.contains($0) }) else { return false }
        let letters = head.filter(isLetter)
        return String(String.UnicodeScalarView(letters)).lowercased().hasPrefix("viawhisperm8chats")
    }

    /// Marker-Zeile für gesendete Prompts (Kennzeichnung + Ein-Hop-Regel).
    ///
    /// `actor` ist nie vertrauenswürdig: Titel und Ordnernamen wählt jeder Chat
    /// selbst. Er steht deshalb immer hinter „von“ und kann die Zeile weder
    /// umbrechen noch beenden. Nur ein freigegebener Desktop-Chat (`desktop`)
    /// steht ohne „von“ direkt hinter dem Präfix.
    ///
    /// `deliveryID`: eindeutige Kennung einer Zustellung mitten in der Arbeit;
    /// daran erkennt die App ihre Quittung im Verlauf (`MidTurnDelivery`).
    static func markedPrompt(
        _ prompt: String, actor: String, desktop: DesktopChatSender? = nil, deliveryID: String? = nil
    ) -> String {
        let time = markerTimeFormatter.string(from: Date())
        let source = desktop?.label ?? "von \(oneLineActor(actor))"
        let id = deliveryID.map { " · #\($0)" } ?? ""
        return "\(markerPrefix) · \(source) · \(time)\(id)]\n\(prompt)"
    }

    private static func oneLineActor(_ actor: String) -> String {
        let breaking = CharacterSet.newlines.union(.controlCharacters)
        return String(String.UnicodeScalarView(actor.unicodeScalars.map { breaking.contains($0) ? " " : $0 }))
            .replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    /// Was tatsächlich ins Terminal geht. In eine Shell nie die Markerzeile:
    /// Ihr Zeilenumbruch schickte `[via …` als Befehl ab (E2E-Befund
    /// 12.11.2026), und eine Shell hat keinen Agenten, für den die
    /// Ein-Hop-Regel gälte. Die Herkunft steht ohnehin im Audit-Log.
    static func deliveredPrompt(
        _ prompt: String, actor: String, desktop: DesktopChatSender? = nil, toShell: Bool, deliveryID: String? = nil
    ) -> String {
        toShell ? prompt : markedPrompt(prompt, actor: actor, desktop: desktop, deliveryID: deliveryID)
    }

    private static let markerTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
