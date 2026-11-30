import Foundation

// MARK: - Folgeauftrags-Warteschlange (enqueue / queue / dequeue)

/// Pure Darstellungslogik der Warteschlange — ohne App und ohne Socket
/// testbar.
enum ChatsQueueSupport {
    /// Eine Zeile pro Auftrag. Position zählt nur OFFENE Aufträge; erledigte
    /// behalten keine Nummer, sonst sähe die Liste aus, als stünde noch etwas
    /// aus.
    /// Textanfang eines Auftrags, einzeilig.
    static func head(of prompt: String) -> String {
        String(prompt.replacingOccurrences(of: "\n", with: " ").prefix(60))
    }

    /// Ungeklärte sind geprüft und entfernt, nicht „storniert“: Sie können gelaufen sein.
    static func dequeueLine(cancelled: Int, reviewed: Int, remaining: Int) -> String {
        let stopped = cancelled - reviewed
        let parts = [stopped > 0 ? "\(stopped) Auftrag/Aufträge storniert" : nil,
                     reviewed > 0 ? "\(reviewed) mit unklarem Ausgang nach Prüfung entfernt" : nil].compactMap { $0 }
        return "✓ \(parts.joined(separator: ", ")) (offen: \(remaining))"
    }

    /// Eine Zeile je storniertem Auftrag: Kurz-ID und Textanfang (WM8-64).
    static func cancelledLines(_ items: [(id: String, head: String)]) -> [String] {
        items.map { item in
            let short = UUID(uuidString: item.id).map(shortID) ?? String(item.id.lowercased().prefix(8))
            return "   × \(short)  \(item.head)"
        }
    }

    static func line(for prompt: QueuedPrompt, position: Int?, now: Date) -> String {
        let head = head(of: prompt.prompt)
        let age = ChatsOutput.relative(from: prompt.enqueuedAt, to: now)
        let marker: String
        switch prompt.state {
        case .pending: marker = position.map { "\($0)." } ?? "–"
        case .delivering: marker = "→"
        case .delivered: marker = "✓"
        case .cancelled: marker = "×"
        case .failed: marker = "✗"
        case .unknown: marker = "⚠︎"
        }
        var text = "\(marker) \(head)"
        switch prompt.state {
        case .pending:
            text += "  (seit \(age), von \(prompt.enqueuedBy) · id \(shortID(prompt.id)))"
            // Warum er wartet, wenn ein Versuch schon zurückgehalten wurde (WM8-121).
            if let reason = prompt.lastError { text += "\n     wartet: \(reason)" }
        case .delivering: text += "  (wird gerade zugestellt)"
        case .delivered: text += "  (zugestellt)"
        case .cancelled: text += prompt.reviewed == true ? "  (Ausgang unklar, geprüft und entfernt)" : "  (storniert)"
        case .failed: text += "  (gescheitert: \(prompt.lastError ?? "unbekannt"))"
        case .unknown:
            text += "  (\(prompt.lastError ?? "Ausgang unklar: App wurde während der Zustellung beendet")"
                + " · id \(shortID(prompt.id)), nach dem Nachsehen: chats dequeue <ref> \(shortID(prompt.id)))"
        }
        return text
    }

    /// Kurzstatus für `show`. `nil`, wenn nichts aussteht — dann soll `show`
    /// gar keine Zeile drucken. Erwartet die SICHTBARE Liste (wartende plus
    /// klärungsbedürftige) und trennt beides in der Aussage.
    static func summary(open visible: [QueuedPrompt]) -> String? {
        guard !visible.isEmpty else { return nil }
        let waiting = visible.filter(\.isOpen)
        let review = visible.filter(\.needsReview)

        var parts: [String] = []
        if !waiting.isEmpty {
            let delivering = waiting.contains { $0.state == .delivering }
            let suffix = delivering ? " (einer wird gerade zugestellt)" : ""
            parts.append(waiting.count == 1
                ? "1 Folgeauftrag wartet\(suffix)"
                : "\(waiting.count) Folgeaufträge warten\(suffix)")
        }
        if !review.isEmpty {
            parts.append(review.count == 1
                ? "1 Auftrag mit unklarem Ausgang"
                : "\(review.count) Aufträge mit unklarem Ausgang")
        }
        return parts.joined(separator: " · ")
    }

