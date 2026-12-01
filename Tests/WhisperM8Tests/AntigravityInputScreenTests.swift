import XCTest
@testable import WhisperM8

/// WM8-142: „idle“ heißt bei agy nicht „Eingabefeld frei“. Geprüft an echten
/// Bildschirmen von agy 1.5.20 (`AntigravityScreenFixture`).
final class AntigravityInputScreenTests: XCTestCase {
    private typealias Fixture = AntigravityScreenFixture
    private typealias Screen = AntigravityInputScreen

    private func field(_ screen: Fixture.Screen, file: StaticString = #filePath, line: UInt = #line) throws -> Screen.Field {
        guard case .text(let field) = screen.reading else {
            XCTFail("\(screen.reading)", file: file, line: line)
            throw XCTSkip("kein Feld")
        }
        return field
    }

    private func words(_ count: Int) -> String {
        var text = "", index = 0
        while text.count < count { text += "wort\(index) "; index += 1 }
        return String(text.prefix(count)).trimmingCharacters(in: .whitespaces) + "."
    }

    private func numbered(_ count: Int) -> String { (0..<count).map { "Zeile \($0) mit Text" }.joined(separator: "\n") }

    // MARK: Ablesen

    func testFreeFieldInAllMeasuredSizes() {
        for screen in [Fixture.empty, Fixture.emptyWithSuggestion, Fixture.afterTurn, Fixture.mediumEmpty,
                       Fixture.smallEmpty, Fixture.smallEmptyWithSuggestion] {
            XCTAssertEqual(screen.reading, .empty, screen.text)
            XCTAssertNil(AntigravityFieldProblem(screen.reading, version: "1.5.20"))
        }
    }

    /// M4: Der blasse Hinweis nach dem Start gilt nie als Entwurf. Ein Entwurf
    /// gilt nie als leer, auch nicht mit dem Cursor am Anfang (Ctrl+A).
    func testAutoAndPlanMode() throws {
        for screen in [Fixture.autoStart, Fixture.planStart, Fixture.mediumAutoStart, Fixture.smallAutoStart,
                       Fixture.smallPlanStart] {
            XCTAssertEqual(screen.reading, .empty, screen.text)
        }
        for var screen in [Fixture.autoDraft, Fixture.planDraft, Fixture.smallPlanDraft] {
            XCTAssertTrue(Screen.shows("entwurf eins", in: try field(screen)))
            screen.cursor.col = 2
            let moved = try field(screen)
            XCTAssertEqual(moved.rows, ["entwurf eins"])
            XCTAssertFalse(Screen.shows("entwurf eins", in: moved), "Cursor steht nicht am Ende")
        }
    }

    /// Der Kern des Befunds: In all diesen Fällen meldet agy „idle“ oder
    /// etwas, das wie Arbeit aussieht, und das Feld nimmt nichts an.
    func testDialogsAreNeverAFreeField() {
        for (name, screen) in [("model", Fixture.model), ("skills", Fixture.skills), ("help", Fixture.help),
                               ("permission", Fixture.permission), ("question", Fixture.question),
                               ("mediumModel", Fixture.mediumModel), ("mediumSkills", Fixture.mediumSkills),
                               ("mediumHelp", Fixture.mediumHelp), ("smallModel", Fixture.smallModel),
                               ("smallSkills", Fixture.smallSkills)] {
            XCTAssertEqual(screen.reading, .dialog, name)
            XCTAssertFalse(screen.reading.fieldHasFocus, name)
        }
    }

    /// `/model` zeigt oben ein leeres „>“ zwischen zwei Linien. Erst der Cursor
    /// macht daraus ein Eingabefeld.
    func testEmptyPromptAboveADialogIsNotEnough() throws {
        let lines = Fixture.model.lines
        let prompt = try XCTUnwrap(lines.firstIndex(of: ">"))
        XCTAssertEqual(lines[prompt - 1], String(repeating: "─", count: 120))
        XCTAssertEqual(lines[prompt + 1], String(repeating: "─", count: 120))
        XCTAssertEqual(Fixture.model.reading, .dialog)
        // Selbst mit dem Cursor dort bliebe es gesperrt: darunter liegt der Dialog.
        let moved = Screen.read(lines: lines, cursor: (row: prompt, col: 2), cols: 120, alternate: false)
        XCTAssertFalse(moved.fieldHasFocus, "\(moved)")
    }

