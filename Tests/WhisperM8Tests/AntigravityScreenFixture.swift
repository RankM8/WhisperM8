@testable import WhisperM8

/// Bildschirme von agy 1.5.20, mit SwiftTerm nachgerendert (WM8-142).
/// Nur der Aufbau: Linien (`=RULE=`), Feldinhalt, Bedienhinweise; alles
/// andere ist durch „x“ ersetzt.
enum AntigravityScreenFixture {
    struct Screen {
        var cols: Int
        var cursor: (row: Int, col: Int)
        var alternate = false
        var text: String

        var lines: [String] {
            text.split(separator: "\n", omittingEmptySubsequences: false).map {
                $0 == "=RULE=" ? String(repeating: "─", count: cols) : String($0)
            }
        }

        var reading: AntigravityInputScreen {
            .read(lines: lines, cursor: cursor, cols: cols, alternate: alternate)
        }
    }

    // Modi `auto` und `plan` (M4): blasser Hinweis im leeren Feld, Fußzeile mit Modus.
    static let autoStart = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Auto mode: edits & safe commands auto-approved (shift+tab to cycle)
        =RULE=
        ? for shortcuts                                                                               auto x xxxxxx x xxxx x xxx
        """#)

    static let planStart = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Plan mode: research & plan only (shift+tab to cycle)
        =RULE=
        ? for shortcuts                                                                               plan x xxxxxx x xxxx x xxx
        """#)

