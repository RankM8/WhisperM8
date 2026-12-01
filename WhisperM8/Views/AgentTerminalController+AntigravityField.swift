import AppKit
import Foundation

/// Ruhe nach einem Ereignis (WM8-142). Sie endet über die Main Queue, nicht
/// per Uhrvergleich: Nach einem Hänger liefe sonst ein vorher eingereihter
/// Auftrag, bevor agys Ausgabe gelesen ist, und die Frist wäre trotzdem um.
/// Schlafzeit zählt nicht als Ruhe. Kosten: ein kleiner Block je Ereignis, nur bei agy.
@MainActor
final class AntigravityQuietPeriod {
    private(set) var isQuiet = true
    private(set) var lastAt: ContinuousClock.Instant?
    private var generation = 0

    func begin() {
        generation += 1
        isQuiet = false
        lastAt = .now
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + AgentTerminalController.antigravityQuietSeconds) { [weak self] in
            // Noch ein Umlauf: erst die Ausgabe, die schon in der Reihe steht.
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.isQuiet = true
            }
        }
    }
}

/// Was zuletzt in einen agy-Tab ging (WM8-142). Bis der Bildschirm die Folge
/// zeigt, ist er nicht verlässlich.
@MainActor
struct AntigravityInputMarks {
    /// Taste oder Klick des Nutzers.
    let userInput = AntigravityQuietPeriod()
    /// Dasselbe ohne die Editier-Tasten des Controllers: Die ändern nur den
    /// Text im Feld und dürfen schnell aufeinander folgen.
    let userInputBesidesEditing = AntigravityQuietPeriod()
    /// Text, den die App eingefügt hat, mit oder ohne Enter.
    let appInsert = AntigravityQuietPeriod()
    /// Einfügung, deren Enter noch nicht entschieden ist. Ohne Ablauf: Der
    /// Versuch läuft immer, oder der Controller ist weg.
    var enterOutstanding: Date?
    /// Die letzte Einfügung war noch nicht im Feld zu sehen.
    var insertUnseen = false
    /// Erste und letzte Ablesung einer Folge von „zeichnet gerade neu“.
    var redrawing: (since: ContinuousClock.Instant, last: ContinuousClock.Instant)?
    /// Die letzte Einfügung kam, bevor die davor sichtbar war: Im Feld können
    /// zwei Texte stehen. Dann geht kein Enter der App.
    var insertOverlapped = false
}

/// agys Eingabefeld am Bildschirm (WM8-142): Text und Tasten nur, wenn es
/// sichtbar frei ist. Gelesen wird nur der Speicher des Terminals: je Einfügen,
/// solange ein Enter oder der Start noch aussteht (alle 0,1 bzw. 0,2 s,
/// höchstens rund 7 s), je bestätigender oder Editier-Taste am Controller und je
/// Stoß beim Leeren (dort nach den `lstat` der Statusprüfung: drei, mit nur gemerkter
/// Konversation sechs). Nie in einem Body.
extension AgentTerminalController {
    /// So lange nach einer Taste oder einem Klick des Nutzers in diesem Tab geht
    /// weder Text noch Enter der App hinaus: Der Bildschirm zeigt die Folge erst verzögert
    /// (Messung im Plan, Paket 3). Dieselbe Frist gilt nach jeder Einfügung der App.
    nonisolated static let antigravityQuietSeconds: TimeInterval = 0.5

    nonisolated static let antigravityRedrawingLimit: TimeInterval = 5
    /// Länger als der Abstand, in dem die Warteschlange nachsieht (1 s).
    nonisolated static let antigravityRedrawingGap: TimeInterval = 3

    func antigravityInputScreen() -> AntigravityInputScreen {
        guard isRunning else { return .unknownLayout }
        // Erst den Rückstand einer gedrosselten Pane verarbeiten.
        terminal.flushPendingOutput()
        guard !isScrolledBack else { return .scrolledBack }
        PerformanceCounters.shared.count(.controllerScreenRead)
        let screen = ControllerScreenCapture.antigravityScreen(
            of: terminal.getTerminal(), cursorVisible: !terminal.programHidCursor)
        if case .text = screen { antigravityMarks.insertUnseen = false }
        return screen
    }

    var antigravityVersion: String? {
        AgentSessionStatusCoordinator.shared.antigravityBridge.lastLine(for: sessionID)?.version
    }

