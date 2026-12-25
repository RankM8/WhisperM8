import AppKit
import Foundation

/// Schaetzt konservativ, was im Eingabefeld (Composer) einer Claude-/Codex-TUI
/// stehen koennte. Zwei Fragen, zwei Flags:
///
/// - `mayHaveUnsentInput`: ein eigener, noch nicht abgeschickter Entwurf des
///   Users. Ein Beenden der TUI verwirft ihn (`--stop-and-resume` verweigert
///   ohne `--force`), ein programmatischer Versand hinge sich daran (`send`
///   lehnt ab, die Queue wartet — `PromptDeliveryGate`). Zusammengesetzt aus
///   dem getippten Entwurf (`mayHaveTypedInput`) und dem von der App
///   eingefuegten, nicht abgeschickten Text (`mayHoldInsertedText`, WM8-121).
/// - `mayHoldRestoredPrompt`: ein alter Prompt, den die Claude-CLI selbst
///   zurueckgelegt hat — nach einem Abbruch (ESC, Ctrl+C) oder per
///   Doppel-ESC-Rewind. Er steht schon im Transcript; ein programmatischer
///   Versand leert das Feld vorher (`AgentTerminalController.sendPrompt`).
///
/// Warum Schaetzung und kein Lesen des Terminal-Puffers (Review S1,
/// 05.11.2026): Die Claude-TUI zeichnet ihr Eingabefeld mit Ink, versteckt den
/// echten Cursor, zeigt im leeren Feld einen Platzhaltertext, und Rahmen,
/// Prompt-Zeichen und Position wechseln mit Version, Theme, Mods und
/// Fensterbreite; Codex zeichnet ganz anders. Ein Parser darauf waere ein
/// stiller Fehlerpfad. Die Tastendruecke und die eigenen Zustellungen sieht die
/// App dagegen vollstaendig — die Schaetzung ist deshalb bewusst grob, aber
/// fehlt im Zweifel in die sichere Richtung.
///
/// Konservativ heisst: im Zweifel „vielleicht". Ein Fehlalarm kostet ein
/// `--force`, eine Wartezeit in der Queue oder ein harmloses Ctrl+C in ein
/// leeres Feld; ein uebersehener Rueckleger liesse einen zurueckgezogenen
/// Auftrag zusammen mit dem neuen erneut laufen.
struct TerminalComposerDraftTracker: Equatable {
    /// So lange nach einem programmatischen Absenden gilt ESC/Ctrl+C als
    /// Abbruch, auch wenn der Status noch nicht `working` zeigt: Der
    /// Registry-Status kommt mit kurzer Verzoegerung nach dem Return, ein
    /// schnelles ESC lief sonst als „nur ESC" durch (Review S1, Fall 2).
    static let interruptWindowAfterProgrammaticSubmit: TimeInterval = 5

    /// Getippter Entwurf (Tasten, Cmd+V, ↑ bei Codex). Ein Turn-Start loescht
    /// ihn: Wer tippt, schickt meist selbst mit Enter ab, und die Schaetzung
    /// blieb sonst nach Tasten in Dialogen dauerhaft stehen (Review W4b).
    private(set) var mayHaveTypedInput = false

    /// Beim Einlesen eines Bildes bleibt das Feld noch bis zu drei Sekunden
    /// leer. Ein leeres Bild darf den Entwurf erst danach widerlegen.
    static let inputGrace: TimeInterval = 5
    private(set) var lastInputAt: Date?

    func remainingInputGrace(now: Date) -> TimeInterval {
        guard let lastInputAt else { return 0 }
        let elapsed = now.timeIntervalSince(lastInputAt)
        guard elapsed >= 0 else { return 0 } // Uhr zurückgestellt: keine neue Frist beginnen.
        return max(0, Self.inputGrace - elapsed)
    }

