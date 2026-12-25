import Foundation
import LocalAuthentication

/// Nimmt Anmeldungen von Chats der Claude-Desktop-App entgegen
/// (`whisperm8 chats introduce`, Einstellungen › CLI & Skills) und fragt den
/// User mit Touch ID oder Mac-Passwort. Ein bloßer Klick reicht nicht: Den
/// könnte ein Chat auslösen, der den Mac bedient.
@MainActor
final class DesktopIntroductionDesk {
    static let shared = DesktopIntroductionDesk()

    enum Confirmation: Equatable, Sendable {
        case confirmed
        case declined
        /// Niemand hat geantwortet, oder macOS hat den Dialog beendet.
        case expired
        /// Dieser Mac kann den User nicht bestätigen (etwa kein Passwort).
        case unavailable
    }

    enum State: String, Equatable, Sendable {
        case allowed, waiting, declined, expired, unavailable
        /// Eine andere Anmeldung ist offen.
        case busy
        /// Nachgefragt, ohne dass eine Anmeldung läuft.
        case none
    }

    struct Question: Equatable, Sendable {
        var name: String
        var chatTitle: String
        var project: String
        var replacesOther: Bool
    }

    struct Dependencies {
        var store: DesktopChatSenderStore = .shared
        var processStart: (Int32) -> Date? = { ClaudeSessionRegistry.processStartTime(pid: $0) }
        var confirm: (Question) async -> Confirmation = DesktopIntroductionDesk.askWithTouchID
        /// Nach der Freigabe: Der Chat heißt auch in WhisperM8 so.
        var onAllowed: (DesktopChatSender) -> Void = DesktopIntroductionDesk.nameChat
        var audit: (ChatsAuditEntry) -> Void = { ChatsAuditLog.shared.append($0) }
    }

    private let dependencies: Dependencies
    private var pendingKey: String?
    /// Ausgang der letzten Frage je Prozess. „Abgelehnt“ bleibt stehen, und zwei
    /// unbeantwortete Fragen zählen genauso, damit kein Chat den User überhäuft.
    private var outcomes: [String: State] = [:]
    private var unanswered: [String: Int] = [:]

    init(dependencies: Dependencies = Dependencies()) {
        self.dependencies = dependencies
    }

    /// Prozess-ID und Startzeit vom Kernel. Die Sitzungs-ID gehört nicht dazu:
    /// Die könnte der Chat in seiner Registry-Datei ändern und neu fragen.
    private func key(_ record: ClaudeSessionRecord) -> String {
        "\(record.pid)-\(dependencies.processStart(record.pid)?.timeIntervalSince1970 ?? 0)"
    }

    /// Anmeldung eines Chats. `start: false` fragt nur den Stand ab und öffnet
    /// nie einen Dialog.
    func introduce(_ record: ClaudeSessionRecord, name: String, start: Bool) -> State {
        let wanted = DesktopChatSender.displayName(from: name)
        if let current = dependencies.store.sender(for: record),
           current.name.caseInsensitiveCompare(wanted) == .orderedSame { return .allowed }
        let key = self.key(record)
        if pendingKey == key { return .waiting }
        if outcomes[key] == .declined { return .declined }
        guard start else { return outcomes[key] ?? .none }
        guard pendingKey == nil else { return .busy }
        Task { await self.ask(record, name: wanted) }
        // Schon jetzt belegt, damit zwei Aufrufe nicht zwei Dialoge öffnen.
        pendingKey = key
        return .waiting
    }

    /// Freigabe aus den Einstellungen; geht auch nach einem „Nein“.
    func allowFromSettings(_ record: ClaudeSessionRecord) async -> State {
        guard pendingKey == nil else { return .busy }
        pendingKey = key(record)
        return await ask(record, name: DesktopChatSender.displayName(from: record.name))
    }

