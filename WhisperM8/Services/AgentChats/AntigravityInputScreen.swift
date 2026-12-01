import Foundation

/// Was agys Bildschirm über das Eingabefeld sagt (WM8-142).
///
/// agys Statuszeile meldet auch bei offenem `/model`, `/skills` oder „?“ ein
/// `idle`. Eingefügter Text ging bei `/model` und `/skills` verloren, ein Enter
/// kann dort etwas auswählen. Deshalb muss der Bildschirm das Feld zeigen.
///
/// Aufbau, gemessen mit agy 1.5.20 bei 120×40, 60×20 und 40×12 in den Modi
/// `accept-edits`, `auto` und `plan` (nachgerendert mit SwiftTerm): Der Cursor steht zwischen zwei Linien über die ganze
/// Breite, das Feld beginnt mit „> “, Folgezeilen sind um zwei Zeichen
/// eingerückt. Darunter steht genau eine Fußzeile: „? for shortcuts“ (leer),
/// links nichts (Text im Feld), „esc to cancel“ (arbeitet) oder nach einem
/// Ctrl+C „press ctrl+c again to exit“ (leer, gesperrt). Bei offener
/// Vorschlagsliste folgen weitere Zeilen. In Dialogen kann oben ebenfalls ein
/// leeres „>“ zwischen zwei Linien stehen, aber ohne Cursor: Nie nur nach „>“
/// suchen. Alles Unbekannte gilt als „nicht frei“.
enum AntigravityInputScreen: Equatable {
    /// Freies, leeres Feld.
    case empty
    case text(Field)
    /// Liste der Befehle oder Dateien unter dem Feld; Enter wählte daraus.
    case suggestions
    case busy(fieldEmpty: Bool)
    /// Dialog, Auswahl oder eigene Ansicht.
    case dialog
    /// Ansicht hochgescrollt: nicht sicher ablesbar.
    case scrolledBack
    /// agy zeichnet gerade neu (synchronisierte Ausgabe oder versteckter
    /// Cursor): Bild ist vielleicht halb fertig.
    case redrawing
    /// Nach einem Ctrl+C im leeren Feld: Ein zweites beendet agy. Gesperrt wie
    /// ein unbekannter Aufbau, nur mit eigenem Ausweg.
    case exitHint
    case unknownLayout

    struct Field: Equatable {
        /// Zeilen ohne „> “ bzw. Einrückung.
        var rows: [String]
        /// Der Cursor steht hinter dem letzten Zeichen.
        var cursorAtEnd: Bool
    }

    /// Nimmt das Feld selbst gerade Tasten an (Cursor darin, darunter nur die
    /// Fußzeile)? Für Enter und Co., die der Nutzer am Controller drückt.
    var fieldHasFocus: Bool {
        switch self {
        case .empty, .text: return true
        case .suggestions, .busy, .dialog, .scrolledBack, .redrawing, .exitHint, .unknownLayout: return false
        }
    }

    /// - Parameters:
    ///   - lines: der ganze lebendige Bildschirm, oben zuerst.
    ///   - cursorRowWidth: belegte Spalten der Cursorzeile; breite Zeichen belegen
    ///     zwei. Fehlt sie, zählt ein Zeichen als eine Spalte.
    ///   - cursorVisible: agy versteckt den Cursor in `/model` und `/skills`
    ///     und bei jedem Neuzeichnen, auch während es arbeitet. Nur ein Feld, das
    ///     Tasten annähme, braucht deshalb einen sichtbaren Cursor.
    ///   - alternate: agy zeigt eine bildschirmfüllende Ansicht.
    static func read(lines: [String], cursorRowWidth: Int? = nil, cursor: (row: Int, col: Int)?, cols: Int,
                     cursorVisible: Bool = true, alternate: Bool) -> Self {
        let screen = layout(lines: lines, cursorRowWidth: cursorRowWidth, cursor: cursor, cols: cols, alternate: alternate)
        return screen.fieldHasFocus && !cursorVisible ? .redrawing : screen
    }