    /// Kurz-ID eines Auftrags, wie `chats queue` sie zeigt und `dequeue` sie nimmt.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.lowercased().prefix(8))
    }

    /// `dequeue <ref> <Nr | ID>…` (WM8-64): Nummer aus `chats queue` (zählt
    /// nur offene Aufträge) oder ID, auch gekürzt ab vier Zeichen. Sicher ist
    /// die ID: Eine Nummer verschiebt sich, sobald vorn zugestellt wird. Aufgelöst
    /// wird vorher gegen die gelesene Liste, storniert dann nur genau diese
    /// IDs: Ein inzwischen neu vorgemerkter Auftrag geht so nie mit (15.11.,
    /// `--all` nahm einen zwischen Lesen und Stornieren eingetroffenen mit).
    /// `review`: ungeklärte Aufträge, nur über ihre ID erreichbar.
    static func resolveSelectors(_ selectors: [String], open: [QueuedPrompt],
                                 review: [QueuedPrompt] = []) -> Result<[UUID], DequeueSelectorError> {
        var ids: [UUID] = []
        for selector in selectors {
            let id: UUID
            // Eine Kurz-ID kann nur aus Ziffern bestehen („02476228“, rund 2 % der
            // IDs). Passt die Angabe genau auf einen offenen Auftrag, gilt sie als
            // ID, sonst als Nummer (WM8-119). Nummern ab vier Stellen kommen in
            // einer Warteschlange praktisch nicht vor.
            let lowered = selector.lowercased()
            let idMatches = lowered.count >= 4 ? (open + review).filter { $0.id.uuidString.lowercased().hasPrefix(lowered) } : []
            if Int(selector) != nil, idMatches.count == 1 {
                id = idMatches[0].id
            } else if let number = Int(selector) {
                guard number >= 1, number <= open.count else {
                    return .failure(.init(message: "Nr. \(number) gibt es nicht (offen: \(open.count)). `chats queue <ref>` zeigt die Nummern."))
                }
                id = open[number - 1].id
            } else {
                guard lowered.count >= 4 else {
                    return .failure(.init(message: "„\(selector)“ ist zu kurz: Nummer oder mindestens vier Zeichen der ID."))
                }
                let matches = idMatches
                guard matches.count == 1 else {
                    return .failure(.init(message: matches.isEmpty
                        ? "Kein offener Auftrag mit der ID „\(selector)“ (schon zugestellt oder storniert?)."
                        : "„\(selector)“ passt auf \(matches.count) offene Aufträge, bitte länger angeben."))
                }
                id = matches[0].id
            }
            if !ids.contains(id) { ids.append(id) }
        }
        return .success(ids)
    }

    struct DequeueSelectorError: Error, Equatable {
        var message: String
    }

    static func json(for prompt: QueuedPrompt, position: Int?) -> [String: Any] {
        var dict: [String: Any] = [
            "id": prompt.id.uuidString,
            "state": prompt.state.rawValue,
            "prompt": prompt.prompt,
            "promptChars": prompt.prompt.count,
            "enqueuedAt": ChatsOutput.iso(prompt.enqueuedAt),
            "enqueuedBy": prompt.enqueuedBy,
        ]
        if let position { dict["position"] = position }
        if let delivered = prompt.deliveredAt { dict["deliveredAt"] = ChatsOutput.iso(delivered) }
        if let error = prompt.lastError { dict["lastError"] = error }
        return dict
    }
}

