import Foundation

// `session.send` — der Sende-Weg von `chats send`, aus dem Request-Handler
// ausgelagert (Größen-Grenze; WM8-69, ohne Verhaltensänderung). Guards und
// Paste laufen weiter in EINEM MainActor-Block ohne await dazwischen.

extension AgentControlRequestHandler {
    // MARK: session.send

    func sessionSend(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        guard let targetString = request.params["targetSessionID"]?.stringValue,
              let targetID = UUID(uuidString: targetString) else {
            return .failure(requestID: request.requestID, code: .invalid, message: "targetSessionID fehlt/ungültig")
        }
        guard let prompt = request.params["prompt"]?.stringValue, !prompt.isEmpty else {
            return .failure(requestID: request.requestID, code: .invalid, message: "prompt fehlt/leer")
        }
        let submit = request.params["submit"]?.boolValue ?? true
        // Standard nur „ruht“: In eine offene Rückfrage geht ein Prompt nur auf
        // ausdrücklichen Wunsch (`--answer`), sonst stünde er als Antwort des
        // Users im Dialog (WM8-71/85).
        let ifStatus = request.params["ifStatus"]?.arrayValue?.compactMap { $0.stringValue } ?? ["idle"]

        // Idempotenz — atomar reservieren VOR der Ausführung. Ein bekanntes
        // Duplikat pastet nie erneut; ein noch LAUFENDES Original meldet
        // „inFlight" (Ausgang offen) statt eines falschen Erfolgs.
        switch reserveIdempotency(request.requestID) {
        case .fresh:
            break
        case .completedEarlier(let date):
            return .success(requestID: request.requestID, result: .object([
                "ack": "duplicate", "target": ["id": targetString],
                "at": ISO8601DateFormatter().string(from: date),
            ]))
        case .stillInFlight:
            return .failure(requestID: request.requestID, code: .conflict,
                            message: "Anfrage mit dieser requestID läuft noch — Ausgang per `chats audit` prüfen")
        }

        let actorID = request.actor.sessionID.flatMap(UUID.init(uuidString:))
        let markerActor = await auditActorLabel(request.actor)
        // Nur ein geprüfter Absender zählt für Board-Hinweise (WM8-119).
        let verifiedActor = actorID.flatMap {
            AgentSessionTokenRegistry.shared.verify(sessionID: $0, token: request.actor.token) ? $0 : nil
        }

        // Arbeitet der Chat, zählt nur eine Quittung aus seinem Verlauf. Wer den
        // Status selbst vorgibt, bekommt „arbeitet“ nur, wenn er es nennt.
        let explicitStatus = request.params["ifStatus"] != nil && !ifStatus.contains("working")
        let midTurnOn = submit && InstantDelivery.isOn(for: targetID)
        let wasWorking = await MainActor.run {
            AgentSessionStatusCoordinator.shared.statusStore.status(for: targetID) == .working
                && AgentTerminalRegistry.shared.controller(for: targetID)?.command.keyboardProfile == .claudeCodeChat
        }
        if midTurnOn, wasWorking {
            await MidTurnDelivery.waitForOpening(
                isBusy: { MidTurnDelivery.isAwaitingReceipt(targetID) },
                isReadable: {
                    AgentTerminalRegistry.shared.controller(for: targetID)?
                        .composerFieldForSendCheck().fieldForRelease != nil
                })
        }
        let transcript = midTurnOn ? await Self.midTurnSource(targetID)?.url : nil
        let deliveryID = MidTurnDelivery.newDeliveryID()

        let sentAt = Date()
        // ATOMARER MainActor-Block: Guards + Paste ohne await dazwischen.
        let (outcome, clearedInput, usageWarning, verify, receiptFrom, pasted, paste) = await MainActor.run {
            () -> (SendOutcome, Bool, String?, Bool, MidTurnDelivery.Source?, String, AgentTerminalController.AntigravityPaste?) in
            var clearedInput = false
            var usageWarning: String?
            var verify = false
            var receiptFrom: MidTurnDelivery.Source?
            var pasted = ""
            var paste: AgentTerminalController.AntigravityPaste?
            let outcome: SendOutcome = {
                // Unmittelbar vor der Wirkung: Hat der Client inzwischen aufgegeben
                // (MainActor hing), nicht mehr einfügen (WM8-85).
                if request.isExpired() { return .failure(.expired, Self.expiredMessage) }
                let registry = AgentTerminalRegistry.shared
                let workspace = AgentWorkspaceUIModel.shared.workspace
                guard let session = workspace.sessions.first(where: { $0.id == targetID }),
                      session.status != .archived else {
                    return .failure(.notFound, "Session nicht gefunden oder archiviert")
                }
                // Selbst-Send-Schutz — nie, auch nicht mit force.
                if let actorID, actorID == targetID {
                    return .failure(.selfSend, "An sich selbst senden ist nicht erlaubt (Endlosschleife)")
                }
                guard let controller = registry.controller(for: targetID), controller.isRunning else {
                    return .failure(.noPty, "Keine laufende PTY — Tab mit `chats open` starten")
                }
                // Start-Race: Ein frisch resumter Chat meldet `idle` (launching
                // bildet bewusst darauf ab), ist aber noch nicht aufnahmebereit.
                // `sendPrompt` schreibt blind — der Paste ginge verloren oder käme
                // beim Retry doppelt an. Kein --force-Bypass: hier gibt es nichts
                // zu erzwingen, nur einen sicheren Weg (`enqueue`).
                // WM8-100: Auch „bereit“ heißt im Startfenster erst etwas, wenn
                // Claudes Eingabefeld am Bildschirm steht.
                let coordinator = AgentSessionStatusCoordinator.shared
                let inputPending = coordinator.startupInputPending(targetID)
                let readiness = ChatsSendReadinessGuard.decide(
                    lifecycle: coordinator.lifecycleState(for: targetID), inputPending: inputPending)
                if case .notReady = readiness {
                    let adopted = coordinator.adoptedSessions.contains(targetID)
                    return .failure(.notReady, ChatsSendReadinessGuard.message(
                        for: readiness, adopted: adopted, inputPending: inputPending) ?? "Chat startet noch")
                }
                // Am Nutzungslimit würde der Prompt verbraucht, ohne dass der Chat
                // arbeitet (WM8-69). Kein --force-Bypass, sicherer Weg: `enqueue`.
                // Auch ein Chat, der ruhte, als sein Konto ans Limit kam, hat keine
                // eigene Limit-Zeile: die kontoweite Sicht hält ihn ebenso auf.
                if !AgentUsageLimit.isSlashCommand(prompt),
                   let message = ChatsSendReadinessGuard.usageLimitMessage(
                       session.blockingUsageLimit(in: workspace.sessions)) {
                    return .failure(.notReady, message)
                }
                usageWarning = AgentUsageLimit.isSlashCommand(prompt) ? nil
                    : session.usageLimitWarning(in: workspace.sessions).map(ChatsSendReadinessGuard.creditsWarning)
                let runtime = AgentSessionStatusCoordinator.shared.statusStore.status(for: targetID)
                // Ein Enter wartet noch auf den Text davor (WM8-119): Jetzt
                // eingefügt, verschmölzen beide zu einer Meldung. Auch mit
                // --force nicht; `notReady` lässt die CLI vormerken.
                if MidTurnDelivery.stoppedWhileWaiting(midTurnOn: midTurnOn, wasWorking: wasWorking, runtime: runtime) {
                    return .failure(.conflict, MidTurnDelivery.stoppedMessage)
                }
                if AgentTerminalController.enterPending(for: targetID) || MidTurnDelivery.isAwaitingReceipt(targetID) {
                    return .failure(.notReady, DelayedEnterLanding.enterPendingMessage)
                }
                if Self.approvalPending(targetID, controller) { return .failure(.approvalPending, Self.approvalPendingMessage) } // WM8-75, auch mit --force
                // Status-Guard (--if-status). --force überstimmt ihn (nie den
                // Selbst-Send-Schutz).
                let force = request.params["force"]?.boolValue ?? false
                let reading = controller.composerFieldForSendCheck()
                let working = submit && runtime == .working && controller.command.keyboardProfile == .claudeCodeChat
                let sameTranscript = transcript?.deletingPathExtension().lastPathComponent == session.externalSessionID
                let midTurn = InstantDelivery.isOn(for: targetID) && MidTurnDelivery.allowed(
                    prompt: prompt, submit: submit, explicitStatus: explicitStatus,
                    profile: controller.command.keyboardProfile, runtime: runtime, reading: reading,
                    mayHaveUnsentInput: controller.composerDraft.mayHaveUnsentInput || controller.terminal.hasMarkedText(),
                    secondsSinceUserInput: controller.userActivity.lastAt.map { Date().timeIntervalSince($0) },
                    hasReceiptSource: transcript != nil && sameTranscript,
                    senderAlreadyQueued: AgentPromptQueueStore.shared.openPrompts(for: targetID)
                        .contains { $0.enqueuedBy == markerActor })
                // Eingeschaltet geht in einen arbeitenden Chat nur, was diese Prüfung
                // besteht: weder --force noch --if-status working heben sie auf.
                if midTurnOn, working, !midTurn {
                    return .failure(.conflict, Self.statusConflictMessage(.working, allowed: ["idle"]))
                }
                if !midTurn, let message = Self.statusGuardMessage(runtime, allowed: ifStatus, force: force) {
                    return .failure(.conflict, message)
                }
                // Antigravity: nur bei sicher „ruht“ laut agys Statuszeile; auch
                // mit --force nicht (eine offene Freigabe bestätigte das Enter).
                if let refusal = Self.antigravitySendRefusal(for: session) {
                    return .failure(refusal.code, refusal.message)
                }
                // „idle“ schließt einen offenen Dialog nicht aus: agys Feld muss
                // am Bildschirm frei und leer sein, auch mit --force.
                if let problem = controller.antigravityFieldProblem() {
                    return .failure(.notReady, problem.message)
                }
                // Ein sichtbar leeres Feld schlägt die Tasten-Schätzung (WM8-64),
                // aber nur, wenn die Ansicht unten steht. Sichtbarer Text sperrt
                // auch hochgescrollt (WM8-123).
                let profile = controller.command.keyboardProfile
                // Eine offene Ansicht nähme das Enter (Zurückspulen: „Enter to
                // continue“), auch mit --force nicht (WM8-123).
                if reading.openView != nil { return .failure(.conflict, PromptDeliveryGate.viewOpenMessage) }
                if PromptDeliveryGate.sendBlockedByDraft(
                    // agy: Dass das Feld leer ist, hat der Bildschirm oben gezeigt.
                    mayHaveUnsentInput: profile != .antigravityChat && (controller.composerDraft.mayHaveUnsentInput || reading.inputMayBeLoading),
                    force: force,
                    fieldVisiblyEmpty: PromptSubmitCheck.fieldVisiblyEmpty(field: reading.fieldForRelease, profile: profile)) {
                    return .failure(.conflict, PromptDeliveryGate.draftMessage(
                        insertedText: controller.composerDraft.mayHoldInsertedText))
                }
                // WM8-100: Was am Bildschirm im Feld steht, zählt auch, wenn die
                // Schätzung es für abgeschickt hält (liegengebliebener Auftrag).
                if !force, runtime == .idle, PromptSubmitCheck.visibleDraft(
                    field: reading.field, profile: profile,
                    clearsBeforeSubmit: controller.composerDraft.shouldClearBeforeSubmit) {
                    return .failure(.conflict, PromptSubmitCheck.visibleDraftMessage)
                }
                verify = PromptSubmitCheck.applies(submit: submit, profile: profile, statusAtSend: runtime)
                // Marker-Zeile voranstellen (Kennzeichnung + Ein-Hop) — nur bei Agent-Chats, nie in eine Shell.
                let marked = Self.deliveredPrompt(prompt, actor: markerActor,
                                                  desktop: request.actor.desktopSender, toShell: controller.command.keyboardProfile == .plainShell,
                                                  deliveryID: midTurn ? deliveryID : nil)
                pasted = marked
                if midTurn {
                    // Länge des Verlaufs erst jetzt; ohne Quittung oder Tastenfolge nicht senden.
                    receiptFrom = transcript.flatMap(MidTurnDelivery.freshSource(url:))
                    guard receiptFrom != nil else {
                        return .failure(.conflict, Self.statusConflictMessage(.working, allowed: ["idle"]))
                    }
                    MidTurnDelivery.beginReceipt(targetID, id: deliveryID)
                }
                clearedInput = controller.sendPrompt(marked, submit: submit, quietSubmit: midTurn)
                paste = AgentTerminalController.currentAntigravityPaste(targetID)
                if submit {
                    // Wer wen anstößt, für das Turn-Ende im Journal (WM8-119).
                    TurnContactLedger.shared.noteDelivered(to: targetID, from: verifiedActor, at: sentAt)
                    TurnContactLedger.shared.noteMessaged(from: verifiedActor, to: targetID, at: sentAt)
                }
                return .success(session)
            }()
            return (outcome, clearedInput, usageWarning, verify, receiptFrom, pasted, paste)
        }

        // Mitten in der Arbeit: auf Claudes Quittung warten und den Chat danach
        // für die nächste Sendung freigeben, auf jedem Ausgang.
        var receipt: MidTurnDelivery.Receipt?
        var withheldMidTurn = false
        if let receiptFrom {
            withheldMidTurn = await AgentTerminalController.enterWasWithheld(
                sessionID: targetID, clearedInput: clearedInput, since: sentAt)
            if !withheldMidTurn {
                receipt = await MidTurnDelivery.waitForReceipt(source: receiptFrom, expected: pasted)
            }
        }
        // Erst freigeben, wenn das Ergebnis zugeordnet ist: Sonst zählte ein
        // zurückgehaltenes Abschicken der nächsten Sendung für diese hier.
        defer { if receiptFrom != nil { Task { @MainActor in MidTurnDelivery.endReceipt(targetID, id: deliveryID) } } }

        switch outcome {
        case .failure(var code, var message):
            // Ein Desktop-Chat hat hier kein Terminal: Die CLI merkt dann vor, und er
            // holt sich die Nachricht selbst.
            if code == .noPty, await Self.isDesktopChat(targetID) { (code, message) = (.notReady, Self.desktopTargetMessage) }
            // Kein Paste passiert → Reservierung freigeben, damit ein Retry
            // nach behobenem Konflikt (z. B. Ziel wird idle) nicht als Duplikat
            // abgewiesen wird.
            releaseIdempotency(request.requestID)
            await audit(request.actor, method: "send", target: nil, outcome: code.rawValue,
                        prompt: prompt)
            return .failure(requestID: request.requestID, code: code, message: message,
                            detail: nil)
        case .success(let session):
            // Antigravity: „zugestellt“ heißt bestätigter Start, ohne Enter ein
            // sichtbarer Text im Feld.
            if session.provider == .antigravity {
                var reason: AntigravityUnconfirmed?
                if submit {
                    reason = await Self.antigravityDelivery(paste)
                } else if await !Self.antigravityTextLanded(targetID, text: pasted) {
                    reason = .notVisible
                }
                if let reason {
                    // Verbraucht: Eine Wiederholung könnte denselben Text doppelt schicken.
                    completeIdempotency(request.requestID)
                    await audit(request.actor, method: "send", target: await sessionLabel(targetID),
                                outcome: "unconfirmed", prompt: prompt)
                    return Self.antigravityUnconfirmedResponse(requestID: request.requestID, reason: reason)
                }
            }
            // Zurückgehaltenes Enter (WM8-75) nie als Erfolg, Idempotenz erst danach.
            var withheld = withheldMidTurn
            if receiptFrom == nil, submit, session.provider != .antigravity {
                withheld = await AgentTerminalController.enterWasWithheld(sessionID: targetID, clearedInput: clearedInput, since: sentAt)
            }
            if withheld {
                // Der Text im Feld ist dieser Auftrag: `chats submit` darf ihn
                // nach der Freigabe abschicken (WM8-123).
                await MainActor.run {
                    _ = AgentTerminalRegistry.shared.controller(for: targetID)?.claimWithheldDelivery(queuedPromptID: nil)
                }
                releaseIdempotency(request.requestID)
                await audit(request.actor, method: "send", target: await sessionLabel(targetID), outcome: "withheld", prompt: prompt)
                return Self.enterWithheldResponse(requestID: request.requestID)
            }
            // Erst „zugestellt“, wenn der Text raus ist (WM8-100). Steht er noch
            // im Feld, bleibt die Anfrage verbraucht: ein Wiederholen fügte ihn
            // ein zweites Mal ein.
            let verdict = verify ? await Self.submitVerdict(targetID) : nil
            completeIdempotency(request.requestID)
            let targetLabel = await sessionLabel(targetID)
            if receiptFrom != nil, receipt == nil {
                // Anfrage verbraucht, nie ein zweiter Versuch: höchstens einmal.
                let inField = await MainActor.run {
                    AgentTerminalRegistry.shared.controller(for: targetID)?.composerFieldForSendCheck().field?.hasText == true
                }
                await audit(request.actor, method: "send", target: targetLabel,
                            outcome: inField ? "inInputField" : "unconfirmed", prompt: prompt)
                return inField ? Self.stuckInFieldResponse(requestID: request.requestID)
                    : Self.midTurnUnconfirmedResponse(requestID: request.requestID)
            }
            if verdict == .stuckInField {
                await audit(request.actor, method: "send", target: targetLabel, outcome: "inInputField", prompt: prompt)
                return Self.stuckInFieldResponse(requestID: request.requestID)
            }
            await audit(request.actor, method: "send", target: targetLabel, outcome: "ok", prompt: prompt)
            return .success(requestID: request.requestID, result: .object([
                "ack": "delivered",
                "target": ["id": session.id.uuidString, "title": session.title],
                "promptChars": prompt.count,
                "requestID": request.requestID,
                "clearedInput": clearedInput,
                "receipt": receipt.map { ChatsControlJSON.string($0.rawValue) } ?? ChatsControlJSON.null,
                "submitCheck": verdict.map { ChatsControlJSON.string($0.rawValue) } ?? ChatsControlJSON.null,
                "warning": usageWarning.map { ChatsControlJSON.string($0) } ?? ChatsControlJSON.null,
            ]))
        }
    }
}

