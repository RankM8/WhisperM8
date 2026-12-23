import Foundation

// Was der Controller am unteren Rand eines Claude-Terminals ablesen kann
// (Runde 5, R2): ob eine Ansicht offen ist, die Escape selbst abfängt, und wie
// das Eingabefeld aussieht. Pur; die Zeilen liest der Live-Adapter nur bei
// einer Controller-Eingabe und nur, wenn die Ansicht ganz unten steht.

/// Ansicht von Claude Code, die Escape abfängt (schließen, zurück), statt den
/// laufenden Turn abzubrechen. Die Hinweistexte stammen aus Claude Code
/// 2.1.322 (Hinweis-Komponente `${key} to ${action}`, getrennt mit „ · “; der
/// knappe Stil schreibt sie klein und ohne „to“). Claude zeichnet diese
/// Hinweise abgeblendet (SGR 2); gesucht wird deshalb nur im abgeblendeten
/// Text der untersten Zeilen — normale Ausgabe, die dieselben Wörter enthält,
/// zählt nie.
///
/// Bewusst nicht dabei: die Subagent-/Teammate-Ansicht. Sie hat keinen festen
/// Hinweis, und während der Agent läuft steht dort „esc to interrupt“ —
/// Escape bräche den Chat ab.
enum ControllerOpenView: String, CaseIterable, Sendable {
    /// Ausführliches Transkript (Ctrl+O): „Showing detailed transcript · ctrl+o to toggle“.
    case transcript
    /// `/workflows`: „↑/↓ to select · Enter to view · x to stop · s to save · Esc to close“.
    case workflows
    /// `/tasks` (Dialog „Background“): „↑/↓ to select · Enter to view · x to stop · Esc to close“,
    /// im Detail „… Esc to go back“.
    case tasks
    /// Zurückspulen und andere Dialoge mit „Enter to continue · Esc to cancel“.
    case rewind
    /// Auswahl in der Fußzeile: „… Esc to collapse · ctrl+x ctrl+k to stop all agents“.
    case footerSelection
}

/// Eine Bildschirmzeile in drei Fassungen, Zeichen für Zeichen gleich lang.
struct ControllerScreenLine: Equatable, Sendable {
    /// Alles, was dasteht (Trennlinien, Prompt-Zeichen — Claude blendet „❯“ ab).
    var full: String
    /// Ohne abgeblendete und unsichtbare Zellen (Platzhalter zählen nicht als Text).
    var plain: String
    /// Nur die abgeblendeten Zellen (Hinweise), alles andere als Leerzeichen.
    var dim: String

    init(full: String, plain: String, dim: String) {
        self.full = full
        self.plain = plain
        self.dim = dim
    }

    /// Für Tests: ganze Zeile in einer Fassung.
    static func plain(_ text: String) -> ControllerScreenLine {
        ControllerScreenLine(full: text, plain: text, dim: String(repeating: " ", count: text.count))
    }

    static func dimmed(_ text: String) -> ControllerScreenLine {
        ControllerScreenLine(full: text, plain: String(repeating: " ", count: text.count), dim: text)
    }
}

/// Das Eingabefeld von Claude oder Codex, wie es am Bildschirm steht.
struct ControllerPromptField: Equatable, Sendable {
    /// Zeilen des Felds (mehrzeiliger Entwurf: mehr als eine).
    var rows: Int
    /// Zeile des Cursors im Feld (0 = erste); `nil`, wenn der Terminal-Cursor
    /// nicht im Feld steht oder unbekannt ist.
    var cursorRow: Int?
    /// Der Cursor steht ganz am Anfang des Felds (direkt hinter dem Prompt).
    var cursorAtStart: Bool
    /// Im Feld steht kein (nicht abgeblendeter) Text.
    var isEmpty: Bool
    /// Hinter dem Prompt-Zeichen steht gar nichts, auch nichts Abgeblendetes
    /// (kein grauer Vorschlag, kein abgeblendeter Platzhalter). Nur das zählt
    /// für „sichtbar leer“, das den Sendeweg lockert (WM8-64).
    var isBlank: Bool = false
    /// Was im Feld steht, auch Abgeblendetes, ohne Prompt-Zeichen; Zeilen mit
    /// Leerzeichen verbunden, Rahmen und Einrückung bleiben stehen. Nur für
    /// den Vergleich mit einem zurückgehaltenen Auftrag (`WithheldFieldMatch`,
    /// WM8-123), nie für „leer“ oder „Text“.
    var text: String = ""