    /// Die App hat Text ins Feld gelegt, ohne abzuschicken: Diktat ohne
    /// Senden, „→ Jarvis“ und Triage am Ticket, `chats send --no-submit`,
    /// Report, Datei-Drop, zurueckgehaltenes Enter (WM8-121). Anders als der
    /// getippte Entwurf loescht ihn ein Turn-Start NICHT: Beginnt der Chat von
    /// selbst einen Turn (Hintergrund-Befehl fertig, Subagent, Wecker), steht
    /// der Text weiter im Feld, und die Warteschlange haengte ihre Meldung
    /// daran und schickte beides ab. Frei wird er nur durch Enter, Ctrl+C,
    /// programmatisches Absenden oder Leeren — oder ein am Bildschirm sichtbar
    /// leeres Feld (`PromptDeliveryGate`, `fieldVisiblyEmpty`).
    private(set) var mayHoldInsertedText = false
    /// Steht vielleicht ein nicht abgeschickter Entwurf im Feld, getippt oder
    /// eingefuegt? Diese Frage stellen Schutz, `send` und Warteschlange.
    var mayHaveUnsentInput: Bool { mayHaveTypedInput || mayHoldInsertedText }

    /// Ein Auftrag steht im Feld, weil sein Enter wegen einer Freigabe
    /// zurueckgehalten wurde (WM8-75). Er gilt als eingefuegter Text
    /// (`mayHoldInsertedText`). Beanspruchen ihn `chats send` oder die
    /// Warteschlange als ihren Auftrag, darf `chats submit` ihn abschicken,
    /// solange seitdem nichts getippt, eingefuegt oder geholt wurde (WM8-123).
    /// Ein Diktat mit Senden beansprucht ihn nie: Dessen Text gehoert dem User.
    struct WithheldDelivery: Equatable {
        /// Von `chats send` oder der Warteschlange beansprucht.
        var fromSender = false
        /// Vorgemerkter Auftrag der Warteschlange; `submit` verbucht ihn als
        /// zugestellt, sonst kaeme er beim naechsten Turn-Ende ein zweites Mal.
        var queuedPromptID: UUID?
        /// Seit dem Zurueckhalten weder getippt noch eingefuegt oder geholt.
        var untouched = true
        /// Der eingefuegte Text, wie ihn `pastePrompt` geschickt hat. `submit`
        /// vergleicht ihn mit dem abgelesenen Feld (`WithheldFieldMatch`):
        /// Tasten kurz nach der Freigabe zaehlen hier noch als Dialog-Antwort,
        /// koennen aber schon im Feld stehen. `nil` (aelteres Manifest): Dann
        /// schickt `submit` nichts ab.
        var text: String?
    }
    private(set) var withheldDelivery: WithheldDelivery?
    /// Ein Enter (Tastatur, Controller, programmatisch) hat einen vorgemerkten
    /// Auftrag mit zurückgehaltenem Enter abgeschickt; der Controller verbucht
    /// ihn in der Warteschlange als zugestellt (`takeSubmittedWithheldQueueID`).
    /// Sonst stellte die Warteschlange ihn beim nächsten Turn-Ende ein zweites
    /// Mal zu. Auch nach Bearbeiten: Was im Feld stand, ist raus (WM8-123).
    private(set) var submittedWithheldQueueID: UUID?
    /// Der Vermerk, den dieses Enter geräumt hat, für den Fall, dass der Text
    /// doch im Feld blieb (`recordSubmitStayedInField`).
    private var submittedWithheld: WithheldDelivery?

