import Foundation

/// Kein Zielargument und keine Pfade zum Entfernen. Die Bestätigung bezieht sich
/// auf genau den Stand aus „list“, auch wenn inzwischen neue Dateien ankamen.
enum ChatsFilesCommand {
    static func parse(_ arguments: [String]) -> [String: String]? {
        guard let action = arguments.first else { return nil }
        switch action {
        case "list", "folder":
            return arguments.count == 1 ? ["action": action] : nil
        case "remove", "clear":
            guard arguments.count == (action == "remove" ? 4 : 3),
                  arguments[arguments.count - 2] == "--confirm",
                  let revision = UUID(uuidString: arguments.last ?? "") else { return nil }
            var result = ["action": action, "revision": revision.uuidString]
            if action == "remove" {
                guard let id = UUID(uuidString: arguments[1]) else { return nil }
                result["id"] = id.uuidString
            }
            return result
        default: return nil
        }
    }
    static func run(_ arguments: [String]) -> Int32 {
        guard let params = parse(arguments) else {
            CLIIO.err("whisperm8 chats files folder | list | remove <ID> --confirm <Stand> | clear --confirm <Stand>")
            return ChatsCLIExit.usage
        }
        switch ChatsLiveSupport.perform(method: "session.files", params: params) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: params["action"] == "list") { result in
                if let path = result["folder"]?.stringValue { return path }
                return result["complete"]?.boolValue == true
                    ? "Aus der Ablage entfernt. Originale unverändert."
                    : "Einträge entfernt. Mindestens eine lokale Kopie blieb aus Sicherheitsgründen erhalten."
            }
            return ChatsCLIExit.ok
        }
    }
}

extension AgentControlRequestHandler {
    @MainActor func sessionFiles(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        await Self.files(request, shelf: .shared, verify: { id, token in
            AgentSessionTokenRegistry.shared.verify(sessionID: id, token: token)
        }, active: { id in
            guard let session = AgentWorkspaceUIModel.shared.session(id: id) else { return false }
            return !session.isTerminal && session.status != .archived
        })
    }

    @MainActor static func files(_ request: ChatsControlRequest, shelf: ChatFileShelf,
                                 verify: @escaping @Sendable (UUID, String) -> Bool,
                                 active: (UUID) -> Bool) async -> ChatsControlResponse {
        func fail(_ code: ChatsControlErrorCode) -> ChatsControlResponse {
            .failure(requestID: request.requestID, code: code, message: "Nur die eigene aktuelle Ablage ist verfügbar. Befehl und Stand mit „chats files list“ prüfen.")
        }
        guard let chat = request.actor.sessionID.flatMap(UUID.init(uuidString:)),
              let token = request.actor.token, !token.isEmpty, verify(chat, token), active(chat) else { return fail(.conflict) }
        let valid: ChatFileShelf.Check = { !request.isExpired() && verify(chat, token) }
        guard valid(), !Task.isCancelled else { return fail(.expired) }
        guard case .object(let params) = request.params, let action = params["action"]?.stringValue else { return fail(.invalid) }
        let result: ChatsControlJSON
        do {
            switch action {
            case "list" where params.count == 1:
                let state = try await shelf.state(chat)
                result = .object(["revision": .string(state.revision.uuidString), "files": .array(state.files.map {
                    .object(["id": .string($0.id.uuidString), "name": .string($0.name), "copy": .bool($0.copy != nil)])
                })])
            case "folder" where params.count == 1:
                result = .object(["folder": .string(try await shelf.folder(chat, valid: valid))])
            case "remove", "clear":
                guard params.count == (action == "remove" ? 3 : 2),
                      let revision = params["revision"]?.stringValue.flatMap(UUID.init(uuidString:)) else { return fail(.invalid) }
                let id = params["id"]?.stringValue.flatMap(UUID.init(uuidString:))
                guard action == "clear" || id != nil else { return fail(.invalid) }
                let complete = try await shelf.remove(chat, id: id, revision: revision, valid: valid)
                NotificationCenter.default.post(name: ChatFileShelf.changed, object: chat)
                result = .object(["complete": .bool(complete)])
            default: return fail(.invalid)
            }
        } catch { return fail(.conflict) }
        guard valid(), active(chat) else { return fail(.expired) }
        return .success(requestID: request.requestID, result: result)
    }
}