    func testSuggestionsAndWorkAreNotFree() {
        for screen in [Fixture.suggestions, Fixture.mediumSuggestions, Fixture.smallSuggestions] {
            XCTAssertEqual(screen.reading, .suggestions)
            XCTAssertFalse(screen.reading.fieldHasFocus)
        }
        XCTAssertEqual(Fixture.working.reading, .busy(fieldEmpty: true))
        XCTAssertFalse(Fixture.working.reading.fieldHasFocus)
    }

    func testDraftsAreRead() throws {
        XCTAssertEqual(try field(Fixture.draft), .init(rows: ["entwurf eins"], cursorAtEnd: true))
        XCTAssertEqual(try field(Fixture.threeLines), .init(rows: ["erste Zeile", "zweite Zeile", "dritte Zeile"], cursorAtEnd: true))
        XCTAssertTrue(Fixture.draft.reading.fieldHasFocus, "Enter des Nutzers am Controller bleibt möglich")
        XCTAssertEqual(AntigravityFieldProblem(Fixture.draft.reading, version: nil), .draft)
    }

    /// Nach einem agy-Update mit anderem Aufbau: nie frei.
    func testUnknownLayoutsAreNeverFree() {
        let good = Fixture.empty
        func read(_ lines: [String], cursor: (row: Int, col: Int)? = good.cursor, cols: Int = good.cols) -> Screen {
            Screen.read(lines: lines, cursor: cursor, cols: cols, alternate: false)
        }
        XCTAssertEqual(read(good.lines), .empty)
        XCTAssertEqual(read(good.lines, cursor: nil), .unknownLayout)
        XCTAssertEqual(read(good.lines, cursor: (row: 999, col: 2)), .unknownLayout)
        XCTAssertEqual(read(good.lines, cols: 119), .unknownLayout, "Linie nicht über die ganze Breite")
        XCTAssertEqual(read([]), .unknownLayout)
        XCTAssertEqual(read(good.lines.map { $0.hasPrefix(">") ? "❯" : $0 }), .unknownLayout, "anderes Zeichen vor dem Feld")
        XCTAssertEqual(read(good.lines.map { $0.hasPrefix("? for shortcuts") ? "ctrl+c again to exit" : $0 }), .unknownLayout)
        XCTAssertEqual(read(good.lines.filter { !$0.hasPrefix("? for shortcuts") }), .unknownLayout, "keine Fußzeile")
        XCTAssertEqual(read(good.lines + ["noch etwas darunter"]), .unknownLayout)
        XCTAssertEqual(Screen.read(lines: good.lines, cursor: good.cursor, cols: good.cols, alternate: true), .dialog)
        XCTAssertEqual(AntigravityFieldProblem(.unknownLayout, version: "1.6.0"), .layoutUnknown(version: "1.6.0"))
        XCTAssertTrue(AntigravityFieldProblem.layoutUnknown(version: "1.6.0").message.contains("1.6.0"))
        XCTAssertEqual(AntigravityFieldProblem(.scrolledBack, version: nil), .scrolledBack)
    }

    // MARK: Steht unser Text im Feld?

    func testShortTextMustMatchExactly() throws {
        let draft = try field(Fixture.draft)
        XCTAssertTrue(Screen.shows("entwurf eins", in: draft))
        for other in ["entwurf", "entwurf eins1", "entwurf zwei", "", "x entwurf eins"] {
            XCTAssertFalse(Screen.shows(other, in: draft), other)
        }
        XCTAssertTrue(Screen.shows("erste Zeile\nzweite Zeile\ndritte Zeile", in: try field(Fixture.threeLines)))
        let wrapped = String(repeating: "Wort ", count: 40)
        XCTAssertTrue(Screen.shows(wrapped, in: try field(Fixture.wrapped)))
        XCTAssertTrue(Screen.shows(wrapped, in: try field(Fixture.smallWrapped)))
        XCTAssertFalse(Screen.shows(wrapped + "x", in: try field(Fixture.wrapped)))
        var moved = draft
        moved.cursorAtEnd = false
        XCTAssertFalse(Screen.shows("entwurf eins", in: moved), "Cursor nicht am Ende: jemand war im Feld")
    }

