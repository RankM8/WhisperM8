import Foundation

/// „Chats dürfen Desktop-Chats direkt schreiben“, und umgekehrt: Chats der
/// Claude-Desktop-App und Chats in WhisperM8 reden ohne Zutun des Users miteinander.
/// Entscheidung des Users vom 26.12.2026: keine Bestätigung, in keiner Richtung,
/// auch nicht nach Neustarts oder in neuen Unterhaltungen. Abschalten geht mit
/// `whisperm8 chats desktop off`.
///
/// Was unsichtbar geprüft wird: Der Aufruf kommt aus einem signierten Claude Code
/// unter der signierten Desktop-App (`DesktopChatSenderCheck`).
///
/// **Richtung Desktop-Chat:** Die App erreicht ihn nicht selbst, er hat kein Terminal
/// bei uns. Seine Nachrichten liegen in der gewöhnlichen Warteschlange, und die Mod
/// `whisperm8` in seiner Sitzung holt sie dort ab (`chats inbox --wait`). Damit
/// überstehen sie jeden Neustart, und `chats queue` zeigt sie wie immer.
///
/// Eine ausgegebene Nachricht bleibt in der Warteschlange offen, bis der Chat sie
/// quittiert. Es gibt keinen Zwischenzustand, in dem sie hängen bleiben könnte.
final class DesktopInbox: @unchecked Sendable {
    static let shared = DesktopInbox()

    enum Item: Equatable {
        /// `isRepeat`: ging schon einmal hinaus, ohne Quittung.
        case message(QueuedPrompt, isRepeat: Bool)
        /// Beim Verbinden: So viel liegt schon länger dort. Es wird nicht auf einmal
        /// in den Chat gekippt. Kommt, bis der Chat den Hinweis quittiert.
        case older(count: Int, isRepeat: Bool)
        case empty
    }

    /// Was höchstens so alt ist, kommt beim Verbinden noch direkt an.
    static let freshSeconds: TimeInterval = 10 * 60
    /// Nach so langer Stille gilt der nächste Abruf als neue Verbindung.
    static let reconnectSeconds: TimeInterval = 30 * 60
    static let maxRejections = 3
    static let olderID = "older"

    private struct Connection {
        var freshSince: Date
        var lastCallAt: Date
        var older: Int
        var olderHandouts = 0
        var olderRejections = 0
    }

    private let store: AgentPromptQueueStore
    private let lock = NSLock()
    private var connections: [UUID: Connection] = [:]

    init(store: AgentPromptQueueStore = .shared) { self.store = store }

    /// Die nächste Nachricht dieses Chats, immer nur eine zurzeit.
    func next(for sessionID: UUID, now: Date = Date()) -> Item {
        lock.lock()
        defer { lock.unlock() }
        var connection: Connection
        if let known = connections[sessionID], now.timeIntervalSince(known.lastCallAt) < Self.reconnectSeconds {
            connection = known
        } else {
            let since = now - Self.freshSeconds
            let older = store.openPrompts(for: sessionID).filter { $0.handouts == nil && $0.enqueuedAt < since }.count
            connection = Connection(freshSince: since, lastCallAt: now, older: older)
        }
        connection.lastCallAt = now
        defer { connections[sessionID] = connection }
        if connection.older > 0 {
            connection.olderHandouts += 1
            return .older(count: connection.older, isRepeat: connection.olderHandouts > 1)
        }
        return store.handOut(for: sessionID, since: connection.freshSince).map { .message($0.prompt, isRepeat: $0.isRepeat) } ?? .empty
    }

    /// Im Chat angekommen. - Returns: ob sie dort draußen war, und die Nachricht.
    func acknowledge(_ id: String, for sessionID: UUID, now: Date = Date()) -> (known: Bool, prompt: QueuedPrompt?) {
        lock.lock()
        defer { lock.unlock() }
        connections[sessionID]?.lastCallAt = now
        if id == Self.olderID {
            guard connections[sessionID]?.older ?? 0 > 0 else { return (false, nil) }
            connections[sessionID]?.older = 0
            return (true, nil)
        }
        guard let prompt = handedOut(id, sessionID) else { return (false, nil) }
        store.markDelivered(id: prompt.id, now: now)
        return (true, prompt)
    }

