import Foundation

/// `chats send` an einen arbeitenden Claude-Chat: sofort einfügen und abschicken
/// statt bis zum Turn-Ende vormerken.
///
/// Claude Code nimmt Text auch während der Arbeit an, reiht ihn selbst ein und
/// gibt ihn nach dem laufenden Schritt an das Modell. Gemessen an 2.1.358
/// (25.12.2026): sechs Nachrichten im Abstand von 2,5 s, alle einzeln und in
/// Reihenfolge, nach 1 bis 6 s gelesen. Die Warteschlange der App stellt
/// dagegen erst am Turn-Ende zu, bei einem fast immer arbeitenden Chat also
/// nach Stunden.
///
/// „Zugestellt“ heißt hier: Die Quittung steht in Claudes Verlauf. Ohne
/// Quittung meldet `send` einen unklaren Ausgang und sendet nie erneut.
enum MidTurnDeliveryMode: Int {
    case off, ownKey, usersKey
    /// Aus, aber der Eintrag der App ließ sich nicht entfernen: Er gehört ihr weiter.
    case offOwnKeyLeft

    var isOn: Bool { self == .ownKey || self == .usersKey }
}

enum MidTurnDelivery {
    /// Abgeblendeter Hinweis im sonst leeren Feld, solange Claude schon eine
    /// Nachricht eingereiht hat.
    static let queuedHint = "Press up to edit queued messages"

    /// Pur: Darf jetzt in den laufenden Turn geschrieben werden? Strenger als an
    /// einen ruhenden Chat: Das Feld muss sichtbar frei sein, die
    /// Tasten-Schätzung reicht nicht. Freigabe, Rückfrage, Limit und offene
    /// Ansicht prüft `sessionSend` zusätzlich wie immer.
    static func allowed(
        prompt: String, submit: Bool, explicitStatus: Bool, profile: TerminalKeyboardProfile,
        runtime: AgentSessionRuntimeStatus?, reading: ComposerFieldReading,
        mayHaveUnsentInput: Bool, secondsSinceUserInput: TimeInterval?,
        hasReceiptSource: Bool, senderAlreadyQueued: Bool
    ) -> Bool {
        guard submit, !explicitStatus, profile == .claudeCodeChat, runtime == .working else { return false }
        // Slash-Befehle (`/compact`) wirken auf den ganzen Chat: erst am Turn-Ende.
        guard !AgentUsageLimit.isSlashCommand(prompt) else { return false }
        // Bildpfade liest Claude erst ein und ersetzt sie; ein Enter in dieser Zeit
        // ging schon verloren (WM8-119), und die Quittung sähe anders aus.
        guard !containsImagePath(prompt) else { return false }
        // Ohne lesbaren Verlauf gäbe es keine Quittung. Wartet vom selben Absender
        // schon etwas, überholte diese Nachricht die frühere.
        guard hasReceiptSource, !senderAlreadyQueued else { return false }
        // Holt der Nutzer gerade etwas ins Feld (Ctrl+S, Undo), ist es vielleicht
        // noch nicht gezeichnet.
        if let secondsSinceUserInput, secondsSinceUserInput < userQuietSeconds { return false }
        // Ein leer aussehendes Feld hebt Tastenspuren hier nicht auf: Hängt Claude
        // beim Zeichnen, zeigt der Bildschirm einen getippten Entwurf noch nicht.
        guard !mayHaveUnsentInput else { return false }
        guard let field = reading.fieldForRelease else { return false }
        return PromptSubmitCheck.fieldVisiblyEmpty(field: field, profile: profile) || showsOnlyQueuedHint(field)
    }

    static let userQuietSeconds: TimeInterval = 1.5

    /// Der Chat arbeitete, als die Sendung kam, und hat angehalten, während sie auf
    /// ihren Moment wartete. Dann nie in den gewöhnlichen Weg mit Enter wechseln:
    /// Der Nutzer beginnt vielleicht gerade zu tippen. Die CLI merkt vor, und die
    /// Warteschlange stellt einem ruhenden Chat gleich zu.
    static func stoppedWhileWaiting(midTurnOn: Bool, wasWorking: Bool, runtime: AgentSessionRuntimeStatus?) -> Bool {
        midTurnOn && wasWorking && runtime != .working
    }

    static let stoppedMessage = "Der Ziel-Chat hat gerade angehalten; vorgemerkt kommt der Text gleich an."

    static func showsOnlyQueuedHint(_ field: ControllerPromptField) -> Bool {
        field.isEmpty && field.rows == 1 && field.cursorRow == 0 && field.cursorAtStart
            && field.text.trimmingCharacters(in: .whitespaces) == queuedHint
    }

