import Foundation

// `queue.enqueue` und `queue.cancel` — aus dem Request-Handler ausgelagert
// (Größen-Grenze, WM8-100).

extension AgentControlRequestHandler {
    /// Längstens so lange wartet `enqueue` auf das Ergebnis einer sofortigen
    /// Zustellung: Das Enter wartet bis zu 3 s auf den Text im Feld (WM8-119),
    /// das Nachsehen danach höchstens 4 s, bei agy zusammen bis zu 7,5 s. Der
    /// Rest ist Luft für einen ausgelasteten Main Thread. Bleibt unter der
    /// Frist des Handlers (15 s, `ChatsControlProtocol.handlerTimeoutSeconds`).
    static let enqueueSettleSeconds: TimeInterval = 11

    // MARK: queue.enqueue / queue.cancel

    /// Folgeaufträge vormerken und stornieren. Das LESEN der Warteschlange
    /// läuft bewusst nicht über den Socket — die CLI liest die Queue-Datei
    /// direkt, damit `chats queue` auch bei geschlossener App funktioniert.
    static let antigravityAwaitingMessage =
        "Der Antigravity-Chat wartet auf eine Entscheidung (Freigabe oder Plan) — im Tab beantworten; `chats enqueue` stellt danach zu"
    static let antigravityWrittenMessage =
        "Der Antigravity-Chat ist nicht bereit: agy hat seit der letzten Bereit-Meldung in seine Sitzung geschrieben (etwa eine Freigabe bei ausgefallener Statuszeile) — im Tab nachsehen; `chats enqueue` stellt zu, sobald agy wieder ruht"
    static let antigravityUnreadableMessage =
        "Der Antigravity-Chat ist nicht bereit: agys Sitzungsdatei ist nicht lesbar — im Tab nachsehen; `chats enqueue` stellt zu, sobald agy wieder ruht"
    static let antigravityClockMessage =
        "Der Antigravity-Chat ist nicht bereit: Die Uhr des Macs wurde zurückgestellt oder eine Dateizeit liegt in der Zukunft — im Tab nachsehen. Ein von Hand im Tab gestarteter Turn löst eine neue Meldung aus; `chats enqueue` stellt danach zu, sobald agy ruht und die Zeiten stimmen"
    static let antigravityAwaitingStatusMessage =
        "Der Antigravity-Chat ist nicht bereit: Nach dem letzten Enter der App steht agys nächste Statusmeldung noch aus — `chats enqueue` stellt zu, sobald agy ruht"
    static let antigravityRestartStatusMessage =
        "Der Antigravity-Chat ist nicht bereit: Seit dem Neustart der App hat agy keine Statusmeldung geschrieben, und ein ruhender agy meldet sich nicht von selbst. Ruht er mit leerem Feld, im Tab einen Buchstaben tippen und mit der Rücktaste wieder löschen (kein Ctrl+C, kein Enter) — `chats enqueue` stellt danach zu"
    static let antigravityNotReadyMessage =
        "Der Antigravity-Chat ruht nicht sicher (arbeitet, startet oder sein Status ist unbekannt) — `chats enqueue` stellt zu, sobald agy ruht"

    /// Darf jetzt in einen Antigravity-Chat getippt werden? `nil` = ja (oder
    /// kein agy-Chat). Gilt auch mit `--force`.
    @MainActor
    static func antigravitySendRefusal(for session: AgentChatSession) -> (code: ChatsControlErrorCode, message: String)? {
        guard session.provider == .antigravity else { return nil }
        return antigravitySendRefusal(verdict: AgentSessionStatusCoordinator.shared.antigravityInputVerdict(session.id))
    }

    /// Pur: Ablehnung aus dem Urteil der Prüfung.
    static func antigravitySendRefusal(verdict: AntigravityInputVerdict) -> (code: ChatsControlErrorCode, message: String)? {
        switch verdict {
        case .ready: return nil
        case .awaitingDecision: return (.approvalPending, antigravityAwaitingMessage)
        case .notReady: return (.notReady, antigravityNotReadyMessage)
        case .writtenSinceReady: return (.notReady, antigravityWrittenMessage)
        case .conversationUnreadable: return (.notReady, antigravityUnreadableMessage)
        case .clockUnsure: return (.notReady, antigravityClockMessage)
        case .awaitingStatus: return (.notReady, antigravityAwaitingStatusMessage)
        case .awaitingStatusAfterRestart: return (.notReady, antigravityRestartStatusMessage)
        }
    }

