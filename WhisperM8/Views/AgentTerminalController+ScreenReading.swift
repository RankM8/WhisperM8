import Foundation
import SwiftTerm

// Ablesen des unteren Bildschirmrands für den Controller (Runde 5, R2):
// offene Claude-Ansicht und Eingabefeld. Nur im Ereignis-Pfad einer
// Controller-Eingabe, nie in einem Body und nie je Abtastwert.

extension AgentTerminalController {
    /// Unterer Rand des lebendigen Bildschirms, nur bei Claude und Codex und
    /// nur, wenn die Ansicht ganz unten steht (sonst zeigt `getLine` den
    /// hochgescrollten Ausschnitt). `nil` heißt: nicht ablesbar.
    func controllerScreenSnapshot(inspectQuestion: (([String]) -> Void)? = nil) -> ControllerScreenSnapshot? {
        let profile = command.keyboardProfile
        guard isRunning, profile == .claudeCodeChat || profile == .codexChat else { return nil }
        // Erst den Rückstand einer gedrosselten Pane verarbeiten, dann prüfen,
        // ob die Ansicht unten steht (`controllerBottomLines`).
        terminal.flushPendingOutput()
        let swiftTerm = terminal.getTerminal()
        // Nur Ansagen folgen auch hochgescrollt der lebendigen Frageseite.
        // Eingabeschutz und Controller verwenden weiter den sichtbaren Ausschnitt.
        if let inspectQuestion, profile == .claudeCodeChat {
            guard !swiftTerm.synchronizedOutputActive else { return nil }
            PerformanceCounters.shared.count(.controllerScreenRead)
            let capture = ControllerScreenCapture.calloutLines(of: swiftTerm)
            inspectQuestion(capture.lines.map(\.full))
            return ControllerScreenReading.read(lines: capture.lines, cursor: capture.cursor, detectViews: true)
        }
        guard !isScrolledBack else {
            // Hochgescrollt zeigt `getLine` den Ausschnitt, nicht den lebendigen
            // Bildschirm. Bei Codex dort trotzdem die Freigabe lesen (WM8-107):
            // Gerade bei offener Freigabe scrollt man hoch, um zu lesen, was Codex
            // vorhat. Alles andere bleibt hochgescrollt unbekannt wie bisher;
            // ohne Freigabe deshalb weiter `nil`.
            guard profile == .codexChat else { return nil }
            PerformanceCounters.shared.count(.controllerScreenRead)
            let live = ControllerScreenCapture.liveBottomLines(of: swiftTerm)
            guard ControllerScreenReading.isCodexApproval(live.lines.map(\.full)) else { return nil }
            return ControllerScreenSnapshot(codexApproval: true)
        }
        PerformanceCounters.shared.count(.controllerScreenRead)
        let capture = terminal.controllerBottomLines()
        return ControllerScreenReading.read(
            lines: capture.lines, cursor: capture.cursor, detectViews: profile == .claudeCodeChat,
            detectCodexApproval: profile == .codexChat)
    }

    /// Bildschirm für Prüfungen, die dadurch nur strenger werden (WM8-123):
    /// Sendesperre bei Text im Feld, Freigabe- und Dialog-Erkennung, offene
    /// Ansicht. Bei Claude auch hochgescrollt vom lebendigen Bildschirm; der
    /// Cursor kommt ohnehin von dort (`getCursorLocation` ist `buffer.y`),
    /// Zeilen und Cursor passen also zusammen. `atBottom`: Die Ansicht steht
    /// unten; nur dann darf ein leeres Feld etwas freigeben. Einmal je
    /// Zustellversuch bzw. `send`, nie je Taste.
    func sendCheckScreen() -> (snapshot: ControllerScreenSnapshot?, atBottom: Bool) {
        guard let capture = claudeSendCheckLines() else {
            return (controllerScreenSnapshot(), !isScrolledBack)
        }
        return (ControllerScreenReading.read(lines: capture.lines, cursor: capture.cursor, detectViews: true),
                capture.atBottom)
    }