    static func containsImagePath(_ text: String) -> Bool {
        text.range(of: #"\.(png|jpe?g|gif|webp|bmp|tiff?|heic)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Eine Sendung zur Zeit

    /// Chats, deren letzte Sendung noch auf ihre Quittung wartet. Bis dahin geht
    /// keine zweite hinein: Hängt Claude beim Zeichnen, sähe das Feld leer aus,
    /// und beide Texte verschmölzen.
    @MainActor private static var awaitingReceipt: [UUID: (id: String, since: Date)] = [:]

    @MainActor static func isAwaitingReceipt(_ sessionID: UUID, now: Date = Date()) -> Bool {
        guard let since = awaitingReceipt[sessionID]?.since else { return false }
        return now.timeIntervalSince(since) < lockSeconds
    }

    @MainActor static func beginReceipt(_ sessionID: UUID, id: String, now: Date = Date()) {
        awaitingReceipt[sessionID] = (id, now)
    }

    /// Löst nur die eigene Sperre: Eine verspätete Sendung nimmt der nächsten ihre nicht weg.
    @MainActor static func endReceipt(_ sessionID: UUID, id: String) {
        if awaitingReceipt[sessionID]?.id == id { awaitingReceipt[sessionID] = nil }
    }

    /// Notnagel, falls eine Sendung nie endet: so lang wie die Frist des Handlers.
    static let lockSeconds: TimeInterval = 15

    static func newDeliveryID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased() }


    /// Wartet kurz auf einen günstigen Moment: bis die Sendung davor quittiert ist
    /// und das Feld lesbar ist (Claude zeichnet beim Arbeiten oft neu). Ohne das
    /// landete eine Nachricht wegen eines einzigen ungünstigen Bildes in der
    /// Warteschlange, und alle weiteren desselben Absenders mit ihr.
    static func waitForOpening(
        isBusy: @MainActor () -> Bool, isReadable: @MainActor () -> Bool,
        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) async {
        for _ in 0..<20 {
            guard await MainActor.run(body: { isBusy() }) else { break }
            await sleep(0.15)
        }
        for _ in 0..<4 {
            guard await MainActor.run(body: { !isReadable() }) else { return }
            await sleep(0.15)
        }
    }

    // MARK: Quittung

    enum Receipt: String, Equatable {
        /// Claude hat die Nachricht eingereiht, das Modell liest sie nach dem laufenden Schritt.
        case queued
        /// Das Modell hat sie im laufenden Turn bekommen.
        case absorbed
        /// Der Turn war inzwischen zu Ende, sie hat einen neuen gestartet.
        case startedTurn
    }

    /// Verlauf und seine Länge vor dem Einfügen. Gelesen wird nur, was danach
    /// kommt: Ein gleicher Text von vorhin ist keine Quittung.
    struct Source: Equatable {
        var url: URL
        var offset: UInt64
    }

    /// Unmittelbar vor dem Einfügen gelesen, samt Tastenbelegung: Beide können
    /// sich geändert haben, während die Sendung auf ihren Moment wartete.
    /// Kosten: eine Dateigröße und eine kleine Datei.
    static func freshSource(url: URL) -> Source? {
        guard ClaudeQuietSubmitKey.isBound(configDir: ClaudeQuietSubmitKey.configDir(ofTranscript: url)) else { return nil }
        return source(url: url)
    }

    static func source(url: URL) -> Source? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else {
            return nil
        }
        return Source(url: url, offset: size.uint64Value)
    }