    /// Pur: Ablehnung aus Freigabe-Prüfung und Zustand.
    static func antigravitySendRefusal(
        acceptsInput: Bool, lifecycle: AgentSessionLifecycleState?
    ) -> (code: ChatsControlErrorCode, message: String)? {
        guard !acceptsInput else { return nil }
        if case .awaitingInput? = lifecycle { return (.approvalPending, antigravityAwaitingMessage) }
        return (.notReady, antigravityNotReadyMessage)
    }

    func queueMutation(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        guard let targetString = request.params["targetSessionID"]?.stringValue,
              let targetID = UUID(uuidString: targetString) else {
            return .failure(requestID: request.requestID, code: .invalid, message: "targetSessionID fehlt/ungültig")
        }
        let store = AgentPromptQueueStore.shared
        let actorLabel = await auditActorLabel(request.actor)

        if request.method == "queue.cancel" {
            let ids = request.params["ids"]?.arrayValue?.compactMap { $0.stringValue }
                .compactMap(UUID.init(uuidString:))
            let cancelled = store.cancel(sessionID: targetID, ids: ids.map(Set.init))
            // Pille „Meldung wartet“ gleich nachführen, nicht erst in 30 s (WM8-123).
            await MainActor.run { AgentPromptQueueDelivery.shared.noteQueueChanged(targetID) }
            await audit(request.actor, method: "queue-cancel", target: await sessionLabel(targetID),
                        outcome: "ok", prompt: nil)
            return .success(requestID: request.requestID, result: .object([
                "ok": .bool(true),
                "cancelled": .number(Double(cancelled.count)),
                // Je Auftrag ID und Textanfang: Wer storniert, sieht, was (WM8-64).
                "items": .array(cancelled.map { prompt in
                    .object([
                        "id": .string(prompt.id.uuidString),
                        "head": .string(ChatsQueueSupport.head(of: prompt.prompt)),
                    ])
                }),
                "remaining": .number(Double(store.openPrompts(for: targetID).count)),
                // Ungeklärte, die jemand geprüft und entfernt hat.
                "reviewed": .number(Double(cancelled.filter { $0.reviewed == true }.count)),
            ]))
        }

        guard let prompt = request.params["prompt"]?.stringValue,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(requestID: request.requestID, code: .invalid, message: "prompt fehlt/leer")
        }

        // Dieselben Grundregeln wie `send`: kein Selbst-Auftrag, kein Ziel im
        // Archiv. Der Status-Guard entfällt bewusst — ein Chat, der ARBEITET,
        // ist genau der Grund, warum es diesen Befehl gibt.
        let actorID = request.actor.sessionID.flatMap(UUID.init(uuidString:))
        if let actorID, actorID == targetID {
            return .failure(requestID: request.requestID, code: .selfSend,
                            message: "An sich selbst kann kein Folgeauftrag vorgemerkt werden")
        }
        let valid: Bool = await MainActor.run {
            AgentWorkspaceUIModel.shared.workspace.sessions
                .contains { $0.id == targetID && $0.status != .archived }
        }
        guard valid else {
            return .failure(requestID: request.requestID, code: .notFound,
                            message: "Session nicht gefunden oder archiviert")
        }
        // Antigravity: Vormerken geht immer; zugestellt wird erst, wenn agy
        // sicher ruht (`AgentPromptQueueDelivery`).

