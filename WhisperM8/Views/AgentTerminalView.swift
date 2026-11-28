import AppKit
import SwiftTerm
import SwiftUI

/// `LocalProcessTerminalView`-Subklasse die den Bell-Sound abfaengt.
/// `scrollWheel` ist in SwiftTerm leider `public override` (nicht `open`) —
/// daher kann es nicht via Subclass abgefangen werden. Stattdessen nutzt
/// `TerminalScrollGuard` (siehe unten) einen NSEvent-Monitor.
///
/// **Scroll-Lock waehrend Streaming:** SwiftTerm's `Terminal.userScrolling`-
/// Flag entscheidet, ob neuer Output `yDisp` (Display-Top) auf `yBase`
/// (Cursor-Position) zurueckzieht. Das Flag wird aber NUR beim Scrollbar-Drag
/// gesetzt — beim Trackpad-Wheel-Scroll bleibt es false. Folge: liest der User
/// gerade aelteren Output, springt die View bei jeder neuen Zeile zurueck
/// nach unten. Wir machen das selber, indem wir die beiden Delegate-Pfade
/// trennen: `scrolled(source: Terminal, yDisp:)` feuert nur bei Output
/// (Terminal.scroll()), `scrolled(source: TerminalView, position:)` feuert
/// auch bei User-Wheel/Scrollbar. Daraus laesst sich rekonstruieren, wann
/// der User „weg vom Tail" gegangen ist, und wir korrigieren die
/// Output-getriebenen Spruenge zurueck zur User-Position.
final class QuietableTerminalView: LocalProcessTerminalView {
    /// The Agent Chats window is movable by its background because the titlebar
    /// is hidden. Terminal text selection must never fall through to that
    /// window-drag behavior.
    override var mouseDownCanMoveWindow: Bool { false }

    /// SwiftTerm legt den Scroller auf `.overlay` — und Overlay-Scroller
    /// blenden ihren Knob aus, sobald man kurz nicht scrollt. Übrig blieb die
    /// Rinne ohne Positionsanzeige. `.legacy` hält den Knob dauerhaft
    /// sichtbar, so wie es der User vom Terminal erwartet.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if scrollerStyle != .legacy {
            scrollerStyle = .legacy
        }
    }

    /// SwiftTerms Metal-GPU-Renderer — Opt-in, Default aus (Begründung in
    /// `AppPreferences.isAgentTerminalMetalRendererEnabled`: das Schriftbild
    /// leidet, der Gewinn ist unbelegt). Einmal pro Prozess gelesen —
    /// Umschalten erfordert App-Neustart.
    static let metalRendererOptIn = AppPreferences.shared.isAgentTerminalMetalRendererEnabled

    /// Aktivierung erst, wenn die View im Window hängt — in makeNSView ist
    /// der Container noch fensterlos und die MTKView hätte keine Surface.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard Self.metalRendererOptIn, window != nil, !isUsingMetalRenderer else { return }
        do {
            try setUseMetal(true)
            Logger.agentPerformance.info("terminal_metal_renderer_enabled")
        } catch {
            Logger.agentPerformance.warning("terminal_metal_renderer_failed error=\(error.localizedDescription, privacy: .public)")
        }
    }

    /// `true`, solange die Ansicht exakt am Buffer-Ende steht und neuer
    /// Output sichtbar bleiben soll. Faellt auf `false`, sobald der User
    /// hochscrollt; wird wieder `true`, sobald er ans Ende zurueckkehrt
    /// (knapp davor rastet ein Abwaerts-Scroll ein, `TerminalTailFollow`).
    private var isFollowingTail: Bool = true

    /// Zuletzt gesehene Display-Row — daraus die Scroll-Richtung fuers
    /// Einrasten. Auch Output-Scrolls aktualisieren sie.
    private var lastObservedYDisp: Int?

    /// Die Display-Row, an der der User stehen wollte, als er das Tail-
    /// Following verlassen hat. Nach jedem Output-getriggerten Scroll
    /// stellen wir sie wieder her.
    private var preservedYDisp: Int?

    /// Reentry-Guards: `scrollTo(row:)` ruft die TerminalView-Variante von
    /// `scrolled` rekursiv auf — wir wollen den Status dann NICHT als
    /// User-Scroll werten.
    private var isRestoringScroll: Bool = false
    private var isOutputScrollInFlight: Bool = false

    /// Größenänderung samt Umbruch des Puffers messen (WM8-101). Nur bei
    /// echter Änderung; ohne Detail-Stufe kostet das einen Vergleich.
    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size, PerfBudgets.terminalResize.isActive else {
            super.setFrameSize(newSize)
            return
        }
        PerfBudgets.terminalResize.withInterval {
            super.setFrameSize(newSize)
        }
    }

    override func bell(source: Terminal) {
        guard AppPreferences.shared.isTerminalBellEnabled,
              !AppPreferences.shared.agentAlertLevel.silencesNotifications else { return }
        super.bell(source: source)
    }

    // MARK: - Feed-Drosselung (Plan F11)

    /// Render-Priorität der Pane: nur `.focusedVisible` verarbeitet Bytes
    /// sofort; Hintergrund-Panes bündeln auf ~12,5 Hz (`TerminalFeedBatcher`).
    enum OutputPriority {
        case focusedVisible
        case backgroundVisible
    }

    /// Flush-Intervall der Hintergrund-Panes (~12,5 Hz)…
    private static let flushInterval: TimeInterval = 0.080
    /// …phasenversetzt auf einem 16-ms-Raster, damit acht Hintergrund-Panes
    /// nicht alle 80 ms gleichzeitig feuern.
    private lazy var flushPhaseOffset: TimeInterval =
        Double(abs(ObjectIdentifier(self).hashValue) % 5) * 0.016

    private lazy var feedBatcher = TerminalFeedBatcher(
        feed: { [weak self] bytes, batched in
            self?.feedDirect(bytes, batched: batched)
        },
        scheduleFlush: { [weak self] fire in
            let workItem = DispatchWorkItem(block: fire)
            let delay = Self.flushInterval + (self?.flushPhaseOffset ?? 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
            return { workItem.cancel() }
        }
    )

    private func feedDirect(_ bytes: ArraySlice<UInt8>, batched: Bool) {
        PerformanceCounters.shared.count(.terminalFeedFlush, bytes: bytes.count)
        if batched {
            // Misst Parser + Render-Scheduling eines gebündelten Flushes
            // (grid.streamingFrame, Budget 16,7 ms) — keine GPU-Zeit.
            let token = PerfBudgets.gridStreamingFrame.begin()
            super.dataReceived(slice: bytes)
            PerfBudgets.gridStreamingFrame.end(token)
            PerfSignposts.grid.emitEvent("grid.streaming.flush")
        } else {
            super.dataReceived(slice: bytes)
        }
    }

    /// Alle PTY-Bytes laufen durch den Batcher — im Fokus-Modus reicht er
    /// direkt durch (kein Verhaltensunterschied zu vorher).
    override func dataReceived(slice: ArraySlice<UInt8>) {
        assert(Thread.isMainThread)
        // Der heißeste Pfad der App: bei Firehose-Output tausende Aufrufe pro
        // Sekunde. Deshalb hier ausschließlich Zähler (~1 ns) und niemals ein
        // os_signpost (~686 ns) — siehe `PerfTier`. Das Verhältnis
        // Chunks-zu-Flushes zeigt, wie stark die Bündelung tatsächlich greift.
        PerformanceCounters.shared.count(.terminalFeedChunk, bytes: slice.count)
        feedBatcher.receive(slice)
        PerformanceCounters.shared.reportPending(bytes: feedBatcher.pendingByteCount)
    }

    /// Fokuswechsel im Grid: Hintergrund-Panes drosseln, die Fokus-Pane
    /// flusht ihren Rückstand sofort (Reihenfolge bleibt FIFO).
    func setOutputPriority(_ priority: OutputPriority) {
        feedBatcher.isThrottling = priority != .focusedVisible
    }

    /// Teardown: gepufferte Bytes nicht verlieren, solange die View lebt.
    func flushPendingOutput() {
        feedBatcher.flushPending()
    }

    /// Wird AUSSCHLIESSLICH vom Output-Pfad (`Terminal.scroll()`) gerufen —
    /// SwiftTerm hat fuer User-getriggerte Scrolls einen anderen Code-Pfad,
    /// der diese Variante nicht feuert. Damit ist hier garantiert: jedes
    /// Eintreffen bedeutet „neue Output-Zeile, yDisp wurde gerade auf yBase
    /// gezogen". Wenn der User vorher oben stand, korrigieren wir den
    /// Sprung sofort wieder zurueck.
    override func scrolled(source terminal: Terminal, yDisp: Int) {
        isOutputScrollInFlight = true
        super.scrolled(source: terminal, yDisp: yDisp)
        isOutputScrollInFlight = false

        // Alt-Buffer (TUI-Modus) hat keinen Scrollback — Auto-Follow ist
        // die einzige sinnvolle Option. Trackpad-Wheel-Events werden ueber
        // `TerminalScrollGuard` als XTerm-SGR-Bytes an die TUI weitergegeben.
        if terminal.isCurrentBufferAlternate {
            isFollowingTail = true
            preservedYDisp = nil
            return
        }

        guard !isFollowingTail,
              let preserved = preservedYDisp,
              preserved < yDisp,
              !isRestoringScroll
        else { return }

        // scrollTo(row:) feuert wieder die TerminalView-Variante; ohne den
        // Reentry-Guard wuerde sie dort die User-Position ueberschreiben.
        isRestoringScroll = true
        scrollTo(row: preserved, notifyAccessibility: false)
        isRestoringScroll = false
    }

    /// Feuert bei JEDEM Scroll (User UND Output). Wir filtern Output-
    /// Reentrys ueber die Flags und behandeln nur „echte" User-Aktionen
    /// (Trackpad-Wheel, Scrollbar-Drag, Page-Up/Down).
    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)

        let yDisp = getTerminal().getTopVisibleRow()
        let previousYDisp = lastObservedYDisp
        lastObservedYDisp = yDisp

        if isRestoringScroll || isOutputScrollInFlight { return }
        if getTerminal().isCurrentBufferAlternate {
            isFollowingTail = true
            preservedYDisp = nil
            return
        }

        let distance = TerminalTailFollow.distanceToTail(
            yDisp: yDisp, position: position, canScroll: canScroll
        )
        let movedDown = previousYDisp.map { yDisp > $0 } ?? false
        switch TerminalTailFollow.decide(distanceToTail: distance, movedDown: movedDown) {
        case .follow:
            isFollowingTail = true
            preservedYDisp = nil
        case .snapToTail:
            // Exakt ans Ende — erst dort beendet SwiftTerm `userScrolling`
            // und laesst den Viewport wieder mit dem Output mitlaufen.
            isRestoringScroll = true
            scrollTo(row: Int.max, notifyAccessibility: false)
            isRestoringScroll = false
            isFollowingTail = true
            preservedYDisp = nil
        case .detach:
            isFollowingTail = false
            preservedYDisp = yDisp
        }
    }
}