    func testPlaceholdersMustHaveTheRightSize() throws {
        let lines = (0..<24).map { "Zeile \($0)" }.joined(separator: "\n")
        XCTAssertTrue(Screen.shows(lines, in: try field(Fixture.pastedLines)))
        XCTAssertTrue(Screen.shows(lines, in: try field(Fixture.smallPastedLines)))
        XCTAssertFalse(Screen.shows(lines + "\nmehr", in: try field(Fixture.pastedLines)))
        XCTAssertTrue(Screen.shows(numbered(12), in: try field(Fixture.mediumPastedTwelve)))
        XCTAssertFalse(Screen.shows(numbered(11), in: try field(Fixture.mediumPastedTwelve)))

        XCTAssertEqual(words(1572).count, 1573)
        XCTAssertTrue(Screen.shows(words(1572), in: try field(Fixture.pastedCharacters)))
        XCTAssertFalse(Screen.shows(words(1573), in: try field(Fixture.pastedCharacters)))
        // Zeichen, nicht Bytes.
        let umlauts = Screen.Field(rows: ["[Pasted text #1 1200 chars]"], cursorAtEnd: true)
        XCTAssertTrue(Screen.shows(String(repeating: "ä", count: 1200), in: umlauts))
        XCTAssertFalse(Screen.shows(String(repeating: "ä", count: 600), in: umlauts))
        // Etwas davor oder dahinter: nicht nur unser Text.
        let extra = Screen.Field(rows: ["a [Pasted text #1 +24 lines]"], cursorAtEnd: true)
        XCTAssertFalse(Screen.shows(lines, in: extra))
    }

    func testCutOffFieldMustShowTheEndOfOurText() throws {
        let cut = try field(Fixture.mediumCutOff)
        XCTAssertEqual(cut.rows.first, "↑ 3 more lines")
        XCTAssertTrue(Screen.shows(words(700), in: cut))
        XCTAssertFalse(Screen.shows(words(700) + "1", in: cut))
        XCTAssertFalse(Screen.shows("ganz anderer Text", in: cut))
        XCTAssertFalse(Screen.shows("xy", in: .init(rows: ["↑ 1 more line", "y"], cursorAtEnd: true)), "zu wenig zu sehen")
    }

    // MARK: Vor dem Enter

    private func step(_ screen: Screen, elapsed: TimeInterval = 0.1, accepts: Bool = true, touched: Bool = false,
                      quiet: Bool = true) -> AntigravityEnterCheck.Step {
        AntigravityEnterCheck.step(screen: screen, text: "entwurf eins", version: "1.5.20", elapsed: elapsed,
                                   acceptsInput: { accepts }, touched: touched, quiet: quiet)
    }

    func testEnterOnlyWhenOurTextIsInTheField() {
        XCTAssertEqual(step(Fixture.draft.reading), .send)
        XCTAssertEqual(step(Fixture.threeLines.reading), .wait)
        XCTAssertEqual(step(Fixture.threeLines.reading, elapsed: 3), .withhold(.notConfirmed))
    }

    /// Nach der Frist nie mehr ein Enter, auch wenn alles passt (Hänger, Schlaf).
    func testNoEnterAfterTheDeadlineEvenIfTheTextMatches() {
        XCTAssertEqual(step(Fixture.draft.reading, elapsed: 2.9), .send)
        for elapsed in [AntigravityEnterCheck.maxWaitSeconds, 30, 3_600] {
            XCTAssertEqual(step(Fixture.draft.reading, elapsed: elapsed), .withhold(.tooLate))
        }
    }