        // Hat der Client schon aufgegeben (MainActor hing), nicht mehr
        // vormerken: Seine Wiederholung käme sonst doppelt an (WM8-85).
        if request.isExpired() {
            await audit(request.actor, method: "queue-enqueue", target: await sessionLabel(targetID),
                        outcome: "expired", prompt: prompt)
            return Self.expiredResponse(request)
        }
        let enqueuedVerified = actorID.map {
            AgentSessionTokenRegistry.shared.verify(sessionID: $0, token: request.actor.token)
        } ?? (request.actor.desktopSender != nil)
        let entry: QueuedPrompt
        do {
            entry = try store.enqueue(sessionID: targetID, prompt: prompt, by: actorLabel, verified: enqueuedVerified,
                                      bySession: enqueuedVerified ? actorID : nil,
                                      desktopGrant: request.actor.desktopSender?.grant)
        } catch {
            // Nicht gesichert → kein Erfolg melden (LR-AK-018).
            await audit(request.actor, method: "queue-enqueue", target: await sessionLabel(targetID),
                        outcome: "failed", prompt: prompt)
            return .failure(requestID: request.requestID, code: .internalError,
                            message: "Folgeauftrag konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        // Der Absender hat sich gemeldet: Sein Turn-Ende braucht kein „fertig“
        // auf dem Board des Ziels (WM8-119).
        await MainActor.run {
            TurnContactLedger.shared.noteMessaged(from: enqueuedVerified ? actorID : nil, to: targetID)
        }
        let open = store.openPrompts(for: targetID)
        let position = (open.firstIndex { $0.id == entry.id }).map { $0 + 1 } ?? open.count

        // Wartet das Ziel gerade ohnehin, kann der Auftrag sofort laufen —
        // sonst läge er bis zum nächsten Turn-Ende brach, das nie kommt.
        let runtime = await MainActor.run {
            AgentSessionStatusCoordinator.shared.statusStore.status(for: targetID)
        }
        var deliveredNow = false
        var stuckInField = false
        if runtime == .idle || runtime == nil {
            await MainActor.run { AgentPromptQueueDelivery.shared.deliverNow(for: targetID) }
            // Verbucht wird erst nach dem Nachsehen (WM8-75, WM8-100): kurz
            // abwarten, sonst hieße ein laufendes Zustellen „vorgemerkt“.
            let deadline = ContinuousClock.now.advanced(by: .seconds(Self.enqueueSettleSeconds))
            while ContinuousClock.now < deadline {
                guard store.all().first(where: { $0.id == entry.id })?.state == .delivering else { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let settled = store.all().first { $0.id == entry.id }
            deliveredNow = settled?.state == .delivered
            stuckInField = settled?.state == .failed && settled?.lastError == AgentPromptQueueDelivery.stuckError
            // Antigravity: Ausgang unklar oder noch nicht bestätigt ist kein „vorgemerkt“ (Exit 6).
            let isAntigravity = await MainActor.run {
                AgentWorkspaceUIModel.shared.workspace.sessions.first { $0.id == targetID }?.provider == .antigravity
            }
            if isAntigravity, let settled, settled.state == .unknown || settled.state == .delivering {
                await audit(request.actor, method: "queue-enqueue", target: await sessionLabel(targetID),
                            outcome: "unconfirmed", prompt: prompt)
                return .failure(requestID: request.requestID, code: .unconfirmed,
                                message: settled.state == .unknown ? settled.lastError ?? AntigravityUnconfirmed.open.message
                                    : AntigravityUnconfirmed.open.message,
                                detail: .object(["id": .string(entry.id.uuidString), "resend": .bool(false),
                                                 "enterSent": (settled.state == .unknown ? settled.enterSent : nil)
                                                    .map { .bool($0) } ?? .null,
                                                 "reason": .string("unconfirmed")]))
            }
        }

        await audit(request.actor, method: "queue-enqueue", target: await sessionLabel(targetID),
                    outcome: "ok", prompt: prompt)
        return .success(requestID: request.requestID, result: .object([
            "ok": true,
            "id": entry.id.uuidString,
            "position": position,
            "queued": store.openPrompts(for: targetID).count,
            "deliveredImmediately": deliveredNow,
            "stuckInField": stuckInField,
            "runtimeStatus": runtime?.rawValue ?? "unknown",
            "target": ["id": targetID.uuidString],
        ]))
    }
}