/// Faengt Mausrad-Events VOR der Dispatch zur SwiftTerm-View ab.
///
/// **Problem 1 — Propagation-Leak:** TUIs wie `claude agents` rendern im
/// Alternate-Screen-Buffer der per Definition keinen Scrollback hat.
/// SwiftTerm's Default-`scrollWheel` macht in Alt-Buffer-Mode zwar visuell
/// nichts, aber das Event kann in unerwartete SwiftUI/NSResponder-Stellen
/// propagieren (User berichtet: Trackpad-Scroll im `claude agents`-Chat
/// bewegt die Sidebar/Prompt-History).
///
/// **Problem 2 — Stuck im Viewport:** der User kann lange Claude-Antworten
/// nicht hochscrollen, weil Alt-Buffer = kein Scrollback.
///
/// **Strategie:**
/// 1. Wenn Terminal die scroll-Target-View ist UND wir im Alt-Buffer sind:
/// 2. Wir senden XTerm-SGR-Mouse-Wheel-Bytes ans PTY (Button 64/65) — das
///    folgt dem XTerm/iTerm-Standard fuer Wheel-Reporting. Apps wie Claude
///    Code / Ink koennen darauf reagieren (Scroll der eigenen Viewport).
/// 3. Wir verschlucken das Original-Event hart (return nil) — keine
///    Propagation zur Sidebar.
///
/// Im normalen Buffer (echter Scrollback): Event durchreichen damit
/// SwiftTerm's natuerliches Scrollen weiterhin funktioniert.
@MainActor
final class TerminalScrollGuard {
    private weak var terminalView: LocalProcessTerminalView?
    private var monitor: Any?
    /// Akkumulator fuer kontinuierliche Trackpad-Deltas — wir feuern erst
    /// einen SGR-Event pro "Schwelle", damit wir Claude nicht mit
    /// Mikro-Bytes ueberfluten.
    private var pendingDeltaY: CGFloat = 0
    private static let scrollThreshold: CGFloat = 1.0

    init(attachedTo terminalView: LocalProcessTerminalView) {
        self.terminalView = terminalView
        self.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    /// P6 S4: Expliziter Abbau — Controller beendeter Prozesse leben für den
    /// Scrollback weiter, ihre app-weiten Monitore sollen das nicht.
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

    /// Liefert `nil` zurueck, wenn das Event verschluckt wurde (Alt-Buffer-Mode).
    /// Sonst das Original-Event fuer den normalen Dispatch.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let terminal = terminalView,
              let window = terminal.window,
              event.window === window
        else {
            return event
        }

        // Nur greifen wenn das Terminal-View die scroll-Target-View ist —
        // sonst sollen Sidebar / Tab-Strip ihre eigene Scrolls bekommen.
        guard isEventTargetingTerminal(event: event, window: window, terminal: terminal) else {
            return event
        }

        // Alt-Buffer? Dann XTerm-SGR-Wheel-Bytes ans PTY senden und
        // Original-Event verschlucken.
        if terminal.getTerminal().isCurrentBufferAlternate {
            forwardWheelToTerminal(event: event, terminal: terminal)
            return nil
        }

        return event
    }

    /// Sendet XTerm-SGR-Mouse-Wheel-Sequenzen ans PTY. SwiftTerm's eigene
    /// Mouse-Reporting-Pipeline reagiert nur auf Click+Drag — Wheel ist
    /// nicht im Default-Pfad. Wir bauen die Bytes selbst:
    ///
    ///   `ESC [ < 64 ; col ; row M`  (Wheel Up, Press)
    ///   `ESC [ < 65 ; col ; row M`  (Wheel Down, Press)
    ///
    /// Spalte/Reihe sind 1-basiert. Wir nehmen die Cursor-Position als
    /// Approximation — Ink-TUIs ignorieren die Koordinaten ohnehin und
    /// nutzen nur den Button-Code.
    ///
    /// Wir akkumulieren Trackpad-Deltas und feuern erst bei Schwellen-
    /// Erreichen, damit das PTY nicht mit Mikro-Bytes ueberflutet wird.
    private func forwardWheelToTerminal(event: NSEvent, terminal: LocalProcessTerminalView) {
        // Trackpad liefert oft Sub-Linien-Deltas; mit `scrollingDeltaY` (Float)
        // statt `deltaY` (Int) bleiben wir praeziser.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 10
        guard delta != 0 else { return }

        pendingDeltaY += delta
        while abs(pendingDeltaY) >= Self.scrollThreshold {
            let direction: Int = pendingDeltaY > 0 ? 64 : 65
            sendWheelByte(button: direction, terminal: terminal)
            pendingDeltaY -= (pendingDeltaY > 0 ? Self.scrollThreshold : -Self.scrollThreshold)
        }
    }

