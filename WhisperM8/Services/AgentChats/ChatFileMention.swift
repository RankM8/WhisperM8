import Foundation

/// „Im Chat nennen“ (WM8-184): Dateinamen ins Eingabefeld des eigenen Chats, nie mit Enter.
///
/// Derselbe Weg wie Diktat und „→ Jarvis“: `BoardChatInputs` prüft Rückfrage, Freigabe,
/// offene Ansicht, Start und Nutzungslimit, `LiveDictationChatWriter` schreibt einen
/// Einfüge-Block ohne Absenden. Hier kommen nur der Text und die Meldung dazu.
@MainActor struct ChatFileMention {
    enum Outcome: Equatable { case inserted, refused(String) }

    var refusal: (UUID) -> BoardChatInputRules.Refusal?
    var fieldHasText: (UUID) -> Bool
    /// Schreibt ohne Enter. `false`, wenn nichts ankam.
    var insert: (String, UUID) -> Bool
    /// Tastatur ins Terminal des Chats, damit man den Satz gleich fertig schreibt.
    var focus: (UUID) -> Void = { _ in }

    static let live = ChatFileMention(
        refusal: { chat in
            let inputs = BoardChatInputs.shared
            return BoardChatInputRules.refusal(state: inputs.chatState(chat), approvalPending: inputs.approvalPending(chat))
        },
        fieldHasText: { chat in
            switch BoardChatInputs.shared.fieldVisibility(chat) {
            case .empty: return false
            case .hasText: return true
            case .unknown: return BoardChatInputs.shared.hasUnsentInput(chat)
            }
        },
        insert: { BoardChatInputs.shared.insert($0, $1) },
        focus: { AgentTerminalRegistry.shared.controller(for: $0)?.focusTerminal() })

    /// Nur Namen, keine Pfade und kein Inhalt. Das Leerzeichen am Ende lässt gleich weiterschreiben.
    nonisolated static func text(_ files: [ChatFileShelf.Entry]) -> String {
        files.map { String(localized: "“\(TicketCopyText.flat(($0.path as NSString).lastPathComponent))”") }
            .joined(separator: ", ") + " "
    }

    func callAsFunction(_ files: [ChatFileShelf.Entry], chat: UUID, title: String) -> Outcome {
        guard !files.isEmpty else { return .refused(String(localized: "Nothing was added.")) }
        let name = BoardChatText.callName(title)
        if let refusal = refusal(chat) { return .refused(BoardChatInputRules.message(refusal, chatName: name)) }
        let lead = fieldHasText(chat) ? " " : ""
        guard insert(lead + Self.text(files), chat) else {
            return .refused(BoardChatInputRules.message(.notRunning, chatName: name))
        }
        return .inserted
    }
}
