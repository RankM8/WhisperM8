import Foundation

/// Stellt vorgemerkte Folgeaufträge zu, sobald ein Chat seinen Turn beendet.
///
/// Zustellfenster ist ausschließlich das Turn-Ende (`AgentSessionEffect
/// .turnCompleted`). Bei `awaitingInput` wird NICHT zugestellt — dort wartet
/// der Chat auf die Antwort zu einer konkreten Rückfrage, und ein
/// Folgeauftrag würde als diese Antwort interpretiert.
///
/// Zustellgarantie: **höchstens einmal.** Der Zustand `delivering` wird vor
/// dem Paste persistiert; bricht die App dazwischen ab, wird der Auftrag beim
/// Start als `unknown` markiert statt erneut gesendet. Eine doppelt erteilte
/// Beauftragung ist teurer als eine sichtbare Rückfrage.
@MainActor
final class AgentPromptQueueDelivery {
    static let shared = AgentPromptQueueDelivery()

    let store: AgentPromptQueueStore
    /// Kurze Wartezeit zwischen Turn-Ende und Paste: die TUI muss ihren
    /// Prompt wieder anzeigen, sonst landet der Text im Nirgendwo.
    private let settleDelay: TimeInterval
    /// Hinweis am Chat, solange Meldungen wegen des Eingabefelds warten (WM8-123).
    let notices: QueueHoldNotices
    /// Je Chat höchstens ein geplanter neuer Versuch; ein neuer ersetzt ihn.
    private var heldRetryToken: [UUID: UUID] = [:]
    private var lastReturnRetryAt: [UUID: Date] = [:]
    /// So oft sieht die Warteschlange nach, solange eine Meldung wegen Text im
    /// Feld oder einer offenen Ansicht wartet. Sonst stieß nur das nächste
    /// Turn-Ende an, und das kommt bei einem ruhenden Chat nie.
    static let heldRetrySeconds: TimeInterval = 30

    /// Chat zur ID aus dem Workspace der App; im Test austauschbar.
    private let sessionLookup: @MainActor (UUID) -> AgentChatSession?
    /// Ablehnung eines agy-Chats, `nil` = er ruht sicher; im Test austauschbar.
    /// Eine Auswertung des Urteils je Versuch (bis zu sechs `lstat`). Der
    /// zweite Wert sagt, ob eine Ablehnung ins Log darf: beim Zustellversuch
    /// ja, bei der Nachschau der Pille nicht.
    private let antigravityRefusal: @MainActor (UUID, Bool) -> AntigravityQueueRefusal?

    /// Warum ein agy-Chat gerade nichts annimmt.
    struct AntigravityQueueRefusal: Equatable {
        /// Steht im Auftrag (`chats queue`).
        var message: String
        /// Pille, wenn der Grund lange halten kann und einen Ausweg hat; `nil` = keine.
        var hold: QueueHoldNotices.Reason?
    }

    /// Pur: Urteil der Prüfung → Ablehnung der Warteschlange.
    nonisolated static func antigravityRefusal(verdict: AntigravityInputVerdict) -> AntigravityQueueRefusal? {
        guard verdict != .ready else { return nil }
        let message = AgentControlRequestHandler.antigravitySendRefusal(verdict: verdict)?.message
            ?? AgentControlRequestHandler.antigravityNotReadyMessage
        return AntigravityQueueRefusal(
            message: message, hold: verdict == .awaitingStatusAfterRestart ? .awaitingStatusAfterRestart : nil)
    }

    init(store: AgentPromptQueueStore = .shared, settleDelay: TimeInterval = 0.6,
         notices: QueueHoldNotices = .shared,
         sessionLookup: @escaping @MainActor (UUID) -> AgentChatSession? = { id in
             AgentWorkspaceUIModel.shared.workspace.sessions.first { $0.id == id }
         },
         antigravityRefusal: @escaping @MainActor (UUID, Bool) -> AntigravityQueueRefusal? = { id, logs in
             antigravityRefusal(verdict: AgentSessionStatusCoordinator.shared.antigravityInputVerdict(
                 id, logsRefusal: logs))
         }) {
        self.store = store
        self.settleDelay = settleDelay
        self.notices = notices
        self.sessionLookup = sessionLookup
        self.antigravityRefusal = antigravityRefusal
    }

