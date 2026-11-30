import AppKit
import Foundation

/// agys Eingabefeld am Bildschirm (WM8-142): Text und Tasten nur, wenn es
/// sichtbar frei ist. Gelesen wird nur der Speicher des Terminals: je Einfügen,
/// solange ein Enter oder der Start noch aussteht (alle 0,1 bzw. 0,2 s,
/// höchstens rund 7 s) und bei bestätigenden Tasten am Controller. Nie in einem Body.
extension AgentTerminalController {
    /// So lange nach einer Taste oder einem Klick des Nutzers in diesem Tab geht
    /// weder Text noch Enter der App hinaus: Der Bildschirm zeigt die Folge erst verzögert
    /// (Messung im Plan, Paket 3).
    nonisolated static let antigravityQuietSeconds: TimeInterval = 0.5

    func antigravityInputScreen() -> AntigravityInputScreen {
        guard isRunning else { return .unknownLayout }
        // Erst den Rückstand einer gedrosselten Pane verarbeiten.
        terminal.flushPendingOutput()
        guard !isScrolledBack else { return .scrolledBack }
        PerformanceCounters.shared.count(.controllerScreenRead)
        return ControllerScreenCapture.antigravityScreen(of: terminal.getTerminal())
    }

    var antigravityVersion: String? {
        AgentSessionStatusCoordinator.shared.antigravityBridge.lastLine(for: sessionID)?.version
    }

    /// Nur agy-Tabs: Warum das Feld nicht frei und leer ist; `nil` = frei.
    func antigravityFieldProblem() -> AntigravityFieldProblem? {
        guard command.keyboardProfile == .antigravityChat else { return nil }
        // Auch vor dem Text: Ein eben geöffneter Dialog ist vielleicht noch nicht gezeichnet.
        let since = lastAntigravityUserInputAt.map { Self.seconds(since: $0) }
        guard AntigravityEnterCheck.isQuiet(since, Self.antigravityQuietSeconds) else { return .recentInput }
        return AntigravityFieldProblem(antigravityInputScreen(), version: antigravityVersion)
    }

    /// Warum jetzt kein Text in diesen agy-Tab darf; `nil` = darf hinein (oder
    /// kein agy-Tab). Erst agys Statuszeile, dann der Bildschirm.
    func antigravityTextBlock() -> DictationChatState? {
        guard command.keyboardProfile == .antigravityChat else { return nil }
        return Self.antigravityTextBlock(
            status: AgentSessionStatusCoordinator.shared.antigravityDictationBlock(sessionID),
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
    /// die Fußzeile.
    func antigravityAcceptsKeys() -> Bool {
        AgentSessionStatusCoordinator.shared.antigravityAcceptsInput(sessionID) && antigravityInputScreen().fieldHasFocus
    }

    /// Eine Taste oder ein Klick des Nutzers in diesem Tab.
    func noteAntigravityUserInput() {
        guard command.keyboardProfile == .antigravityChat else { return }
        lastAntigravityUserInputAt = .now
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
            guard let self, event.window === self.terminal.window else { return event }
            let point = self.terminal.convert(event.locationInWindow, from: nil)
            if self.terminal.bounds.contains(point) { self.noteAntigravityUserInput() }
            return event
        }
    }

    // MARK: Enter nach dem Einfügen

    /// Schickt das Enter erst, wenn unser Text sichtbar im Feld steht. Wartet
    /// asynchron, höchstens `AntigravityEnterCheck.maxWaitSeconds`; danach
    /// bleibt das Enter aus.
    func scheduleAntigravityEnter(text: String) {
        let pastedAt = Date()
        let marks = (writes: composerDraft.programmaticWrites, resets: composerDraft.fieldResets)
        Self.pendingEnterSince[sessionID] = pastedAt
        attemptAntigravityEnter(text: text, pastedAt: pastedAt, started: .now, marks: marks,
                                after: DelayedEnterLanding.firstDelaySeconds)
    }

    private func attemptAntigravityEnter(text: String, pastedAt: Date, started: ContinuousClock.Instant,
                                         marks: (writes: Int, resets: Int),
                                         after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let key = AntigravityPaste(sessionID: self.sessionID, pastedAt: pastedAt)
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
            let userInput = self.lastAntigravityUserInputAt
            let step = AntigravityEnterCheck.step(
                screen: self.antigravityInputScreen(), text: text, version: self.antigravityVersion,
                elapsed: Self.seconds(since: started),
                acceptsInput: { AgentSessionStatusCoordinator.shared.antigravityAcceptsInput(self.sessionID) },
                touched: draft.programmaticWrites != marks.writes || draft.fieldResets != marks.resets
                    || (userInput.map { $0 >= started } ?? false),
                sinceUserInput: userInput.map { Self.seconds(since: $0) },
                quietSeconds: Self.antigravityQuietSeconds)
            switch step {
            case .wait:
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