    /// Nur agy-Tabs: Warum das Feld nicht frei und leer ist; `nil` = frei.
    func antigravityFieldProblem() -> AntigravityFieldProblem? {
        guard command.keyboardProfile == .antigravityChat else { return nil }
        // Sonst stünden zwei Texte im Feld. Ist es oben abgeschnitten, sähe
        // die Prüfung vor dem Enter nur den zweiten.
        guard !antigravityInsertUnsettled else { return .insertPending }
        // Auch vor dem Text: Ein eben geöffneter Dialog ist vielleicht noch nicht gezeichnet.
        guard antigravityMarks.userInput.isQuiet else { return .recentInput }
        let screen = antigravityInputScreen()
        if screen == .redrawing {
            // Dauerhaft versteckter Cursor, etwa nach einem agy-Update: Grund
            // zeigen, statt jede Sekunde still nachzusehen.
            // Liegen die Ablesungen weit auseinander, ist es keine Folge.
            let previous = antigravityMarks.redrawing.flatMap {
                Self.seconds(since: $0.last) < Self.antigravityRedrawingGap ? $0.since : nil
            }
            let since = previous ?? .now
            antigravityMarks.redrawing = (since, .now)
            if Self.seconds(since: since) >= Self.antigravityRedrawingLimit {
                return .layoutUnknown(version: antigravityVersion)
            }
        } else {
            antigravityMarks.redrawing = nil
        }
        if screen == .empty, antigravityMarks.insertUnseen { return .insertUnseen }
        return AntigravityFieldProblem(screen, version: antigravityVersion)
    }

    /// Warum jetzt kein Text in diesen agy-Tab darf; `nil` = darf hinein (oder
    /// kein agy-Tab). Erst agys Statuszeile, dann der Bildschirm.
    func antigravityTextBlock() -> DictationChatState? {
        guard command.keyboardProfile == .antigravityChat else { return nil }
        return Self.antigravityTextBlock(
            status: antigravityStatusBlock(),
            problem: { self.antigravityFieldProblem() })
    }

    /// Pur: Die Statuszeile entscheidet zuerst, dann der Bildschirm.
    nonisolated static func antigravityTextBlock(
        status: DictationChatState?, problem: () -> AntigravityFieldProblem?
    ) -> DictationChatState? {
        status ?? problem().map(DictationChatState.fieldNotFree)
    }

    /// Enter und Co., die der Nutzer selbst am Controller drückt: Sein Entwurf
    /// darf im Feld stehen, aber der Cursor muss darin sein und darunter nur
    /// die Fußzeile. Auch hier muss der Tab kurz in Ruhe gewesen sein; nur
    /// Editier-Tasten dürfen einander schnell folgen.
    func antigravityAcceptsKeys(for key: TerminalControlKey) -> Bool {
        let last = Self.antigravityEditingKeys.contains(key)
            ? antigravityMarks.userInputBesidesEditing : antigravityMarks.userInput
        return last.isQuiet && antigravityRests() && antigravityInputScreen().fieldHasFocus
    }

    /// Eine Taste oder ein Klick des Nutzers in diesem Tab.
    /// - Parameter editing: Editier-Taste vom Controller, die die Feldprüfung
    ///   bestanden hat.
    func noteAntigravityUserInput(editing: Bool = false) {
        guard command.keyboardProfile == .antigravityChat else { return }
        antigravityMarks.userInput.begin()
        if !editing { antigravityMarks.userInputBesidesEditing.begin() }
        // Der Nutzer war im Tab und sieht, was dort steht.
        antigravityMarks.insertUnseen = false
    }

    /// Die App fügt gleich Text ein, mit oder ohne Enter. Vor dem Schreiben rufen.
    /// - Parameter viaPasteKey: Cmd+V der App. Ob es hier ankommt, entscheidet
    ///   AppKit; deshalb nur die kurze Ruhe. Kommt es an, meldet es der Tab
    ///   (`noteAntigravityActivity`).
    func noteAntigravityInsert(viaPasteKey: Bool = false) {
        guard command.keyboardProfile == .antigravityChat else { return }
        antigravityMarks.insertOverlapped = antigravityInsertUnsettled || antigravityMarks.insertUnseen
        antigravityMarks.appInsert.begin()
        if !viaPasteKey { antigravityMarks.insertUnseen = true }
    }