    /// Text in einem offenen Dialog verschwindet: Das Enter bleibt für immer aus.
    func testEnterNeverGoesIntoADialog() {
        for screen in [Fixture.model, .init(cols: 120, cursor: Fixture.skills.cursor, alternate: true, text: Fixture.skills.text),
                       Fixture.permission, Fixture.question, Fixture.suggestions, Fixture.working, Fixture.empty] {
            XCTAssertEqual(step(screen.reading), .wait)
            if case .withhold = step(screen.reading, elapsed: 3) {} else { XCTFail("\(screen.reading)") }
        }
        XCTAssertEqual(step(Fixture.model.reading, elapsed: 3), .withhold(.dialog))
        XCTAssertEqual(step(.unknownLayout, elapsed: 3), .withhold(.layoutUnknown(version: "1.5.20")))
        XCTAssertEqual(step(Fixture.empty.reading, elapsed: 3), .withhold(.notConfirmed), "Text kam nie an")
    }

    func testEnterStopsWhenTheChatWasUsedOrStoppedResting() {
        XCTAssertEqual(step(Fixture.draft.reading, accepts: false), .withhold(.notResting))
        XCTAssertEqual(step(Fixture.draft.reading, touched: true), .withhold(.touched))
        // Kurz vorher getippt oder geklickt: erst Ruhe abwarten.
        XCTAssertEqual(step(Fixture.draft.reading, quiet: false), .wait)
        XCTAssertEqual(step(Fixture.draft.reading, quiet: true), .send)
        XCTAssertEqual(step(Fixture.draft.reading, elapsed: 3, quiet: false), .withhold(.touched))
    }

    // MARK: Nach dem Enter

    func testStartedNeedsAnEmptyFieldAndWork() {
        typealias Check = AntigravityStartCheck
        func verdict(_ screens: [(Screen, Bool)], elapsed: TimeInterval) -> Check.Verdict? {
            var seen = Check.Seen()
            for (screen, working) in screens { Check.note(&seen, screen: screen, workingSinceEnter: working) }
            return Check.evaluate(seen, elapsed: elapsed)
        }
        XCTAssertEqual(verdict([(.busy(fieldEmpty: true), true)], elapsed: 0.4), .started)
        XCTAssertEqual(verdict([(.empty, false), (.dialog, true)], elapsed: 1), .started, "kurzer Turn oder gleich eine Freigabe")
        // Nur eines von beiden ist nie ein Erfolg.
        XCTAssertNil(verdict([(.empty, false)], elapsed: 1))
        XCTAssertEqual(verdict([(.empty, false)], elapsed: 6), .unconfirmed)
        XCTAssertEqual(verdict([(Fixture.draft.reading, true)], elapsed: 6), .unconfirmed)
        XCTAssertEqual(verdict([(.busy(fieldEmpty: false), true)], elapsed: 6), .unconfirmed)
        XCTAssertEqual(verdict([(.dialog, false)], elapsed: 6), .unconfirmed)
        XCTAssertEqual(verdict([], elapsed: 6), .unconfirmed)
    }

    /// Die Statuszeile (Dateizeiten) wird erst gelesen, wenn der Text passt.
    func testStatusLineIsOnlyReadWhenTheTextIsThere() {
        func reads(_ screen: Screen) -> Int {
            var count = 0
            _ = AntigravityEnterCheck.step(screen: screen, text: "entwurf eins", version: nil, elapsed: 0.1,
                                           acceptsInput: { count += 1; return true }, touched: false,
                                           quiet: true)
            return count
        }
        XCTAssertEqual(reads(Fixture.empty.reading), 0)
        XCTAssertEqual(reads(Fixture.draft.reading), 1)
    }

    /// Ein Dialog mit eigenem Textfeld ist kein Eingabefeld.
    func testFooterWithKeyHintsIsADialog() {
        for hint in ["   enter Submit · esc Cancel", "  Esc to go back", "      tab Amend", "  ↑/↓ Navigate", "  Return to send"] {
            var lines = Fixture.draft.lines
            lines[Fixture.draft.cursor.row + 2] = hint
            let reading = Screen.read(lines: lines, cursor: Fixture.draft.cursor, cols: 120, alternate: false)
            XCTAssertEqual(reading, .dialog, hint)
        }
    }