    /// Eingabefeld für `send` und Warteschlange (WM8-123), dieselbe Ablesung
    /// wie `sendCheckScreen`, dazu die Ansichten, die nur die Sendeprüfung
    /// kennt (`ComposerFieldReading.viewWithoutUsableField`).
    func composerFieldForSendCheck(now: Date = Date()) -> ComposerFieldReading {
        guard let capture = claudeSendCheckLines() else { return .unreadable }
        let snapshot = ControllerScreenReading.read(lines: capture.lines, cursor: capture.cursor, detectViews: true)
        let view = snapshot.openView?.rawValue
            ?? ComposerFieldReading.viewWithoutUsableField(capture.lines.map(\.full))
        return ComposerFieldReading(field: snapshot.promptField, atBottom: capture.atBottom, openView: view,
                                    dialogVisible: snapshot.dialogVisible || snapshot.questionDialog,
                                    redrawing: terminal.getTerminal().synchronizedOutputActive,
                                    inputMayBeLoading: composerDraft.remainingInputGrace(now: now) > 0)
    }

    /// Nimmt gerade eine Auswahl oder Suche die Tasten? Liest bis zu 48 Zeilen: Ein langer Entwurf
    /// oder viele Zeilen unter dem Feld schieben seine obere Linie aus den üblichen 16. Für „Im Chat
    /// nennen“ (WM8-184), einmal je Klick.
    func choiceListOnScreen() -> Bool {
        terminal.flushPendingOutput()
        return Self.showsChoiceList(ControllerScreenCapture.calloutLines(of: terminal.getTerminal()).lines.map(\.full))
    }

    /// Pur: Hinweiszeile einer Liste ganz unten, ausführlich („Enter to select · Esc to cancel“) oder
    /// knapp („enter select · esc cancel“). Unter einem sichtbaren Eingabefeld zählt sie nicht, dort
    /// steht sie auch im Alltag. „esc to interrupt“ gehört zur laufenden Arbeit, nicht zu einer Liste.
    nonisolated static func showsChoiceList(_ lines: [String]) -> Bool {
        if let box = ControllerScreenReading.promptBox(in: lines),
           !ControllerScreenReading.dialogBelow(Array(lines[(box.lower + 1)...])) { return false }
        let hint = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(3).joined(separator: " ").lowercased()
        return hint.range(of: #"\benter (to )?(select|confirm|continue|choose|view|open|apply|set)\b|\btype to \w|\besc (to )?(cancel|close|exit|clear|go back|back)\b"#,
                          options: .regularExpression) != nil
    }

    /// Untere Zeilen eines laufenden Claude-Chats: unten wie der Controller,
    /// hochgescrollt vom lebendigen Bildschirm. `nil` bei Codex und Shell.
    private func claudeSendCheckLines()
        -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?, atBottom: Bool)? {
        guard isRunning, command.keyboardProfile == .claudeCodeChat else { return nil }
        terminal.flushPendingOutput()
        PerformanceCounters.shared.count(.controllerScreenRead)
        if isScrolledBack {
            let live = ControllerScreenCapture.liveBottomLines(of: terminal.getTerminal())
            return (live.lines, live.cursor, false)
        }
        let capture = terminal.controllerBottomLines()
        return (capture.lines, capture.cursor, true)
    }

    /// Die Ansicht ist hochgescrollt: normaler Puffer mit Verlauf, und der
    /// Ausschnitt steht nicht ganz unten. Im Alternate-Puffer nie (dort gibt
    /// es keinen Verlauf). Einzige Quelle für „hochgescrollt“: Sendeschutz und
    /// Bildschirm-Lesen (WM8-107) ebenso wie Kreis „Ans Ende“ (WM8-116). Liest
    /// nur Zahlen der Ansicht, kein Zeilen-Text.
    var isScrolledBack: Bool {
        !(terminal.getTerminal().isCurrentBufferAlternate || !terminal.canScroll || terminal.scrollPosition >= 1)
    }

    /// Um `step` Bildschirme blättern (R1 + rechter Stick, WM8-116), mit
    /// Überlappung (`ControllerScrollPaging`). Im Alternate-Puffer wie das
    /// Scrollen als Mausrad an die TUI (höchstens 30 Schritte je Aufruf).
    func scrollHistoryPage(_ step: Int) {
        scrollHistory(lines: ControllerScrollPaging.lines(step: step, rows: terminal.getTerminal().rows))
    }

    /// Ganz ans Ende (Kreis im hochgescrollten Chat, WM8-116). Schickt nichts
    /// an das Programm; im Alternate-Puffer ohne Wirkung.
    func scrollHistoryToBottom() {
        guard isScrolledBack else { return }
        terminal.scroll(toPosition: 1)
    }

    /// Steht unten ein Freigabe-Dialog von Codex (WM8-67)? Nur Codex, nur ganz
    /// unten ablesbar; hochgescrollt `false` (dann zählt nur der Status).
    func codexApprovalOnScreen() -> Bool {
        guard command.keyboardProfile == .codexChat else { return false }
        return controllerScreenSnapshot()?.codexApproval ?? false
    }
}