// MARK: - Nachsehen nach dem Enter (WM8-100)

extension AgentControlRequestHandler {
    /// Liest Status und Eingabefeld, bis klar ist, ob der Text raus ist.
    static func submitVerdict(_ sessionID: UUID) async -> PromptSubmitCheck.Verdict {
        await PromptSubmitCheck.waitForVerdict(probe: {
            let status = AgentSessionStatusCoordinator.shared.statusStore.status(for: sessionID)
            let field = AgentTerminalRegistry.shared.controller(for: sessionID)?.controllerScreenSnapshot()?.promptField
            return (status, field)
        })
    }

    /// Text steht im Feld: kein „delivered“, nie neu senden oder vormerken
    /// (`resend: false` wertet die CLI wie beim zurückgehaltenen Enter aus).
    static func stuckInFieldResponse(requestID: String) -> ChatsControlResponse {
        .failure(requestID: requestID, code: .conflict, message: PromptSubmitCheck.stuckMessage,
                 detail: .object(["textInField": .bool(true), "resend": .bool(false),
                                  "reason": .string("inInputField")]))
    }
}

// MARK: - Status-Konflikt (WM8-85)

extension AgentControlRequestHandler {
    /// Status-Guard. `--force` überspringt ihn, aber nie den Schutz einer
    /// offenen Frage: Die beantwortet nur `--answer` (bzw. `awaitingInput` in
    /// `--if-status`), Entscheidung Jarvis nach dem Vorfall vom 14.11.
    static func statusGuardMessage(_ runtime: AgentSessionRuntimeStatus?, allowed: [String], force: Bool) -> String? {
        guard let runtime, !allowed.contains(runtime.rawValue) else { return nil }
        if force, runtime != .awaitingInput { return nil }
        return statusConflictMessage(runtime, allowed: allowed)
    }

    static func statusConflictMessage(_ runtime: AgentSessionRuntimeStatus, allowed: [String]) -> String {
        if runtime == .awaitingInput, !allowed.contains(runtime.rawValue) {
            return "Ziel wartet auf eine Antwort (Rückfrage an den User). send beantwortet sie nicht von sich aus. "
                + "Vorgemerkt kommt der Prompt nach der Antwort; bewusst antworten: `chats send <ref> --answer …`."
        }
        return "Ziel ist \(runtime.rawValue) (erlaubt: \(allowed.joined(separator: ",")))"
    }
}

// MARK: - Veraltete Anfrage (WM8-85)

extension AgentControlRequestHandler {
    static let expiredMessage = "Anfrage verworfen: Der Client hatte schon aufgegeben (keine Antwort in seiner Frist). "
        + "Nichts ausgeführt."

    static func expiredResponse(_ request: ChatsControlRequest) -> ChatsControlResponse {
        .failure(requestID: request.requestID, code: .expired, message: expiredMessage)
    }
}