    /// Den Auftrag darf `chats submit` abschicken: beansprucht, unberuehrt, und
    /// er ist das Einzige, was der Tracker im Feld vermutet.
    var submittableWithheldDelivery: WithheldDelivery? {
        guard let withheldDelivery, withheldDelivery.fromSender, withheldDelivery.untouched,
              mayHoldInsertedText, !mayHaveTypedInput else { return nil }
        return withheldDelivery
    }
    /// Ein Turn wurde abgebrochen (ESC, Ctrl+C, `chats interrupt`) oder ein
    /// Rewind hat eine alte Nachricht ins Feld gelegt. Ein programmatischer
    /// Versand haengte seinen Text daran an, und der abgebrochene Auftrag
    /// liefe mit dem neuen Prompt zusammen erneut los (E2E 17.10.2026).
    private(set) var mayHoldRestoredPrompt = false
    /// Der Controller hat mit → einen grauen Vorschlag ins Feld geholt
    /// (Claude). Zaehlt nur fuer `fieldMayHaveText`, nicht als eigener Entwurf.
    private(set) var mayShowAcceptedSuggestion = false
    /// Codex: Der Controller hat mit ↑ einen alten Prompt ins leere Feld geholt,
    /// und seither wurde nichts getippt. Fuer Schutz und Warteschlange zaehlt er
    /// wie ein Entwurf (`mayHaveUnsentInput`); R1 + Kreuz schickt ihn aber nicht
    /// erneut ab (Review Runde 5, Befund 3).
    private(set) var mayHoldRecalledCodexPrompt = false
    /// Codex: Das Feld wurde vielleicht geleert (Ctrl+U), ohne dass der
    /// Entwurfs-Verdacht faellt. Holt ↑ danach etwas, ist es ein
    /// zurueckgeholter Prompt (Review Runde 5).
    private var mayHaveEmptiedField = false
    /// Zeitpunkt des letzten programmatischen Absendens (`chats send`,
    /// Queue-Zustellung).
    private(set) var lastProgrammaticSubmitAt: Date?
    /// Ein Abbruch kam nach dem letzten Absenden. Dann darf ein spaet
    /// gemeldeter Turn-Start (der zu genau diesem abgebrochenen Turn gehoert)
    /// den Rueckleger nicht wieder vergessen.
    private var interruptedSinceSubmit = false
    /// Zaehlt jedes Schreiben ins Feld, das nicht getippt ist (Absenden,
    /// Einfuegen, Datei-Drop, Leeren). Ein verzögertes Ctrl+C prüft daran, ob seit seiner Planung
    /// jemand anderes geschrieben hat (`deferredClearIsSafe`).
    private(set) var programmaticWrites = 0
    /// Wie oft das Feld abgeschickt oder geleert wurde (Enter, Ctrl+C,
    /// programmatisch). Der Sammelauftrag der Triage merkt sich den Stand:
    /// Hat er sich geändert, ist der Auftrag raus, auch wenn danach schon
    /// wieder etwas getippt wurde (WM8-124).
    private(set) var fieldResets = 0
    /// Zählt jede Taste und jedes Einfügen des Users, auch Kürzel, die die
    /// Schätzung sonst übergeht (Ctrl+S holt einen Entwurf zurück, Ctrl+Minus
    /// macht rückgängig). Ändert er sich zwischen Einfügen und Abschicken,
    /// schickt die Zustellung mitten in der Arbeit nichts ab.
    private(set) var userEvents = 0
    private(set) var lastUserEventAt: Date?
    /// Aufeinanderfolgende ESC ohne Text dazwischen. Ab zwei oeffnet Claude im
    /// leeren Feld die Rewind-Auswahl; das Return darin ist kein Absenden.
    private var escapeRun = 0

    /// Vor einem programmatischen Versand zuerst leeren? Nur bei vermutetem
    /// zurueckgelegtem Prompt — der steht schon im Transcript. Ein eigener
    /// Entwurf des Users (auch ein bearbeiteter Rueckleger) bleibt unangetastet;
    /// dann haelt `PromptDeliveryGate` die Zustellung an.
    var shouldClearBeforeSubmit: Bool {
        mayHoldRestoredPrompt && !mayHaveUnsentInput
    }

    /// Darf ein Ctrl+C, das beim Stand `writes` geplant wurde, jetzt noch
    /// raus? Nur, wenn seitdem nichts programmatisch geschrieben hat.
    func deferredClearIsSafe(sinceWrites writes: Int) -> Bool {
        programmaticWrites == writes
    }

