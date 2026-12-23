import Foundation

/// „Im Chat nennen“ (WM8-184): Dateinamen ins Eingabefeld des eigenen Chats, nie mit Enter.
///
/// Derselbe Weg wie Diktat und „→ Jarvis“: `BoardChatInputs` prüft Rückfrage, Freigabe,
/// offene Ansicht, Start und Nutzungslimit, `LiveDictationChatWriter` schreibt einen
/// Einfüge-Block ohne Absenden. Hier kommen nur der Text und die Meldung dazu.
@MainActor struct ChatFileMention {
    enum Outcome: Equatable { case inserted, refused(String) }
    enum Block: Equatable {
        /// Dieselben Gründe wie bei „→ Jarvis“.
        case board(BoardChatInputRules.Refusal)
        /// Ein anderer Auftrag wird gerade zugestellt, sein Enter steht noch aus.
        case delivering
        /// Eine Auswahlliste nimmt gerade die Tasten.
        case menuOpen

        func message(chatName: String) -> String {
            switch self {
            case .board(let refusal): return BoardChatInputRules.message(refusal, chatName: chatName)
            case .delivering: return String(localized: "\(chatName) is just receiving another message. Nothing was added. Try again in a moment.")
            case .menuOpen: return String(localized: "A selection is open in \(chatName). Close it first. Nothing was added.")
            }
        }
    }

    var refusal: (UUID) -> Block?
    var fieldHasText: (UUID) -> Bool
    /// Schreibt ohne Enter. `false`, wenn nichts ankam.
    var insert: (String, UUID) -> Bool
    /// Tastatur ins Terminal des Chats, damit man den Satz gleich fertig schreibt.
    var focus: (UUID) -> Void = { _ in }

    static let live = make(
        inputs: .shared, controller: { AgentTerminalRegistry.shared.controller(for: $0) },
        status: { AgentSessionStatusCoordinator.shared.statusStore.status(for: $0) })

    /// `inputs` bringt die Regeln von „→ Jarvis“ mit, der Bildschirm des Terminals macht sie strenger.
    static func make(inputs: BoardChatInputs, controller: @escaping (UUID) -> AgentTerminalController?,
                     status: @escaping (UUID) -> AgentSessionRuntimeStatus?) -> ChatFileMention {
        ChatFileMention(
            refusal: { chat in
                if let refusal = BoardChatInputRules.refusal(state: inputs.chatState(chat), approvalPending: inputs.approvalPending(chat)) {
                    return .board(refusal)
                }
                return controller(chat)?.mentionBlock(status: status(chat))
            },
            fieldHasText: { chat in
                switch inputs.fieldVisibility(chat) {
                case .empty: return false
                case .hasText: return true
                case .unknown: return inputs.hasUnsentInput(chat)
                }
            },
            insert: { inputs.insert($0, $1) },
            focus: { controller($0)?.focusTerminal() })
    }

    /// Nur Namen, keine Pfade und kein Inhalt. Das Leerzeichen am Ende lässt gleich weiterschreiben.
    nonisolated static func text(_ files: [ChatFileShelf.Entry]) -> String {
        files.map { String(localized: "“\(TicketCopyText.flat(($0.path as NSString).lastPathComponent))”") }
            .joined(separator: ", ") + " "
    }

    func callAsFunction(_ files: [ChatFileShelf.Entry], chat: UUID, title: String) -> Outcome {
        guard !files.isEmpty else { return .refused(String(localized: "Nothing was added.")) }
        let name = BoardChatText.callName(title)
        if let refusal = refusal(chat) { return .refused(refusal.message(chatName: name)) }
        let lead = fieldHasText(chat) ? " " : ""
        guard insert(lead + Self.text(files), chat) else {
            return .refused(BoardChatInputRules.message(.notRunning, chatName: name))
        }
        return .inserted
    }
}

extension AgentTerminalController {
    /// Strenger als das Diktat, unmittelbar vor dem Einfügen gelesen: Das Diktat darf bewusst in eine
    /// erkannte Frage schreiben, Dateinamen nie. Der Bildschirm zählt auch, wenn der Status noch
    /// „arbeitet“ sagt. Einmal je Klick, nie in einem Body.
    func mentionBlock(status: AgentSessionRuntimeStatus?, now: Date = Date()) -> ChatFileMention.Block? {
        if Self.enterPending(for: sessionID, now: now) || Self.clearedForPaste(sessionID, now: now) { return .delivering }
        // Läge vermutlich noch ein abgebrochener Prompt im Feld, räumte `sendPrompt` es erst auf und fügte
        // 150 ms später ein. Bis dahin gälten diese Prüfungen nicht mehr: Ein Auftrag der Warteschlange
        // nähme die Namen mit. Ohne Aufräumen folgt das Einfügen auf die Prüfung ohne Pause.
        if Self.clearsBeforeSubmit(draft: composerDraft, profile: command.keyboardProfile, status: status) {
            return .board(.inputUncertain)
        }
        if controllerChoiceListOpen(status: status, at: now) { return .menuOpen }
        if codexApprovalOnScreen() { return .board(.awaitingInput) }
        // Codex' Feld liest die App nicht, seine Listen nennen unten aber die Tasten. agy prüft sich selbst.
        if command.keyboardProfile == .codexChat { return choiceListOnScreen() ? .menuOpen : nil }
        guard command.keyboardProfile == .claudeCodeChat else { return nil }
        let reading = composerFieldForSendCheck(now: now)
        if reading.dialogVisible { return .board(.awaitingInput) }
        if reading.openView != nil { return .board(.viewOpen) }
        if reading.redrawing { return .board(.inputUncertain) }
        return reading.field == nil && choiceListOnScreen() ? .menuOpen : nil
    }
}
