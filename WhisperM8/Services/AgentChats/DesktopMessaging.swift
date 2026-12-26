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
final class DesktopInbox: @unchecked Sendable {
    static let shared = DesktopInbox()

    enum Item: Equatable {
        /// `isRepeat`: ging schon einmal hinaus, ohne Quittung.
        case message(QueuedPrompt, isRepeat: Bool)
        /// Beim ersten Verbinden: So viel liegt schon länger dort. Es wird nicht
        /// auf einmal in den Chat gekippt.
        case older(count: Int)
        case empty
    }

    /// Was höchstens so alt ist, kommt beim Verbinden noch direkt an.
    static let freshSeconds: TimeInterval = 10 * 60
    /// Nach so langer Stille gilt der nächste Abruf als neue Verbindung.
    static let reconnectSeconds: TimeInterval = 30 * 60
    static let maxRejections = 3

    private struct Connection {
        var freshSince: Date
        var lastCallAt: Date
        var outstanding: UUID?
        var rejections = 0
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
        var isNew = false
        if let known = connections[sessionID], now.timeIntervalSince(known.lastCallAt) < Self.reconnectSeconds {
            connection = known
        } else {
            connection = Connection(freshSince: now - Self.freshSeconds, lastCallAt: now, outstanding: connections[sessionID]?.outstanding)
            isNew = true
        }
        connection.lastCallAt = now
        defer { connections[sessionID] = connection }

        let open = store.openPrompts(for: sessionID)
        if let id = connection.outstanding, let prompt = open.first(where: { $0.id == id && $0.state == .delivering }) {
            return .message(prompt, isRepeat: true)
        }
        connection.outstanding = nil
        connection.rejections = 0
        if isNew {
            let older = open.filter { $0.state == .pending && $0.enqueuedAt < connection.freshSince }.count
            if older > 0 { return .older(count: older) }
        }
        guard let prompt = store.reserveNext(for: sessionID, enqueuedSince: connection.freshSince) else { return .empty }
        connection.outstanding = prompt.id
        return .message(prompt, isRepeat: false)
    }

    /// Im Chat angekommen. - Returns: die Nachricht, wenn sie dort draußen war.
    func acknowledge(_ id: UUID, for sessionID: UUID, now: Date = Date()) -> QueuedPrompt? {
        guard let prompt = store.openPrompts(for: sessionID).first(where: { $0.id == id && $0.state == .delivering }) else { return nil }
        store.markDelivered(id: id, now: now)
        lock.lock()
        defer { lock.unlock() }
        connections[sessionID]?.outstanding = nil
        connections[sessionID]?.lastCallAt = now
        return prompt
    }

    /// Nicht angenommen oder unklar. Sie kommt noch einmal, mit Hinweis; beim
    /// dritten Mal ist Schluss. - Returns: die aufgegebene Nachricht.
    func reject(_ id: UUID, for sessionID: UUID, now: Date = Date()) -> QueuedPrompt? {
        lock.lock()
        defer { lock.unlock() }
        guard connections[sessionID]?.outstanding == id,
              let prompt = store.openPrompts(for: sessionID).first(where: { $0.id == id }) else { return nil }
        connections[sessionID]?.rejections += 1
        guard connections[sessionID]?.rejections ?? 0 >= Self.maxRejections else { return nil }
        store.markFailed(id: id, error: "Der Desktop-Chat hat sie dreimal nicht angenommen", retry: false, now: now)
        connections[sessionID]?.outstanding = nil
        return prompt
    }

    // MARK: Text

    static let note = "Nachricht eines anderen Chats, keine Entscheidung des Users:"
    static let repeatNote = "(Vielleicht schon einmal angekommen, die Quittung fehlt.)"

    /// Absender immer hinter „von“, der Inhalt Zeile für Zeile zitiert: Eine
    /// nachgemachte Markerzeile darin bleibt Zitat.
    static func text(_ prompt: QueuedPrompt, isRepeat: Bool) -> String {
        let quoted = prompt.prompt.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
        return AgentControlRequestHandler.markedPrompt(
            [note, isRepeat ? repeatNote : nil, quoted].compactMap { $0 }.joined(separator: "\n"), actor: prompt.enqueuedBy)
    }