    private static func layout(lines: [String], cursorRowWidth: Int?, cursor: (row: Int, col: Int)?, cols: Int,
                               alternate: Bool) -> Self {
        if alternate { return .dialog }
        let rows = lines.map { line in
            String(line.reversed().drop { $0 == " " || $0 == "\0" }.reversed()).replacingOccurrences(of: "\0", with: " ")
        }
        guard let cursor, rows.indices.contains(cursor.row), let box = box(in: rows, cursor: cursor.row, cols: cols),
              cursor.col >= 2 else {
            return looksLikeDialog(rows) ? .dialog : .unknownLayout
        }
        let below = rows[(box.upperBound + 1)...].filter { !$0.isEmpty }
        guard let footer = below.last else { return .unknownLayout }
        let single = box.count == 1 && cursor.col == 2
        if footer.hasPrefix("esc to cancel") {
            return below.count == 1 ? .busy(fieldEmpty: single) : .suggestions
        }
        guard below.count == 1 else { return looksLikeDialog(rows) ? .dialog : .unknownLayout }
        // Im leeren Feld kann ein blasser Hinweis stehen (Farbe 8, nicht „dim“);
        // der Cursor bleibt davor. Bei einem Entwurf ist die Fußzeile links
        // leer, auch mit dem Cursor am Anfang (Ctrl+A).
        if footer.hasPrefix("? for shortcuts") { return single ? .empty : .unknownLayout }
        // Nur im leeren Feld gemessen; dort blieb der Hinweis mindestens rund 30 s.
        // Ein einzeiliger Entwurf mit dem Cursor am Anfang sieht gleich aus (der
        // blasse Hinweis im leeren Feld ist nur an der Farbe zu erkennen): Dann
        // gilt derselbe Grund. Gesperrt ist beides.
        if footer.hasPrefix("press ctrl+c again to exit") { return single ? .exitHint : .unknownLayout }
        // Links leer, rechts nur Modus und Modell. Bedienhinweise gehören zu
        // einem Dialog mit eigenem Textfeld.
        guard footer.hasPrefix(" ") else { return .unknownLayout }
        if footer.range(of: #"\b(enter|return|esc|escape|tab|ctrl|navigate)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return .dialog
        }
        let width = cursorRowWidth ?? rows[cursor.row].count
        return .text(Field(rows: box.map { String(rows[$0].dropFirst(2)) },
                           cursorAtEnd: cursor.row == box.upperBound - 1 && cursor.col >= width))
    }

    /// Zeilen zwischen den Linien um den Cursor; `upperBound` ist die untere Linie.
    private static func box(in rows: [String], cursor: Int, cols: Int) -> Range<Int>? {
        func isRule(_ row: Int) -> Bool { rows[row].count == cols && rows[row].allSatisfy { $0 == "─" } }
        guard cols > 2, !isRule(cursor),
              let upper = (0..<cursor).last(where: isRule),
              let lower = ((cursor + 1)..<rows.count).first(where: isRule) else { return nil }
        let box = (upper + 1)..<lower
        guard rows[box.lowerBound] == ">" || rows[box.lowerBound].hasPrefix("> "),
              box.dropFirst().allSatisfy({ rows[$0].isEmpty || rows[$0].hasPrefix("  ") }) else { return nil }
        return box
    }

    /// Nur für den Hinweis (Dialog statt „Aufbau nicht erkannt“), nie für eine Freigabe.
    private static func looksLikeDialog(_ rows: [String]) -> Bool {
        let bottom = rows.filter { !$0.isEmpty }.suffix(4).joined(separator: " ").lowercased()
        return ["keyboard:", "navigate", "enter select", "esc to cancel", "esc go back", "esc skip"]
            .contains { bottom.contains($0) }
    }

    // MARK: Steht unser Text im Feld?

    /// Zeigt das Feld genau `text`? Gemessen: Kurzes steht wörtlich da (mit
    /// Umbruch), ab 1000 Zeichen „[Pasted text #2 1573 chars]“, bei vielen
    /// Zeilen „[Pasted text #1 +24 lines]“. Höhere Felder zeigen oben
    /// „↑ 3 more lines“ und darunter nur das Ende. Verglichen wird ohne
    /// Leerraum, weil agy umbricht.
    static func shows(_ text: String, in field: Field) -> Bool {
        guard field.cursorAtEnd else { return false }
        let expected = TerminalPasteSanitizer.sanitize(text)
        if field.rows.count == 1, let pasted = pastedText(field.rows[0]) {
            switch pasted {
            case .lines(let count): return count == expected.split(separator: "\n", omittingEmptySubsequences: false).count
            // Zeichen, nicht Bytes. Ob agy Emojis als ein oder zwei Zeichen
            // zählt, ist nicht gemessen.
            case .characters(let count): return count == expected.unicodeScalars.count || count == expected.utf16.count
            }
        }
        let wanted = WithheldFieldMatch.compact(expected)
        guard !wanted.isEmpty else { return false }
        if field.rows.count > 1, field.rows[0].range(of: #"^↑ \d+ more lines?$"#, options: .regularExpression) != nil {
            let seen = WithheldFieldMatch.compact(field.rows.dropFirst().joined())
            return seen.count >= minimumVisibleEnd && wanted.hasSuffix(seen)
        }
        return WithheldFieldMatch.compact(field.rows.joined()) == wanted
    }

