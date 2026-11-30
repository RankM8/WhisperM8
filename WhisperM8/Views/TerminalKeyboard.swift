import AppKit
import SwiftTerm

// Tastatur der Agent-Terminals: welche TUI im PTY läuft, wie macOS-Kürzel in
// Steuerzeichen übersetzt werden, und der Handler am Fenster. Aus
// AgentTerminalView.swift ausgelagert (Größengrenze).

/// Welche TUI laeuft im PTY? Bestimmt die Byte-Sequenzen, die wir fuer
/// bestimmte Combos schicken (insbesondere Shift+Enter).
///
/// - `claudeCodeChat` / `codexChat`: interaktive Chat-TUIs, die Multi-Line-
///   Input via Backslash-Continuation (`\<CR>`) akzeptieren.
/// - `claudeAgentsView`: `claude agents` Dashboard mit eigenem Input-Field
///   ohne Backslash-Konvention. Erwartet die moderne CSI-u-Sequenz fuer
///   Shift+Enter (`ESC [ 13 ; 2 u`, kitty keyboard protocol).
/// - `plainShell`: normales Terminal (Login-Shell, kein Agent). Die
///   Readline/ZLE-Mappings (Word-Kill, Word-Move, Zeilenanfang/-ende, Undo)
///   gelten weiter; TUI-Spezifika (Shift+Enter-Continuation, Alt+P =
///   Claude-Model-Switch) werden bewusst NICHT gemappt.
enum TerminalKeyboardProfile: Equatable {
    case claudeCodeChat
    case codexChat
    case claudeAgentsView
    case plainShell
    /// Googles `agy`: eigenes Eingabefeld, Shift+Enter als Ctrl+J
    /// (Zeilenumbruch laut agy-Doku), Einfügen immer in Klammern.
    case antigravityChat
}

/// Reine Übersetzungs-Logik von macOS-Tastenkombinationen in die TUI-üblichen
/// Control-Sequences, wie sie Claude Code, Codex CLI (beide Ink-basiert) und
/// Readline-Tools erwarten. Window-frei testbar.
///
/// **Mappings (siehe Plan-File):**
/// - `Option+Backspace` → `Ctrl+W` (`0x17`) — backward-kill-word
/// - `Command+Backspace` → `Ctrl+U` (`0x15`) — unix-line-discard
/// - `Command+Z` (ohne Shift) → `Ctrl+_` (`0x1f`) — readline-undo
/// - `Option+←` / `→` → `Esc+B` / `Esc+F` — Wort-Cursorbewegung
/// - `Command+←` / `→` (ohne Option) → `Ctrl+A` / `Ctrl+E` — Zeilenanfang / -ende
///   (`Command+Option+←` / `→` wird bewusst durchgereicht — der Agent-Chats-
///   Window-Monitor nutzt es für den Tab-Wechsel)
/// - `Shift+Enter` (Chat-Profile) → `\` + `CR` — Backslash-Continuation
/// - `Shift+Enter` (Agents-View) → `ESC [ 13 ; 2 u` — kitty/CSI-u
enum TerminalShortcut {
    /// Virtual-Key-Codes (NSEvent.keyCode) der relevanten Tasten.
    enum KeyCode {
        public static let z: UInt16 = 6
        public static let p: UInt16 = 35
        public static let returnKey: UInt16 = 36
        public static let delete: UInt16 = 51   // Backspace
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
    }