    /// Stellt den nächsten offenen Auftrag der Session zu, falls einer wartet.
    func deliverNext(for sessionID: UUID) {
        guard !store.openPrompts(for: sessionID).isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(settleDelay * 1_000_000_000))
            self.deliverNow(for: sessionID)
        }
    }

    /// Der eigentliche Zustellschritt — Reservierung, Guards und Paste in
    /// einem MainActor-Durchlauf ohne `await` dazwischen (gleiche
    /// TOCTOU-Freiheit wie die Send-Pipeline).
    func deliverNow(for sessionID: UUID, transcriptChecked: Bool = false) {
        // Wurde das Enter dieses Auftrags einmal zurückgehalten, kann er
        // inzwischen raus sein, ohne dass die App es verbuchen konnte: erst
        // im Transcript nachsehen, abseits des Main Threads (WM8-123).
        if !transcriptChecked, let next = store.openPrompts(for: sessionID).first,
           next.state == .pending, next.enterWithheld {
            checkAlreadySent(next, sessionID: sessionID)
            return
        }
        // Fehlt nach dem Start das Eingabefeld, gar nicht erst reservieren:
        // sonst schriebe jeder Versuch die Queue-Datei zweimal (WM8-100).
        if AgentSessionStatusCoordinator.shared.startupInputPending(sessionID),
           !store.openPrompts(for: sessionID).isEmpty {
            retryAfterStartup(sessionID)
            return
        }
        // Ein Enter wartet noch auf den Text davor (WM8-119, etwa eine
        // Meldung mit Bildpfaden): gleich wieder nachsehen, nicht reservieren.
        // Danach arbeitet der Chat meist, dann stellt das Turn-Ende zu.
        if AgentTerminalController.enterPending(for: sessionID) || MidTurnDelivery.isAwaitingReceipt(sessionID),
           !store.openPrompts(for: sessionID).isEmpty {
            retryAfterPendingEnter(sessionID)
            return
        }
        // Freigabe entzogen oder Desktop-Chat beendet: Der Name gilt nicht mehr.
        guard let reserved = store.reserveNext(for: sessionID)
            .map(DesktopChatSenderStore.shared.withCurrentProof) else { return }
        // Auch vor dem Update vorgemerkte Slash-Befehle sind keine Eingabe
        // am Terminal, selbst wenn die CLI das spätere Enter so einstuft.
        if AgentControlRequestHandler.isCalloutCommand(reserved.prompt) {
            store.markFailed(id: reserved.id, error: "Ansagen nur direkt im eigenen Chat einstellen.", retry: false)
            deliverNext(for: sessionID)
            return
        }

        guard let session = sessionLookup(sessionID),
              session.status != .archived else {
            store.markFailed(id: reserved.id, error: "Session nicht gefunden oder archiviert", retry: false)
            return
        }
        // Antigravity: nur zustellen, wenn agy laut Statuszeile sicher ruht;
        // sonst bleibt der Auftrag vorgemerkt (Turn-Ende oder „bereit“ stößt
        // erneut an). Eine offene Freigabe bestätigte das Enter (WM8-75).
        if session.provider == .antigravity, let refusal = antigravityRefusal(sessionID, true) {
            store.markFailed(id: reserved.id, error: refusal.message, retry: true)
            // Wieder „ruht“ stößt an; eine Pille vom Feld wäre jetzt falsch.
            // Nach einem Neustart meldet ein ruhender agy aber nichts von
            // selbst: dann eine Pille mit Ausweg, bis er sich meldet.
            showAntigravityRefusalHold(sessionID, refusal.hold)
            return
        }
        guard let controller = AgentTerminalRegistry.shared.controller(for: sessionID),
              controller.isRunning else {
            // Kein Prozess mehr: zurück in die Warteschlange. Der Auftrag
            // bleibt sichtbar und geht nicht verloren — nach `resume` läuft
            // er beim nächsten Turn-Ende an.
            notices.clear(sessionID)
            store.markFailed(id: reserved.id, error: "Keine laufende PTY — wartet auf Start", retry: true)
            return
        }
        // agy: „idle“ schließt einen offenen Dialog nicht aus; das Feld muss
        // am Bildschirm frei und leer sein. Sonst bleibt der Auftrag liegen.
        if let problem = controller.antigravityFieldProblem() {
            store.markFailed(id: reserved.id, error: problem.message, retry: true)
            waitForAntigravityField(sessionID, problem)
            return
        }
        // Am Nutzungslimit würde der Auftrag verbraucht (WM8-69): liegen
        // lassen; nach dem Limit stößt der Koordinator die Zustellung an.
        if let message = ChatsSendReadinessGuard.usageLimitMessage(session.blockingUsageLimit(in: AgentWorkspaceUIModel.shared.workspace.sessions)) {
            store.markFailed(id: reserved.id, error: message, retry: true)
            return
        }
        // Status erneut prüfen: zwischen Turn-Ende und Settle-Delay kann der
        // Chat schon wieder arbeiten (z. B. weil jemand direkt getippt hat).
        let coordinator = AgentSessionStatusCoordinator.shared
        let runtime = coordinator.statusStore.status(for: sessionID)
        let profile = controller.command.keyboardProfile
        let inputPending = coordinator.startupInputPending(sessionID)
        switch currentDecision(sessionID, controller) {
        case .deliver:
            notices.clear(sessionID)
        case .busy(let runtime):
            notices.clear(sessionID)
            store.markFailed(id: reserved.id, error: "Ziel ist \(runtime) — wartet, bis der Chat fertig ist", retry: true)
            return
        case .notReady:
            notices.clear(sessionID)
            store.markFailed(id: reserved.id, error: "Chat startet noch — Zustellung, sobald er bereit ist", retry: true)
            // Gilt der Chat schon als bereit, fehlt aber das Eingabefeld, stößt
            // kein Zustandswechsel mehr an: selbst nachsehen (WM8-100). Endet
            // spätestens mit dem Startfenster. (Meist greift schon die Prüfung
            // vor dem Reservieren oben.)
            if inputPending { retryAfterStartup(sessionID) }
            return
        case .draftPending:
            store.markFailed(id: reserved.id, error: Self.draftPendingError(controller.composerDraft), retry: true)
            hold(sessionID, reason: .textInField, profile: profile)
            return
        case .viewOpen:
            store.markFailed(id: reserved.id, error: Self.viewOpenError, retry: true)
            hold(sessionID, reason: .viewOpen, profile: profile)
            return
        }
        // Freigabe oder Dialog statt des Eingabefelds (Status hinkt hinterher):
        // nie zustellen, der Auftrag bleibt vorgemerkt (WM8-75). Das Rennen
        // „Freigabe geht in den 80 ms bis zum Enter auf“ gibt es hier nicht —
        // die Queue stellt nur an einen ruhenden Chat zu.
        if DelayedEnterGuard.approvalPending(
            status: coordinator.statusStore.status(for: sessionID),
            lifecycle: coordinator.lifecycleState(for: sessionID),
            screen: controller.sendCheckScreen().snapshot) {
            store.markFailed(id: reserved.id, error: "Freigabe oder Dialog offen — wartet, bis der Chat fertig ist", retry: true)
            return
        }

        let marked = AgentControlRequestHandler.deliveredPrompt(
            // Ging schon an diesen Chat in der Desktop-App, ohne Quittung.
            reserved.handouts == nil ? reserved.prompt : DesktopInbox.repeatNote + "\n" + reserved.prompt,
            actor: "Warteschlange · \(reserved.enqueuedBy)",
            desktop: DesktopChatSenderStore.shared.sender(forGrant: reserved.desktopGrant),
            toShell: controller.command.keyboardProfile == .plainShell)
        // Ein Entwurf des Users hält die Zustellung oben an (`draftPending`,
        // bleibt in der Queue); ein vermuteter alter Rückleger wird geräumt.
        let sentAt = Date()
        let verify = PromptSubmitCheck.applies(submit: true, profile: profile, statusAtSend: runtime)
        let clearedInput = controller.sendPrompt(marked, submit: true)
        let paste = AgentTerminalController.currentAntigravityPaste(sessionID)
        // Wer diesen Turn anstößt, für das Turn-Ende im Journal (WM8-119).
        TurnContactLedger.shared.noteDelivered(to: sessionID, from: reserved.enqueuedBySessionID, at: sentAt)
        let title = session.title
        // Erst verbuchen, wenn das verzögerte Enter raus ist (WM8-75): Hält die
        // Prüfung es zurück, bleibt der Auftrag vorgemerkt statt „zugestellt“.
        Task { @MainActor [store] in
            // Antigravity: nur ein bestätigter Start gilt als zugestellt; sonst
            // „Ausgang unklar“, nie ein zweiter Versuch (WM8-142).
            if profile == .antigravityChat {
                if let reason = await AgentControlRequestHandler.antigravityDelivery(paste) {
                    store.markUnknown(id: reserved.id, error: reason.message, enterSent: reason.enterSent)
                    self.notifySender(of: reserved, targetID: sessionID,
                                      notice: Self.unconfirmedNotice(targetTitle: title, targetID: sessionID))
                    ChatsAuditLog.shared.append(Self.deliveryAuditEntry(
                        for: reserved, target: title, at: Date(), outcome: "unconfirmed"))
                    Logger.agentStore.notice(
                        "queue_unconfirmed session=\(sessionID.uuidString, privacy: .public) id=\(reserved.id.uuidString, privacy: .public) reason=\(String(describing: reason), privacy: .public)")
                    return
                }
            } else if await AgentTerminalController.enterWasWithheld(
                sessionID: sessionID, clearedInput: clearedInput, since: sentAt) {
                store.markEnterWithheld(id: reserved.id, error: Self.withheldError, text: marked, at: sentAt)
                // Mit der ID: `chats submit` verbucht ihn dann als zugestellt (WM8-123).
                AgentTerminalRegistry.shared.controller(for: sessionID)?.claimWithheldDelivery(queuedPromptID: reserved.id)
                Logger.agentStore.notice(
                    "queue_withheld session=\(sessionID.uuidString, privacy: .public) id=\(reserved.id.uuidString, privacy: .public)")
                return
            }
            // Steht der Text nach dem Enter noch im Feld, ist er nicht zugestellt —
            // und wird auch nicht noch einmal eingefügt (WM8-100).
            if verify, await AgentControlRequestHandler.submitVerdict(sessionID) == .stuckInField {
                store.markFailed(id: reserved.id, error: Self.stuckError, retry: false)
                self.notifySenderOfStuck(reserved, targetTitle: title, targetID: sessionID)
                Logger.agentStore.notice(
                    "queue_stuck_in_field session=\(sessionID.uuidString, privacy: .public) id=\(reserved.id.uuidString, privacy: .public)")
                return
            }
            store.markDelivered(id: reserved.id)
            ChatsAuditLog.shared.append(Self.deliveryAuditEntry(for: reserved, target: title, at: Date()))
            Logger.agentStore.notice(
                "queue_delivered session=\(sessionID.uuidString, privacy: .public) id=\(reserved.id.uuidString, privacy: .public) clearedInput=\(clearedInput, privacy: .public)")
        }
    }

    // MARK: Warten wegen des Eingabefelds (WM8-123)

    private func currentDecision(_ sessionID: UUID, _ controller: AgentTerminalController) -> PromptDeliveryGate.Decision {
        // agy: derselbe Blick auf das Feld wie vor der Zustellung.
        if let problem = controller.antigravityFieldProblem() {
            return problem == .busy ? .busy(AgentSessionRuntimeStatus.working.rawValue) : .viewOpen
        }
        let coordinator = AgentSessionStatusCoordinator.shared
        if controller.command.keyboardProfile == .antigravityChat {
            // Das Feld ist sichtbar leer; die Tasten-Schätzung hielte es nach
            // einem von Hand gelöschten Entwurf weiter für belegt.
            return PromptDeliveryGate.forQueue(
                runtime: coordinator.statusStore.status(for: sessionID),
                lifecycle: coordinator.lifecycleState(for: sessionID),
                mayHaveUnsentInput: false, inputPending: coordinator.startupInputPending(sessionID),
                visibleDraft: false, fieldVisiblyEmpty: true, viewOpen: false)
        }
        return Self.gateDecision(
            draft: controller.composerDraft,
            reading: controller.composerFieldForSendCheck(),
            profile: controller.command.keyboardProfile,
            runtime: coordinator.statusStore.status(for: sessionID),
            lifecycle: coordinator.lifecycleState(for: sessionID),
            inputPending: coordinator.startupInputPending(sessionID))
    }

    /// Meldung wartet wegen Text im Feld oder einer Ansicht: Hinweis am Chat
    /// zeigen und in 30 s wieder nachsehen.
    private func hold(_ sessionID: UUID, reason: QueueHoldNotices.Reason, profile: TerminalKeyboardProfile) {
        let reason = Self.shownReason(reason, profile: profile)
        notices.set(.init(count: store.openPrompts(for: sessionID).count, reason: reason,
                          fieldReadable: Self.fieldReadable(profile)), for: sessionID)
        // Nach der Schutzfrist frisch prüfen, auch wenn kein Turn mehr kommt.
        // Ein echter Entwurf bleibt danach im normalen 30-Sekunden-Takt.
        let grace = profile == .claudeCodeChat && reason == .textInField
            ? AgentTerminalRegistry.shared.controller(for: sessionID)?.composerDraft.remainingInputGrace(now: Date()) ?? 0
            : 0
        scheduleHeldRetry(sessionID, after: grace > 0 ? max(0.1, grace) : Self.heldRetrySeconds)
    }

    /// agys Feld ist nicht frei: je nach Grund kurz warten (ohne Pille), mit
    /// Pille in 30 s nachsehen oder auf das Turn-Ende warten.
    private func waitForAntigravityField(_ sessionID: UUID, _ problem: AntigravityFieldProblem) {
        switch Self.antigravityWait(problem) {
        case .turnEnd:
            notices.clear(sessionID)
        case .retrySoon:
            notices.clear(sessionID)
            scheduleHeldRetry(sessionID, after: Self.antigravityShortRetrySeconds)
        case .hold:
            hold(sessionID, reason: Self.antigravityHoldReason(problem), profile: .antigravityChat)
        }
    }

    /// Pur: Die Gründe für Claude (Text im Feld, Ansicht offen) heißen bei agy
    /// „Feld nicht frei“; agys eigene Gründe bleiben.
    nonisolated static func shownReason(
        _ reason: QueueHoldNotices.Reason, profile: TerminalKeyboardProfile
    ) -> QueueHoldNotices.Reason {
        profile == .antigravityChat && [.textInField, .viewOpen].contains(reason) ? .fieldNotFree : reason
    }

    nonisolated static func antigravityHoldReason(_ problem: AntigravityFieldProblem) -> QueueHoldNotices.Reason {
        switch problem {
        case .insertUnseen: return .insertUnseen
        case .exitHint: return .exitHint
        case .awaitingStatusAfterRestart: return .awaitingStatusAfterRestart
        default: return .fieldNotFree
        }
    }

    enum AntigravityWait: Equatable { case turnEnd, retrySoon, hold }

    nonisolated static let antigravityShortRetrySeconds: TimeInterval = 1

    nonisolated static func antigravityWait(_ problem: AntigravityFieldProblem) -> AntigravityWait {
        switch problem {
        case .busy: return .turnEnd
        case .recentInput, .insertPending, .redrawing: return .retrySoon
        default: return .hold
        }
    }

    /// Das Feld liest die App nur bei Claude-Chats ab (`composerFieldForSendCheck`).
    nonisolated static func fieldReadable(_ profile: TerminalKeyboardProfile) -> Bool {
        profile == .claudeCodeChat
    }

    /// Die Warteschlange des Chats hat sich außerhalb der Zustellung geändert
    /// (`chats dequeue`): Hinweis sofort nachführen statt erst beim nächsten
    /// Versuch in bis zu 30 s. Ist nichts mehr offen, verschwindet die Pille
    /// und der geplante Versuch entfällt. Nur Speicher und ein Lesen der Queue.
    func noteQueueChanged(_ sessionID: UUID) {
        guard let current = notices.notices[sessionID] else { return }
        let next = QueueHoldNotices.notice(current, afterOpenCount: store.openPrompts(for: sessionID).count)
        notices.set(next, for: sessionID)
        if next == nil { heldRetryToken[sessionID] = nil }
    }

    private func scheduleHeldRetry(_ sessionID: UUID, after seconds: TimeInterval) {
        let token = UUID()
        heldRetryToken[sessionID] = token
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.heldRetryToken[sessionID] == token else { return }
            self.retryHeld(sessionID)
        }
    }

    /// Neuer Versuch für eine wartende Meldung. Sieht erst nach, ohne zu
    /// reservieren: Wartet sie weiter, wird die Queue-Datei nicht geschrieben,
    /// nur der Hinweis nachgeführt. Arbeitet der Chat oder startet er noch,
    /// übernehmen die üblichen Anstöße (Turn-Ende, bereit).
    private func retryHeld(_ sessionID: UUID) {
        heldRetryToken[sessionID] = nil
        if notices.notices[sessionID]?.reason == .awaitingStatusAfterRestart {
            return refreshAntigravityRefusalHold(sessionID)
        }
        let controller = AgentTerminalRegistry.shared.controller(for: sessionID)
        let running = controller?.isRunning == true
        if running, !store.openPrompts(for: sessionID).isEmpty, let problem = controller?.antigravityFieldProblem() {
            return waitForAntigravityField(sessionID, problem)
        }
        let decision = running ? controller.map { currentDecision(sessionID, $0) } : nil
        switch Self.retryAction(openCount: store.openPrompts(for: sessionID).count, decision: decision) {
        case .deliver:
            deliverNow(for: sessionID)
        case .hold(let reason):
            hold(sessionID, reason: reason, profile: controller?.command.keyboardProfile ?? .claudeCodeChat)
        case .stop:
            notices.clear(sessionID)
        }
    }

    /// Pille für eine agy-Ablehnung mit Ausweg setzen, sonst räumen. Solange
    /// sie steht, alle 30 s nur das Urteil neu lesen (ohne zu reservieren):
    /// Gibt eine Meldung frei, sperrt danach aber ein anderer Grund, oder
    /// endet agy, bliebe sie sonst mit einem Ausweg stehen, der nichts mehr
    /// bringt. Zugestellt wird weiter über die Statusmeldung.
    func refreshAntigravityRefusalHold(_ sessionID: UUID) {
        showAntigravityRefusalHold(sessionID, antigravityRefusal(sessionID, false)?.hold)
    }

    private func showAntigravityRefusalHold(_ sessionID: UUID, _ hold: QueueHoldNotices.Reason?) {
        let open = store.openPrompts(for: sessionID).count
        guard open > 0, let reason = hold else {
            notices.clear(sessionID)
            return
        }
        notices.set(.init(count: open, reason: reason, fieldReadable: Self.fieldReadable(.antigravityChat)),
                    for: sessionID)
        scheduleHeldRetry(sessionID, after: Self.heldRetrySeconds)
    }

    enum HeldRetryAction: Equatable {
        case deliver
        case hold(QueueHoldNotices.Reason)
        /// Nichts mehr offen, kein Prozess, oder der Chat arbeitet bzw.
        /// startet: Dann übernehmen die üblichen Anstöße.
        case stop
    }

    /// Pur: Was ein neuer Versuch für eine wartende Meldung tut. `decision`
    /// ist `nil` ohne laufenden Prozess.
    nonisolated static func retryAction(openCount: Int, decision: PromptDeliveryGate.Decision?) -> HeldRetryAction {
        guard openCount > 0, let decision else { return .stop }
        switch decision {
        case .deliver: return .deliver
        case .draftPending: return .hold(.textInField)
        case .viewOpen: return .hold(.viewOpen)
        case .busy, .notReady: return .stop
        }
    }

    /// Das Terminal steht wieder unten (Scroll-Ereignis der Ansicht): Jetzt ist
    /// ein leeres Feld ablesbar. Wartet eine Meldung, gleich nachsehen statt
    /// erst nach 30 s. Höchstens einmal je Sekunde; ohne wartende Meldung nur
    /// ein Nachschlagen im Speicher.
    func noteReturnedToBottom(_ sessionID: UUID, now: Date = Date()) {
        guard notices.notices[sessionID] != nil,
              Self.returnRetryAllowed(last: lastReturnRetryAt[sessionID], now: now) else { return }
        lastReturnRetryAt[sessionID] = now
        scheduleHeldRetry(sessionID, after: settleDelay)
    }

    nonisolated static func returnRetryAllowed(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= 1
    }

    /// Entscheidung der Warteschlange aus Status, Entwurfs-Schätzung und dem
    /// am Bildschirm abgelesenen Eingabefeld. Pur und für Tests offen, damit
    /// sie genau die Zusammensetzung der Zustellung prüfen (WM8-121). Sichtbarer
    /// Text sperrt auch hochgescrollt; ein leeres Feld gibt nur unten frei
    /// (WM8-123).
    nonisolated static func gateDecision(
        draft: TerminalComposerDraftTracker,
        reading: ComposerFieldReading,
        profile: TerminalKeyboardProfile,
        runtime: AgentSessionRuntimeStatus?,
        lifecycle: AgentSessionLifecycleState?,
        inputPending: Bool
    ) -> PromptDeliveryGate.Decision {
        PromptDeliveryGate.forQueue(
            runtime: runtime,
            lifecycle: lifecycle,
            mayHaveUnsentInput: draft.mayHaveUnsentInput || reading.inputMayBeLoading,
            inputPending: inputPending,
            visibleDraft: PromptSubmitCheck.visibleDraft(
                field: reading.field, profile: profile, clearsBeforeSubmit: draft.shouldClearBeforeSubmit),
            fieldVisiblyEmpty: PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: profile),
            viewOpen: reading.openView != nil)
    }

    /// Wie oben, mit einem Feld, das unten abgelesen wurde (Tests).
    nonisolated static func gateDecision(
        draft: TerminalComposerDraftTracker,
        field: ControllerPromptField?,
        profile: TerminalKeyboardProfile,
        runtime: AgentSessionRuntimeStatus?,
        lifecycle: AgentSessionLifecycleState?,
        inputPending: Bool
    ) -> PromptDeliveryGate.Decision {
        let reading = ComposerFieldReading(field: field, atBottom: true,
            inputMayBeLoading: profile == .claudeCodeChat && draft.remainingInputGrace(now: Date()) > 0)
        return gateDecision(draft: draft, reading: reading, profile: profile,
                            runtime: runtime, lifecycle: lifecycle, inputPending: inputPending)
    }

    /// Grund der Wartezeit für `chats queue`. Eingefügter Text hat einen
    /// eigenen: Er wartet nicht auf das Turn-Ende, sondern darauf, dass er
    /// abgeschickt oder gelöscht wird (WM8-121).
    nonisolated static func draftPendingError(_ draft: TerminalComposerDraftTracker) -> String {
        draft.mayHoldInsertedText ? insertedTextError : "Entwurf im Eingabefeld — wartet, bis der Chat fertig ist"
    }

    nonisolated static let viewOpenError = "Ansicht von Claude offen (Transkript, /tasks, Agent-Liste, /config …) — "
        + "wartet, bis sie geschlossen ist"

    nonisolated static let insertedTextError = "Eingefügter, nicht abgeschickter Text im Eingabefeld (Diktat ohne Senden, "
        + "„→ Jarvis“, `send --no-submit`) — wartet, bis er abgeschickt oder gelöscht ist. Ist das Feld leer, "
        + "zählt das erst, wenn das Terminal ganz unten steht; dann geht die Meldung beim nächsten Turn-Ende "
        + "oder `enqueue` raus"

    static let stuckError = "Steht im Eingabefeld, nicht abgeschickt — `chats submit` schickt ihn ab"

    nonisolated static let withheldError = "Enter zurückgehalten: Freigabe ging auf — Text steht im Feld. Nach der "
        + "Freigabe schickt `chats submit` ihn ab und verbucht ihn hier als zugestellt"

    /// Der Absender erfährt es von selbst, nicht erst über `chats queue`
    /// (WM8-100): Hinter einem stehengebliebenen Auftrag staut sich
    /// sonst alles, ohne dass es jemand merkt. Nur an einen belegten Chat,
    /// nie an den Empfänger selbst; die Meldung selbst meldet nichts weiter.
    private func notifySenderOfStuck(_ prompt: QueuedPrompt, targetTitle: String, targetID: UUID) {
        notifySender(of: prompt, targetID: targetID, notice: Self.stuckNotice(targetTitle: targetTitle, targetID: targetID))
    }

    private func notifySender(of prompt: QueuedPrompt, targetID: UUID, notice: String) {
        guard let sender = Self.stuckNoticeRecipient(for: prompt, targetID: targetID) else { return }
        guard (try? store.enqueue(sessionID: sender, prompt: notice, by: "WhisperM8", verified: true)) != nil else { return }
        deliverNext(for: sender)
    }

    nonisolated static func stuckNoticeRecipient(for prompt: QueuedPrompt, targetID: UUID) -> UUID? {
        guard let sender = prompt.enqueuedBySessionID, sender != targetID else { return nil }
        return sender
    }

    /// Antigravity: Ausgang unklar (WM8-142).
    nonisolated static func unconfirmedNotice(targetTitle: String, targetID: UUID, at: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "dd.MM. HH:mm"
        return "Stand \(formatter.string(from: at)): Bei deinem vorgemerkten Auftrag an „\(targetTitle)“ ist der Ausgang "
            + "unklar. Er gilt nicht als zugestellt und wird nicht wiederholt. Nicht noch einmal senden, erst im Chat "
            + "nachsehen. Den Grund nennt `whisperm8 chats queue \(ChatsOutput.shortID(targetID))`."
    }

    nonisolated static func stuckNotice(targetTitle: String, targetID: UUID, at: Date = Date()) -> String {
        // Mit Uhrzeit: Die Meldung kann erst Tage später ankommen.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "dd.MM. HH:mm"
        return "Stand \(formatter.string(from: at)): Dein vorgemerkter Auftrag an „\(targetTitle)“ steht dort im "
            + "Eingabefeld und wurde nicht abgeschickt. "
            + "Nicht noch einmal senden: `whisperm8 chats submit \(ChatsOutput.shortID(targetID))` schickt ihn ab, "
            + "`whisperm8 chats tail \(ChatsOutput.shortID(targetID))` zeigt den Stand."
    }

    /// Neuer Versuch, sobald das wartende Enter entschieden sein kann
    /// (höchstens 3 s, alle 0,5 s nachsehen; nur ein Nachschlagen im Speicher).
    private func retryAfterPendingEnter(_ sessionID: UUID) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self.deliverNow(for: sessionID)
        }
    }

    /// Neuer Versuch eine Sekunde später, solange das Eingabefeld nach dem
    /// Start fehlt.
    private func retryAfterStartup(_ sessionID: UUID) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(AgentSessionStatusCoordinator.startupInputPollSeconds * 1_000_000_000))
            self.deliverNow(for: sessionID)
        }
    }

    /// Audit-Eintrag der Zustellung: Absender und Verifikation stammen aus dem
    /// Moment des Einstellens (LR-CLI-011), der Kopf ist einzeilig wie bei `send`.
    nonisolated static func deliveryAuditEntry(for prompt: QueuedPrompt, target: String, at date: Date,
                                               outcome: String = "ok") -> ChatsAuditEntry {
        ChatsAuditEntry(
            at: date, actor: prompt.enqueuedBy, verified: prompt.enqueuedVerified,
            method: "queue-deliver",
            target: target, outcome: outcome,
            promptChars: prompt.prompt.count,
            promptHead: ChatsAuditLog.promptHead(prompt.prompt))
    }
}