    private func sendWheelByte(button: Int, terminal: LocalProcessTerminalView) {
        // 1-basierte Koordinaten — die meisten TUIs ignorieren sie bei Wheel.
        let col = 1
        let row = 1
        let press = "\u{1b}[<\(button);\(col);\(row)M"
        terminal.send(txt: press)
    }

    /// Wir laufen den Hit-Test im Window-Koordinaten-System um zu pruefen
    /// ob die scroll-Maus-Position innerhalb des Terminal-NSViews liegt.
    private func isEventTargetingTerminal(
        event: NSEvent,
        window: NSWindow,
        terminal: LocalProcessTerminalView
    ) -> Bool {
        let pointInWindow = event.locationInWindow
        guard let hitView = window.contentView?.hitTest(pointInWindow) else { return false }
        // hitView kann das Terminal direkt sein oder eine Subview davon
        // (z. B. SwiftTerm's CaretView). Wir checken die Parent-Hierarchie.
        var current: NSView? = hitView
        while let v = current {
            if v === terminal { return true }
            current = v.superview
        }
        return false
    }
}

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

@MainActor
final class AgentTerminalController: NSObject, ObservableObject, Identifiable, @preconcurrency LocalProcessTerminalViewDelegate {
    let id = UUID()
    let sessionID: UUID
    /// Control-Token dieses PTY-Laufs (für den Widerruf beim Ende; geht bei
    /// der Übergabe im Manifest mit).
    var issuedControlToken: String?
    /// Neustart ohne Chatverlust: abgelöste Leitung, bis `COMMIT` durch ist
    /// (`AgentTerminalController+Handover`). Solange gehört die Kopie der App.
    var handoverHandle: LocalProcess.HandoverHandle?
    /// Übergeben: der Prozess läuft beim Aufbewahrer weiter. Kein Ctrl+C,
    /// kein Ende melden, kein Token widerrufen.
    private(set) var isHandedOver = false
    /// Vom Aufbewahrer übernommen statt selbst gestartet. Eine Ansicht, die so
    /// einen Chat zeigt, hängt ihren Teil der Ende-Meldung an
    /// (`viewTerminationHandler`), weil sie ihn nicht selbst gestartet hat.
    private(set) var isAdopted = false
    /// Teil der Ende-Meldung, den die Ansicht braucht (Rückweg nach
    /// gescheitertem Andocken, Fehlertext, Auffrischen). Für übernommene Chats;
    /// gestartete Chats bekommen ihn beim Start über die Registry.
    var viewTerminationHandler: ((AgentChatTermination.Outcome) -> Void)?
    let terminal = QuietableTerminalView(frame: .zero)
    let command: AgentLaunchCommand
    private var keyboardShortcutHandler: TerminalKeyboardShortcutHandler?
    private var scrollGuard: TerminalScrollGuard?
    /// Finger-Bedienung am Touch-Display (`AgentTerminalController+Touch`).
    var touchGestures: TerminalTouchGestures?
    /// Ersetzt SwiftTerms internen `terminalDelegate`, um Link-Klicks abzufangen
    /// (siehe `AgentTerminalLinkInterceptor`). Stark gehalten, weil
    /// `terminalDelegate` `weak` ist.
    private var linkInterceptor: AgentTerminalLinkInterceptor?

    @Published private(set) var isRunning = false
    @Published private(set) var hasStarted = false
    @Published private(set) var exitCode: Int32?
    /// Startzeit des Prozesses — unterscheidet einen sofort gescheiterten
    /// `claude attach` von einem Agent, der nach langer Zeit endete.
    private(set) var startedAt: Date?
    /// Steht im Composer vielleicht ungesendeter Text? Schutz fuer
    /// `chats move-account --stop-and-resume`, das die TUI beendet.
    private(set) var composerDraft = TerminalComposerDraftTracker()
    /// Schutzregeln der Controller-Belegung (gerade gesendet, kein zweites
    /// Escape, frische Eingabe, Auswahl offen); AgentTerminalController+ControllerInput.
    var controllerMarks = ControllerTerminalMarks()

    /// Zuletzt abgeschickt, auf jedem Weg: Enter vom Controller oder von der
    /// Tastatur, Diktat mit Senden, `chats send`, Menü-Befehle.
    var lastSubmitAt: Date? { controllerMarks.lastSubmitAt(programmatic: composerDraft.lastProgrammaticSubmitAt) }

    var processID: Int32? {
        let pid = terminal.process.shellPid
        return pid > 0 ? pid : nil
    }

    /// Injiziert Text in die laufende TUI, als hätte der User ihn getippt —
    /// bewusst OHNE abschließendes Enter (wie beim Finder-Datei-Drop): der
    /// User sieht den Text im Composer und schickt ihn selbst ab. Genutzt
    /// vom Subagent-Report-Routing („Report → in Claude-Chat einfügen";
    /// Protokoll `PromptRoutableTerminal`).
    func sendUserText(_ text: String) {
        guard isRunning else { return }
        if command.keyboardProfile == .antigravityChat {
            if sendUserTextToAntigravity(text) { composerDraft.recordTextInserted() }
            return
        }
        terminal.send(txt: text)
        composerDraft.recordTextInserted()
    }

    /// Text wurde auf anderem Weg in die TUI gelegt (Datei-Drop).
    func noteComposerTextInserted() {
        composerDraft.recordTextInserted()
    }

    /// Übernahme nach dem Neustart: Das Manifest meldet einen Entwurf.
    func noteComposerDraftAdopted(insertedText: Bool,
                                  withheldDelivery: TerminalComposerDraftTracker.WithheldDelivery? = nil) {
        composerDraft.recordDraftAdopted(insertedText: insertedText, withheldDelivery: withheldDelivery)
    }

    /// Enter eines Auftrags zurückgehalten; `claimWithheldDelivery` sagt, wem er gehört (WM8-123).
    func noteDeliveryWithheld(text: String) { composerDraft.recordDeliveryWithheld(text: text) }
    @discardableResult
    func claimWithheldDelivery(queuedPromptID: UUID?) -> Bool {
        composerDraft.claimWithheldDelivery(queuedPromptID: queuedPromptID)
    }
    func takeSubmittedWithheldQueueID() -> UUID? { composerDraft.takeSubmittedWithheldQueueID() }
    func noteSubmitStayedInField(queuedPromptID: UUID) { composerDraft.recordSubmitStayedInField(queuedPromptID: queuedPromptID) }

