import Foundation

// Senden an einen Antigravity-Chat (WM8-142): „zugestellt“ heißt, dass das
// Feld nach dem Enter leer war und agy Arbeit gemeldet hat. Alles andere ist
// „Ausgang unklar“ (Exit 6), nie ein Erfolg und nie eine Wiederholung.

extension AgentControlRequestHandler {
    /// Sieht nach dem Enter nach, bis der Start feststeht oder die Frist um
    /// ist. Liest nur den Speicher des Terminals, wartet abseits des Main Threads.
    static func antigravityStartVerdict(
        _ sessionID: UUID, since: Date,
        probe: @escaping @MainActor (UUID, Date) -> (screen: AntigravityInputScreen, working: Bool) = liveStartProbe,
        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        clock: () -> Date = Date.init
    ) async -> AntigravityStartCheck.Verdict {
        let start = clock()
        var seen = AntigravityStartCheck.Seen()
        while true {
            let now = await MainActor.run { probe(sessionID, since) }
            AntigravityStartCheck.note(&seen, screen: now.screen, workingSinceEnter: now.working)
            if let verdict = AntigravityStartCheck.evaluate(seen, elapsed: clock().timeIntervalSince(start)) {
                return verdict
            }
            await sleep(AntigravityStartCheck.pollSeconds)
        }
    }

    @MainActor
    static func liveStartProbe(_ sessionID: UUID, since: Date) -> (screen: AntigravityInputScreen, working: Bool) {
        let screen = AgentTerminalRegistry.shared.controller(for: sessionID)?.antigravityInputScreen() ?? .unknownLayout
        let workAt = AgentSessionStatusCoordinator.shared.antigravityLastWorkAt[sessionID]
        return (screen, workAt.map { $0 >= since } ?? false)
    }

    /// Ohne Enter: Steht der eingefügte Text in der Frist sichtbar im Feld?
    static func antigravityTextLanded(
        _ sessionID: UUID, text: String,
        screen: @escaping @MainActor (UUID) -> AntigravityInputScreen = {
            AgentTerminalRegistry.shared.controller(for: $0)?.antigravityInputScreen() ?? .unknownLayout
        },
        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        clock: () -> Date = Date.init
    ) async -> Bool {
        let start = clock()
        while true {
            let now = await MainActor.run { screen(sessionID) }
            if case .text(let field) = now, AntigravityInputScreen.shows(text, in: field) { return true }
            if clock().timeIntervalSince(start) >= AntigravityEnterCheck.maxWaitSeconds { return false }
            await sleep(DelayedEnterLanding.pollSeconds)
        }
    }
}

extension AgentControlRequestHandler {
    /// Warum ein Auftrag an agy nicht als zugestellt gilt.
    enum AntigravityUnconfirmed: Equatable {
        /// Eingefügt, Enter blieb aus.
        case enterWithheld(AntigravityFieldProblem)
        /// Enter raus, Start nicht bestätigt.
        case notStarted
        /// Ohne Enter: Der Text ist nicht im Feld zu sehen.
        case notVisible
        /// Die Zustellung läuft noch oder brach ab.
        case open

        var enterSent: Bool? {
            switch self {
            case .enterWithheld, .notVisible: return false
            case .notStarted: return true
            case .open: return nil
            }
        }

        var message: String {
            switch self {
            case .enterWithheld(let problem):
                return String(localized: "Outcome unclear: the app tried to insert the text, but Enter wasn't sent. \(problem.message) Check the chat. Don't send it again.")
            case .notStarted:
                return String(localized: "Outcome unclear: Enter was sent, but the chat didn't confirm that it started. Check the chat. Don't send it again.")
            case .notVisible:
                return String(localized: "Outcome unclear: the app tried to insert the text, but it isn't visible in the input field. Check the chat. Don't send it again.")
            case .open:
                return String(localized: "Outcome unclear: the delivery hasn't been confirmed yet. Check the chat. Don't send it again.")
            }
        }
    }

    /// Nach `sendPrompt` mit Enter: `nil` = gestartet und damit zugestellt.
    /// Als Beleg zählt nur Arbeit nach dem Enter.
    static func antigravityDelivery(_ paste: AgentTerminalController.AntigravityPaste?) async -> AntigravityUnconfirmed? {
        switch await AgentTerminalController.antigravityEnterOutcome(paste) {
        case .withheld(let problem):
            return .enterWithheld(problem)
        case .sent(let sentAt):
            guard let paste else { return .open }
            return await antigravityStartVerdict(paste.sessionID, since: sentAt) == .started ? nil : .notStarted
        }
    }

    static func antigravityUnconfirmedResponse(
        requestID: String, reason: AntigravityUnconfirmed
    ) -> ChatsControlResponse {
        .failure(requestID: requestID, code: .unconfirmed, message: reason.message,
                 detail: .object(["resend": .bool(false), "reason": .string("unconfirmed"),
                                  "enterSent": reason.enterSent.map { .bool($0) } ?? .null]))
    }
}
