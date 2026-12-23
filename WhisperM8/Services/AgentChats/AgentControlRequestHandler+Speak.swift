import Foundation

// MARK: - speech.speak (`whisperm8 speak "<text>"`)

/// Gesprochene Ansage eines Chats. Die App stellt den Namen des Chats voran —
/// aber nur mit gültigem Session-Token; ohne (Terminal, fremder Prozess)
/// spricht sie den Text ohne Namen. Den Text selbst protokolliert sie nie,
/// auch nicht im Audit-Log (nur die Länge).
extension AgentControlRequestHandler {
    static let speechMethods: Set<String> = ["speech.speak"]

    static func isCalloutCommand(_ text: String) -> Bool {
        guard let word = text.split(whereSeparator: \.isWhitespace).first?.lowercased() else { return false }
        return ["/callout", "/voice-callout", "/whisperm8:callout", "/whisperm8:voice-callout"].contains(word)
    }

    /// Keine Weckentscheidung allein aus einem alten Status ableiten. Nur
    /// Hintergrundarbeit der eigenen laufenden Sitzung zählt, niemals das Board.
    @MainActor
    private static func calloutPulse(_ command: String, id: UUID) async -> ChatsControlJSON {
        let calls = ChatCallouts.shared
        switch command {
        case "pulse-work": calls.toolContinued(id)
        case "pulse-promote", "pulse-cancel": AgentSessionStatusCoordinator.shared.promoteCallout(id)
        case "pulse-task":
            AgentSessionStatusCoordinator.shared.promoteCallout(id)
            calls.wake.resume(id)
        case "pulse-failed": calls.wake.fail(id)
        default: break
        }
        guard ["pulse-tool", "pulse-idle", "pulse-check"].contains(command), calls.mode(id) == .status else {
            return .object(calls.configuration(id))
        }
        let limited = AgentWorkspaceUIModel.shared.session(id: id)?.activeUsageLimit() != nil
        guard !limited, SpeechCalloutCenter.shared.canAnnounce else {
            return .object(calls.configuration(id, limited: limited))
        }
        let tool = command == "pulse-tool"
        var background = false
        if !tool {
            let monitor = ClaudeBackgroundTaskMonitor.shared
            let target = monitor.liveTarget(sessionID: id)
            if let pid = target.pid, let url = target.url, let start = ProcessStartTime.microseconds(pid: pid) {
                let open = await Task.detached(priority: .utility) {
                    monitor.hasCalloutWork(id, url: url, since: Date(timeIntervalSince1970: Double(start) / 1_000_000))
                }.value
                let current = monitor.liveTarget(sessionID: id)
                background = open && current.pid == pid && current.url == url && ProcessStartTime.microseconds(pid: pid) == start
            }
        }
        let state = AgentSessionStatusCoordinator.shared.states[id]
        let active = tool || background
        if !active, state == .working { return .object(calls.configuration(id)) }
        let hold: Bool
        switch state {
        case .working: hold = !tool
        case .ready, .turnDone: hold = tool
        default: hold = true
        }
        let queued = !tool && !AgentPromptQueueStore.shared.openPrompts(for: id).isEmpty
        return .object(calls.configuration(id, active: active, hold: hold || queued, claim: command != "pulse-check",
                                           tool: tool, limited: AgentWorkspaceUIModel.shared.session(id: id)?.activeUsageLimit() != nil))
    }

    func speechRequest(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        let text = request.params["text"]?.stringValue ?? ""
        let verified: UUID? = request.actor.sessionID
            .flatMap(UUID.init(uuidString:))
            .flatMap { id in
                AgentSessionTokenRegistry.shared.verify(sessionID: id, token: request.actor.token) ? id : nil
            }
        let command = request.params["mode"]?.stringValue
        if let id = verified, let command, command.hasPrefix("pulse-") {
            let info = await Self.calloutPulse(command, id: id)
            return .success(requestID: request.requestID, result: info)
        }
        let response: ChatsControlResponse = await MainActor.run {
            let center = SpeechCalloutCenter.shared
            let chats = ChatCallouts.shared
            if let json = request.params["configuration"]?.stringValue {
                guard let id = verified, command == nil, text.isEmpty, json.utf8.count <= 8192,
                      let input = try? JSONDecoder().decode(CalloutConfiguration.self, from: Data(json.utf8)),
                      chats.configure(input.mode, for: id, minutes: input.minutes, wish: input.wish) else {
                    return .failure(requestID: request.requestID, code: .invalid, message: "Ungültige Ansagewahl. Takt: 2 bis 60 Minuten.")
                }
                return .success(requestID: request.requestID, result: .object(chats.configuration(id)))
            }
            if let mode = command {
                guard let id = verified else {
                    return .failure(requestID: request.requestID, code: .invalid, message: "Nur im eigenen Chat verfügbar.")
                }
                if let initial = ["jarvis": ChatCalloutMode.always, "legacy-off": .off, "legacy-on": .important][mode] {
                    chats.set(initial, for: id, onlyIfUnset: true)
                } else if mode != "status" {
                    // --mode status bleibt eine lesende Abfrage. Schreiben über --configure.
                    guard let value = ChatCalloutMode(rawValue: mode) else {
                        return .failure(requestID: request.requestID, code: .invalid, message: "Unbekannter Ansagemodus.")
                    }
                    chats.set(value, for: id)
                }
                return .success(requestID: request.requestID, result: .object(chats.configuration(id)))
            }
            guard center.isEnabled else {
                return .failure(requestID: request.requestID, code: .unsupported, message: SpeechCalloutSettings.disabledMessage)
            }
            if let verified, [.off, .questions].contains(chats.mode(verified)) {
                return .success(requestID: request.requestID, result: .object(["status": .string("aus")]))
            }
            let title = verified.flatMap { id in
                AgentWorkspaceUIModel.shared.workspace.sessions.first(where: { $0.id == id })?.title
            }
            let outcome = center.enqueue(
                sessionID: verified,
                speaker: title.flatMap(SpeechCalloutText.spokenName(fromTitle:)),
                text: text,
                modelUpdate: verified.map { [.smart, .status].contains(chats.mode($0)) } ?? false
            )
            switch outcome {
            case .queued, .replaced:
                if let verified { chats.manual(verified) }
            case .empty, .muted, .debounced: break
            }
            guard outcome != .empty else {
                return .failure(requestID: request.requestID, code: .invalid, message: "Kein Text zum Vorlesen.")
            }
            return .success(requestID: request.requestID, result: .object(outcome.json))
        }
        await audit(request.actor, method: "speak", target: nil,
                    outcome: response.ok ? (response.result?["status"]?.stringValue ?? "ok") : (response.error?.code ?? "error"),
                    prompt: nil)
        return response
    }
}

enum SpeechCalloutSettings {
    static let disabledMessage =
        "Ansagen sind abgeschaltet (defaults write com.whisperm8.app speechCalloutsEnabled -bool YES schaltet sie ein)."
}
