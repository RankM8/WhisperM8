import Foundation

/// Nur Präsentationsdateien im eigenen Projekt direkt anzeigen. Für andere
/// reguläre Dateien wird ausschließlich eine Anfrage mit dem echten Pfad gezeigt.
struct RegiePreviewPlan: Equatable {
    let target: RegieLocalText.Target
    let requiresConfirmation: Bool

    private static let documents: Set<String> = [
        "md", "markdown", "txt", "html", "htm", "css", "swift", "js", "ts", "jsx", "tsx", "py", "csv"
    ]

    static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasPrefix("//") && path.utf8.count < Int(PATH_MAX)
            && path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    /// Dateisystemzugriffe ausschließlich abseits des Main Threads.
    static func prepare(path: String, project: String) throws -> Self {
        guard validPath(path) else { throw RegieLocalText.Failure.unsupported }
        let target = try RegieLocalText.Target(URL(fileURLWithPath: path, isDirectory: false))
        guard validPath(target.url.path) else { throw RegieLocalText.Failure.unsupported }
        let direct = canPresent(target, original: path, project: project)
        return Self(target: target, requiresConfirmation: !direct)
    }

    private static func canPresent(_ target: RegieLocalText.Target, original: String, project: String) -> Bool {
        let ext = target.url.pathExtension.lowercased()
        guard documents.contains(ext) || RegieMedia.images.contains(ext), validPath(project),
              let canonical = realpath(project, nil) else { return false }
        defer { free(canonical) }
        let root = String(cString: canonical)
        guard root != "/", root != AppInstance.home.resolvingSymlinksInPath().path,
              target.url.path.utf8.starts(with: (root + "/").utf8) else { return false }
        // Auch der angeforderte Pfad muss im Projekt liegen. Versteckte Vorfahren
        // des Projekts (z. B. die Testwurzel) sind nicht Teil des relativen Pfads.
        guard let prefix = [project, root].first(where: { original.utf8.starts(with: ($0 + "/").utf8) }) else { return false }
        for relative in [target.url.path.dropFirst(root.count + 1), original.dropFirst(prefix.count + 1)] {
            for part in relative.lowercased().split(separator: "/") where part != "." {
                if part.hasPrefix(".") || part.contains("secret") || part.contains("credential") ||
                    part.contains("password") || part.contains("token") { return false }
            }
        }
        var info = stat()
        return lstat(original, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1
            && info.st_ino == target.inode && info.st_dev == target.device
    }
}

/// Die Zustellung ist synchron auf dem Main Thread. Ohne passendes aktives
/// Fenster bleibt nichts vorgemerkt, das später in einem anderen Chat aufginge.
@MainActor final class RegiePreviewOffer {
    static let notification = Notification.Name("regie.preview.offer")
    let chat: UUID
    let project: String
    let plan: RegiePreviewPlan
    private(set) var accepted = false

    init(chat: UUID, project: String, plan: RegiePreviewPlan) {
        self.chat = chat
        self.project = project
        self.plan = plan
    }

    func accept(activeChat: UUID?, projectPath: String?, isKeyWindow: Bool) -> RegieFileRequest? {
        guard !accepted, isKeyWindow, activeChat == chat, projectPath == project else { return nil }
        accepted = true
        return RegieFileRequest(chat: chat, url: plan.target.url, plan: plan)
    }
}

extension AgentControlRequestHandler {
    @MainActor func sessionPreview(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        await Self.preview(request, verify: { id, token in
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
        _ request: ChatsControlRequest,
        verify: (UUID, String) -> Bool,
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
        guard let plan = await Task.detached(priority: .userInitiated, operation: {
            try? RegiePreviewPlan.prepare(path: path, project: project)
        }).value else { return fail(.notFound, "Keine lokale, reguläre Datei an diesem Pfad.") }
        guard !request.isExpired(), !Task.isCancelled, verify(chat, token), projectPath(chat) == project else {
            return fail(.expired, "Die Vorschau ist nicht mehr aktuell.")
        }
        let offer = RegiePreviewOffer(chat: chat, project: project, plan: plan)
        present(offer)
        guard offer.accepted else {
            return fail(.notReady, "Den aufrufenden Chat im Vordergrund öffnen und die Datei erneut anfordern.")
        }
        return .success(requestID: request.requestID, result: .object([
            "accepted": .bool(true), "confirmationRequired": .bool(plan.requiresConfirmation)
        ]))
    }
}