    /// Die echte Fußzeile mit Modus und Modell bleibt ein normales Feld.
    func testNormalFooterIsNoDialog() {
        var lines = Fixture.draft.lines
        lines[Fixture.draft.cursor.row + 2] = String(repeating: " ", count: 80) + "accept-edits · Modell Neon · low"
        let reading = Screen.read(lines: lines, cursor: Fixture.draft.cursor, cols: 120, alternate: false)
        XCTAssertEqual(reading, Fixture.draft.reading)
    }

    /// Das leere Feld sieht frei aus, aber ein weiteres Ctrl+C beendet agy.
    /// Eigener Grund mit Ausweg, sonst gesperrt wie ein unbekannter Aufbau.
    func testExitHintIsLockedWithItsOwnWayOut() {
        XCTAssertEqual(Fixture.exitHint.reading, .exitHint)
        XCTAssertFalse(Screen.exitHint.fieldHasFocus)
        let problem = AntigravityFieldProblem(.exitHint, version: "1.5.20")
        XCTAssertEqual(problem, .exitHint)
        XCTAssertNotEqual(problem?.message, AntigravityFieldProblem.layoutUnknown(version: "1.5.20").message)
        XCTAssertTrue(problem?.message.contains("Ctrl+C") == true)
        XCTAssertEqual(step(.exitHint), .wait)
        XCTAssertEqual(step(.exitHint, elapsed: 3), .withhold(.exitHint))
        // Nur das leere Feld ist gemessen. Ein Entwurf mit dem Cursor weiter rechts
        // oder mehr Zeilen: unbekannt.
        var draft = Fixture.exitHint
        draft.text = draft.text.replacingOccurrences(
            of: "> Auto mode: edits & safe commands auto-approved (shift+tab to cycle)", with: "> entwurf eins")
        draft.cursor.col = 14
        XCTAssertNotEqual(draft.text, Fixture.exitHint.text)
        XCTAssertEqual(draft.reading, .unknownLayout)
        // Ein einzeiliger Entwurf mit dem Cursor am Anfang sieht aus wie das
        // leere Feld mit blassem Hinweis: derselbe Grund, gesperrt.
        draft.cursor.col = 2
        XCTAssertEqual(draft.reading, .exitHint)
        XCTAssertFalse(draft.reading.fieldHasFocus)
        draft.text = draft.text.replacingOccurrences(of: "> entwurf eins", with: "> erste Zeile\n  zweite Zeile")
        draft.cursor = (row: 3, col: 2)
        XCTAssertEqual(draft.reading, .unknownLayout)
        // Auch mit einer weiteren Zeile darunter bleibt es unbekannt.
        XCTAssertEqual(Screen.read(lines: Fixture.exitHint.lines + ["noch etwas darunter"], cursor: (row: 2, col: 2),
                                   cols: 89, alternate: false), .unknownLayout)
    }

    func testRedrawingIsNeverFree() {
        XCTAssertFalse(Screen.redrawing.fieldHasFocus)
        XCTAssertEqual(AntigravityFieldProblem(.redrawing, version: nil), .redrawing)
        XCTAssertEqual(step(.redrawing), .wait)
        XCTAssertEqual(step(.redrawing, elapsed: 3), .withhold(.redrawing))
    }

    /// Vorgemerkte Aufträge gehen von selbst raus; niemand soll sie erneut senden.
    func testProblemsNeverAskToSendAgain() {
        for problem in [AntigravityFieldProblem.dialog, .suggestions, .draft, .scrolledBack, .busy, .recentInput] {
            XCTAssertFalse(problem.message.lowercased().contains("again"), problem.message)
            XCTAssertFalse(problem.message.contains("noch einmal"), problem.message)
        }
    }

    func testEveryProblemHasItsOwnMessage() {
        let all: [AntigravityFieldProblem] = [.dialog, .suggestions, .draft, .scrolledBack, .busy, .layoutUnknown(version: "1.5.20"),
                                              .layoutUnknown(version: nil), .notConfirmed, .touched, .notResting, .recentInput, .exitHint,
                                              .awaitingStatusAfterRestart, .redrawing, .ended, .tooLate]
        XCTAssertEqual(Set(all.map(\.message)).count, all.count)
    }
}
