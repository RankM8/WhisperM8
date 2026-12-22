import Foundation

/// Die Zustellung ist synchron auf dem Main Thread. Ohne passendes aktives
/// Fenster bleibt nichts vorgemerkt, das später in einem anderen Chat aufginge.
@MainActor final class RegiePreviewOffer {
    static let notification = Notification.Name("regie.preview.offer")
    let chat: UUID
    let project: String
    let plan: RegiePreviewPlan
    let page: ChatFileShelf.Page
    private(set) var accepted = false

    init(chat: UUID, project: String, plan: RegiePreviewPlan, page: ChatFileShelf.Page) {
        self.page = page
        self.chat = chat
        self.project = project
        self.plan = plan
    }

    func accept(activeChat: UUID?, projectPath: String?, isKeyWindow: Bool) -> RegieFileRequest? {
        guard !accepted, isKeyWindow, activeChat == chat, projectPath == project else { return nil }
        accepted = true
        return RegieFileRequest(chat: chat, url: plan.target.url, plan: plan, page: page)
    }
}

extension AgentControlRequestHandler {
    @MainActor func sessionPreview(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        await Self.preview(request, shelf: .shared, verify: { id, token in
            AgentSessionTokenRegistry.shared.verify(sessionID: id, token: token)
        }, projectPath: { id in
            let model = AgentWorkspaceUIModel.shared
            guard let session = model.session(id: id), !session.isTerminal, session.status != .archived else { return nil }
            return model.workspace.projects.first { $0.id == session.projectID }?.path
        }, present: { offer in
            NotificationCenter.default.post(name: RegiePreviewOffer.notification, object: offer)
        })
    }

    @MainActor static func preview(
        _ request: ChatsControlRequest, shelf: ChatFileShelf,
        verify: @escaping @Sendable (UUID, String) -> Bool,
        projectPath: (UUID) -> String?,
        present: (RegiePreviewOffer) -> Void
    ) async -> ChatsControlResponse {
        func fail(_ code: ChatsControlErrorCode, _ message: String) -> ChatsControlResponse {
            .failure(requestID: request.requestID, code: code, message: message)
        }
        guard let chat = request.actor.sessionID.flatMap(UUID.init(uuidString:)),
              let token = request.actor.token, !token.isEmpty, verify(chat, token) else {
            return fail(.conflict, "Die Vorschau muss aus dem eigenen laufenden WhisperM8-Chat kommen.")
        }
        guard case .object(let fields) = request.params, fields.count == 1,
              let path = fields["path"]?.stringValue, RegiePreviewPlan.validPath(path) else {
            return fail(.invalid, "Genau eine lokale Datei angeben, keinen Zielchat.")
        }
        guard !request.isExpired(), !Task.isCancelled else { return fail(.expired, "Vorschau abgelaufen.") }
        guard let project = projectPath(chat) else { return fail(.notFound, "Kein Projekt für diesen Chat.") }
        let page: ChatFileShelf.Page
        do {
            page = try await shelf.page(chat, intent: .present(path), valid: {
                !request.isExpired() && verify(chat, token)
            })
        } catch { return fail(.conflict, "Die private Dateiablage ist nicht verfügbar.") }
        guard !request.isExpired(), !Task.isCancelled, verify(chat, token), projectPath(chat) == project else {
            return fail(.expired, "Die Vorschau ist nicht mehr aktuell.")
        }
        guard let target = page.content?.target ?? page.finderTarget else {
            if page.problem == .denied { return fail(.conflict, "macOS verweigert den Dateizugriff.") }
            return fail(.invalid, "Die Datei fehlt, ist geschützt, nicht lokal oder wurde beim Lesen verändert.")
        }
        let plan = RegiePreviewPlan(target: target)
        let offer = RegiePreviewOffer(chat: chat, project: project, plan: plan, page: page)
        present(offer)
        if let problem = page.problem {
            let reason: String
            switch problem {
            case .tooLarge: reason = "Die Datei ist zu groß (Text bis 512 KiB, Bilder bis 24 MiB)."
            case .image: reason = "Das Bild ist beschädigt oder sein Format wird nicht unterstützt."
            case .encoding: reason = "Kein lesbarer UTF-8-Text."
            default: reason = "Keine Vorschau für diesen Dateityp."
            }
            return fail(.invalid, reason + (offer.accepted
                ? " Zum manuellen Öffnen unter „Dateien“ auf „Im Finder zeigen“ klicken."
                : " Die Datei kann manuell im Finder geöffnet werden."))
        }
        return .success(requestID: request.requestID, result: .object([
            "accepted": .bool(true), "confirmationRequired": .bool(false),
            "stored": .bool(true), "presented": .bool(offer.accepted)
        ]))
    }
}