enum ChatsQueueCommand {
    /// `enqueue <ref> [--] "<prompt>"` — Folgeauftrag vormerken.
    static func enqueue(_ arguments: [String]) -> Int32 {
        var positionals: [String] = []
        var json = false
        var index = 0
        var afterSeparator = false
        while index < arguments.count {
            let arg = arguments[index]
            if afterSeparator {
                positionals.append(arg)
                index += 1
                continue
            }
            switch arg {
            case "--": afterSeparator = true
            case "--json": json = true
            default:
                if arg.hasPrefix("-") { CLIIO.err("Unbekannte Option: \(arg)"); return ChatsCLIExit.usage }
                positionals.append(arg)
            }
            index += 1
        }
        guard positionals.count >= 2 else {
            CLIIO.err("Usage: whisperm8 chats enqueue <ref> -- \"<prompt>\" [--json]")
            return ChatsCLIExit.usage
        }
        let ref = positionals[0]
        let prompt = positionals.dropFirst().joined(separator: " ")

        let targetID: UUID
        switch ChatsLiveSupport.resolveTarget(ref: ref) {
        case .resolved(let id, _): targetID = id
        case .failed(let code): return code
        }

        switch ChatsLiveSupport.perform(method: "queue.enqueue", params: [
            "targetSessionID": targetID.uuidString, "prompt": prompt,
        ]) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else {
                return ChatsLiveSupport.reportUnconfirmed(response, json: json) ?? ChatsLiveSupport.mapError(response)
            }
            // Sofort zugestellt, aber im Eingabefeld stehengeblieben (WM8-100):
            // kein Erfolg, und nie noch einmal vormerken.
            if response.result?["stuckInField"]?.boolValue == true {
                if json { CLIIO.out(ChatsOutput.encodeJSON(ChatsLiveSupport.jsonObject(from: response))) }
                CLIIO.err("✗ " + PromptSubmitCheck.stuckMessage)
                return ChatsCLIExit.conflict
            }
            ChatsLiveSupport.printResult(response, json: json) { result in
                let queued = result["queued"]?.intValue ?? 0
                if result["deliveredImmediately"]?.boolValue == true {
                    return "✓ direkt zugestellt (Chat war frei)"
                }
                let position = result["position"]?.intValue ?? queued
                let status = result["runtimeStatus"]?.stringValue ?? "unbekannt"
                return "✓ vorgemerkt als Nr. \(position) (Chat ist \(status); Zustellung beim nächsten Turn-Ende)"
            }
            return ChatsCLIExit.ok
        }
    }

    /// `queue [<ref>] [--json]` — Warteschlange anzeigen. Läuft app-unabhängig
    /// direkt von Disk, damit man auch bei geschlossener App sieht, was noch
    /// aussteht.
    static func list(_ arguments: [String]) -> Int32 {
        var refs: [String] = []
        var json = false
        for arg in arguments {
            switch arg {
            case "--json": json = true
            default:
                if arg.hasPrefix("-") { CLIIO.err("Unbekannte Option: \(arg)"); return ChatsCLIExit.usage }
                refs.append(arg)
            }
        }
        guard refs.count <= 1 else {
            CLIIO.err("Usage: whisperm8 chats queue [<ref>] [--json]")
            return ChatsCLIExit.usage
        }

        let context = ChatsCommandContext.load()
        let all = AgentPromptQueueStore.read(from: AgentPromptQueueStore.defaultFileURL())

        var sessionFilter: UUID?
        if let ref = refs.first {
            switch ChatsLiveSupport.resolveTarget(ref: ref, includeArchived: true) {
            case .resolved(let id, _): sessionFilter = id
            case .failed(let code): return code
            }
        }

        // Ohne Ref: nur was noch aussteht oder geklärt werden muss. Mit Ref:
        // die volle Historie dieser Session (inkl. zugestellter Aufträge).
        let relevant = all.filter { entry in
            guard sessionFilter == nil || entry.sessionID == sessionFilter else { return false }
            return sessionFilter != nil || entry.isOpen || entry.needsReview
        }
        let bySession = Dictionary(grouping: relevant, by: \.sessionID)

        if json {
            var sessions: [[String: Any]] = []
            for (sessionID, prompts) in bySession {
                let open = AgentPromptQueueLogic.openPrompts(for: sessionID, in: prompts)
                let entry = context.view.entries.first { $0.session.id == sessionID }
                var dict: [String: Any] = [
                    "sessionID": sessionID.uuidString,
                    "openCount": open.count,
                    "prompts": prompts
                        .sorted { $0.enqueuedAt < $1.enqueuedAt }
                        .map { prompt in
                            ChatsQueueSupport.json(
                                for: prompt,
                                position: open.firstIndex { $0.id == prompt.id }.map { $0 + 1 })
                        },
                ]
                if let entry {
                    dict["project"] = entry.projectName
                    dict["title"] = entry.session.title
                }
                sessions.append(dict)
            }
            sessions.sort { ($0["sessionID"] as? String ?? "") < ($1["sessionID"] as? String ?? "") }
            CLIIO.out(ChatsOutput.encodeJSON([
                "schemaVersion": 1,
                "generatedAt": ChatsOutput.iso(context.now),
                "openTotal": relevant.filter(\.isOpen).count,
                "sessions": sessions,
            ]))
            return ChatsCLIExit.ok
        }

        guard !bySession.isEmpty else {
            CLIIO.out("Keine vorgemerkten Folgeaufträge.")
            return ChatsCLIExit.ok
        }
        for (sessionID, prompts) in bySession.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let entry = context.view.entries.first { $0.session.id == sessionID }
            let name = entry.map { "\($0.projectName)/\($0.session.title)" } ?? ChatsOutput.shortID(sessionID)
            let open = AgentPromptQueueLogic.openPrompts(for: sessionID, in: prompts)
            let oldest = open.map(\.enqueuedAt).min().map { ", älteste seit " + ChatsOutput.relative(from: $0, to: context.now) } ?? ""
            CLIIO.out("── \(name)  (\(open.count) offen\(oldest))")
            for prompt in prompts.sorted(by: AgentPromptQueueLogic.isOrderedBefore) {
                let position = open.firstIndex { $0.id == prompt.id }.map { $0 + 1 }
                CLIIO.out("   " + ChatsQueueSupport.line(for: prompt, position: position, now: context.now))
            }
            // Blockadeerklärung pro Session: „wartet seit X" allein sagt nicht,
            // ob der Auftrag gleich rausgeht oder dauerhaft feststeckt.
            if !open.isEmpty, let entry {
                let runtime = ChatsStatusProbe.probe(entry: entry, now: context.now)
                let modified = runtime.transcriptPath.flatMap { path -> Date? in
                    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                }
                let reason = ChatsQueueBlockExplainer.reason(
                    openCount: open.count,
                    runtimeStatus: runtime.status?.rawValue,
                    statusSince: runtime.since,
                    transcriptModifiedAt: modified,
                    hasProcess: runtime.status != .stopped,
                    now: context.now)
                if let line = ChatsQueueBlockExplainer.line(for: reason) {
                    CLIIO.out("   \(line)")
                }
            }
        }
        return ChatsCLIExit.ok
    }

    /// `dequeue <ref> [<Nr | ID>…] [--id UUID]… [--all]` — offene Aufträge stornieren.
    static func cancel(_ arguments: [String]) -> Int32 {
        var refs: [String] = []
        var ids: [String] = []
        var all = false
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--id":
                index += 1
                guard index < arguments.count else {
                    CLIIO.err("--id erwartet eine Auftrags-ID (siehe `chats queue --json`).")
                    return ChatsCLIExit.usage
                }
                ids.append(arguments[index])
            case "--all": all = true
            case "--json": json = true
            default:
                if arg.hasPrefix("-") { CLIIO.err("Unbekannte Option: \(arg)"); return ChatsCLIExit.usage }
                refs.append(arg)
            }
            index += 1
        }
        guard !refs.isEmpty else {
            CLIIO.err("Usage: whisperm8 chats dequeue <ref> <Nr | ID>… | --id UUID… | --all [--json]")
            return ChatsCLIExit.usage
        }
        let selectors = Array(refs.dropFirst())
        guard all || !ids.isEmpty || !selectors.isEmpty else {
            CLIIO.err("Was soll storniert werden? Kurz-ID aus `chats queue <ref>` (sicher), Nummer oder --all.")
            return ChatsCLIExit.usage
        }
        guard !(all && !(ids.isEmpty && selectors.isEmpty)) else {
            CLIIO.err("--all und einzelne Aufträge schließen sich aus.")
            return ChatsCLIExit.usage
        }

        let targetID: UUID
        switch ChatsLiveSupport.resolveTarget(ref: refs[0], includeArchived: true) {
        case .resolved(let id, _): targetID = id
        case .failed(let code): return code
        }
        if !selectors.isEmpty {
            let all = AgentPromptQueueStore.read(from: AgentPromptQueueStore.defaultFileURL())
            let open = AgentPromptQueueLogic.openPrompts(for: targetID, in: all)
            let review = all.filter { $0.sessionID == targetID && $0.needsReview }
            switch ChatsQueueSupport.resolveSelectors(selectors, open: open, review: review) {
            case .success(let resolved): ids += resolved.map(\.uuidString)
            case .failure(let error):
                CLIIO.err(error.message)
                return ChatsCLIExit.notFound
            }
        }

        var params: [String: Any] = ["targetSessionID": targetID.uuidString]
        if !ids.isEmpty { params["ids"] = ids }

        switch ChatsLiveSupport.perform(method: "queue.cancel", params: params) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: json) { result in
                let cancelled = result["cancelled"]?.intValue ?? 0
                let remaining = result["remaining"]?.intValue ?? 0
                if cancelled == 0 { return "– nichts zu stornieren (offen: \(remaining))" }
                let items: [(id: String, head: String)] = (result["items"]?.arrayValue ?? []).compactMap { item in
                    guard let id = item["id"]?.stringValue else { return nil }
                    return (id, item["head"]?.stringValue ?? "")
                }
                return ([ChatsQueueSupport.dequeueLine(
                    cancelled: cancelled, reviewed: result["reviewed"]?.intValue ?? 0, remaining: remaining)]
                    + ChatsQueueSupport.cancelledLines(items)).joined(separator: "\n")
            }
            return ChatsCLIExit.ok
        }
    }
}