    /// ESC ohne Modifier oder Ctrl+C: in der Claude-TUI waehrend eines Turns
    /// der Abbruch. Auch der Status-Koordinator meldet damit den
    /// Abbruch-Verdacht (`observeTerminalInterruptKey`, Review R2).
    static func isInterruptKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        return (keyCode == 53 && flags.isEmpty) || (keyCode == 8 && flags.contains(.control))
    }

    /// Zaehlt ein ESC/Ctrl+C (Taste oder `chats interrupt`) bei diesem Status
    /// als Abbruch eines Turns?
    func countsAsInterrupt(status: AgentSessionRuntimeStatus?, now: Date) -> Bool {
        if status == .working { return true }
        guard let lastProgrammaticSubmitAt else { return false }
        return now.timeIntervalSince(lastProgrammaticSubmitAt) < Self.interruptWindowAfterProgrammaticSubmit
    }

    /// Ein Turn laeuft an — also wurde abgeschickt. Ein danach Getipptes
    /// setzt die Schaetzung wieder. Ein Abbruch, der NACH dem Absenden kam,
    /// bleibt stehen: Der Status meldet den Start dieses Turns oft erst, wenn
    /// das ESC schon durch ist.
    /// Steht vermutlich irgendetwas im Feld — eigener Entwurf, Rueckleger,
    /// zurueckgeholter oder per → uebernommener Text? Nur wenn nicht, sperrt
    /// der Controller Pfeil links bei Claude (leeres Feld: ← schickt die
    /// Sitzung in die Agent-Ansicht).
    var fieldMayHaveText: Bool {
        mayHaveUnsentInput || mayHoldRestoredPrompt || mayShowAcceptedSuggestion
    }

    /// Steht vermutlich nur ein alter Prompt im Feld — zurueckgelegt (Claude)
    /// oder mit ↑ zurueckgeholt und unveraendert (Claude, Codex)? Dann schickt
    /// R1 + Kreuz nichts ab.
    var holdsOnlyRecalledPrompt: Bool {
        if mayHoldRecalledCodexPrompt { return true }
        return mayHoldRestoredPrompt && !mayHaveUnsentInput && !mayShowAcceptedSuggestion
    }

    /// → vom Controller ausserhalb einer Rueckfrage und offenen Auswahl: holt
    /// in Claude den grauen Vorschlag ins Feld.
    mutating func recordSuggestionAccepted() {
        mayShowAcceptedSuggestion = true
        withheldDelivery?.untouched = false
    }

    /// Eingefuegter Text bleibt stehen (`mayHoldInsertedText`, WM8-121).
    mutating func recordSubmittedByTurnStart() {
        mayHaveTypedInput = false
        mayShowAcceptedSuggestion = false
        mayHoldRecalledCodexPrompt = false
        escapeRun = 0
        if !interruptedSinceSubmit {
            mayHoldRestoredPrompt = false
        }
    }

    mutating func recordTurnInterrupted() {
        mayHoldRestoredPrompt = true
        interruptedSinceSubmit = true
    }

    /// `chats interrupt` hat ein ESC geschickt.
    mutating func recordInterruptSignal(status: AgentSessionRuntimeStatus?, now: Date) {
        if countsAsInterrupt(status: status, now: now) {
            recordTurnInterrupted()
        }
    }

    /// Tastendruck an die Terminal-View, mit Kontext. Ergaenzt
    /// `recordKeyDown` um das, was nur in einer Claude-TUI gilt
    /// (`restoresPromptOnInterrupt`): Abbruch per ESC/Ctrl+C legt den Prompt
    /// zurueck, Doppel-ESC + Return holt per Rewind eine alte Nachricht ins
    /// Feld. In Dialogen (`awaitingInput`: Freigabe, Frage, Plan) antworten
    /// 1/2/y ohne Enter und ESC schliesst den Dialog — das betrifft das
    /// Eingabefeld nicht (LR-CLI-002).
    mutating func recordTerminalKey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        status: AgentSessionRuntimeStatus?,
        restoresPromptOnInterrupt: Bool,
        now: Date
    ) {
        userEvents &+= 1
        lastUserEventAt = now
        guard status != .awaitingInput else {
            // Auch im Antwortfeld kann die CLI noch ein Bild einlesen.
            if Self.isPaste(keyCode: keyCode, modifiers: modifiers) {
                recordUserPaste(at: now)
                return
            }
            // Der Status hinkt nach einer Freigabe hinterher: Wer gleich
            // weitertippt, tippt schon ins Feld. Typische Antworten im Dialog
            // lassen einen zurückgehaltenen Auftrag unberührt, alles andere
            // macht ihn zum Text des Users (WM8-123).
            if withheldDelivery != nil, !Self.isDialogAnswerKey(keyCode: keyCode, modifiers: modifiers) {
                withheldDelivery?.untouched = false
            }
            return
        }
        guard restoresPromptOnInterrupt else {
            recordKeyDown(keyCode: keyCode, modifiers: modifiers, now: now)
            return
        }
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        let isEscape = keyCode == 53 && flags.isEmpty
        let isControlC = Self.isInterruptKey(keyCode: keyCode, modifiers: modifiers) && !isEscape
        let isSubmit = (keyCode == 36 || keyCode == 76) && !flags.contains(.shift) && !flags.contains(.option)

        if isEscape || isControlC, countsAsInterrupt(status: status, now: now) {
            // Abbruch: Claude legt den Prompt des Turns zurueck. Ctrl+C leert
            // dabei ein Feld mit Text, statt abzubrechen — ein eigener Entwurf
            // ist danach also weg; ein vermuteter Rueckleger schadet nicht.
            recordTurnInterrupted()
            if isControlC { clearDraft() }
            // Ein zweites ESC kann schon die Rewind-Auswahl oeffnen.
            escapeRun = isEscape ? escapeRun + 1 : 0
            return
        }
        if isEscape {
            escapeRun += 1
            return
        }
        if isSubmit, escapeRun >= 2, !mayHaveUnsentInput {
            // Auswahl in der Rewind-Liste (Doppel-ESC im leeren Feld): Claude
            // legt die gewaehlte alte Nachricht ins Feld, abgeschickt wird
            // nichts.
            escapeRun = 0
            mayHoldRestoredPrompt = true
            interruptedSinceSubmit = true
            return
        }
        if !Self.navigationKeyCodes.contains(keyCode) {
            escapeRun = 0
        }
        recordKeyDown(keyCode: keyCode, modifiers: modifiers, now: now)
    }

    /// Pfeile, Bild, Pos1/Ende: Bewegen in der Rewind-Liste, kein Text.
    private static let navigationKeyCodes: Set<UInt16> = [115, 116, 119, 121, 123, 124, 125, 126]
    /// Antworten in Claudes Dialogen (Freigabe, Frage, Plan): Enter, ESC,
    /// Tab, Leertaste, Pfeile, Ziffern, y und n.
    private static let dialogAnswerKeyCodes: Set<UInt16> = [
        36, 76, 53, 48, 49, 123, 124, 125, 126,
        18, 19, 20, 21, 23, 22, 26, 28, 25, 29,   // 1 bis 9, 0
        16, 45,                                   // y, n
    ]

    /// Ctrl+W, Ctrl+U, Ctrl+K, Ctrl+H: loeschen im Feld Text, sind also keine
    /// Antwort im Dialog (Rand zu WM8-123).
    private static let controlEditingKeyCodes: Set<UInt16> = [13, 32, 40, 4]

    private static func isPaste(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 9 && !modifiers.isDisjoint(with: [.command, .control])
    }

    /// Einfügen von Hand zählt wie Tippen. Das Enter in einer Rückfrage gilt
    /// dem Dialog, erst der folgende Turn räumt die Schätzung auf. Ein zuvor
    /// von der App eingefügter Entwurf behält seinen eigenen Schutz.
    mutating func recordUserPaste(at now: Date = Date()) {
        userEvents &+= 1
        lastUserEventAt = now
        withheldDelivery?.untouched = false
        mayHaveTypedInput = true
        lastInputAt = now
        mayHoldRecalledCodexPrompt = false
        mayHaveEmptiedField = false
    }

    /// Taste, die in einem Dialog eine Antwort ist und keinen Text ins Feld
    /// schreibt. Cmd+V und Ctrl+V fügen ein, Ctrl+W/U/K/H löschen.
    static func isDialogAnswerKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if isPaste(keyCode: keyCode, modifiers: flags) { return false }
        if flags.contains(.command) { return true }
        if flags.contains(.control) { return !controlEditingKeyCodes.contains(keyCode) }
        return dialogAnswerKeyCodes.contains(keyCode)
    }

    /// ESC und Navigation: aendern keinen Text im Feld.
    private static let textNeutralKeyCodes: Set<UInt16> = navigationKeyCodes.union([53])

    /// Tastendruck, der an die Terminal-View ging — nur die Text-Schaetzung,
    /// ohne Abbruch-Logik (siehe `recordTerminalKey`).
    mutating func recordKeyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, now: Date = Date()) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if Self.isPaste(keyCode: keyCode, modifiers: flags) {
            recordUserPaste(at: now)
            return
        }
        // Jede Taste ausser ESC und Navigation kann den zurueckgehaltenen
        // Auftrag veraendert haben (Tippen, Loeschen, Tab, Einfuegen). Enter
        // und Ctrl+C raeumen ihn unten ohnehin.
        let submits = (keyCode == 36 || keyCode == 76) && !flags.contains(.shift) && !flags.contains(.option)
        if !Self.textNeutralKeyCodes.contains(keyCode), !submits {
            withheldDelivery?.untouched = false
        }
        switch keyCode {
        case 36, 76:
            // Return/Enter schickt ab; mit Shift/Option ist es ein Zeilenumbruch
            // im Entwurf.
            mayHoldRecalledCodexPrompt = false
            if flags.contains(.shift) || flags.contains(.option) {
                mayHaveTypedInput = true
                lastInputAt = now
            } else {
                noteWithheldSubmitted()
                clearDraft()
                mayHoldRestoredPrompt = false
                mayShowAcceptedSuggestion = false
                interruptedSinceSubmit = false
            }
        case 8 where flags.contains(.control):
            // Ctrl+C leert in Claude Code den Composer.
            clearDraft()
            mayHoldRestoredPrompt = false
            mayShowAcceptedSuggestion = false
            mayHoldRecalledCodexPrompt = false
            interruptedSinceSubmit = false
        case 32 where flags.contains(.control):
            // Ctrl+U loescht bis zum Zeilenanfang — im einzeiligen Feld alles.
            // Der Entwurfs-Verdacht bleibt (mehrzeilig bleibt Text stehen), aber
            // ein folgendes ↑ zaehlt als Zurueckholen.
            mayHoldRecalledCodexPrompt = false
            mayHaveEmptiedField = true
        case 51, 117:
            // Loeschen fuegt keinen Text ein, veraendert aber einen
            // zurueckgeholten Prompt: danach ist er ein eigener Entwurf.
            mayHoldRecalledCodexPrompt = false
        case 53, 48, 115, 119, 116, 121, 123, 124, 125, 126:
            // ESC, Tab, Loeschen, Navigation: fuegen keinen neuen Text ein. Ein
            // nach ESC-Abbruch zurueckgelegter Prompt steht bereits im
            // Transcript — ihn zu verwerfen verliert nichts.
            break
        default:
            // Andere Cmd-/Ctrl-Kuerzel sind Bedienung, kein Text.
            if flags.contains(.command) || flags.contains(.control) { break }
            mayHaveTypedInput = true
            lastInputAt = now
            mayHoldRecalledCodexPrompt = false
            mayHaveEmptiedField = false
        }
    }

    /// Pfeil hoch vom Controller ausserhalb einer Rueckfrage und einer offenen
    /// Auswahl: holt den letzten Prompt (in einer Shell den letzten Befehl)
    /// ins Feld. Bei Claude steht er schon im Transcript wie ein Rueckleger —
    /// ein programmatischer Versand („Weiter“, Menue-Befehl, `chats send`)
    /// leert das Feld vorher. Sonst gilt er vorsichtshalber als Entwurf.
    /// - Parameter fieldVisiblyEmpty: Das Feld war vor dem ↑ am Bildschirm
    ///   sichtbar leer (`ControllerScreenReading`); `nil`, wenn nicht ablesbar.
    mutating func recordHistoryRecall(isClaude: Bool, fieldVisiblyEmpty: Bool? = nil) {
        withheldDelivery?.untouched = false
        if isClaude {
            mayHoldRestoredPrompt = true
        } else {
            // Codex holt nur aus einem leeren Feld (oder aus einem unveraendert
            // zurueckgeholten Prompt) den Verlauf; in einem eigenen Entwurf
            // bewegt ↑ den Cursor. Nur dann ist es ein zurueckgeholter Prompt.
            // Leer heisst: kein Entwurf geschaetzt, geleert (Ctrl+U) oder am
            // Bildschirm sichtbar leer (etwa nach Ruecktaste bis zum Anfang).
            let wasEmpty = !mayHaveUnsentInput || mayHaveEmptiedField || fieldVisiblyEmpty == true
            if fieldVisiblyEmpty == false, !mayHoldRecalledCodexPrompt {
                // Sichtbar Text im Feld, und der kam nicht vom Zurueckholen.
                mayHoldRecalledCodexPrompt = false
            } else if wasEmpty || mayHoldRecalledCodexPrompt {
                mayHoldRecalledCodexPrompt = true
            }
            mayHaveEmptiedField = false
            mayHaveTypedInput = true
        }
    }

    /// Eingefuegter Text ohne Absenden (Diktat ohne Senden, „→ Jarvis“,
    /// Datei-Drop, Report-Routing, `chats send --no-submit`). Bleibt ueber
    /// einen Turn-Start hinweg stehen (`mayHoldInsertedText`).
    mutating func recordTextInserted(at now: Date = Date()) {
        lastInputAt = now
        withheldDelivery?.untouched = false
        mayHoldInsertedText = true
        mayHoldRecalledCodexPrompt = false
        mayHaveEmptiedField = false
        programmaticWrites += 1
    }

    /// Das Enter eines Auftrags wurde zurueckgehalten (WM8-75): Der Text steht
    /// als eingefuegter Text im Feld. Wem er gehoert, sagt erst
    /// `claimWithheldDelivery` (WM8-123).
    mutating func recordDeliveryWithheld(text: String? = nil) {
        recordTextInserted()
        withheldDelivery = WithheldDelivery(text: text)
    }

    /// `chats send` oder die Warteschlange: Der zurueckgehaltene Text ist ihr
    /// Auftrag. Nur, solange er unberuehrt ist; sonst bleibt er Text, den
    /// `submit` nicht abschickt. - Returns: beansprucht?
    @discardableResult
    mutating func claimWithheldDelivery(queuedPromptID: UUID?) -> Bool {
        guard withheldDelivery?.untouched == true, mayHoldInsertedText else { return false }
        withheldDelivery?.fromSender = true
        withheldDelivery?.queuedPromptID = queuedPromptID
        return true
    }

    private mutating func noteWithheldSubmitted() {
        if let id = withheldDelivery?.queuedPromptID {
            submittedWithheldQueueID = id
            submittedWithheld = withheldDelivery
        }
    }

    /// Das Enter hat nur eine Vervollständigung gewählt (@-Datei, Slash-Menü):
    /// Der Text steht noch im Feld. Dann gilt er wieder als eingefügt und als
    /// derselbe Auftrag, aber bearbeitet; erst das nächste echte Enter
    /// verbucht ihn (Rand zu WM8-123).
    mutating func recordSubmitStayedInField(queuedPromptID: UUID) {
        mayHoldInsertedText = true
        // Derselbe Vermerk wie vor dem Enter: Wer per Vervollständigung
        // bearbeitet hat, hat ihn schon berührt; ein liegengebliebenes
        // `submit` bleibt abschickbar.
        withheldDelivery = submittedWithheld?.queuedPromptID == queuedPromptID
            ? submittedWithheld
            : WithheldDelivery(fromSender: true, queuedPromptID: queuedPromptID, untouched: false)
        submittedWithheld = nil
    }

    /// Einmal abholen: Welcher vorgemerkte Auftrag ist mit einem Enter raus?
    mutating func takeSubmittedWithheldQueueID() -> UUID? {
        defer { submittedWithheldQueueID = nil }
        return submittedWithheldQueueID
    }

    /// Programmatisch abgeschickt (`chats send`, Queue-Zustellung) oder
    /// geleert (Ctrl+C von `sendComposerClear`). `programmaticAt` nur beim
    /// echten Absenden: ab dann laeuft das Abbruch-Fenster.
    mutating func recordSubmitted(programmaticAt date: Date? = nil) {
        // Nur echtes Absenden; ein Leeren per Ctrl+C lässt ihn vorgemerkt.
        if date != nil { noteWithheldSubmitted() }
        clearDraft()
        mayHoldRestoredPrompt = false
        mayShowAcceptedSuggestion = false
        mayHoldRecalledCodexPrompt = false
        mayHaveEmptiedField = false
        interruptedSinceSubmit = false
        escapeRun = 0
        programmaticWrites += 1
        if let date { lastProgrammaticSubmitAt = date }
    }

    /// Nach einem Neustart ohne Chatverlust: Das Manifest meldet einen
    /// Entwurf. Eingefuegter Text bleibt eingefuegt; was die alte App nicht
    /// unterschied (aeltere Manifeste), gilt wie bisher als getippt.
    mutating func recordDraftAdopted(insertedText: Bool, withheldDelivery: WithheldDelivery? = nil,
                                    lastInputAt: Date? = nil) {
        // Die Übergabe selbst ist keine neue Eingabe.
        self.lastInputAt = lastInputAt
        programmaticWrites += 1
        if insertedText {
            mayHoldInsertedText = true
            self.withheldDelivery = withheldDelivery
        } else {
            mayHaveTypedInput = true
        }
    }

    /// Enter, Ctrl+C, programmatisches Absenden oder Leeren: Das Feld ist
    /// leer, getippt wie eingefuegt.
    private mutating func clearDraft() {
        lastInputAt = nil
        mayHaveTypedInput = false
        mayHoldInsertedText = false
        withheldDelivery = nil
        fieldResets &+= 1
    }
}