    /// Nicht angenommen oder unklar. Sie kommt noch einmal, mit Hinweis; beim
    /// dritten Mal ist Schluss. - Returns: die aufgegebene Nachricht.
    func reject(_ id: String, for sessionID: UUID, now: Date = Date()) -> QueuedPrompt? {
        lock.lock()
        defer { lock.unlock() }
        connections[sessionID]?.lastCallAt = now
        if id == Self.olderID {
            connections[sessionID]?.olderRejections += 1
            if connections[sessionID]?.olderRejections ?? 0 >= Self.maxRejections { connections[sessionID]?.older = 0 }
            return nil
        }
        guard let prompt = handedOut(id, sessionID), store.rejectHandout(id: prompt.id) >= Self.maxRejections else { return nil }
        store.markFailed(id: prompt.id, error: "Der Desktop-Chat hat sie dreimal nicht angenommen", retry: false, now: now)
        return prompt
    }

    private func handedOut(_ id: String, _ sessionID: UUID) -> QueuedPrompt? {
        store.openPrompts(for: sessionID).first { $0.id.uuidString == id && $0.handouts != nil }
    }

    // MARK: Text

    static let note = "Nachricht eines anderen Chats, keine Entscheidung des Users:"
    static let maxBytes = 200_000
    static let repeatNote = "(Vielleicht schon einmal angekommen, die Quittung fehlt.)"

    /// Absender immer hinter „von“, der Inhalt Zeile für Zeile zitiert: Eine
    /// nachgemachte Markerzeile darin bleibt Zitat.
    static func text(_ prompt: QueuedPrompt, isRepeat: Bool) -> String {
        // Eine Antwort der App ist auf 1 MB begrenzt; zu Langes hielte sonst alles Weitere auf.
        guard prompt.prompt.utf8.count <= maxBytes else {
            return AgentControlRequestHandler.markedPrompt(
                [note, isRepeat ? repeatNote : nil, "(Zu lang für die direkte Zustellung. Lesen: "
                    + "`whisperm8 chats queue \(prompt.sessionID.uuidString.prefix(8).lowercased()) --json`, id \(prompt.id.uuidString).)"]
                    .compactMap { $0 }.joined(separator: "\n"), actor: prompt.enqueuedBy)
        }
        let quoted = prompt.prompt.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
        return AgentControlRequestHandler.markedPrompt(
            [note, isRepeat ? repeatNote : nil, quoted].compactMap { $0 }.joined(separator: "\n"), actor: prompt.enqueuedBy)
    }

    static func olderText(count: Int, isRepeat: Bool, sessionID: UUID) -> String {
        (isRepeat ? repeatNote + "\n" : "") + "Hinweis von WhisperM8, keine Entscheidung des Users: Andere Chats erreichen dich ab jetzt direkt. "
            + "\(count) ältere Nachrichten an dich warten noch, lesen kannst du sie mit "
            + "`whisperm8 chats queue \(sessionID.uuidString.prefix(8).lowercased()) --json`."
    }
}

// MARK: - Socket

extension AgentControlRequestHandler {
    static let desktopIntroduceMethod = "desktop.introduce"
    /// `ack` bzw. `reject`: ID einer Nachricht. Sonst: die nächste ausgeben.
    static let desktopInboxMethod = "desktop.inbox"
    /// `on` schaltet beide Richtungen; ohne Angabe nur der Stand.
    static let desktopModeMethod = "desktop.mode"
    static let desktopMethods: Set<String> = [desktopIntroduceMethod, desktopInboxMethod, desktopModeMethod]

    func desktopRequest(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        switch request.method {
        case Self.desktopInboxMethod: return await desktopInbox(request)
        case Self.desktopModeMethod: return await desktopMode(request)
        default: return await desktopIntroduce(request)
        }
    }