    /// Etwas geht ohne sichtbare Folge in den Tab (`paste:`, Esc der App): nur
    /// Ruhe. Eine noch nicht sichtbare Einfügung bleibt gemerkt.
    /// - Parameter withText: Dabei kam Text ins Feld, auch aus Cmd+V der App.
    func noteAntigravityActivity(withText: Bool = false) {
        guard command.keyboardProfile == .antigravityChat else { return }
        antigravityMarks.userInput.begin()
        antigravityMarks.userInputBesidesEditing.begin()
        if withText { antigravityMarks.insertUnseen = true }
    }

    /// Wartet noch ein Enter, oder ist die letzte Einfügung der App so frisch,
    /// dass der Bildschirm sie vielleicht noch nicht zeigt?
    private var antigravityInsertUnsettled: Bool {
        antigravityMarks.enterOutstanding != nil || Self.enterPending(for: sessionID)
            || !antigravityMarks.appInsert.isQuiet
    }

    /// Läuft auch im Schlaf weiter und lässt sich nicht verstellen.
    nonisolated static func seconds(since instant: ContinuousClock.Instant) -> TimeInterval {
        let parts = instant.duration(to: .now).components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    /// Beobachtet Klicks in das Terminal. Nur bei agy, sonst kein Monitor.
    func installAntigravityClickMonitor() {
        guard command.keyboardProfile == .antigravityChat, antigravityClickMonitor == nil else { return }
        antigravityClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.noteAntigravityClick(event)
            return event
        }
    }

    /// Zählt nur Klicks in den Text des Terminals. Pille und Notizkarte liegen
    /// in seiner Fläche darüber, Scroll- und Suchleiste sind Kinder von ihm:
    /// Wer sie anklickt, hat nicht nachgesehen. Pille und Scrollen ans Ende
    /// stoßen gleich danach die Warteschlange an.
    func noteAntigravityClick(_ event: NSEvent) {
        guard let window = terminal.window, event.window === window, let content = window.contentView else { return }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard Self.antigravityClickCounts(hit: content.hitTest(point), terminal: terminal) else { return }
        noteAntigravityUserInput()
    }

    /// Nicht nur das Terminal selbst: Mit Metal liegt eine Zeichenfläche darin.
    static func antigravityClickCounts(hit: NSView?, terminal: NSView) -> Bool {
        var view = hit
        while let current = view, current !== terminal {
            // SwiftTerms Suchleiste ist eine `NSVisualEffectView` und intern, also
            // nicht am Typ zu erkennen. Das gilt nur, solange unter dem Terminal
            // keine andere liegt: Klicks darauf zählten sonst nicht mehr.
            if current is NSScroller || current is NSVisualEffectView { return false }
            view = current.superview
        }
        return view === terminal
    }

    // MARK: Enter nach dem Einfügen

    /// Schickt das Enter erst, wenn unser Text sichtbar im Feld steht. Wartet
    /// asynchron, höchstens `AntigravityEnterCheck.maxWaitSeconds`; danach
    /// bleibt das Enter aus.
    func scheduleAntigravityEnter(text: String) {
        let pastedAt = Date()
        // `overlapped` gilt für genau diese Einfügung (`noteAntigravityInsert`
        // lief im selben Durchlauf). Zweite Sicherung, falls ein Weg die
        // Textprüfung auslässt.
        let marks = (writes: composerDraft.programmaticWrites, resets: composerDraft.fieldResets,
                     overlapped: antigravityMarks.insertOverlapped)
        Self.pendingEnterSince[sessionID] = pastedAt
        antigravityMarks.enterOutstanding = pastedAt
        attemptAntigravityEnter(text: text, pastedAt: pastedAt, started: .now, marks: marks,
                                after: DelayedEnterLanding.firstDelaySeconds)
    }