    @discardableResult
    private func ask(_ record: ClaudeSessionRecord, name: String) async -> State {
        let key = self.key(record)
        defer { pendingKey = nil }
        guard let started = dependencies.processStart(record.pid) else {
            outcomes[key] = .expired
            return .expired
        }
        let holder = dependencies.store.holder(ofName: name)
        let answer = await dependencies.confirm(Question(
            name: name, chatTitle: Self.shortText(record.name),
            project: Self.shortText(record.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }),
            replacesOther: holder.map { $0.pid != record.pid } ?? false))
        var state: State
        switch answer {
        case .confirmed: state = .allowed
        case .declined: state = .declined
        case .expired: state = .expired
        case .unavailable: state = .unavailable
        }
        // Während der Frage kann der Chat geendet und die PID neu vergeben sein.
        if state == .allowed, dependencies.processStart(record.pid) != started { state = .expired }
        let sender = DesktopChatSender(sessionID: record.sessionID, name: name, folder: record.cwd,
                                       pid: record.pid, processStart: started)
        if state == .allowed {
            unanswered[key] = nil
            dependencies.store.allow(sender)
            dependencies.onAllowed(sender)
        } else if state == .expired {
            unanswered[key, default: 0] += 1
            if unanswered[key, default: 0] >= 2 { state = .declined }
        }
        outcomes[key] = state
        dependencies.audit(ChatsAuditEntry(
            at: Date(), actor: sender.label, verified: state == .allowed, method: "introduce",
            target: nil, outcome: state.rawValue, promptChars: nil, promptHead: nil))
        return state
    }

    /// Titel und Projekt stammen aus einer Datei, die der Chat ändern kann: ohne
    /// Umbrüche und Steuerzeichen und kurz, damit sie die Warnung dahinter nicht
    /// aus dem Dialog schieben.
    nonisolated static func shortText(_ text: String?) -> String {
        let hidden = CharacterSet.newlines.union(.controlCharacters)
        let line = String(String.UnicodeScalarView((text ?? "").unicodeScalars.prefix(400).map { hidden.contains($0) ? " " : $0 }))
            .split(separator: " ").joined(separator: " ")
        guard !line.isEmpty else { return "?" }
        return line.count > 40 ? line.prefix(40) + "…" : line
    }

    // MARK: Live

    /// Zwei Minuten, dann schließt die Frage sich selbst und zählt nicht als Nein.
    private static let answerSeconds: UInt64 = 120

    nonisolated private static func askWithTouchID(_ question: Question) async -> Confirmation {
        let context = LAContext()
        let timeout = Task {
            try await Task.sleep(nanoseconds: answerSeconds * 1_000_000_000)
            context.invalidate()
        }
        defer { timeout.cancel() }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason(question))
                ? .confirmed : .declined
        } catch {
            return confirmation(for: error)
        }
    }

    nonisolated static func reason(_ question: Question) -> String {
        question.replacesOther
            ? String(localized: "allow the desktop chat “\(question.chatTitle)” (\(question.project)) as “\(question.name)”. It replaces the current one and may pass on your decisions. Confirm only if you just set up this chat yourself")
            : String(localized: "allow the desktop chat “\(question.chatTitle)” (\(question.project)) as “\(question.name)”. It may then pass on your decisions. Confirm only if you just set up this chat yourself")
    }

    nonisolated static func confirmation(for error: Error) -> Confirmation {
        switch (error as? LAError)?.code {
        case .userCancel, .userFallback, .authenticationFailed: return .declined
        case .appCancel, .systemCancel, .notInteractive: return .expired
        default: return .unavailable
        }
    }

    private static func nameChat(_ sender: DesktopChatSender) {
        let sessions = AgentWorkspaceUIModel.shared.workspace.sessions
        guard let id = AgentCallerIdentityCheck.lookups(sessions: sessions).sessionForExternalID(sender.sessionID),
              let session = sessions.first(where: { $0.id == id }), !session.title.hasPrefix(sender.name) else { return }
        do {
            try AgentSessionStore().renameSession(id: id, title: sender.name)
        } catch {
            Logger.agentStore.error("desktop_sender_rename_failed \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - `desktop.introduce`

extension AgentControlRequestHandler {
    static let desktopIntroduceMethod = "desktop.introduce"

    func desktopIntroduce(
        _ request: ChatsControlRequest, desk: DesktopIntroductionDesk? = nil
    ) async -> ChatsControlResponse {
        guard let record = request.actor.desktopChat else {
            return .failure(requestID: request.requestID, code: .conflict,
                            message: "Nur ein laufender Chat der Claude-Desktop-App kann sich anmelden.")
        }
        guard let name = request.params["name"]?.stringValue,
              DesktopChatSender.displayName(from: name) == name.trimmingCharacters(in: .whitespaces) else {
            return .failure(requestID: request.requestID, code: .invalid,
                            message: "Name fehlt oder enthält andere Zeichen als Buchstaben, Ziffern, Leerzeichen, - und _ (höchstens 40)")
        }
        if request.isExpired() { return Self.expiredResponse(request) }
        let start = request.params["start"]?.boolValue ?? false
        let state = await MainActor.run {
            (desk ?? .shared).introduce(record, name: name, start: start)
        }
        return .success(requestID: request.requestID, result: .object([
            "state": state.rawValue,
            "sender": DesktopChatSender.labelPrefix + DesktopChatSender.displayName(from: name),
        ]))
    }
}
