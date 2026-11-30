import AppKit

/// Cmd+V der App (Diktat ins vordere Programm, Schnellaktion, Zwischenablage-
/// Verlauf) geht nie in einen Antigravity-Tab, der nicht sicher ruht
/// (WM8-142): Dort könnte ein Dialog offen sein, den agy nicht meldet. Ein
/// Cmd+V des Nutzers selbst läuft hier nicht durch.
@MainActor
enum AntigravityPasteGuard {
    struct Terminal {
        var view: NSView
        var sessionID: UUID
        var profile: TerminalKeyboardProfile
    }

    static func block(target: NSRunningApplication) -> DictationChatState? {
        // Andere Programme haben keine Chats von uns.
        guard target.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return nil }
        return block(
            responders: currentReceivers(), terminals: runningTerminals(),
            chatBlock: { AgentTerminalRegistry.shared.controller(for: $0)?.antigravityTextBlock() })
    }

    /// Unmittelbar vor dem Cmd+V der App: Bis es ankommt und gezeichnet ist,
    /// geht kein anderer Text der App in diese agy-Tabs.
    static func noteInsert(target: NSRunningApplication) {
        guard target.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return }
        for id in antigravityChats(responders: currentReceivers(), terminals: runningTerminals()) {
            AgentTerminalRegistry.shared.controller(for: id)?.noteAntigravityInsert(viaPasteKey: true)
        }
    }

    private static func currentReceivers() -> [NSResponder] {
        let app = NSApplication.shared
        return receivers(
            actionTarget: app.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil),
            keyResponder: app.keyWindow?.firstResponder,
            visibleResponders: { app.windows.filter(\.isVisible).compactMap(\.firstResponder) })
    }

    private static func runningTerminals() -> [Terminal] {
        AgentTerminalRegistry.shared.runningControllers.map {
            Terminal(view: $0.terminal, sessionID: $0.sessionID, profile: $0.command.keyboardProfile)
        }
    }

    /// Wer das Einfügen bekäme. Das sagt AppKit, nicht der Fokus: Nimmt im
    /// Fenster mit der Tastatur nichts `paste:` an (Statusliste, Popover), geht
    /// es an das Hauptfenster. Direkt nach dem Aktivieren kennt AppKit noch
    /// kein Ziel; dann zählt jedes sichtbare Fenster.
    static func receivers(
        actionTarget: Any?, keyResponder: NSResponder?, visibleResponders: () -> [NSResponder]
    ) -> [NSResponder] {
        // Textfelder nehmen den Text selbst, auch die Suche im Terminal.
        if actionTarget is NSText { return [] }
        let known = [actionTarget as? NSResponder, keyResponder].compactMap { $0 }
        return actionTarget == nil ? known + visibleResponders() : known
    }

    /// Ist ein Empfänger ein agy-Terminal (oder eine Ansicht darin), das gerade
    /// keinen Text annimmt?
    static func block(
        responders: [NSResponder], terminals: [Terminal], chatBlock: (UUID) -> DictationChatState?
    ) -> DictationChatState? {
        for id in antigravityChats(responders: responders, terminals: terminals) {
            if let blocked = chatBlock(id) { return blocked }
        }
        return nil
    }

    /// Die agy-Chats unter den Empfängern.
    static func antigravityChats(responders: [NSResponder], terminals: [Terminal]) -> [UUID] {
        responders.compactMap { $0 as? NSView }.flatMap { focused in
            terminals.filter { $0.profile == .antigravityChat && focused.isDescendant(of: $0.view) }.map(\.sessionID)
        }
    }

    /// Die übrigen Anhänge kamen nicht an (Ziel nicht mehr vorn oder nicht bereit).
    static var attachmentsMessage: String {
        String(localized: "Not all attachments were inserted, because the target changed or can't safely take input right now. The text is on the clipboard.")
    }

    static func dropMessage(for state: DictationChatState?) -> String {
        if case .fieldNotFree(let problem)? = state {
            return String(localized: "\(problem.message) The files weren't added.")
        }
        return String(localized: "The chat can't safely take input right now, so the files weren't added. Drop them again when it's idle.")
    }

    /// Ohne ⌘V-Tipp: Er führte in einen offenen Dialog.
    static var pillHint: String { String(localized: "On the clipboard · chat not ready") }

    /// Grund und Ausweg, wenn der Bildschirm ihn hergibt.
    static func message(for state: DictationChatState) -> String {
        guard case .fieldNotFree(let problem) = state else { return message }
        return String(localized: "\(problem.message) Nothing was inserted, the content is on the clipboard.")
    }

    static var message: String {
        String(localized: "The chat in front can't safely take input right now, so nothing was inserted. The content is on the clipboard.")
    }
}