    /// Dasselbe Feld ohne Text, für den Zusammenhang des Controllers.
    var withoutText: ControllerPromptField {
        var copy = self
        copy.text = ""
        return copy
    }

    /// Sicher Text im Feld: Text steht da, und der Cursor steht nicht am
    /// Anfang eines einzeiligen Felds. Ein grauer Platzhalter, der nicht als
    /// abgeblendet markiert ist, steht im leeren Feld mit dem Cursor am
    /// Anfang — er zählt so nicht als Text.
    var hasText: Bool {
        guard !isEmpty, let cursorRow else { return false }
        return rows > 1 || cursorRow > 0 || !cursorAtStart
    }
}

/// Ergebnis einer Ablesung.
struct ControllerScreenSnapshot: Equatable, Sendable {
    var openView: ControllerOpenView?
    var promptField: ControllerPromptField?
    /// Unten steht Claudes Frage-Dialog (AskUserQuestion) mit Auswahl und
    /// freiem Textfeld, keine Freigabe (`isQuestionDialog`).
    var questionDialog = false
    /// Kein Eingabefeld, dafür ein Dialog mit nummerierten Optionen oder einer
    /// Freigabe-Frage in den untersten Zeilen (`dialogBelow`) — nur Claude (WM8-75).
    var dialogVisible = false
    /// Unten steht ein Freigabe-Dialog von Codex (`isCodexApproval`) — nur
    /// Codex (WM8-67). Codex meldet Freigaben der App nicht, der Bildschirm ist
    /// die einzige Quelle.
    var codexApproval = false
}

enum ControllerScreenReading {
    /// So viele Zeilen von unten liest der Live-Adapter.
    static let lineCount = 16
    /// Ohne Eingabefeld zählen nur so viele unterste nicht leere Zeilen als
    /// Hinweiszeilen (Dialoge stehen ganz unten, ein Hinweis bricht höchstens
    /// einmal um).
    static let hintLineCount = 2
    /// So viele unterste nicht leere Zeilen prüft `dialogVisible`.
    static let dialogLineCount = 8

    /// - Parameters:
    ///   - lines: die unteren Zeilen des lebendigen Bildschirms, oben zuerst.
    ///   - cursor: Cursor in diesen Zeilen (Zeile, Spalte), sofern bekannt.
    ///   - detectViews: nur bei Claude (Codex hat diese Ansichten nicht).
    ///   - detectCodexApproval: nur bei Codex.
    static func read(
        lines: [ControllerScreenLine], cursor: (row: Int, col: Int)?, detectViews: Bool, detectCodexApproval: Bool = false
    ) -> ControllerScreenSnapshot {
        // Steht unter dem vermeintlichen Feld ein Dialog, ist es kein
        // Eingabefeld (etwa eine Trennlinie aus Tool-Ausgabe über einer Zeile
        // mit „>“ und darunter die obere Linie eines Freigabe-Dialogs). Kreuz
        // bei „arbeitet“ hängt am sichtbaren Feld (`claudePromptVisible`).
        let box = promptBox(in: lines.map(\.full)).flatMap { box in
            dialogBelow(Array(lines[(box.lower + 1)...]).map(\.full)) ? nil : box
        }
        var snapshot = ControllerScreenSnapshot()
        if let box {
            snapshot.promptField = field(in: lines, box: box, cursor: cursor)
        }
        if detectViews {
            // Mit sichtbarem Eingabefeld zählen nur die Zeilen darunter (die
            // Fußzeile); ohne nur die untersten nicht leeren Zeilen. Gesucht
            // wird nur im abgeblendeten Text.
            let candidates = box.map { Array(lines[($0.lower + 1)...]) } ?? lines
            let hintLines = candidates
                .filter { !$0.full.trimmingCharacters(in: .whitespaces).isEmpty }
                .suffix(box == nil ? hintLineCount : lineCount)
                .map(\.dim)
            snapshot.openView = openView(dimHintLines: hintLines, hasPromptBox: box != nil)
            snapshot.questionDialog = box == nil && isQuestionDialog(lines.map(\.full))
            // Nur bei Claude: Codex' Eingabefeld kennt `promptBox` nicht, dort
            // hielte jede nummerierte Liste in der Ausgabe das Enter zurück.
            // Gesucht in den untersten Zeilen, wo Dialoge stehen.
            if box == nil {
                let bottom = lines.map(\.full).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                snapshot.dialogVisible = dialogBelow(Array(bottom.suffix(dialogLineCount)))
            }
        }
        if detectCodexApproval {
            snapshot.codexApproval = isCodexApproval(lines.map(\.full))
        }
        return snapshot
    }