    /// Übersetzt eine Tastenkombination in Bytes für das Terminal.
    /// Liefert `nil`, wenn die Combo nicht abgefangen werden soll
    /// (Original-Event geht dann durch zur NSResponder-Pipeline).
    static func bytes(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?,
        profile: TerminalKeyboardProfile = .claudeCodeChat
    ) -> [UInt8]? {
        let hasOption = modifiers.contains(.option)
        let hasCommand = modifiers.contains(.command)
        let hasControl = modifiers.contains(.control)
        let hasShift = modifiers.contains(.shift)

        // Ctrl+- (bzw. Ctrl+_) → Readline-Undo (`Ctrl+_` = 0x1f).
        // SwiftTerm sendet Ctrl+_ nur, wenn `charactersIgnoringModifiers == "_"`.
        // Auf deutscher Tastatur liefert die Minus-Taste aber "-" und SwiftTerm
        // verwirft das Event komplett — Undo per Ctrl+- funktioniert dadurch nie.
        if hasControl && !hasCommand && !hasOption,
           let ch = characters,
           ch == "-" || ch == "_" {
            return [0x1f]
        }

        // Ctrl+Return in Claude-Chats: „Jetzt senden“ (`chat:sendNow`, Standard
        // auf ctrl+enter). Ohne Kitty-Protokoll käme nur CR an; deshalb die
        // gleichwertige Folge Ctrl+X Ctrl+S.
        if hasControl, !hasCommand, !hasOption, !hasShift, keyCode == KeyCode.returnKey,
           profile == .claudeCodeChat {
            return [0x18, 0x13]
        }

        // Cmd-Combos kollidieren mit Ctrl-Combos auf TUI-Ebene → wenn Control gehalten
        // wird, immer durchreichen (User will die Standard-Control-Sequence).
        guard !hasControl else { return nil }

        switch keyCode {
        case KeyCode.delete:
            if hasOption && !hasCommand { return [0x17] }   // Ctrl+W
            if hasCommand { return [0x15] }                  // Ctrl+U
        case KeyCode.leftArrow:
            if hasOption && !hasCommand { return [0x1b, 0x62] }  // Esc+B
            // Nur reines Cmd+← → Ctrl+A. Cmd+Option+← (Chrome) und Cmd+Shift+←
            // (Safari) bleiben frei für den Tab-Wechsel (Agent-Chats-Monitor).
            if hasCommand && !hasOption && !hasShift { return [0x01] }  // Ctrl+A
        case KeyCode.rightArrow:
            if hasOption && !hasCommand { return [0x1b, 0x66] }  // Esc+F
            // Nur reines Cmd+→ → Ctrl+E. Cmd+Option+→ (Chrome) und Cmd+Shift+→
            // (Safari) bleiben frei für den Tab-Wechsel (Agent-Chats-Monitor).
            if hasCommand && !hasOption && !hasShift { return [0x05] }  // Ctrl+E
        case KeyCode.z:
            // Cmd+Shift+Z (Redo) bewusst durchreichen — Readline kennt kein Redo.
            if hasCommand && !hasShift,
               characters?.lowercased() == "z" {
                return [0x1f]   // Ctrl+_ (Readline-undo)
            }
        case KeyCode.returnKey:
            // Shift+Enter braucht je nach TUI unterschiedliche Sequenzen.
            // Ohne Eingriff sendet SwiftTerm bei Enter und Shift+Enter
            // identisch nur `\r`.
            if hasShift && !hasOption && !hasCommand {
                switch profile {
                case .claudeCodeChat, .codexChat:
                    // Backslash-Continuation: Claude Code und Codex CLI
                    // akzeptieren `\<CR>` als Multi-Line-Input.
                    return [0x5c, 0x0d]
                case .claudeAgentsView:
                    // `claude agents` hat ein eigenes Input-Field ohne
                    // Backslash-Konvention. Es nutzt das kitty keyboard
                    // protocol (`/terminal-setup` aktiviert es automatisch
                    // bei Claude Code installs) und erwartet die CSI-u-
                    // Sequenz `ESC [ 13 ; 2 u` fuer Shift+Enter.
                    return [0x1b, 0x5b, 0x31, 0x33, 0x3b, 0x32, 0x75]
                case .plainShell:
                    // Normale Shell: Shift+Enter ist ein gewöhnliches Enter,
                    // keine Continuation-Konvention — Event durchreichen.
                    return nil
                case .antigravityChat:
                    // agy nimmt Shift+Enter oder Ctrl+J als Zeilenumbruch.
                    // Ctrl+J wirkt unabhängig davon, ob agy gerade das
                    // Kitty-Tastaturprotokoll eingeschaltet hat.
                    return [0x0a]
                }
            }
        case KeyCode.p:
            // Alt+P → `ESC p` (Meta-P), Claude Codes Model-Switch.
            // Ohne Mapping würde `optionAsMetaKey=false` das macOS-Sonderzeichen
            // `π` an die TUI schicken, statt der erwarteten Meta-Sequenz.
            // In der normalen Shell gibt es keinen Model-Switch — dort soll
            // Option+P das macOS-Sonderzeichen liefern (deutsches Layout).
            if hasOption && !hasCommand && !hasShift,
               profile != .plainShell, profile != .antigravityChat {
                return [0x1b, 0x70]
            }
        default:
            break
        }

        return nil
    }
}

/// Bindet `TerminalShortcut` an einen konkreten `LocalProcessTerminalView` an.
/// Verantwortlich für NSEvent-Monitor-Lifecycle, Window-/firstResponder-Gating
/// und das eigentliche Senden der Bytes ans Terminal.
///
/// Wird genutzt anstelle eines `keyDown`-Subclass-Overrides, weil SwiftTerms
/// `keyDown` zwar `public override`, aber nicht `open` ist — externes
/// Subclassing scheidet aus.
@MainActor
final class TerminalKeyboardShortcutHandler {
    private weak var terminalView: LocalProcessTerminalView?
    private let profile: TerminalKeyboardProfile
    private var monitor: Any?

    /// Wird bei jedem KeyDown gerufen, der an unsere Terminal-View geht
    /// (also wenn die View `firstResponder` ist) — unabhaengig davon, ob das
    /// Event von unserem Shortcut-Handler konsumiert oder von SwiftTerms
    /// Default-Pfad weiterverarbeitet wird. Dient als „User tut gerade was
    /// in der TUI"-Signal fuer externe Observer (z. B. den
    /// `ActiveBackgroundSessionTracker`, der dadurch sofort refreshen kann).
    var onAnyTerminalKeyDown: (() -> Void)?

    /// Wie `onAnyTerminalKeyDown`, aber mit dem Event — fuer die
    /// Entwurfs-Schaetzung des Controllers (`TerminalComposerDraftTracker`).
    var onTerminalKeyDownEvent: ((NSEvent) -> Void)?

    init(
        attachedTo terminalView: LocalProcessTerminalView,
        profile: TerminalKeyboardProfile
    ) {
        self.terminalView = terminalView
        self.profile = profile
        self.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    /// P6 S4: Expliziter Abbau — siehe TerminalScrollGuard.detach().
    func detach() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Liefert `nil` zurück, wenn das Event konsumiert wurde (Sequence wurde an die PTY geschickt),
    /// ansonsten das Original-Event für die normale NSResponder-Pipeline.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let terminal = terminalView,
              let window = terminal.window,
              event.window === window,
              window.firstResponder === terminal
        else {
            return event
        }

        // Listener feuert unabhaengig davon, ob unser Shortcut-Mapping greift —
        // SwiftTerm verarbeitet Standardtasten (Pfeil, Enter, Buchstabe) selbst,
        // wir wollen aber auch DIESE Aktionen als "User-Aktivitaet" wissen.
        onAnyTerminalKeyDown?()
        onTerminalKeyDownEvent?(event)

        guard let bytes = TerminalShortcut.bytes(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            characters: event.charactersIgnoringModifiers,
            profile: profile
        ) else {
            return event
        }

        terminal.send(bytes)
        return nil
    }
}