    static let autoDraft = Screen(cols: 120, cursor: (row: 2, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > entwurf eins
        =RULE=
                                                                                                      auto x xxxxxx x xxxx x xxx
        """#)

    static let planDraft = Screen(cols: 120, cursor: (row: 2, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > entwurf eins
        =RULE=
                                                                                                      plan x xxxxxx x xxxx x xxx
        """#)

    static let mediumAutoStart = Screen(cols: 60, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Auto mode: edits & safe commands auto-approved (shift+...
        =RULE=
        ? for shortcuts                   auto x xxxxxx x xxxx x xxx
        """#)

    static let smallAutoStart = Screen(cols: 40, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Auto mode: edits & safe commands a...
        =RULE=
        ? for shortcuts
        """#)

    static let smallPlanStart = Screen(cols: 40, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Plan mode: research & plan only (s...
        =RULE=
        ? for shortcuts
        """#)

    static let smallPlanDraft = Screen(cols: 40, cursor: (row: 2, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > entwurf eins
        =RULE=
                      plan x xxxxxx x xxxx x xxx
        """#)

    /// Nach einem Ctrl+C im leeren Feld, bei 89×40 (`auto`). Mit dem
    /// blassen Hinweis nach dem Start, wie aufgenommen.
    static let exitHint = Screen(cols: 89, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Auto mode: edits & safe commands auto-approved (shift+tab to cycle)
        =RULE=
        press ctrl+c again to exit                                    auto x xxxxxx x xxxx x xxxx
        """#)

    static let emptyWithSuggestion = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > xxxxxxxxxxxx xxxxx xxxx xxxxx xxxxxxxxxxxxx xxxxxxxxxx xx xxxxxx
        =RULE=
        ? for shortcuts                                                                       xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let empty = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        >
        =RULE=
        ? for shortcuts                                                                       xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let draft = Screen(cols: 120, cursor: (row: 2, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > entwurf eins
        =RULE=
                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let threeLines = Screen(cols: 120, cursor: (row: 4, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > erste Zeile
          zweite Zeile
          dritte Zeile
        =RULE=
                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let wrapped = Screen(cols: 120, cursor: (row: 3, col: 87), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort
        =RULE=
                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let pastedLines = Screen(cols: 120, cursor: (row: 2, col: 28), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > [Pasted text #1 +24 lines]
        =RULE=
                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let suggestions = Screen(cols: 120, cursor: (row: 2, col: 3), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > /
        =RULE=
        > xxxxxxxx             xxx x xxxxxxxxx xx xxx xxxxxxxxx
          xxxxxxx              xxxx xxxxxxxxx xxxxxx xxxxxx
          xxxxxxxxx            xxxx xxx xxxxxx xxxxxxxxx
          xxxx                 xxx x xxxx xxxxxxxx xxxxxxx xxxxxxxxxxxx xxx xxxxxxx xxxx
          xxxxxxxxxx           xxxx xxxxxxx xxxxx xxx xxxxxxx
           x xx xxxx

          ↑/↓ Navigate · enter Select · tab Complete
        esc to cancel                                                                         xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let help = Screen(cols: 120, cursor: (row: 38, col: 120), alternate: true, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxxxxxxx xxx   xxxxxxx    xxxxxxxx    xxxxxxxxx   xxxx xx xxx xx xxxxxx
        xxxxxxxx xxxxxxxxx
          xxxxxxxxxxxx xx xxxxxxxxx

        > x                               xxxx xxxxx xxxxxxxx
          x x xxxxx                       xxxxxx xxxxxxx xxxxxxxx
          xxxxxxxxxx xxxxxxx xxxxxxxxxxx  xxxxxx xxxxxxx
          xxxxx                           xxxxxx xxxxxxxx
          xxxxx                           xxxx xxxx xxxxxxxx xxxxxx xxxxxxxx xxxxxxx
          xxxxxx xxxxxx                   xxxxx xxxxxxxxxxx
          xxxxxxx xxxxxxxxxxxx            xxxx
          xxxxxxx xxx                     xx xxxx x xxxxxxx
          xxxxxx                          xxxx
          xxxxxxxx                        xx xx xxxxxx
          xxxxxx                          xxxx xxxxxx xx xxxxxxx
          xxxxxxxxx                       xx xx xxx
          xxxxxx                          xxxxxxx xxxxxxxx xxxx
          xxxxxx                          xxxxx xxx xxxxxx
          xxxxxx                          xxxxxx xxxxxxxxxx xxxx
          xxxxxx                          xxxxxx xxxxxxxx
          xxxxxxxxxxxx                    xxxx
          xxxxxx                          xxxx xxxxxx xxxx xxxx xxxxx
          xxxxxx                          xxxxxxx xxx
          xxxxx                           xxxx xxxxxxx xx xxxxxxx
          xx                              xxxxxx
          xx                              xxxxxx
          xx                              xxxxx xxxxx xxxxxxxxx
          xxxxxxxxxx                      xxxx xxxx xxxx
          xxxxxxxxx                       xxxxx xxxx
          xxxxxxxx                        xxxx xxxx xx
          xxxxx xx xx xxxxxx

        Keyboard: ↑/↓ Navigate  ←/→ Switch View  esc Close

                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let model = Screen(cols: 120, cursor: (row: 25, col: 0), alternate: false, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxx xxxxx

          xxxxxxx
                  xxxxxxxxxxxxxxxxxxxx

        > xxxxxx x xxxx         xxxxxxxxx
          xxxxxx x xxxxxx
          xxxxxx x xxxxx
          xxxxxx x xxxxxxxx
          xxxxxxxxxxxx
          xxxxxx xxx xxxxx
          xxxxxx xxxx xxx
          xxxxxx xxxxxx xxx
          xxxxxxx xxxx xxxxxxxx

          xxxxxx  x      xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx      x
                        xxx      xxxxxx      xxxx       xxxxx
                    xxxxxx xxxxxxxxxx xxxxxxx xxxxxxxxx x xxxxx xxx xxxxxxx xxxxx

        Keyboard: ↑/↓ Navigate  ←/→ Effort  enter Select  esc Go Back

                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let skills = Screen(cols: 120, cursor: (row: 34, col: 120), alternate: true, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxx
        xx xxxxxx

        xxxxxx xxx xxxxxx
          xxxxxxxxxx xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx

        xxxxxx xxxxxx x xxxx xxxxxxxxxxxxxxxx
          xxxxxxxxxxxxx xxx xxxx xxx xxxx xxxxx xx xxxx xxxxxxx xxxx xx xxx xxxxxx xx xxxxxxxxx xxxxxxxxx xxxx xxxxx xxxxxx xxx
          xxxxxxxxx xxxx xx xxx xxxxxx xxx xx xxx xxxxxxx xxxxx xxxx xxx xxxxxxxx xxxxxx xxx xxxxxxxxx xxxxxx xx x xxxxxxxxxxxx
          xxxxxxxx xxx xxxx xxx xxxx xxxxx xxxxxxxxxx xxx x xxxxx xxxx xxxxx x xxxxxxxx xxx xxxx xxx x xxx xxxxxxxxxxxx xxx xxx
          xxxxx xxxxx xxx xxxx xxxxx xxx xxxxxxxx xx xxxx xxxxx xx x xxxxxxxxxx xxxxxx xxxxxx xxxxx xxxxxx xxx xxxxxxxxx x xxxx
          xxxxxxxxxxx xxx xxxxxxxx x xxxx xxxxx xxxxxxxxx xxxx xxx xxxx xxx x xxxxxx xxx xxx xx xxx xxxxx xxxx x xxxx xxx xxxxx

        xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx x xxxx xxxxxxxxx
          xxxxxxxxxx xxxxxxxxxx xxx xxxxx x xxxxxxx xxxxx xxx xxxxxxx xx xxxxxxxxx xxxxx x xxxxxx xxxxxxx xx xxxxxxxx xxxx xxxx
          xxxxxxxxxxx xxxxxxxxxx xxxx xxxxxxxx xxxxxx xxx xxxxxx xxxxxxxxxx xxxxxxx xxxxxxxxx xxxxxxxxx xxx xxx xxxx xxxx xxxxx

        xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx x xxxxxxxx
          xxxxxxxxxxxxxxxxxxx xxxxxxxxxxxxx xxxxx xxx xxxxxxxxx xxx xxx xxxxxxxxxxx xxxxxxxxxxxxx xxxxxxx xxx xx xxx x xxxxxxxx
          xxxxxxxxxxxxxxxxxx xxxxxxxx x xxxxxxxxxxxxx xxxxxx xxxxx xxxxxxxxxx xxx xxxxxxx xxx xxxxxx xxxxxxxxxxx xxx x xxxxxxxx
          xxxxxxxx xxxxxxxxxxx xxxxxxxxxxx xxxxx xx xxxxxx xxx xxxxxx x xxxxxxxxx xxxxxxxxxx xxxxxxxxxxx xxx xxxxxxx x xxxxxxxx
          xxxxxxxxxxxxxxxxxxxxxxx xxxxxxxx xxx xxxxxx xxx xxxxxxxx xxxxxxx xxxxx xxxxxxxxx xxxxxxxxxx xxx xxxxxxxxxx x xxxxxxxx
          xxxxxxxxxxxxxxxxxx xxxxxxxxxxxxx xxxxxxx xxxxxx xxxxxxxxx xx xxxxxx xxxxxx xxxxxx xxxxxx xxx xxxxxxxxx xxx x xxxxxxxx
          xxxxxxxxxxxxx xxx xx xxxxx xxx xxx x xxxxxxx xxxxxxxx xxxxxx xxxx xxx xxxxxxxxxxxxxx xxxxx x xxxxxx xxxxxx x xxxxxxxx
          xxx xxxxxx xxxxxxxx x xxxxx xxxxxx xxx x xxxxxx xxxxxxx xxxxxx xxxxxxx xx xxxxxxxx xx xxx xxxxx xxxx xxxxx x xxxxxxxx

        Keyboard: ↑/↓ Navigate  enter View  esc Cancel

                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let working = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""
        x  xxxxxxxxxxxxx
        =RULE=
        >
        =RULE=
        esc to cancel                                                                         xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let afterTurn = Screen(cols: 120, cursor: (row: 2, col: 2), alternate: false, text: #"""

        =RULE=
        >
        =RULE=
        ? for shortcuts                                                                       xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let permission = Screen(cols: 120, cursor: (row: 13, col: 0), alternate: false, text: #"""
        xxxxxxx
        =RULE=

        xxxxxxxxxx xxxxxxxxxx xxxx
           xxxx xxxxxxxxxxxxxxxxxxxxxxxx

        xxx xxxx xxxxxxxx
        > xx xxxx xxx xxxxxxx
          xx xxxx xxx xxxxxx xxxxx xx xxxx xxxxxxxxxxxx xxx xxxxxxxx xxxx xxxxx xxxx xxxxxx
          xx xxxx xxx xxxxxx xxxxx xxx xxxxxxxx xxxx xxxxx xxxx xxxxxx xxxxxxxx xx xxxxxxxxxxxxxx
          xx xxx xxxxxx

          ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command
        esc to cancel                                                                         xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let question = Screen(cols: 120, cursor: (row: 10, col: 0), alternate: false, text: #"""
        xxxxxxxx
        =RULE=

        xxxxxxxx xxxx xxx xx xxxxx

        > xx xxx
          xx xxxx
          xx xxxxxxxxxxx

          ↑/↓ Navigate · enter Select · esc Skip
        esc to cancel                                                                         xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumEmpty = Screen(cols: 60, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > xxxxxxxxxxxx xxxxx xxxx xxxxx xxxxxxxxxxxxx xxxxxxxxxxxxx
        =RULE=
        ? for shortcuts           xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumThreeLines = Screen(cols: 60, cursor: (row: 4, col: 14), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > erste Zeile
          zweite Zeile
          dritte Zeile
        =RULE=
                                  xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumSuggestions = Screen(cols: 60, cursor: (row: 2, col: 3), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > /
        =RULE=
        > xxxxxxxx             xxx x xxxxxxxxx xx xxx xxxxxxxxx
          xxxxxxx              xxxx xxxxxxxxx xxxxxx xxxxxx
          xxxxxxxxx            xxxx xxx xxxxxx xxxxxxxxx
          xxxx                 xxx x xxxx xxxxxxxx xxxxxxx xxxxxxxx
          xxxxxxxxxx           xxxx xxxxxxx xxxxx xxx xxxxxxx
           x xx xxxx

          ↑/↓ Navigate · enter Select · tab Complete
        esc to cancel             xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumHelp = Screen(cols: 60, cursor: (row: 18, col: 56), alternate: true, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxxxxxxx xxx   xxxxxxx    xxxxxxxx    xxxxxxxxx
        xxxxxxxx xxxxxxxxx
          xxxxxxxxxxxx xx xxxxxxxxx

        > x                               xxxx xxxxx xxxxxxxx
          x x xxxxx                       xxxxxx xxxxxxx xxxxxxxx
          xxxxxxxxxx xxxxxxx xxxxxxxxxxx  xxxxxx xxxxxxx
          xxxxx                           xxxxxx xxxxxxxx
          xxxxx                           xxxx xxxx xxxxxxxx xxxxx
          xxxxxx xxxxxx                   xxxxx xxxxxxxxxxx
          xxxxxxx xxxxxxxxxxxx            xxxx
          xxxxxxx xxx                     xx xxxx x xxxxxxx
          xxxxxx                          xxxx
          xxxxxxxx                        xx xx xxxxxx
          xxxxxx                          xxxx xxxxxx xx xxxxxxx
        """#)

    static let mediumModel = Screen(cols: 60, cursor: (row: 19, col: 27), alternate: false, text: #"""
        =RULE=
        >
        =RULE=
        xxxxxx xxxxx

          xxxxxxx
                  xxxxxxxxxxxxxxxxxxxx

        > xxxxxx x xxxx         xxxxxxxxx
          xxxxxx x xxxxxx
          xxxxxx x xxxxx

          xxxxxx  x      xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx      x
                        xxx      xxxxxx      xxxx       xxxxx
          xxxx xx x xxxxxx

        Keyboard: ↑/↓ Navigate  ←/→ Effort  enter Select
          esc Go Back

                                  xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumSkills = Screen(cols: 60, cursor: (row: 18, col: 46), alternate: true, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxx
        xx xxxxxx

        xxxxxx xxx xxxxxx
          xxxxxxxxxx xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx

        xxxxxx xxxxxx x xxxx xxxxxxxxxxxxxxxx
          xxxxxxxxxxxxx xxx xxxx xxx xxxx xxxxx xx xxxx xxxxxxx xxx
          xxxxxxxxx xxxx xx xxx xxxxxx xxx xx xxx xxxxxxx xxxxx xxx
          xxxxxxxx xxx xxxx xxx xxxx xxxxx xxxxxxxxxx xxx x xxxxxxx
          xxxx xx xx xxxxxx

        Keyboard: ↑/↓ Navigate  enter View  esc Cancel
        """#)

    static let smallEmptyWithSuggestion = Screen(cols: 40, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > xxxxxxxxxxxx xxxxx xxxx xxxxx xxxxxxx
        =RULE=
        ? for shortcuts
        """#)

    static let smallWrapped = Screen(cols: 40, cursor: (row: 7, col: 27), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort Wort Wort
          Wort Wort Wort Wort Wort
        =RULE=
              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let smallPastedLines = Screen(cols: 40, cursor: (row: 2, col: 28), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > [Pasted text #1 +24 lines]
        =RULE=
              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let smallSuggestions = Screen(cols: 40, cursor: (row: 1, col: 3), alternate: false, text: #"""
        =RULE=
        > /
        =RULE=
        > xxxxxxxx             xxx x xxxxxxxxxx
          xxxxxxx              xxxx xxxxxxxxxxx
          xxxxxxxxx            xxxx xxx xxxxxxx
          xxxx                 xxx x xxxx xxxxx
          xxxxxxxxxx           xxxx xxxxxxx xxx
           x xx xxxx

          ↑/↓ Navigate · enter Select · tab Comp
        esc to cancel
        """#)

    static let smallModel = Screen(cols: 40, cursor: (row: 11, col: 0), alternate: false, text: #"""
                  xxxxxxxxxxxxxxxxxxxx

        > xxxxxx x xxxx         xxxxxxxxx

          xxxxxx  x     xxxxxxxxxxxxxxxxxxxxxxxx
                       xxx    xxxxxx    xxxx
          xxxx xx x xxxxxx

        Keyboard: ↑/↓ Navigate  ←/→ Effort
          enter Select  esc Go Back

              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let smallSkills = Screen(cols: 40, cursor: (row: 10, col: 40), alternate: true, text: #"""

        =RULE=
        >
        =RULE=
        xxxxxx
        xx xxxxxx

        xxxxxx xxx xxxxxx
          xxxxxxxxxx xxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxx
          xxxxxxx    xxxxxxxxxxxxxxxxxxxxxxxxxxx
        """#)

    static let smallEmpty = Screen(cols: 40, cursor: (row: 2, col: 2), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        >
        =RULE=
        ? for shortcuts
        """#)

    static let mediumCutOff = Screen(cols: 60, cursor: (row: 12, col: 34), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > ↑ 3 more lines
          wort25 wort26 wort27 wort28 wort29 wort30 wort31 wort32
          wort33 wort34 wort35 wort36 wort37 wort38 wort39 wort40
          wort41 wort42 wort43 wort44 wort45 wort46 wort47 wort48
          wort49 wort50 wort51 wort52 wort53 wort54 wort55 wort56
          wort57 wort58 wort59 wort60 wort61 wort62 wort63 wort64
          wort65 wort66 wort67 wort68 wort69 wort70 wort71 wort72
          wort73 wort74 wort75 wort76 wort77 wort78 wort79 wort80
          wort81 wort82 wort83 wort84 wort85 wort86 wort87 wort88
          wort89 wort90 wort91 wort92 wort93 wort94 wort95 wort96
          wort97 wort98 wort99 wort100 wo.
        =RULE=
                                  xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let mediumPastedTwelve = Screen(cols: 60, cursor: (row: 2, col: 28), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > [Pasted text #4 +12 lines]
        =RULE=
                                  xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)

    static let pastedCharacters = Screen(cols: 120, cursor: (row: 2, col: 29), alternate: false, text: #"""
         x xxx xx xxxxxxx
        =RULE=
        > [Pasted text #2 1573 chars]
        =RULE=
                                                                                              xxxxxxxxxxxx x xxxxxx x xxxx x xxx
        """#)
}