    /// Pur: bester Beleg in den neuen Zeilen. `expected` trägt eine eindeutige
    /// Kennung, gleiche Texte sind also unterscheidbar. Die Nachricht muss genau so
    /// angekommen sein: Steht mehr darin, hing sie an einem Entwurf oder einer
    /// anderen Nachricht, und das soll auffallen. Claudes Hülle um lange Texte
    /// (`<pasted_content …>`) zählt nicht. Eine halbe letzte Zeile ist kein JSON
    /// und fällt weg.
    static func receipt(in appended: String, expected: String) -> Receipt? {
        let wanted = AgentPromptQueueDelivery.normalized(TerminalPasteSanitizer.sanitize(expected))
        guard !wanted.isEmpty else { return nil }
        func matches(_ text: String?) -> Bool {
            text.map { AgentPromptQueueDelivery.normalized(unwrapped($0)) == wanted } ?? false
        }
        var best: Receipt?
        for line in appended.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            switch entry["type"] as? String {
            case "queue-operation" where matches(entry["content"] as? String):
                if entry["operation"] as? String == "enqueue" {
                    best = best ?? .queued
                } else if entry["reason"] as? String == "absorbed_mid_turn" {
                    best = .absorbed
                }
            case "user" where entry["isSidechain"] as? Bool != true && matches(userText(entry)):
                best = .startedTurn
            default:
                continue
            }
        }
        return best
    }

    /// Nimmt Claudes Hülle um eingefügten Text ab, wenn sie die ganze Nachricht umschließt.
    static func unwrapped(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.range(of: #"^<pasted_content[^>]*>"#, options: .regularExpression),
              let close = trimmed.range(of: #"</pasted_content[^>]*>$"#, options: .regularExpression),
              open.upperBound <= close.lowerBound else { return text }
        return String(trimmed[open.upperBound..<close.lowerBound])
    }

    /// Text einer Nachricht des Users. Tool-Ergebnisse zählen nicht: Liest der
    /// Chat eine Datei mit demselben Text, ist das keine Quittung.
    private static func userText(_ entry: [String: Any]) -> String? {
        let content = (entry["message"] as? [String: Any])?["content"]
        if let text = content as? String { return text }
        let texts = (content as? [[String: Any]])?.compactMap { block in
            block["type"] as? String == "text" ? block["text"] as? String : nil
        }
        return texts.flatMap { $0.isEmpty ? nil : $0.joined(separator: "\n") }
    }

    static let windowSeconds: TimeInterval = 4
    static let pollSeconds: TimeInterval = 0.2

    /// Wartet auf die erste Quittung, höchstens `windowSeconds`. Kosten: je
    /// Versuch nur die seit dem Einfügen angehängten Bytes, abseits des Main Threads.
    static func waitForReceipt(
        source: Source, expected: String,
        sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        clock: () -> Date = Date.init
    ) async -> Receipt? {
        let start = clock()
        while true {
            if let found = receipt(in: appended(source), expected: expected) { return found }
            guard clock().timeIntervalSince(start) < windowSeconds else { return nil }
            await sleep(pollSeconds)
        }
    }

    static func appended(_ source: Source) -> String {
        guard let handle = try? FileHandle(forReadingFrom: source.url) else { return "" }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: source.offset)) != nil,
              let data = try? handle.readToEnd() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static let unconfirmedMessage = "Der Text ging in den arbeitenden Chat, aber Claude hat ihn nicht quittiert. "
        + "Nicht noch einmal senden, sonst kommt er vielleicht doppelt. `chats tail` zeigt Nachrichten mitten in "
        + "der Arbeit nicht: dem User melden, er sieht im Tab, ob der Text angekommen ist."
}

extension AgentControlRequestHandler {
    /// Verlauf des Ziels für die Quittung, nur für arbeitende Claude-Chats mit
    /// eigener Tastenfolge (sonst
    /// kein Dateizugriff). Vor dem atomaren Block, weil die Suche I/O macht.
    static func midTurnSource(_ targetID: UUID) async -> MidTurnDelivery.Source? {
        let lookup: (cwd: String, externalID: String)? = await MainActor.run {
            guard AppPreferences.shared.midTurnDelivery.isOn,
                  AgentSessionStatusCoordinator.shared.statusStore.status(for: targetID) == .working else { return nil }
            let workspace = AgentWorkspaceUIModel.shared.workspace
            guard let session = workspace.sessions.first(where: { $0.id == targetID }), session.provider == .claude,
                  let externalID = session.externalSessionID, !externalID.isEmpty,
                  let project = workspace.projects.first(where: { $0.id == session.projectID }) else { return nil }
            return (project.path, externalID)
        }
        guard let lookup else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let url = AgentTranscriptLocator.locate(
                provider: .claude, externalSessionID: lookup.externalID,
                cwd: AgentSessionStore.canonicalProjectPath(lookup.cwd)),
                // Ohne eigene Tastenfolge (Schalter aus) bliebe nur Enter, und das
                // kann eine gerade aufgehende Rückfrage beantworten: dann vormerken.
                ClaudeQuietSubmitKey.isBound(configDir: ClaudeQuietSubmitKey.configDir(ofTranscript: url))
            else { return nil }
            return MidTurnDelivery.source(url: url)
        }.value
    }

    static func midTurnUnconfirmedResponse(requestID: String) -> ChatsControlResponse {
        .failure(requestID: requestID, code: .unconfirmed, message: MidTurnDelivery.unconfirmedMessage,
                 detail: .object(["resend": .bool(false), "reason": .string("unconfirmed")]))
    }
}