    private func attemptAntigravityEnter(text: String, pastedAt: Date, started: ContinuousClock.Instant,
                                         marks: (writes: Int, resets: Int, overlapped: Bool),
                                         after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let key = AntigravityPaste(sessionID: self.sessionID, pastedAt: pastedAt)
            // Entschieden ist es auf jedem Weg außer „weiter warten“.
            var waiting = false
            defer { if !waiting, self.antigravityMarks.enterOutstanding == pastedAt { self.antigravityMarks.enterOutstanding = nil } }
            guard Self.pendingEnterSince[self.sessionID] == pastedAt else {
                // Ein neuerer Einfüge-Block hat übernommen.
                Self.noteAntigravityEnter(.withheld(.touched), for: key)
                return
            }
            guard self.isRunning else {
                Self.pendingEnterSince[self.sessionID] = nil
                Self.noteAntigravityEnter(.withheld(.ended), for: key)
                return
            }
            let draft = self.composerDraft
            let userInput = self.antigravityMarks.userInput
            let screen = self.antigravityInputScreen()
            let step = AntigravityEnterCheck.step(
                screen: screen, text: text, version: self.antigravityVersion,
                elapsed: Self.seconds(since: started),
                acceptsInput: { self.antigravityRests() },
                touched: marks.overlapped || draft.programmaticWrites != marks.writes || draft.fieldResets != marks.resets
                    || (userInput.lastAt.map { $0 >= started } ?? false),
                quiet: userInput.isQuiet)
            switch step {
            case .wait:
                waiting = true
                self.attemptAntigravityEnter(text: text, pastedAt: pastedAt, started: started, marks: marks,
                                             after: DelayedEnterLanding.pollSeconds)
            case .withhold(let problem):
                Self.pendingEnterSince[self.sessionID] = nil
                Self.noteAntigravityEnter(.withheld(problem), for: key)
                self.withholdAntigravityEnter(problem, text: text)
            case .send:
                Self.pendingEnterSince[self.sessionID] = nil
                self.noteAntigravityEnterSent()
                Self.noteAntigravityEnter(.sent(Date()), for: key)
                self.terminal.send([0x0D])
            }
        }
    }

    /// Eine Einfügung; der Zeitpunkt unterscheidet mehrere im selben Tab.
    struct AntigravityPaste: Hashable {
        var sessionID: UUID
        var pastedAt: Date
    }

    @MainActor static func noteAntigravityEnter(_ outcome: AntigravityEnterCheck.Outcome, for paste: AntigravityPaste) {
        // Diktate holen ihr Ergebnis nicht ab.
        antigravityEnterOutcomes = antigravityEnterOutcomes.filter { Date().timeIntervalSince($0.key.pastedAt) < 60 }
        antigravityEnterOutcomes[paste] = outcome
    }

    /// Direkt nach `sendPrompt` im selben Main-Thread-Durchlauf lesen.
    @MainActor static func currentAntigravityPaste(_ sessionID: UUID) -> AntigravityPaste? {
        pendingEnterSince[sessionID].map { AntigravityPaste(sessionID: sessionID, pastedAt: $0) }
    }

    /// Wartet, bis feststeht, ob das Enter dieser Einfügung hinausging. Ohne
    /// Vermerk in der Frist ging keins hinaus und geht auch keins mehr: Nach
    /// `maxWaitSeconds` hält jeder Versuch es zurück.
    static func antigravityEnterOutcome(
        _ paste: AntigravityPaste?,
        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        clock: () -> Date = Date.init
    ) async -> AntigravityEnterCheck.Outcome {
        guard let paste else { return .withheld(.tooLate) }
        let deadline = clock().addingTimeInterval(AntigravityEnterCheck.maxWaitSeconds + 0.5)
        while clock() < deadline {
            if let outcome = await MainActor.run(body: { antigravityEnterOutcomes.removeValue(forKey: paste) }) {
                return outcome
            }
            await sleep(0.05)
        }
        return await MainActor.run {
            if pendingEnterSince[paste.sessionID] == paste.pastedAt { pendingEnterSince[paste.sessionID] = nil }
            return antigravityEnterOutcomes.removeValue(forKey: paste) ?? .withheld(.tooLate)
        }
    }

    private func withholdAntigravityEnter(_ problem: AntigravityFieldProblem, text: String) {
        Self.lastWithheldEnterAt[sessionID] = Date()
        Self.lastWithheldAntigravityProblem[sessionID] = problem
        noteDeliveryWithheld(text: text)
        Logger.agentStore.notice(
            "agy_enter_withheld session=\(self.sessionID.uuidString, privacy: .public) reason=\(String(describing: problem), privacy: .public)")
        Self.onDelayedEnterWithheld?(sessionID)
    }
}