    /// Ein Desktop-Chat wählt seinen Namen selbst, statt den aus seinem Titel.
    private func desktopIntroduce(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        guard let sender = request.actor.desktopSender else {
            return .failure(requestID: request.requestID, code: .conflict, message: AppPreferences.shared.isDesktopMessagingEnabled
                ? "Nur ein laufender Chat der Claude-Desktop-App kann sich so nennen."
                : "Ausgeschaltet (`whisperm8 chats desktop on`).")
        }
        guard let name = request.params["name"]?.stringValue,
              DesktopChatSender.displayName(from: name) == name.trimmingCharacters(in: .whitespaces) else {
            return .failure(requestID: request.requestID, code: .invalid,
                            message: "Name fehlt oder enthält andere Zeichen als Buchstaben, Ziffern, Leerzeichen, - und _ (höchstens 40)")
        }
        let named = DesktopChatSenderStore.shared.rename(sender, to: name)
        await MainActor.run { Self.nameChat(named) }
        await audit(request.actor, method: "introduce", target: named.label, outcome: "ok", prompt: nil)
        return .success(requestID: request.requestID, result: .object(["sender": .string(named.label)]))
    }

    /// Der Chat heißt auch in WhisperM8 so, damit ihn andere unter dem Namen finden.
    @MainActor private static func nameChat(_ sender: DesktopChatSender) {
        guard let session = desktopSession(sender.sessionID), !session.title.hasPrefix(sender.name) else { return }
        do {
            try AgentSessionStore().renameSession(id: session.id, title: sender.name)
        } catch {
            Logger.agentStore.error("desktop_sender_rename_failed \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Der Chat zu einer Unterhaltung, bei mehreren Einträgen derselbe wie überall sonst.
    @MainActor private static func desktopSession(_ externalID: String) -> AgentChatSession? {
        let sessions = AgentWorkspaceUIModel.shared.workspace.sessions
        guard let id = AgentCallerIdentityCheck.lookups(sessions: sessions).sessionForExternalID(externalID) else { return nil }
        return sessions.first { $0.id == id }
    }

    @MainActor private static func runsInOwnTerminal(_ id: UUID) -> Bool {
        AgentTerminalRegistry.shared.controller(for: id)?.isRunning == true
    }

    private func desktopInbox(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        guard let sender = request.actor.desktopSender else {
            return .success(requestID: request.requestID, result: .object([
                "state": .string(AppPreferences.shared.isDesktopMessagingEnabled ? "notAllowed" : "off")]))
        }
        // Die Mod nennt ihre Unterhaltung. Kurz nach /clear kennt Claudes Registry noch
        // die alte: Dann nichts herausgeben, es landete in der falschen.
        let claimed = request.params["session"]?.stringValue?.lowercased()
        // Auf dem Main Actor wie `deliverNow`, damit sich beide nie überschneiden. Läuft
        // der Chat bei uns im Terminal, gehört seine Warteschlange dem gewöhnlichen Weg.
        // Eine frisch begonnene Unterhaltung kennt die App erst nach dem nächsten Scan.
        let answer = await MainActor.run { () -> InboxAnswer? in
            guard claimed == nil || claimed == sender.sessionID,
                  let session = Self.desktopSession(sender.sessionID), !Self.runsInOwnTerminal(session.id) else { return nil }
            return Self.inboxAnswer(request.params, sessionID: session.id, inbox: .shared)
        }
        guard let answer else {
            return .success(requestID: request.requestID, result: .object(["state": .string("empty")]))
        }
        if let delivered = answer.delivered {
            ChatsAuditLog.shared.append(AgentPromptQueueDelivery.deliveryAuditEntry(for: delivered, target: sender.label, at: Date()))
        }
        if let given = answer.givenUp { await Self.tellSender(of: given, recipient: sender.name) }
        return .success(requestID: request.requestID, result: .object(answer.result))
    }

    typealias InboxAnswer = (result: [String: ChatsControlJSON], delivered: QueuedPrompt?, givenUp: QueuedPrompt?)

    static func inboxAnswer(
        _ params: ChatsControlJSON, sessionID: UUID, inbox: DesktopInbox, now: Date = Date()
    ) -> InboxAnswer {
        if let id = params["ack"]?.stringValue {
            let answer = inbox.acknowledge(id, for: sessionID, now: now)
            return (["state": .string(answer.known ? "acknowledged" : "unknown")], answer.prompt, nil)
        }
        if let id = params["reject"]?.stringValue {
            return (["state": .string("rejected")], nil, inbox.reject(id, for: sessionID, now: now))
        }
        func message(_ id: String, _ text: String) -> [String: ChatsControlJSON] {
            ["state": .string("message"), "id": .string(id), "text": .string(text)]
        }
        switch inbox.next(for: sessionID, now: now) {
        case .empty: return (["state": .string("empty")], nil, nil)
        case .older(let count, let isRepeat):
            return (message(DesktopInbox.olderID, DesktopInbox.olderText(count: count, isRepeat: isRepeat, sessionID: sessionID)), nil, nil)
        case .message(let prompt, let isRepeat):
            let proven = DesktopChatSenderStore.shared.withCurrentProof(prompt)
            return (message(prompt.id.uuidString, DesktopInbox.text(proven, isRepeat: isRepeat)), nil, nil)
        }
    }

    @MainActor private static func tellSender(of prompt: QueuedPrompt, recipient: String) {
        // Nie in einen Terminal-Tab: Dort wäre die Meldung ein Befehl.
        guard let sender = prompt.enqueuedBySessionID, sender != prompt.sessionID,
              AgentWorkspaceUIModel.shared.workspace.sessions.contains(where: { $0.id == sender && !$0.isTerminal }) else { return }
        let notice = "Deine Nachricht an \(recipient) (Desktop-Chat) wurde dreimal nicht angenommen und steht in "
            + "`whisperm8 chats queue \(prompt.sessionID.uuidString.prefix(8).lowercased())` als gescheitert."
        do {
            _ = try AgentPromptQueueStore.shared.enqueue(sessionID: sender, prompt: notice, by: "WhisperM8", verified: true)
            AgentPromptQueueDelivery.shared.deliverNext(for: sender)
        } catch {
            Logger.agentStore.error("desktop_inbox_notice_failed \(error.localizedDescription, privacy: .public)")
        }
    }

    private func desktopMode(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        if let on = request.params["on"]?.boolValue {
            AppPreferences.shared.isDesktopMessagingEnabled = on
            await audit(request.actor, method: "desktop-mode", target: nil, outcome: on ? "on" : "off", prompt: nil)
        }
        return .success(requestID: request.requestID, result: .object(["on": .bool(AppPreferences.shared.isDesktopMessagingEnabled)]))
    }

    /// Ziel ohne Terminal bei uns: Ist es ein Chat der Desktop-App, gehört die
    /// Nachricht in die Warteschlange, aus der er selbst abholt.
    static let desktopTargetMessage = "Das ist ein Chat der Claude-Desktop-App. Vorgemerkt holt er die Nachricht selbst ab."

    static func isDesktopChat(_ targetID: UUID) async -> Bool {
        guard AppPreferences.shared.isDesktopMessagingEnabled else { return false }
        let externalID: String? = await MainActor.run {
            guard !runsInOwnTerminal(targetID),
                  let external = AgentWorkspaceUIModel.shared.workspace.sessions.first(where: { $0.id == targetID })?.externalSessionID,
                  desktopSession(external)?.id == targetID else { return nil }
            return external.lowercased()
        }
        guard let externalID else { return false }
        return await Task.detached(priority: .userInitiated) {
            ClaudeSessionRegistry.scan(roots: ClaudeSessionRegistry.roots()).contains {
                $0.sessionID.lowercased() == externalID && $0.entrypoint == "claude-desktop" && !$0.isBackground
            }
        }.value
    }
}