    /// Sendet einen Prompt über den Control-Socket (`whisperm8 chats send`) in
    /// die laufende TUI — im Gegensatz zu `sendUserText` mit **Bracketed
    /// Paste** und optionalem Auto-Submit.
    ///
    /// Warum Bracketed Paste Pflicht ist: Claude/Codex-TUIs deuten in
    /// bracketed-Paste-Modus eingebettete Newlines NICHT als Submit. Ohne den
    /// `ESC[200~ … ESC[201~`-Wrap würde jede Zeile eines mehrzeiligen Prompts
    /// sofort abgeschickt. Der Wrap garantiert: ein Block, ein Submit.
    ///
    /// `submit == true`: Return wird NACH einem kurzen Delay gesendet (die TUI
    /// braucht einen Moment, um den Paste zu verarbeiten — dasselbe Muster wie
    /// die 1,0-s-Grace im `AgentPromptRoutingService`).
    ///
    /// - Returns: `true`, wenn vorher ein zurückgelegter Prompt aus dem
    ///   Eingabefeld geräumt wurde (für die Antwort an den Absender).
    @discardableResult
    func sendPrompt(_ text: String, submit: Bool) -> Bool {
        guard isRunning else { return false }
        controllerMarks.choiceListClosed()   // Text ersetzt jede Auswahl des Menüs
        // Nach einem Abbruch oder Rewind steht vermutlich ein alter Prompt im
        // Composer (`TerminalComposerDraftTracker.mayHoldRestoredPrompt`):
        // erst mit Ctrl+C leeren, sonst hängt der neue Prompt daran und der
        // abgebrochene Auftrag liefe mit. Einen eigenen Entwurf des Users
        // fängt vorher `PromptDeliveryGate` ab. Kurz warten, bis die TUI das
        // Leeren verarbeitet hat.
        // Auch bei `--no-submit`: sonst stünde der neue Text hinter dem alten
        // Rückleger, und ein Enter des Users schickte beide ab (Review R3).
        if Self.clearsBeforeSubmit(
            draft: composerDraft,
            profile: command.keyboardProfile,
            status: AgentSessionStatusCoordinator.shared.statusStore.status(for: sessionID)
        ) {
            sendComposerClear()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.pastePrompt(text, submit: submit)
            }
            return true
        }
        pastePrompt(text, submit: submit)
        return false
    }

    /// Pur: Leeren nur bei Claude-Chats im Ruhezustand. Bei offener Rückfrage
    /// oder Freigabe (`awaitingInput`, für `chats send` erlaubt) ginge das
    /// Ctrl+C als Abbruch in den Dialog; ob Codex nach ESC etwas zurücklegt,
    /// ist ungeprüft — dort nie.
    nonisolated static func clearsBeforeSubmit(
        draft: TerminalComposerDraftTracker,
        profile: TerminalKeyboardProfile,
        status: AgentSessionRuntimeStatus?
    ) -> Bool {
        draft.shouldClearBeforeSubmit && profile == .claudeCodeChat && status == .idle
    }

    private func pastePrompt(_ text: String, submit: Bool) {
        guard isRunning else { return }
        // Bereinigt: ein eingebettetes ESC[201~ beendete sonst den Paste-Block (LR-CLI-001).
        // Klammern nur, wo das Programm sie angefordert hat (WM8-47).
        terminal.send(txt: TerminalPasteSanitizer.payload(
            text, profile: command.keyboardProfile,
            bracketedPasteMode: terminal.getTerminal().bracketedPasteMode))
        guard submit else {
            composerDraft.recordTextInserted()
            return
        }
        composerDraft.recordSubmitted(programmaticAt: Date())
        bookSubmittedWithheldDelivery()
        // Return 80 ms später, damit die TUI den Paste-Block verarbeitet hat; bei
        // Claude erst, wenn der Text im Feld steht (Bildpfade, WM8-119). Davor
        // neu prüfen: keine Freigabe aufgegangen (WM8-75).
        scheduleDelayedEnter(statusAtPaste: statusForDelayedEnter, questionAtPaste: questionOpenForDelayedEnter,
                             text: text)
    }

    /// Sendet ein einzelnes ESC an die laufende TUI — Claude/Codex-Abbruch des
    /// aktuellen Turns (`whisperm8 chats interrupt`). Kein generisches
    /// send-keys: bewusst nur dieses eine Signal.
    func sendInterrupt() {
        guard isRunning else { return }
        terminal.send([0x1B])
    }

    /// Schickt eine einzelne Taste an die TUI (Controller-Bedienung). Der
    /// Entwurfs-Tracker und der Abbruch-Verdacht bekommen dieselbe Meldung wie
    /// bei einem echten Tastendruck — diese Taste läuft an den Monitoren vorbei.
    /// - Returns: `false`, wenn kein Prozess läuft.
    @discardableResult
    func sendKey(_ key: TerminalControlKey, now: Date = Date()) -> Bool {
        guard isRunning else { return false }
        let status = AgentSessionStatusCoordinator.shared.statusStore.status(for: sessionID)
        guard controllerAllows(key, status: status, now: now) else { return false }
        // agy: unmittelbar vor der Taste agys Statuszeile (WM8-142, Paket 3).
        guard Self.antigravityKeyAllowed(key, profile: command.keyboardProfile, acceptsInput: {
            AgentSessionStatusCoordinator.shared.antigravityAcceptsInput(self.sessionID)
        }) else { return false }
        let isClaude = command.keyboardProfile == .claudeCodeChat
        let reportsInterrupt = isClaude || command.keyboardProfile == .antigravityChat
        if key == .escape, reportsInterrupt, composerDraft.countsAsInterrupt(status: status, now: now) {
            AgentSessionStatusCoordinator.shared.suspectTurnAborted(sessionID)
        }
        composerDraft.recordTerminalKey(
            keyCode: key.keyCode, modifiers: key.modifiers, status: status,
            restoresPromptOnInterrupt: isClaude, now: now)
        // In einer Rückfrage bestätigt Enter die Auswahl, nicht das Eingabefeld —
        // ein Entwurf dort bleibt stehen und darf nicht als gesendet gelten.
        if key == .enter || key == .sendNow, status != .awaitingInput { composerDraft.recordSubmitted(programmaticAt: now) }
        bookSubmittedWithheldDelivery()
        // ↑ holt im Feld den letzten Prompt zurück (Review 12.11.2026): Ein
        // „Weiter“ oder `chats send` darf sich nicht daran hängen.
        if key == .up, status != .awaitingInput, !controllerChoiceListOpen(status: status, at: now) {
            // Codex: vorher am Bildschirm ablesen, ob das Feld leer ist (nur
            // hier im Ereignis-Pfad, höchstens 12 Zeilen).
            let field = isClaude ? nil : controllerScreenSnapshot()?.promptField
            let empty: Bool? = field.flatMap { $0.isEmpty ? true : ($0.hasText ? false : nil) }
            composerDraft.recordHistoryRecall(isClaude: isClaude, fieldVisiblyEmpty: empty)
        }
        if key == .right, isClaude, status != .awaitingInput, !controllerChoiceListOpen(status: status, at: now) {
            composerDraft.recordSuggestionAccepted()
        }
        noteControllerKey(key, status: status, now: now)
        terminal.send(key.bytes(applicationCursor: terminal.getTerminal().applicationCursor))
        return true
    }

    /// Das Eingabefeld wurde geleert (R3 halten am Controller).
    func noteComposerCleared() {
        composerDraft.recordSubmitted()
    }

    /// Scrollt den Verlauf um `lines` Zeilen (positiv = nach unten). Im
    /// Alternate-Puffer gibt es keinen Scrollback; dort bekommt die TUI
    /// Mausrad-Ereignisse, wie beim Trackpad (`TerminalScrollGuard`).
    func scrollHistory(lines: Int) {
        guard lines != 0 else { return }
        if terminal.getTerminal().isCurrentBufferAlternate {
            guard isRunning else { return }
            let sequence = TerminalScrollStep.wheelSequence(up: lines < 0)
            for _ in 0..<min(abs(lines), 30) { terminal.send(txt: sequence) }
        } else if lines < 0 {
            terminal.scrollUp(lines: -lines)
        } else {
            terminal.scrollDown(lines: lines)
        }
    }

    /// Ein Turn hat begonnen: ein getippter Entwurf gilt als abgeschickt
    /// (LR-CLI-002). Von der App eingefügter Text bleibt stehen — der Chat kann
    /// den Turn von selbst begonnen haben (WM8-121).
    func noteTurnStarted() {
        composerDraft.recordSubmittedByTurnStart()
    }

    /// `chats interrupt` hat ein ESC geschickt. Zählt als Abbruch, wenn der
    /// Chat arbeitet oder gerade erst programmatisch abgeschickt wurde — dann
    /// legt die CLI den Prompt in den Composer zurück (siehe `sendPrompt`).
    func noteInterruptSent(status: AgentSessionRuntimeStatus?) {
        guard command.keyboardProfile == .claudeCodeChat else { return }
        composerDraft.recordInterruptSignal(status: status, now: Date())
    }

    /// `chats interrupt --clear-input`: 400 ms nach dem ESC ein Ctrl+C, das den
    /// zurückgelegten Prompt leert (Vorfall 2026-08-17). Hat bis dahin ein
    /// `send`, die Queue oder ein anderes Leeren ins Feld geschrieben, fällt
    /// es aus: Es träfe sonst den neuen Auftrag oder wäre der zweite Ctrl+C-
    /// Druck in ein leeres Feld — dann beendet sich Claude (Review R1).
    func clearComposerAfterInterrupt() {
        let writes = composerDraft.programmaticWrites
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isRunning else { return }
            guard self.composerDraft.deferredClearIsSafe(sinceWrites: writes) else {
                Logger.agentStore.notice(
                    "composer_clear_skipped session=\(self.sessionID.uuidString, privacy: .public) reason=written_meanwhile")
                return
            }
            self.sendComposerClear()
        }
    }

    /// Nur das Enter für einen Text, der schon im Eingabefeld steht
    /// (`chats submit`, WM8-100). Prüfungen macht der Aufrufer.
    func submitComposer() {
        guard isRunning else { return }
        terminal.send([0x0D])
        composerDraft.recordSubmitted(programmaticAt: Date())
        bookSubmittedWithheldDelivery()
    }

    /// Sendet ein einzelnes Ctrl+C — leert in Claude Code den NICHT-leeren
    /// Composer (`chats interrupt --clear-input`: die CLI legt nach einem
    /// ESC-Abbruch den Prompt des abgebrochenen Turns dorthin zurück). Bei
    /// leerem Composer zeigt die TUI nur den harmlosen Exit-Hinweis. Wie
    /// `sendInterrupt` bewusst genau EIN Signal, kein generisches send-keys.
    func sendComposerClear() {
        guard isRunning else { return }
        terminal.send([0x03])
        composerDraft.recordSubmitted()
    }

    /// Wird gefeuert, wenn der Subprocess den Terminal-Titel per
    /// Escape-Sequenz setzt (OSC 0/2 — Shells melden so laufendes Kommando
    /// bzw. cwd). Genutzt von `.terminal`-Tabs für den Live-Tab-Titel;
    /// Agent-Tabs ignorieren das (Auto-Namer ist dort die Titelquelle).
    /// Dedupliziert: identische Folge-Titel feuern nicht erneut.
    var onTitleChanged: ((String) -> Void)?
    private var lastReportedTitle: String?

    private var onLaunched: () -> Void
    private var onTerminated: (Int32?) -> Void
    private var themeObserver: NSObjectProtocol?

    init(
        sessionID: UUID,
        command: AgentLaunchCommand,
        onLaunched: @escaping () -> Void,
        onTerminated: @escaping (Int32?) -> Void
    ) {
        self.sessionID = sessionID
        self.command = command
        self.onLaunched = onLaunched
        self.onTerminated = onTerminated
        super.init()
        terminal.processDelegate = self

        // SwiftTerm reicht `requestOpenLink` NICHT an den processDelegate
        // weiter. Der Proxy fängt es ab — und blockt zusätzlich das Lesen der
        // Zwischenablage per OSC 52. Beide Gründe stehen in
        // `AgentTerminalLinkInterceptor`; der zweite ist der bleibende.
        let interceptor = AgentTerminalLinkInterceptor(base: terminal) { [weak self] link, params in
            self?.handleOpenLink(link: link, params: params)
        }
        terminal.terminalDelegate = interceptor
        linkInterceptor = interceptor
        // Wieder unten: wartende Meldungen gleich neu versuchen (WM8-123).
        interceptor.onScrolled = { [weak self] position in
            guard let self, position >= 1 else { return }
            AgentPromptQueueDelivery.shared.noteReturnedToBottom(self.sessionID)
        }

        // Initial-Theme an die aktuelle ColorScheme koppeln. Wird bei jedem
        // macOS-Erscheinungsbild-Wechsel oder User-Override-Toggle aktualisiert.
        applyTheme(for: ThemeManager.shared.resolvedColorScheme)
        themeObserver = NotificationCenter.default.addObserver(
            forName: AgentTerminalController.themeDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let scheme = notification.userInfo?["scheme"] as? ColorScheme else { return }
            Task { @MainActor [weak self] in
                self?.applyTheme(for: scheme)
            }
        }

        // Option-Taste NICHT als Meta-Modifikator behandeln, sonst schluckt
        // SwiftTerm die deutschen Sonderzeichen (Option+L=@, Option+8={, …).
        terminal.optionAsMetaKey = false

        // macOS-Edit-Shortcuts (Option/Command+Backspace, Word-Move, Undo) in
        // Claude-Code-/Codex-/Readline-kompatible Control-Sequences übersetzen.
        // Profil aus dem Launch-Command — bestimmt z. B. ob Shift+Enter als
        // Backslash-Continuation (Chat-TUIs) oder als CSI-u (`claude agents`)
        // an die TUI geht.
        keyboardShortcutHandler = TerminalKeyboardShortcutHandler(
            attachedTo: terminal,
            profile: command.keyboardProfile
        )
        keyboardShortcutHandler?.onTerminalKeyDownEvent = { [weak self] event in
            guard let self else { return }
            self.touchGestures?.stopMomentum()
            // Entwurf, Abbruch (ESC/Ctrl+C) und Rewind schätzen — Regeln und
            // Begründung in `TerminalComposerDraftTracker.recordTerminalKey`.
            self.composerDraft.recordTerminalKey(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                status: AgentSessionStatusCoordinator.shared.statusStore.status(for: self.sessionID),
                restoresPromptOnInterrupt: self.command.keyboardProfile == .claudeCodeChat,
                now: Date())
            self.bookSubmittedWithheldDelivery()
            self.noteKeyboardKeyForController(event)
        }

        // Scroll-Guard: blockt Trackpad-Scrolls in Alt-Buffer-Mode (z. B.
        // `claude agents` TUI) damit das Event nicht in die SwiftUI-Sidebar
        // bzw. Tab-Strip propagiert, und forwardet sie als XTerm-SGR-Wheel-
        // Bytes an die TUI. Im normalen Buffer (echter Scrollback) bleibt
        // das Default-Scroll von SwiftTerm aktiv.
        scrollGuard = TerminalScrollGuard(attachedTo: terminal)
        installTouchGestures()
    }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
    }

    /// Wird vom Caller aufgerufen, wenn die externe Session-ID (Claude
    /// conversation UUID / Codex rollout id) waehrend der Laufzeit gebunden
    /// oder umgebunden wird. Aktuell ein No-op — wir speichern die ID nur
    /// im Store, die Transcript-Ansicht liest sie von dort.
    func updateExternalSessionID(_ id: String?) {
        _ = id
    }

    /// Wechselt Terminal-Background + Foreground + 16-Color-ANSI-Palette zur
    /// Laufzeit, ohne den Subprocess neu zu starten. Claude Code / Codex CLI
    /// emittieren ANSI-Color-Indizes (z. B. `ESC[31m` für Rot) — der
    /// tatsächliche RGB-Wert kommt aus `installColors`, daher reicht ein
    /// In-Process-Palette-Swap.
    func applyTheme(for scheme: ColorScheme) {
        let palette = AgentTerminalPalette.palette(for: scheme)
        terminal.nativeBackgroundColor = palette.background
        terminal.nativeForegroundColor = palette.foreground
        terminal.layer?.backgroundColor = palette.background.cgColor
        terminal.installColors(palette.ansi16)
        terminal.needsDisplay = true
    }

    /// Broadcast vom `ThemeManager`, wenn sich das resolved Color-Scheme
    /// ändert (System-Wechsel oder User-Override).
    static let themeDidChangeNotification = Notification.Name("AgentTerminalController.themeDidChange")

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        isRunning = true
        startedAt = Date()
        // Korrigierter PATH (siehe LoginShellEnvironment) verhindert, dass
        // Claude/Codex in einem Subprocess landen, der `git`, `npm`, `mise`-shims
        // nicht findet, weil macOS' launchd uns mit minimalem ENV gestartet hat.
        // Command-Overrides (z. B. CLAUDE_CONFIG_DIR fuer Account-Profile)
        // gewinnen gegen gleichnamige Basis-Eintraege.
        var environment = LoginShellEnvironment.shared.terminalEnvironmentArray()
        if !command.environmentOverrides.isEmpty {
            let overrideKeys = Set(command.environmentOverrides.keys)
            environment.removeAll { entry in
                overrideKeys.contains(String(entry.prefix(while: { $0 != "=" })))
            }
            environment.append(contentsOf: command.environmentOverrides.map { "\($0.key)=\($0.value)" })
        }
        if !command.environmentRemovals.isEmpty {
            environment.removeAll { entry in
                command.environmentRemovals.contains(
                    String(entry.prefix(while: { $0 != "=" }))
                )
            }
        }
        // Identität für `whisperm8 chats`: die Session weiß, WER fragt, wenn
        // sie aus dem Chat heraus die CLI aufruft (Selbst-Send-Schutz,
        // „(du)"-Markierung, Audit). Das Token beweist dem Control-Server, dass
        // der Aufruf wirklich aus dieser PTY stammt. Beide gewinnen gegen
        // etwaige gleichnamige Basis-/Override-Einträge (zuletzt gewinnt).
        let token = AgentSessionTokenRegistry.shared.issueToken(for: sessionID)
        issuedControlToken = token
        environment.removeAll { entry in
            entry.hasPrefix("WHISPERM8_SESSION_ID=") || entry.hasPrefix("WHISPERM8_SESSION_TOKEN=")
        }
        environment.append("WHISPERM8_SESSION_ID=\(sessionID.uuidString)")
        environment.append("WHISPERM8_SESSION_TOKEN=\(token)")
        terminal.startProcess(
            executable: command.executablePath,
            args: command.arguments,
            environment: environment,
            currentDirectory: command.workingDirectory
        )
        if let pid = processID {
            AgentSessionTokenRegistry.shared.bindProcess(sessionID: sessionID, pid: pid, isAttach: command.isClaudeAttach)
        }
        onLaunched()
    }

    func terminate() {
        // Graceful Claude/Codex-Quit: zwei Ctrl+C senden + kurze Wartezeit,
        // damit die TUI ihre eigene Exit-Routine durchlaeuft (Resume-Hinweis,
        // letzter JSONL-Flush) bevor wir den Subprocess hart killen.
        // Ein `claude attach`-Client wird ohne Ctrl+C beendet — der Worker
        // beim Daemon laeuft weiter (Tab schliessen ≠ Agent stoppen).
        if isRunning, command.sendsInterruptOnStop {
            // agy: Während der Arbeit bricht das erste Ctrl+C nur den Turn ab,
            // das zweite beendet dann nicht (gemessen). Deshalb erst Esc
            // (Abbruch), dann zweimal Ctrl+C im Leerlauf (sauberes Ende).
            for step in Self.stopSequence(profile: command.keyboardProfile) {
                switch step {
                case .bytes(let bytes): terminal.send(bytes)
                case .wait(let microseconds): usleep(microseconds)
                }
            }
        }
        terminateAfterInterrupt()
    }

    /// Zweiter Teil von `terminate()` — für das gemeinsame Anhalten mehrerer
    /// Chats (`AgentTerminalRegistry.terminate(sessionIDs:)`), das die
    /// Ctrl+C-Wartezeit einmal für alle zahlt statt einmal pro Chat.
    func terminateAfterInterrupt() {
        // Gepufferte PTY-Bytes (Feed-Drosselung) VOR dem Terminieren
        // verarbeiten — sonst könnten die letzten ≤80 ms Output einer
        // gedrosselten Hintergrund-Pane verloren gehen (Review-Finding:
        // „nie Byte-Verlust" hatte am Teardown eine Lücke).
        terminal.flushPendingOutput()
        // Nur ein noch laufender Prozess braucht das Abholen — nach einem
        // natürlichen Ende hat SwiftTerm schon `waitpid` gerufen, und
        // `shellPid` bleibt gesetzt (wiederverwendete PID wäre fremd).
        let pid = isRunning ? processID : nil
        // Vor dem SIGTERM vermerken: Ein Neustart des Tabs startet sofort neu,
        // während dieser Prozess noch ausläuft — die Doppelstart-Sperre im
        // Builder nimmt ihn deshalb aus (`ClaudeSessionRunningGuard`).
        if let pid { ProcessTerminationLedger.shared.noteTerminating(pid: pid, localID: sessionID) }
        // Terminal-Stand JETZT sichern — nach dem Flush steht der komplette
        // Exit-Output (inkl. `claude --resume …`-Hinweis) im Normal-Buffer,
        // und die Registry entfernt den Controller direkt nach terminate().
        terminal.terminate()
        // SwiftTerm ruft nach terminate() kein waitpid mehr — ohne Abholen
        // bliebe der Prozess bis zum App-Ende ein Zombie.
        if let pid { ChildProcessReaper.reap(pid: pid) }
        isRunning = false
        releaseEventMonitors()
    }

    /// Übernommener Chat (Neustart ohne Chatverlust): gilt als gestartet und
    /// laufend, ohne `forkpty`. Token und Startzeit kommen aus dem Manifest.
    func markAdopted(token: String?, startedAt: Date?) {
        isAdopted = true
        hasStarted = true
        isRunning = true
        self.startedAt = startedAt ?? Date()
        issuedControlToken = token
    }

    /// Chat endete in der Lücke: Bild ist da, der Prozess nicht mehr.
    func markEndedInGap(exitCode: Int32?) {
        hasStarted = true
        isRunning = false
        self.exitCode = exitCode
        releaseEventMonitors()
    }

    /// Nach `COMMIT`: Der Aufbewahrer hält den Chat. Die eigene Kopie der
    /// Leitung schließen, ohne Signal; der Controller gilt als nicht mehr
    /// laufend, damit der Quit-Pfad ihm kein Ctrl+C schickt.
    func completeHandover() {
        guard let handle = handoverHandle else { return }
        handoverHandle = nil
        Darwin.close(handle.fileDescriptor)
        isHandedOver = true
        isRunning = false
        releaseEventMonitors()
    }

    /// App-Quit-Pfad (Registry): Ctrl+C ans PTY, damit die TUI ihre eigene
    /// Exit-Routine faehrt (Resume-Hinweis, JSONL-Flush). Die Wartezeiten
    /// liegen bewusst in der Registry — EINE gemeinsame Pause fuer alle
    /// Chats statt 260 ms pro Chat wie im Einzel-terminate().
    func sendInterruptForAppQuit() {
        guard isRunning, command.sendsInterruptOnStop else { return }
        terminal.send([0x03])
    }

    /// App-Quit-Pfad (Registry): letzten gepufferten Output verarbeiten und
    /// den Terminal-Stand sichern. Idempotent — falls die TUI auf das Ctrl+C
    /// schon selbst beendet hat, hat processTerminated bereits gesichert.
    func captureSnapshotForAppQuit() {
        terminal.flushPendingOutput()
    }

    /// P6 S4: Die app-weiten NSEvent-Monitore (Keyboard-Shortcuts +
    /// Scroll-Guard) werden beim Prozess-Ende abgebaut. Der Controller lebt
    /// fuer den Scrollback weiter — aber ein totes PTY braucht weder
    /// Shortcut-Mapping noch Alt-Buffer-Scroll-Forwarding, und vorher lief
    /// jedes Event der App durch die Monitore ALLER jemals beendeten Tabs.
    private func releaseEventMonitors() {
        keyboardShortcutHandler?.detach()
        keyboardShortcutHandler = nil
        scrollGuard?.detach()
        scrollGuard = nil
    }

    /// Setzt einen Listener auf jeden User-Tastendruck, der an die Terminal-
    /// View geht. Wird vom `AgentChatsView` fuer `.agentView`-TUI-Tabs
    /// benutzt, um den `ActiveBackgroundSessionTracker` sofort zu
    /// "nudgen", wenn der User in der TUI navigiert/attached — statt nur
    /// alle paar Sekunden zu pollen. `nil` setzen entfernt den Listener.
    func setUserKeystrokeListener(_ closure: (() -> Void)?) {
        keyboardShortcutHandler?.onAnyTerminalKeyDown = closure
    }

    /// Macht die `LocalProcessTerminalView` zum Window-`firstResponder`, sodass
    /// Tasteneingaben direkt im PTY landen statt z. B. im Sidebar-Filter-Feld
    /// hängen zu bleiben. Async-dispatch, damit der Aufruf nach dem aktuellen
    /// SwiftUI-Render-Cycle ausgeführt wird — sonst kann das Terminal-NSView
    /// noch gar nicht in der Window-Hierarchie sein, und `makeFirstResponder`
    /// greift ins Leere.
    func focusTerminal() {
        let sessionID = sessionID
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let window = self.terminal.window else {
                // perf.grid: Ziel nicht anwendbar — Messung verwerfen statt
                // in den Timeout zu laufen (no-op ohne laufende Messung
                // bzw. für ein anderes als das aktuelle Ziel).
                GridPerformanceTracker.shared.abortFocusSwitch(sessionID: sessionID)
                return
            }
            // FIFO-Garantie der Feed-Drosselung: den Rückstand VOR dem
            // Tastaturfokus verarbeiten, damit der User den echten Stand
            // sieht (deckt auch Fokuspfade ab, die nicht über
            // setOutputPriority laufen — z. B. den Finder-Drop).
            terminal.flushPendingOutput()
            if window.makeFirstResponder(self.terminal) {
                // perf.grid: Fokuswechsel-Messung abschließen (no-op
                // außerhalb einer laufenden Grid-Messung).
                GridPerformanceTracker.shared.focusApplied(sessionID: sessionID)
            } else {
                GridPerformanceTracker.shared.abortFocusSwitch(sessionID: sessionID)
            }
        }
    }

    /// Feed-Drosselung der Pane (Grid-Fokusmodell, Plan F11): Hintergrund-
    /// Panes bündeln PTY-Bytes auf ~12,5 Hz, die Fokus-Pane verarbeitet
    /// sofort (Umschalten flusht den Rückstand FIFO-treu).
    func setOutputPriority(_ priority: QuietableTerminalView.OutputPriority) {
        terminal.setOutputPriority(priority)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastReportedTitle else { return }
        lastReportedTitle = trimmed
        onTitleChanged?(trimmed)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    /// Behandelt einen Link-/Pfad-Klick aus dem Terminal (geroutet über den
    /// `AgentTerminalLinkInterceptor`, weil SwiftTerm `requestOpenLink` nicht an
    /// den `processDelegate` weiterreicht). Statt SwiftTerms `URL(string:) +
    /// NSWorkspace.open`-Default (das bei Dateipfaden mit `-50` scheitert) routen
    /// wir sauber über den `TerminalLinkResolver`: Web→Browser,
    /// Code/Markdown→PhpStorm, sonstige Datei→Standard-App, Ordner→Finder,
    /// fehlend→klare Meldung, Linear→Board/Linear-App. **Cmd+Alt** zeigt das Ziel
    /// nur im Finder (Linear-Links: direkt in die Linear-App).
    func handleOpenLink(link: String, params: [String: String]) {
        let revealInFinder = NSEvent.modifierFlags.contains(.option)
        let action = TerminalLinkResolver.resolve(
            link: link,
            workingDirectory: command.workingDirectory,
            revealInFinder: revealInFinder,
            fileStatus: { path in
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                return TerminalLinkResolver.FileStatus(exists: exists, isDirectory: isDir.boolValue)
            }
        )
        perform(action)
    }

    private func perform(_ action: TerminalLinkResolver.Action) {
        switch action {
        case .openInEditor(let url):
            // Code/Markdown → PhpStorm (fokussiert das exakte Fenster); fehlt
            // PhpStorm, auf die Standard-App ausweichen. Das Arbeitsverzeichnis
            // der Session dient als Projekt-Hint — sonst legte PhpStorm für
            // Dateien ohne offenes Projekt ein NEUES Projekt im Datei-Ordner an.
            if !PhpStormLauncher.open(path: url.path, projectPath: command.workingDirectory) {
                NSWorkspace.shared.open(url)
            }
        case .openWeb(let url), .openFile(let url), .openFolder(let url):
            // Web → Browser, sonstige Datei → Standard-App, Ordner → Finder:
            // sauberer Open-Pfad (im Gegensatz zu SwiftTerms `URL(string:)`).
            NSWorkspace.shared.open(url)
        case .revealInFinder(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openLinear(let link, let alternate):
            // WM8-132: ⌘-Klick nach Einstellung (ab Werk Board), ⌘⌥ in die Linear-App.
            LinearLinkOpener.live.open(link, gesture: alternate ? .chatAlternateClick : .chatClick)
        case .notFound(let path):
            Logger.terminalSnapshot.debug("terminal_link_not_found path=\(path, privacy: .public)")
            Self.presentLinkAlert(
                title: String(localized: "File not found"),
                message: String(localized: "The linked target no longer exists:\n\(path)")
            )
        case .reject(let reason):
            // Bewusste Ablehnung (leerer/relativer-ohne-Basis/kaputter Link) —
            // kein Modal, nur Telemetrie.
            Logger.terminalSnapshot.debug("terminal_link_rejected reason=\(reason, privacy: .public)")
        }
    }

    /// Klare, eigene Fehlermeldung statt des kryptischen Finder-`-50`-Dialogs.
    private static func presentLinkAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.exitCode = exitCode
            self.isRunning = false
            // Token mit der PTY widerrufen (LR-CLI-005): ein Prozess, der den
            // Lauf überlebt, darf danach nicht mehr als diese Session auftreten.
            if let token = self.issuedControlToken {
                AgentSessionTokenRegistry.shared.revoke(sessionID: self.sessionID, ifToken: token)
                self.issuedControlToken = nil
            }
            // Selbst-Exit (User tippt Ctrl+C/exit in der TUI): letzte
            // gepufferte Bytes verarbeiten, dann den Terminal-Stand sichern.
            // Nach terminate() ist das ein No-op (didCaptureSnapshot).
            self.terminal.flushPendingOutput()
            self.releaseEventMonitors()
            self.onTerminated(exitCode)
        }
    }
}