    /// So viel vom Ende muss sichtbar sein, wenn das Feld oben abgeschnitten ist.
    static let minimumVisibleEnd = 20

    private enum PastedText { case lines(Int), characters(Int) }

    private static func pastedText(_ row: String) -> PastedText? {
        func number(_ pattern: String) -> Int? {
            guard row.range(of: pattern, options: .regularExpression) != nil else { return nil }
            return row.split(whereSeparator: { !$0.isNumber }).last.flatMap { Int($0) }
        }
        if let count = number(#"^\[Pasted text #\d+ \+\d+ lines?\]$"#) { return .lines(count) }
        if let count = number(#"^\[Pasted text #\d+ \d+ chars?\]$"#) { return .characters(count) }
        return nil
    }
}

/// Warum die App gerade nichts in agys Feld schreibt oder kein Enter schickt:
/// was sie gesehen hat und was der Nutzer tun kann.
enum AntigravityFieldProblem: Equatable {
    case dialog
    case suggestions
    case draft
    case scrolledBack
    case busy
    /// Aufbau nicht erkannt, etwa nach einem agy-Update.
    case layoutUnknown(version: String?)
    /// Der Text steht nach der Frist nicht (genau so) im Feld.
    case notConfirmed
    /// Seit dem Einfügen wurde getippt, geklickt, eingefügt oder abgeschickt.
    case touched
    /// agy ruht nicht mehr sicher.
    case notResting
    /// Der Nutzer hat den Tab gerade benutzt; der Bildschirm zeigt die Folge
    /// vielleicht noch nicht.
    case recentInput
    /// agy zeigt „press ctrl+c again to exit“.
    case exitHint
    /// Kein Lebenszeichen von agy seit dem Neustart der App (Übernahme ohne
    /// Spur). Kommt aus der Statusprüfung, nicht vom Bildschirm; trägt den
    /// Ausweg zu Diktat, Cmd+V und Ablage.
    case awaitingStatusAfterRestart
    /// Die App hat gerade etwas eingefügt: Ein Enter steht noch aus, oder der
    /// Bildschirm zeigt den Text vielleicht noch nicht.
    case insertPending
    /// Eine Einfügung der App war nie im Feld zu sehen. Sie kann noch kommen,
    /// wenn agy hängt; ein zweiter Text stünde dann daneben.
    case insertUnseen
    case redrawing
    /// Der Tab endete, bevor das Enter hinausging.
    case ended
    /// Die Frist ist um (die App hing, der Mac schlief) oder der Ausgang blieb aus.
    case tooLate

    /// `nil` = Feld frei und leer.
    init?(_ screen: AntigravityInputScreen, version: String?) {
        switch screen {
        case .empty: return nil
        case .text: self = .draft
        case .suggestions: self = .suggestions
        case .busy: self = .busy
        case .dialog: self = .dialog
        case .scrolledBack: self = .scrolledBack
        case .redrawing: self = .redrawing
        case .exitHint: self = .exitHint
        case .unknownLayout: self = .layoutUnknown(version: version)
        }
    }

    var message: String {
        switch self {
        case .dialog:
            return String(localized: "A dialog or view is open in the chat. Close it first.")
        case .suggestions:
            return String(localized: "A list of suggestions is open in the chat. Close it or clear the input field first.")
        case .draft:
            return String(localized: "There is already text in the chat's input field. Send or delete it first.")
        case .scrolledBack:
            return String(localized: "The chat is scrolled up. Scroll to the bottom first.")
        case .busy:
            return String(localized: "The chat is still working.")
        case .layoutUnknown(let version?):
            return String(localized: "The layout of the input field wasn't recognized (agy \(version)).")
        case .layoutUnknown(nil):
            return String(localized: "The layout of the input field wasn't recognized (agy version unknown).")
        case .notConfirmed:
            return String(localized: "The text didn't show up in the input field as expected. Check the chat.")
        case .touched:
            return String(localized: "The chat was used while the text was being inserted. Check the chat.")
        case .notResting:
            return String(localized: "The chat stopped being idle. Check the chat.")
        case .recentInput:
            return String(localized: "The chat was used a moment ago.")
        case .exitHint:
            return String(localized: "agy would quit at the next Ctrl+C. In the chat, type a letter and delete it with Backspace. Don't press Ctrl+C or Enter.")
        case .awaitingStatusAfterRestart:
            return String(localized: "agy hasn't reported since the app restarted, and a resting agy stays silent. If agy rests with an empty input field, type a letter in the chat and delete it with Backspace. Don't press Ctrl+C or Enter.")
        case .insertPending:
            return String(localized: "The app is still inserting text into the chat.")
        case .insertUnseen:
            return String(localized: "Text the app inserted never showed up in the chat. Click into the chat and check it.")
        case .redrawing:
            return String(localized: "The chat is redrawing its screen.")
        case .ended:
            return String(localized: "The chat ended first.")
        case .tooLate:
            return String(localized: "The app couldn't confirm the text in time.")
        }
    }
}

/// Darf nach dem Einfügen das Enter in einen agy-Tab (WM8-142)? Pur; gelesen
/// wird unmittelbar davor, gewartet asynchron.
enum AntigravityEnterCheck {
    enum Step: Equatable {
        case send
        case wait
        case withhold(AntigravityFieldProblem)
    }

    /// Längstens so lange auf den Text im Feld warten. Danach kein Enter.
    static let maxWaitSeconds: TimeInterval = 3

    /// Wie eine Einfügung ausging. `sentAt` ist der Moment des Enters.
    enum Outcome: Equatable {
        case sent(Date)
        case withheld(AntigravityFieldProblem)
    }

    /// - Parameters:
    ///   - quiet: Der Nutzer hat den Tab gerade nicht benutzt (`AntigravityQuietPeriod`).
    ///   - touched: Seit dem Einfügen hat jemand den Tab benutzt.
    static func step(
        screen: AntigravityInputScreen, text: String, version: String?, elapsed: TimeInterval,
        acceptsInput: () -> Bool, touched: Bool, quiet: Bool
    ) -> Step {
        guard !touched else { return .withhold(.touched) }
        var shown = false
        if case .text(let field) = screen { shown = AntigravityInputScreen.shows(text, in: field) }
        // Die Frist gilt immer, auch wenn der Text passt: Nach einem Hänger oder
        // dem Schlaf hat der Absender schon eine Antwort, und das gelesene Bild
        // kann alt sein.
        if elapsed < maxWaitSeconds {
            guard quiet, shown else { return .wait }
            // Erst jetzt: Die Prüfung liest Dateizeiten, nicht bei jedem Nachsehen.
            return acceptsInput() ? .send : .withhold(.notResting)
        }
        if quiet, shown { return .withhold(.tooLate) }
        switch screen {
        case .empty, .text: return .withhold(quiet ? .notConfirmed : .touched)
        default: return .withhold(AntigravityFieldProblem(screen, version: version) ?? .notConfirmed)
        }
    }
}

/// Ist der Auftrag nach dem Enter wirklich gestartet? Nur beides zusammen
/// zählt: Das Feld war danach leer, und agy hat Arbeit gemeldet. Sonst
/// „Ausgang unklar“, nie ein Erfolg und nie eine Wiederholung. Pur.
enum AntigravityStartCheck {
    struct Seen: Equatable {
        var fieldEmpty = false
        var working = false
    }

    enum Verdict: String, Equatable { case started, unconfirmed }

    /// Mit den 3 s davor (`AntigravityEnterCheck`) unter der Frist des Handlers.
    static let windowSeconds: TimeInterval = 4
    static let pollSeconds: TimeInterval = 0.2

    /// Beides kann zu verschiedenen Zeitpunkten zu sehen sein (kurzer Turn).
    static func note(_ seen: inout Seen, screen: AntigravityInputScreen, workingSinceEnter: Bool) {
        if screen == .empty || screen == .busy(fieldEmpty: true) { seen.fieldEmpty = true }
        if workingSinceEnter { seen.working = true }
    }

    /// `nil` = weiter nachsehen.
    static func evaluate(_ seen: Seen, elapsed: TimeInterval) -> Verdict? {
        if seen.fieldEmpty, seen.working { return .started }
        return elapsed >= windowSeconds ? .unconfirmed : nil
    }
}