extension QuietableTerminalView {
    /// Unterer Rand für den Controller. Vorher den Puffer der Drosselung
    /// leeren: Eine gedrosselte Pane (Raster ohne Fokus, Chat in zwei
    /// Workspaces) zeigte sonst bis zu 80 ms alte Bytes — etwa noch das
    /// Eingabefeld, obwohl Claude schon einen Freigabe-Dialog geschickt hat.
    func controllerBottomLines() -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?) {
        flushPendingOutput()
        return ControllerScreenCapture.bottomLines(of: getTerminal())
    }
}

/// Liest die unteren Zeilen eines SwiftTerm-Terminals in den drei Fassungen
/// von `ControllerScreenLine`. Getrennt vom Controller, damit Tests echte
/// ANSI-Folgen durch einen `Terminal` schicken können.
enum ControllerScreenCapture {
    static func bottomLines(of terminal: Terminal) -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?) {
        bottomLines(of: terminal) { terminal.getLine(row: $0) }
    }

    static func calloutLines(of terminal: Terminal) -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?) {
        let top = liveScreenTop(of: terminal)
        let live = bottomLines(of: terminal, forCallout: true) { terminal.getScrollInvariantLine(row: top + $0) }
        // Eine niedrige Kachel schiebt den Kopf des noch offenen Dialogs in
        // den Rücklauf. Nur bei lebendiger Fußzeile bis zum Kopf ergänzen.
        let rows = live.lines.map(\.full)
        let footer = rows.suffix(2).joined(separator: " ").lowercased()
        let markers = "☐☒☑"
        guard top > 0, terminal.rows < 48, footer.contains("navigate"), footer.contains("select"),
              !rows.contains(where: { row in row.contains { markers.contains($0) } }) else { return live }
        let extended = bottomLines(of: terminal, forCallout: true, history: top) { terminal.getScrollInvariantLine(row: top + $0) }
        let prefix = extended.lines.dropLast(live.lines.count)
        guard let start = prefix.lastIndex(where: { row in row.full.contains { markers.contains($0) } }),
              !prefix[start...].contains(where: { $0.full.lowercased().contains("navigate") }) else { return live }
        return (Array(extended.lines[start...]), extended.cursor.map { ($0.row - start, $0.col) })
    }

    /// Wie `bottomLines`, aber immer vom lebendigen Bildschirm, auch wenn die
    /// Ansicht hochgescrollt ist (WM8-107). Unten steht genau das, was das
    /// Programm zuletzt gezeichnet hat; der Cursor zählt ohnehin dort.
    static func liveBottomLines(of terminal: Terminal) -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?) {
        let top = liveScreenTop(of: terminal)
        return bottomLines(of: terminal) { terminal.getScrollInvariantLine(row: top + $0) }
    }

    /// agys Eingabefeld vom ganzen Bildschirm (es steht nicht immer unten).
    /// Nur aufrufen, wenn die Ansicht unten steht. SwiftTerm hält die
    /// Sichtbarkeit des Cursors intern; sie kommt von der Ansicht.
    static func antigravityScreen(of terminal: Terminal, cursorVisible: Bool) -> AntigravityInputScreen {
        // Das Programm ist mitten im Neuzeichnen; der Puffer ist halb alt.
        guard !terminal.synchronizedOutputActive else { return .redrawing }
        let lines = (0..<terminal.rows).map { row in
            // Über das Terminal, nicht über die Zelle: Emojis und zusammengesetzte
            // Zeichen stehen in dessen Tabelle.
            terminal.getLine(row: row)?.translateToString(trimRight: false, skipNullCellsFollowingWide: true) { cell in
                let character = terminal.getCharacter(for: cell)
                return character == "\u{0}" ? " " : character
            } ?? ""
        }
        let cursor = terminal.getCursorLocation()
        return AntigravityInputScreen.read(
            lines: lines, cursorRowWidth: usedColumns(of: terminal, row: cursor.y),
            cursor: (row: cursor.y, col: cursor.x), cols: terminal.cols,
            cursorVisible: cursorVisible, alternate: terminal.isCurrentBufferAlternate)
    }

    /// Belegte Spalten einer Zeile: ohne Leerzeichen am Ende, breite Zeichen doppelt.
    private static func usedColumns(of terminal: Terminal, row: Int) -> Int? {
        guard let line = terminal.getLine(row: row) else { return nil }
        let last = (0..<terminal.cols).last { col in
            let character = terminal.getCharacter(for: line[col])
            return character != "\u{0}" && character != " "
        }
        return last.map { $0 + max(1, Int(line[$0].width)) } ?? 0
    }

    /// Erste Zeile des lebendigen Bildschirms, gezählt wie
    /// `getScrollInvariantLine`. SwiftTerm hält die Grenze (`yBase`) intern;
    /// sie ist das Pufferende minus die Bildschirmhöhe — dieselbe Rechnung wie
    /// SwiftTerms `scrollPosition` („ganz unten“). Das Pufferende sucht eine
    /// Probe über die gültigen Zeilen: verdoppeln, dann halbieren, also wenige
    /// Zugriffe auch bei 10.000 Zeilen Verlauf.
    static func liveScreenTop(of terminal: Terminal) -> Int {
        let buffer = terminal.buffer
        // Bis hierhin gibt es sicher Zeilen: Der Ausschnitt liegt nie unter dem
        // lebendigen Bildschirm.
        var valid = buffer.totalLinesTrimmed + buffer.yDisp + terminal.rows
        var step = 1
        var invalid = valid
        while terminal.getScrollInvariantLine(row: invalid) != nil {
            valid = invalid + 1
            invalid += step
            step *= 2
        }
        // Alles unter `valid` gibt es, `invalid` nicht.
        while valid < invalid {
            let middle = (valid + invalid) / 2
            if terminal.getScrollInvariantLine(row: middle) != nil { valid = middle + 1 } else { invalid = middle }
        }
        return valid - terminal.rows
    }

    private static func bottomLines(
        of terminal: Terminal, forCallout: Bool = false, history: Int = 0, line lineAt: (Int) -> BufferLine?
    ) -> (lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?) {
        let count = min(forCallout ? 48 : ControllerScreenReading.lineCount, terminal.rows + history)
        let firstRow = terminal.rows - count
        var lines: [ControllerScreenLine] = []
        lines.reserveCapacity(count)
        for row in firstRow..<terminal.rows {
            guard let line = lineAt(row) else {
                lines.append(ControllerScreenLine(full: "", plain: "", dim: ""))
                continue
            }
            // Alle drei Fassungen über dieselbe Zellenfolge: gleich viele Zeichen.
            func render(_ keep: @escaping (CharacterStyle) -> Bool) -> String {
                line.translateToString(trimRight: false, skipNullCellsFollowingWide: true) { cell in
                    // Zusammengesetzte Zeichen liegen in der Tabelle dieses Terminals.
                    let character = terminal.getCharacter(for: cell)
                    // Leere Zellen liefern NUL.
                    return character == "\u{0}" || !keep(cell.attribute.style) ? " " : character
                }
            }
            func isFaint(_ style: CharacterStyle) -> Bool { style.contains(.dim) || style.contains(.invisible) }
            lines.append(ControllerScreenLine(
                full: render { !forCallout || !$0.contains(.invisible) },
                plain: render { !isFaint($0) },
                dim: render { $0.contains(.dim) && !$0.contains(.invisible) }))
        }
        let location = terminal.getCursorLocation()
        let cursorRow = location.y - firstRow
        let cursor = cursorRow >= 0 && cursorRow < count ? (row: cursorRow, col: location.x) : nil
        return (lines, cursor)
    }
}