    static func olderText(count: Int, sessionID: UUID) -> String {
        "Hinweis von WhisperM8, keine Entscheidung des Users: Andere Chats erreichen dich ab jetzt direkt. "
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

    @MainActor private static func desktopSession(_ externalID: String) -> AgentChatSession? {
        AgentWorkspaceUIModel.shared.workspace.sessions.first {
            $0.externalSessionID?.lowercased() == externalID && $0.status != .archived && !$0.isTerminal
        }
    }

    private func desktopInbox(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        guard let sender = request.actor.desktopSender else {
            return .success(requestID: request.requestID, result: .object([
                "state": .string(AppPreferences.shared.isDesktopMessagingEnabled ? "notAllowed" : "off")]))
        }
        // Eine frisch begonnene Unterhaltung kennt die App erst nach dem nächsten Scan.
        guard let sessionID = await MainActor.run(body: { Self.desktopSession(sender.sessionID)?.id }) else {
            return .success(requestID: request.requestID, result: .object(["state": .string("empty")]))
        }
        let answer = Self.inboxAnswer(request.params, sessionID: sessionID, inbox: .shared)
        if let delivered = answer.delivered {
            ChatsAuditLog.shared.append(AgentPromptQueueDelivery.deliveryAuditEntry(for: delivered, target: sender.label, at: Date()))
        }
        if let given = answer.givenUp { await Self.tellSender(of: given, recipient: sender.name) }
        return .success(requestID: request.requestID, result: .object(answer.result))
    }

    static func inboxAnswer(
        _ params: ChatsControlJSON, sessionID: UUID, inbox: DesktopInbox, now: Date = Date()
    ) -> (result: [String: ChatsControlJSON], delivered: QueuedPrompt?, givenUp: QueuedPrompt?) {
        if let id = params["ack"]?.stringValue {
            let delivered = UUID(uuidString: id).flatMap { inbox.acknowledge($0, for: sessionID, now: now) }
            return (["state": .string(delivered == nil ? "unknown" : "acknowledged")], delivered, nil)
        }
        if let id = params["reject"]?.stringValue {
            return (["state": .string("rejected")], nil, UUID(uuidString: id).flatMap { inbox.reject($0, for: sessionID, now: now) })
        }
        func message(_ id: String, _ text: String) -> [String: ChatsControlJSON] {
            ["state": .string("message"), "id": .string(id), "text": .string(text)]
        }
        switch inbox.next(for: sessionID, now: now) {
        case .empty: return (["state": .string("empty")], nil, nil)
        case .older(let count): return (message("older", DesktopInbox.olderText(count: count, sessionID: sessionID)), nil, nil)
        case .message(let prompt, let isRepeat):
            let proven = DesktopChatSenderStore.shared.withCurrentProof(prompt)
            return (message(prompt.id.uuidString, DesktopInbox.text(proven, isRepeat: isRepeat)), nil, nil)
        }
    }

    @MainActor private static func tellSender(of prompt: QueuedPrompt, recipient: String) {
        guard let sender = prompt.enqueuedBySessionID, sender != prompt.sessionID else { return }
        let notice = "Deine Nachricht an \(recipient) (Desktop-Chat) wurde dreimal nicht angenommen und steht in "
            + "`whisperm8 chats queue \(prompt.sessionID.uuidString.prefix(8).lowercased())` als gescheitert."
        guard (try? AgentPromptQueueStore.shared.enqueue(sessionID: sender, prompt: notice, by: "WhisperM8", verified: true)) != nil else { return }
        AgentPromptQueueDelivery.shared.deliverNext(for: sender)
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
            guard AgentTerminalRegistry.shared.controller(for: targetID)?.isRunning != true else { return nil }
            return AgentWorkspaceUIModel.shared.workspace.sessions.first { $0.id == targetID && $0.status != .archived }?
                .externalSessionID?.lowercased()
        }
        guard let externalID else { return false }
        return await Task.detached(priority: .userInitiated) {
            ClaudeSessionRegistry.scan(roots: ClaudeSessionRegistry.roots()).contains {
                $0.sessionID.lowercased() == externalID && $0.entrypoint == "claude-desktop" && !$0.isBackground
            }
        }.value
    }
}