    // MARK: - Codex-Freigabe (WM8-67)

    /// Freigabe-Dialog von Codex, gemessen an Codex CLI 0.169.0 (Befehl außerhalb
    /// der Sandbox): „Would you like to run the following command?“, darunter
    /// „› 1. Yes, proceed (y)“, „2. Yes, and don't ask again …“, „3. No, and
    /// tell Codex what to do differently (esc)“ und ganz unten „Press enter to
    /// confirm or esc to cancel“ (teils abgeblendet, teils fett — deshalb der
    /// volle Text). Erkannt wird an der Hinweiszeile mit einer nummerierten
    /// Option darüber, oder an den festen Optionen (falls die Hinweiszeile
    /// umbricht oder fehlt). Dann müssen beide zugleich ab der ersten Option
    /// dastehen (WM8-107): Eine nummerierte Liste in Codex' eigener Antwort, die
    /// eine davon zitiert, ist keine Freigabe. „(y)“ hängt Codex erst zur
    /// Laufzeit an, deshalb ohne. Dieselbe Hinweiszeile in anderen
    /// Auswahl-Dialogen von Codex sperrt auch — dort gehört ein Diktat ebenso
    /// wenig hin. Ob der Wortlaut noch stimmt, prüft `CodexApprovalWordingTests`
    /// am installierten Codex.
    static func isCodexApproval(_ lines: [String]) -> Bool {
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmpty.isEmpty else { return false }
        func normalized(_ items: [String]) -> String {
            items.map { $0.lowercased() }.joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        let options = nonEmpty.filter(isCodexOptionLine)
        let hint = normalized(Array(nonEmpty.suffix(hintLineCount)))
        if !options.isEmpty, hint.contains("press enter to confirm"), hint.contains("esc to cancel") {
            return true
        }
        // Ab der ersten Option bis unten: So zählen auch umgebrochene Optionen.
        guard let first = nonEmpty.firstIndex(where: isCodexOptionLine) else { return false }
        let dialog = normalized(Array(nonEmpty[first...]))
        return codexApprovalOptions.allSatisfy { dialog.contains($0) }
    }

    /// Feste Optionen der Codex-Freigaben (Codex CLI 0.169.0), klein geschrieben.
    static let codexApprovalOptions = ["yes, proceed", "no, and tell codex what to do differently"]

    /// Nummerierte Option bei Codex: „› 1. Yes, proceed (y)“ oder „  2. …“.
    static func isCodexOptionLine(_ line: String) -> Bool {
        line.range(of: #"^\s*(?:[›>❯]\s*)?\d+\.\s"#, options: .regularExpression) != nil
    }

    /// ← im Claude-Feld: eine Ansicht fängt es ab; sichtbar leeres Feld
    /// sperrt, sichtbarer Text gibt frei; sonst die Schätzung des Trackers.
    static func fieldMayHaveText(screen: ControllerScreenSnapshot?, tracker: Bool) -> Bool {
        if screen?.openView != nil { return true }
        return fieldHasText(screen: screen, tracker: tracker)
    }

    /// Steht Text im Eingabefeld (R1 + Kreuz)? Wie `fieldMayHaveText`, aber
    /// ohne die Ansicht: Eine offene Ansicht sagt nichts über das Feld.
    static func fieldHasText(screen: ControllerScreenSnapshot?, tracker: Bool) -> Bool {
        if let field = screen?.promptField {
            if field.isEmpty { return false }
            if field.hasText { return true }
        }
        return tracker
    }

    // MARK: - Ansichten

    /// Muster der Hinweiszeilen. Jede Ansicht braucht mehrere Teile desselben
    /// Hinweises, jeweils in der ausführlichen oder der knappen Schreibweise.
    static func openView(dimHintLines: [String], hasPromptBox: Bool) -> ControllerOpenView? {
        // Bindestriche und Mehrfach-Leerzeichen vereinheitlichen; alles klein.
        let text = dimHintLines.map { $0.lowercased() }.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        func has(_ needles: String...) -> Bool { needles.allSatisfy { text.contains($0) } }
        // Die Auswahl in der Fußzeile lässt das Eingabefeld stehen.
        if has("to stop all agents"), has("esc to collapse") || has("esc collapse") { return .footerSelection }
        // Die übrigen Ansichten ersetzen das Eingabefeld.
        guard !hasPromptBox else { return nil }
        if has("showing detailed transcript"), has("ctrl+o to toggle") || has("ctrl+o toggle") { return .transcript }
        if has("x to stop", "s to save", "esc to close") || has("x stop", "s save", "esc close") { return .workflows }
        if has("enter to continue", "esc to cancel") || has("enter continue", "esc cancel") { return .rewind }
        if has("enter to view", "x to stop", "esc to close") || has("enter view", "x stop", "esc close")
            || has("x to stop", "esc to go back") || has("x stop", "esc go back") {
            return .tasks
        }
        return nil
    }

    /// Zeichen eines Dialogs von Claude (Freigabe, Rückfrage-Tool, Plan
    /// freigeben) unter einem vermeintlichen Feld: eine nummerierte
    /// Auswahlzeile („❯ 1. Yes“, „  2. No“) oder die Frage dazu. Nicht dabei
    /// sind Hinweise wie „esc to cancel“ oder „esc cancel“: Die stehen auch in
    /// der Fußzeile unter dem echten Feld („opening… · esc to cancel“,
    /// „Continuing automatically … · esc to cancel“, „enter save · esc
    /// cancel“), und Dialoge zeigen ihre Hinweiszeile nicht immer (Claude Code
    /// 2.1.323). Gesucht im ganzen Text: Ein Treffer macht nur vorsichtiger.
    static let dialogQuestions = ["do you want to proceed", "would you like to proceed"]

    /// Claudes Frage-Dialog (AskUserQuestion), gemessen an Claude Code 2.1.325:
    /// nummerierte Optionen, darunter die Hinweiszeile „Enter to select ·
    /// ↑/↓ to navigate · Esc to cancel“ (bei mehreren Fragen „Tab/Arrow keys
    /// to navigate“). Eine Freigabe hat „Do you want to proceed?“ und eine
    /// andere Hinweiszeile („Esc to cancel · Tab to amend“). Ohne Hinweiszeile
    /// gilt es nicht als Frage — dann bleibt das Diktat in der Zwischenablage.
    static func isQuestionDialog(_ lines: [String]) -> Bool {
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard nonEmpty.contains(where: isOptionLine) else { return false }
        // Positiver Anker: die feste Option „Chat about this“ oder die
        // Kopfzeile mit Kästchen (☐ ☒ ✔) — beides gibt es nur im Frage-Dialog.
        let anchored = nonEmpty.contains { line in
            (isOptionLine(line) && line.lowercased().contains("chat about this"))
                || line.contains("☐") || line.contains("☒")
        }
        guard anchored else { return false }
        func normalized(_ items: [String]) -> String {
            items.map { $0.lowercased() }.joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        let all = normalized(nonEmpty)
        guard !dialogQuestions.contains(where: { all.contains($0) }),
              !approvalMarkers.contains(where: { all.contains($0) }) else { return false }
        let hint = normalized(Array(nonEmpty.suffix(hintLineCount)))
        let selects = hint.contains("enter to select") || hint.contains("enter select")
        let navigates = hint.contains("to navigate") || hint.contains(" navigate")
        return selects && navigates
    }

    /// Wörter, die nur in Freigaben stehen (Bearbeiten, Schreiben, Abrufen,
    /// MCP, Plan): Steht eines davon unten, ist es nie die Frage.
    static let approvalMarkers = [
        "do you want to", "tab to amend", "don't ask again", "allow all", "shift+tab", "yes, and",
    ]

    static func dialogBelow(_ lines: [String]) -> Bool {
        if lines.contains(where: isOptionLine) { return true }
        let text = lines.map { $0.lowercased() }.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return dialogQuestions.contains { text.contains($0) }
    }

    /// Nummerierte Auswahlzeile eines Dialogs: „❯ 1. Yes“, „  2. No“, auch im
    /// alten Rahmen („│ ❯ 1. Yes“).
    static func isOptionLine(_ line: String) -> Bool {
        line.range(of: #"^[\s│]*(?:[❯>]\s*)?\d+\.\s"#, options: .regularExpression) != nil
    }

    // MARK: - Eingabefeld

    /// Trennlinien über und unter dem Feld (Zeilen-Indizes).
    struct PromptBox: Equatable {
        var upper: Int
        var lower: Int
    }

    /// Sucht von unten das Feld: zwei Trennlinien, dazwischen mindestens eine
    /// Zeile, die erste beginnt mit dem Prompt (`❯` oder `>`, auch im alten
    /// Rahmen mit `│`). Ist diese Zeile eine Auswahl („❯ 1. Yes“), ist das ein
    /// Dialog im Rahmen und kein Feld; dann gibt es keins (die Suche geht nicht
    /// weiter nach oben in die Ausgabe). Grenze: Ein Entwurf, der mit „1. “
    /// beginnt, gilt so auch nicht als Feld — das macht nur vorsichtiger.
    static func promptBox(in lines: [String]) -> PromptBox? {
        let rules = lines.indices.filter { isRule(lines[$0]) }
        guard rules.count >= 2 else { return nil }
        for index in stride(from: rules.count - 1, through: 1, by: -1) {
            let lower = rules[index]
            let upper = rules[index - 1]
            guard lower - upper >= 2 else { continue }
            guard promptStart(lines[upper + 1]) != nil else { continue }
            return isOptionLine(lines[upper + 1]) ? nil : PromptBox(upper: upper, lower: lower)
        }
        return nil
    }

    static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 10 else { return false }
        let ruleCount = trimmed.filter { ruleCharacters.contains($0) }.count
        if ruleCount * 10 >= trimmed.count * 9 { return true }
        return isNamedRule(line)
    }

    private static let ruleCharacters: Set<Character> = ["─", "━", "╭", "╮", "╰", "╯"]
    /// Längster Name, den eine Linie tragen darf.
    static let maxRuleLabel = 48

    /// Claude schreibt den Namen der Sitzung (`claude --name`, WM8-85) in die
    /// obere Linie des Eingabefelds. Gemessen an 2.1.325 mit einem Namen von
    /// 32 Zeichen (L):
    /// - ab L+6 Spalten: „───── name ─“ (drei und mehr Linienzeichen links)
    /// - L+5: „── name ─“, L+4: „─ name ─“, L+3: „ name ─“ (links nichts)
    /// - darunter gekürzt: „ wm8-100-gus-nachrichten-f0… ─“
    /// Erlaubt ist genau ein kurzer Text mit Leerzeichen davor und danach,
    /// rechts mindestens ein Linienzeichen. Links weniger als drei nur, wenn
    /// der Text kein Leerzeichen enthält (Namen der App haben keines) und
    /// rechts genau ein „─“ steht (so in allen gemessenen Formen); links
    /// keines nur, wenn die Zeile mit einem Leerzeichen beginnt. Sonst hielte
    /// die Regel auch „  Zusammenfassung ─────“ oder „╭─ Titel ─╮“ für eine Linie.
    static func isNamedRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let characters = Array(trimmed)
        let leading = characters.prefix { ruleCharacters.contains($0) }.count
        let trailing = characters.reversed().prefix { ruleCharacters.contains($0) }.count
        guard trailing >= 1, leading + trailing < characters.count else { return false }
        let middle = characters[leading..<(characters.count - trailing)]
        guard middle.last == " ", leading == 0 || middle.first == " " else { return false }
        let label = String(middle).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label.count <= maxRuleLabel,
              !label.contains(where: { ruleCharacters.contains($0) }) else { return false }
        if leading >= 3 { return true }
        guard trailing == 1, characters.last == "─", !label.contains(" ") else { return false }
        return leading > 0 || line.first == " "
    }

    /// Spalte, an der der Text nach dem Prompt-Zeichen beginnt. „!“ ist der
    /// Shell-Modus von Claude Code (am 16.11.2026 an 2.1.325 abgelesen: „! git
    /// sta“ zwischen den Linien, darunter „! for shell mode“). Ohne ihn fand der
    /// Leser dort kein Feld, und ein halb getippter Befehl ging mit einer
    /// Meldung als Shell-Befehl hinaus (WM8-123).
    static func promptStart(_ line: String, plain: String? = nil) -> Int? {
        let characters = Array(line)
        var index = 0
        while index < characters.count, characters[index] == " " || characters[index] == "│" { index += 1 }
        guard index < characters.count, ["❯", ">", "!"].contains(characters[index]) else { return nil }
        index += 1
        if index < characters.count, characters[index] == " " { return index + 1 }
        // Hinter ❯ steht in Claude Code 2.1.354 ein geschütztes Leerzeichen.
        // Auch beim grauen Vorschlag steht der Cursor am Anfang. Das verzögerte
        // Enter muss dann noch auf den Paste warten. Sichtbarer Entwurf mit
        // Cursor davor: `hasText` darf ihn nicht als Platzhalter behandeln.
        if characters[index - 1] == "❯", index < characters.count, characters[index] == "\u{a0}",
           (plain ?? line).dropFirst(index + 1).allSatisfy({ $0 == " " }) { return index + 1 }
        return index
    }

    private static func field(in lines: [ControllerScreenLine], box: PromptBox, cursor: (row: Int, col: Int)?) -> ControllerPromptField {
        let firstRow = box.upper + 1
        let rows = box.lower - box.upper - 1
        // Wo der Text beginnt, sagt die volle Zeile (das „❯“ ist abgeblendet);
        // ob Text dasteht, die Fassung ohne Abgeblendetes.
        let start = promptStart(lines[firstRow].full, plain: lines[firstRow].plain) ?? 0
        var content = String(Array(lines[firstRow].plain).dropFirst(start))
        for row in (firstRow + 1)..<box.lower { content += " " + lines[row].plain }
        let isEmpty = content.replacingOccurrences(of: "│", with: " ")
            .trimmingCharacters(in: .whitespaces).isEmpty
        // Dieselbe Prüfung über die volle Fassung: auch Abgeblendetes zählt.
        var full = String(Array(lines[firstRow].full).dropFirst(start))
        for row in (firstRow + 1)..<box.lower { full += " " + lines[row].full }
        // Im rahmenlosen Prompt zählt selbst ein abgeblendeter senkrechter
        // Strich als Inhalt. Nur beim alten Kasten gehört er zum Rahmen.
        let isBlank = lines[firstRow].full.hasPrefix("❯\u{a0}")
            ? full.allSatisfy { $0 == " " }
            : full.replacingOccurrences(of: "│", with: " ").trimmingCharacters(in: .whitespaces).isEmpty
        var cursorRow: Int?
        var cursorAtStart = false
        if let cursor, cursor.row >= firstRow, cursor.row < box.lower {
            cursorRow = cursor.row - firstRow
            cursorAtStart = cursorRow == 0 && cursor.col <= start
        }
        return ControllerPromptField(rows: rows, cursorRow: cursorRow, cursorAtStart: cursorAtStart, isEmpty: isEmpty,
                                     isBlank: isBlank, text: full)
    }
}