struct AgentTerminalView: NSViewRepresentable {
    @ObservedObject var controller: AgentTerminalController

    func makeNSView(context: Context) -> NSView {
        // Zählt Pane-Aufbauten. Ein Wiederaufbau bei bloßem Umsortieren wäre
        // ein Fehler (der Scrollback ginge sichtbar verloren) — die Zahl hier
        // deckt genau das auf. Erwartung: eine Zählung pro tatsächlich neu
        // geöffneter Pane, nicht pro Layout-Änderung.
        PerformanceCounters.shared.count(.paneMounted)
        let container = AgentTerminalContainerView(frame: .zero)
        container.configure(terminal: controller.terminal, sessionID: controller.sessionID)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let container = nsView as? AgentTerminalContainerView else { return }
        container.configure(terminal: controller.terminal, sessionID: controller.sessionID)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        PerformanceCounters.shared.count(.paneDismantled)
        // Gepufferte Bytes einer gedrosselten Pane vor dem Abbau verarbeiten
        // (der Controller lebt in der Registry weiter — der Scrollback muss
        // vollständig sein).
        nsView.subviews
            .compactMap { $0 as? QuietableTerminalView }
            .forEach { $0.flushPendingOutput() }
        nsView.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// NSView-Container, der `LocalProcessTerminalView` wrappt **und**
/// Finder-Drag-Drop akzeptiert. SwiftTerm selbst registriert keine
/// Drag-Types — beim direkten Drop auf das Terminal landet die Datei sonst
/// einfach im Nichts.
///
/// Verhalten orientiert sich an `Terminal.app`: gedroppte Datei-Pfade werden
/// als Shell-escaped String an die PTY geschrieben, sodass der User sie sofort
/// in einen Befehl einbauen kann (`@<pfad>` für Claude Code, oder einfach in
/// der nächsten Eingabe zitieren). Mehrere Dateien werden mit Leerzeichen
/// getrennt.
final class AgentTerminalContainerView: NSView {
    weak var terminal: LocalProcessTerminalView?
    private var sessionID: UUID?

    /// Prevent clicks in the terminal wrapper from moving the hidden-titlebar
    /// window while the user selects/copies terminal text.
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    // MARK: - Terminal-Adoption (fenster-gebunden + selbstheilend)

    /// Grid-Pane und Einzelansicht teilen sich EIN Terminal-NSView pro
    /// Controller. Beim Ansichtswechsel (Maximize, „Zurück zum Workspace")
    /// existieren kurzzeitig mehrere SwiftUI-Hosts für dasselbe Terminal —
    /// attachte jeder Host sofort (wie früher in makeNSView), konnte ein
    /// verworfener Zwischen-Host das Terminal an sich ziehen und sein
    /// dismantleNSView es ersatzlos aus der Hierarchie werfen: sichtbarer,
    /// aber leerer Container (live per View-Dump belegt, 2026-07-13).
    /// Deshalb adoptiert NUR ein Host, der tatsächlich im Fenster hängt
    /// (viewDidMoveToWindow), und `layout()` heilt jede Rest-Verwaisung —
    /// beides O(1)-Pointer-Vergleiche, kein Polling.
    func configure(terminal: LocalProcessTerminalView, sessionID: UUID) {
        self.terminal = terminal
        self.sessionID = sessionID
        adoptTerminalIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        adoptTerminalIfNeeded()
    }

    override func layout() {
        super.layout()
        adoptTerminalIfNeeded()
    }

    private func adoptTerminalIfNeeded() {
        guard window != nil, let terminal else { return }
        // Fremde Reste (z. B. Terminal eines früheren Controllers) räumen.
        subviews
            .filter { $0 !== terminal }
            .forEach { $0.removeFromSuperview() }
        guard terminal.superview !== self else { return }
        // Bis nach dem nächsten Commit: Layout, gegebenenfalls Umbruch und das
        // erste Zeichnen gehören zum Einhängen (WM8-101). Nur mit Detail-Stufe,
        // sonst entfiele auch der Beobachter.
        if PerfBudgets.paneAttach.isActive {
            let token = PerfBudgets.paneAttach.begin()
            MainRunLoopCommit.afterNextCommit { PerfBudgets.paneAttach.end(token) }
        }
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminal.topAnchor.constraint(equalTo: topAnchor),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        // perf.grid: erwartete Pane hängt in der Hierarchie (no-op außerhalb
        // einer laufenden grid.build-Messung).
        if let sessionID {
            GridPerformanceTracker.shared.didAttach(sessionID: sessionID)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return hasAnyFileURL(in: sender) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return hasAnyFileURL(in: sender) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let terminal else { return false }
        let urls = sender.draggingPasteboard
            .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }

        let payload = TerminalDropPayload.build(from: urls.map(\.path))
        // PTY frisst UTF-8 Bytes — keine `txt:`-API-Annahme, das ist sicherer.
        terminal.send(txt: payload)
        if let sessionID {
            AgentTerminalRegistry.shared.controller(for: sessionID)?.noteComposerTextInserted()
        }
        // Terminal aktivieren, damit der Cursor blinkt und der nächste
        // Tastendruck dort landet.
        window?.makeFirstResponder(terminal)
        return true
    }

    private func hasAnyFileURL(in info: NSDraggingInfo) -> Bool {
        guard let types = info.draggingPasteboard.types else { return false }
        return types.contains(.fileURL)
    }
}

/// Pure Helper: bauen aus Datei-Pfaden den String, der ins Terminal injiziert
/// wird. Mehrere Pfade werden space-getrennt; jeder einzeln shell-escaped,
/// damit Spaces, Umlaute und Sonderzeichen nicht den Befehl zerschießen.
/// Bewusst keine eigene Datei — engl klein gehalten und am Container-Ort,
/// hier auch testbar via `build(from:)`.
enum TerminalDropPayload {
    static func build(from paths: [String]) -> String {
        paths.map(shellEscape).joined(separator: " ")
    }

    /// macOS Terminal.app-Konvention: kein Quoting nötig, wenn der Pfad nur
    /// aus „sicheren" ASCII-Zeichen besteht; sonst Backslash-escape jedes
    /// Sonderzeichens. Wir nehmen denselben Ansatz statt Single-Quote-Wrap,
    /// weil das Resultat optisch näher am normalen Tippverhalten ist.
    static func shellEscape(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.count)
        for scalar in path.unicodeScalars {
            if isShellSafe(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("\\")
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func isShellSafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9":
            return true
        case "/", "-", "_", ".", "+", "=", ":", "@", "%", ",":
            return true
        default:
            return false
        }
    }
}
