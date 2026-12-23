import Foundation

struct CalloutQuestion: Equatable {
    let id: String
    let parts: [String]
    // Nur zum Abgleich im Speicher. Weder Originaltexte noch Bildschirmzeilen
    // zusätzlich aufbewahren, vor allem keine vertraulichen Antwortinhalte.
    let promptKeys: [Int]

    init(id: String, parts: [String], prompts: [String]? = nil) {
        self.id = id
        self.parts = parts
        self.promptKeys = (prompts ?? parts).map(Self.promptKey)
    }

    static func promptKey(_ text: String) -> Int {
        text.filter { !$0.isWhitespace && !"*`".contains($0) }.hashValue
    }
}

struct CalloutReply: Equatable {
    let id: String
    let date: Date
    let parts: [String]
    let question: Bool
    let important: Bool
}

/// Aus demselben begrenzten Ausschnitt wie die Statuszeile, abseits des Main Threads.
/// Nie aus der gekürzten Anzeige rekonstruieren: Sie überspringt auch Antworten.
enum CalloutObservation: Equatable {
    case question(CalloutQuestion)
    case reply(CalloutReply)
    case clear

    /// Eine nachgeschobene Metazeile ist weder eine neue Antwort noch ein
    /// Widerruf der letzten. Der Status kann noch unterwegs sein.
    static func changed(_ tail: String, event: AgentTranscriptEvent?, replyID: UUID?) -> Self? {
        if case .assistantMessageStopped(_, let reason?) = event, replyID == nil,
           !AgentTranscriptStatusDecider.continuationStopReasons.contains(reason) { return nil }
        return read(tail, event: event, replyID: replyID)
    }

    static func read(_ tail: String, event: AgentTranscriptEvent?, replyID: UUID?) -> Self {
        guard tail.contains("AskUserQuestion") || replyID != nil else { return .clear }
        var answered = Set<String>()
        for line in tail.split(separator: "\n").reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let message = row["message"] as? [String: Any] else { continue }
            guard row["isSidechain"] as? Bool != true else { return .clear }
            let blocks = message["content"] as? [[String: Any]] ?? []
            switch row["type"] as? String {
            case "user":
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                guard !results.isEmpty, results.count == blocks.count else { return .clear }
                answered.formUnion(results.compactMap { $0["tool_use_id"] as? String })
            case "assistant":
                guard row["isApiErrorMessage"] as? Bool != true else { return .clear }
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard block["name"] as? String == "AskUserQuestion",
                          let id = block["id"] as? String, !id.isEmpty, !answered.contains(id),
                          let input = block["input"] as? [String: Any],
                          let questions = input["questions"] as? [[String: Any]] else { continue }
                    let parts = questions.compactMap(questionText)
                    guard !parts.isEmpty, parts.count == questions.count else { return .clear }
                    let prompts = questions.map { $0["question"] as? String ?? "" }
                    return .question(.init(id: id, parts: parts, prompts: prompts))
                }
                guard let replyID, case .assistantMessageStopped(let date?, _) = event,
                      let parsed = ClaudeTranscriptReader.parseEntry(row), let text = RegieReply.text(parsed) else { return .clear }
                // Nur eine reine Quittung zum konkreten Board-Weckruf ist still.
                // Dieselbe Antwort auf eine Nutzerfrage gehört vorgelesen.
                if isRoutine(text) {
                    let prior = beforeReceipt(in: tail)
                    if let result = prior.result { return reply(text: result, id: replyID, date: date) }
                    if prior.wake { return .clear }
                }
                return reply(text: text, id: replyID, date: date)
            default: continue
            }
        }
        return .clear
    }

    private static func isRoutine(_ text: String) -> Bool {
        text == "Board abgeglichen."
    }

    /// Nach einem Weckruf ist ein Satz vor dem Werkzeug meist nur Arbeit („Ich
    /// sehe kurz nach.“). Gelesen wird dort nur, was sich als Ergebnis ausweist.
    private static func isMarkedResult(_ text: String) -> Bool {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "*#> \t")) }
        return lines.last?.hasSuffix("?") == true || lines.contains {
            $0.range(of: #"(?i)^(?:ergebnis|wichtig|blockiert|frage|result|important|blocked|question):"#, options: .regularExpression) != nil
        }
    }

    // Nur Text der Hauptantwort seit der letzten echten Prompt-Grenze.
    // Werkzeugargumente, Resultate und frühere Runden gehören nicht zur Ansage.
    private static func beforeReceipt(in tail: String) -> (wake: Bool, result: String?) {
        var result: String?
        var marked: String?
        var sawTool = false
        for line in tail.split(separator: "\n").reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { break }
            if CalloutWake.isInterjection(row) { return (false, result) }
            guard let message = row["message"] as? [String: Any] else { continue }
            guard row["isSidechain"] as? Bool != true, row["isApiErrorMessage"] as? Bool != true else { break }
            let blocks = message["content"] as? [[String: Any]] ?? []
            if row["type"] as? String == "assistant" {
                if blocks.contains(where: { $0["name"] as? String == "AskUserQuestion" }) { break }
                if blocks.contains(where: { $0["type"] as? String == "tool_use" }) { sawTool = true }
                if sawTool, marked == nil, let parsed = ClaudeTranscriptReader.parseEntry(row),
                   let text = RegieReply.text(parsed), !isRoutine(text) {
                    if result == nil { result = text }
                    if isMarkedResult(text) { marked = text }
                }
                continue
            }
            guard row["type"] as? String == "user" else { continue }
            if !blocks.isEmpty && blocks.allSatisfy({ $0["type"] as? String == "tool_result" }) { continue }
            let lines = CalloutWake.pluginLines(row)
            let wake = zip(lines, lines.dropFirst()).contains { line, next in
                line.hasPrefix("[Board] „") && next == "Stand prüfen und das Board nachführen."
            }
            return (wake, wake ? marked : result)
        }
        return (false, result)
    }

    // Die Optionen bekommen je ein eigenes Budget. Alles Übrige steht der
    // Frage zur Verfügung. Bei langem Kontext hat der letzte Fragesatz Vorrang.
    private static func decision(_ raw: String, extras: [String]) -> String {
        let text = safe(spokenChoices(in: raw))
        let rest = extras.map { " " + $0 }.joined()
        let limit = SpeechCalloutText.questionLimit - rest.count
        guard text.count > limit else { return text + rest }
        guard let mark = text.lastIndex(of: "?") else { return SpeechCalloutText.clipped(text, to: limit) + rest }
        let question = text[...mark]
        if question.count <= limit { return String(question) + rest }
        let boundary = text[..<mark].lastIndex { ".!?".contains($0) }
        let last = boundary.map { String(question[question.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? String(question)
        let room = limit - last.count - 1
        guard room > 2 else { return "…" + String(question.suffix(limit - 1)) + rest }
        return SpeechCalloutText.clipped(text, to: room) + " " + last + rest
    }

    // Das Budget gilt je Entscheidung, nicht je Runde. Auch bei langen
    // Beschreibungen bleiben alle vier Titel und die Empfehlung hörbar.
    private static func questionText(_ question: [String: Any]) -> String? {
        guard let text = question["question"] as? String, !text.isEmpty else { return nil }
        var parts = [String]()
        if question["multiSelect"] as? Bool == true { parts.append("Mehrfachauswahl möglich.") }
        let options = question["options"] as? [[String: Any]] ?? []
        guard !confidential(text), !options.contains(where: {
            confidential($0["label"] as? String ?? "") || confidential($0["description"] as? String ?? "")
        }) else { return detailsHint }
        for (i, option) in options.prefix(4).enumerated() {
            guard let label = option["label"] as? String else { continue }
            let title = label.replacingOccurrences(of: #"(?i)\s*\((recommended|empfohlen)\)"#, with: "", options: .regularExpression)
            let recommendation = title == label ? "" : ", empfohlen"
            let heading = "Option \(i + 1): \(short(spokenChoices(in: title), 42))\(recommendation)."
            parts.append(heading)
            if let detail = option["description"] as? String, !detail.isEmpty {
                parts.append(short(detail, 98 - heading.count))
            }
        }
        return decision(text, extras: parts)
    }

    private static func short(_ raw: String, _ limit: Int) -> String {
        SpeechCalloutText.clipped(safe(raw), to: limit)
    }

    private static func isChoice(_ line: String) -> Bool {
        line.range(of: #"(?i)^(?:(?:option\s+)?(?:\d{1,2}|[a-h])[.):]|[-•]|optionen:|options:)\s+"#, options: .regularExpression) != nil
    }

    private static func isRecommendation(_ line: String) -> Bool {
        line.range(of: #"(?i)^(?:(?:meine )?empfehlung:|ich empfehle\b|recommendation:|i recommend\b)"#, options: .regularExpression) != nil
    }

    private static func asksUser(_ line: String, final: Bool, followedByChoice: Bool) -> Bool {
        let lower = line.lowercased()
        if lower.hasPrefix("frage:") || lower.hasPrefix("question:") { return true }
        guard lower.hasSuffix("?"), !isChoice(line), !isRecommendation(line) else { return false }
        // Eine Anrede im Nebensatz („…, wenn du schläfst?“) zählt nicht.
        let main = String(lower.prefix { $0 != "," })
        let personal = main.range(of: #"\b(du|dir|ich|wir|sie|ihnen|you|we|i)\b"#, options: .regularExpression) != nil
        if personal { return true }
        // Erklärende Überschriften sind keine Auswahl, selbst mit „oder“.
        if lower.range(of: #"^(?:warum|weshalb|was (?:passiert|macht)|wie funktioniert|why|what happens)\b"#, options: .regularExpression) != nil { return false }
        return final || followedByChoice
    }

    private static func freeQuestion(in lines: [String], at start: Int) -> String {
        guard !confidential(lines[start]) else { return detailsHint }
        var parts = [String]()
        var choices = 0
        var paragraphBreak = false
        for line in lines.dropFirst(start + 1) {
            if line.isEmpty { paragraphBreak = true; continue }
            if isRecommendation(line) {
                guard !confidential(line) else { return detailsHint }
                parts.append(short(spokenChoices(in: line), 90))
                break
            }
            guard isChoice(line), choices < 5 else { break }
            if paragraphBreak && choices > 0 && (line.hasPrefix("-") || line.hasPrefix("•")) { break }
            guard !confidential(line) else { return detailsHint }
            paragraphBreak = false
            parts.append(short(spokenChoices(in: line), 65))
            choices += 1
        }
        return decision(lines[start], extras: parts)
    }

    static func reply(text: String, id: UUID, date: Date) -> Self {
        // Schon vor der Fragenerkennung ausblenden: Ein Fragezeichen innerhalb
        // eines Codeblocks darf keine eigene (vom Block getrennte) Ansage starten.
        var fence: String?
        var hasCode = false
        var lines = [String]()
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "*#> \t"))
            if let marker = fence {
                if trimmed.hasPrefix(marker) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix { $0 == trimmed.first })
                hasCode = true
            } else if trimmed.contains("?"), !isChoice(trimmed), !isRecommendation(trimmed) {
                // „Alles grün. Soll ich …?“: Die Statuszeile ist keine Frage.
                let marked = trimmed.lowercased().hasPrefix("frage:") || trimmed.lowercased().hasPrefix("question:")
                if marked && trimmed.filter({ $0 == "?" }).count == 1 {
                    lines.append(trimmed)
                } else {
                    let separated = trimmed.replacingOccurrences(of: #"(?<=[.!?])\s+"#, with: "\n", options: .regularExpression)
                    lines.append(contentsOf: separated.components(separatedBy: "\n"))
                }
            } else if !trimmed.isEmpty || lines.last?.isEmpty == false {
                lines.append(trimmed)
            }
        }
        if lines.isEmpty && hasCode { lines.append(detailsHint) }
        guard !lines.isEmpty else { return .clear }
        let last = lines.lastIndex { !$0.isEmpty }
        let questions = lines.indices.lazy.filter { i in
            guard !lines[i].isEmpty else { return false }
            let next = i + 1 < lines.count && lines[i + 1].isEmpty ? i + 2 : i + 1
            return asksUser(lines[i], final: i == last, followedByChoice: lines[i].hasSuffix("?") && next < lines.count && isChoice(lines[next]))
        }
        let parts: [String] = questions.isEmpty
            ? [SpeechCalloutText.clean(safe(lines.lazy.filter { !$0.isEmpty }.prefix(2).joined(separator: " ")))]
            : questions.prefix(4).map { freeQuestion(in: lines, at: $0) }
        let important = lines.contains { line in
            ["wichtig:", "blockiert:", "important:", "blocked:"].contains { line.lowercased().hasPrefix($0) }
        }
        return .reply(.init(id: id.uuidString, date: date, parts: parts, question: !questions.isEmpty, important: important))
    }

    // Nur kurze Wörter an einer Auswahlposition auszeichnen. Alle übrigen
    // Backticks bleiben für den Codefilter erhalten, auch in Beschreibungen.
    private static func spokenChoices(in line: String) -> String {
        guard line.contains("`"), !line.contains("``") else { return line }
        let word = #"\p{Lu}?\p{Ll}{1,18}"#
        let label = #"`(?!(?i:[a-f]{7,}|git|swift|npm|brew|sudo|curl|rm|ls|cd|bash|echo|let|var|return|func|print)\b)("#
            + word + "(?: " + word + #"){0,2})`"#
        let prefix = #"^\s*(?:(?i:option\s+)?\d+[.):]|[-•]|(?i:empfehlung|recommendation):)?\s*"#
        let pair = label + #"(\s+(?i:oder|or)\s+)"# + label
        return line.replacingOccurrences(of: pair, with: "$1$2$3", options: .regularExpression)
            .replacingOccurrences(of: "(" + prefix + ")" + label, with: "$1$2", options: .regularExpression)
    }

    private static let detailsHint = "Bitte lies die Details im Chat."

    // Prüfen, bevor Teile gekürzt werden. Ein Geheimnis in einem einzigen
    // Feld sperrt die gesamte Entscheidung, einschließlich aller Optionen.
    private static func confidential(_ text: String) -> Bool {
        let normalized = text.replacingOccurrences(of: #"(?i)\b(?:\d+(?:[.,]\d+)*\s+tokens?\b(?!\s*(?:ist\b|lautet\b|lauten\b|is\b|=))|token[- ]?(?:limits?|verbrauch|kosten|budget|zähler|anzahl|mengen?|bedarf|volumen|verbrauchsquote|usage|counts?|costs?)\b)"#, with: " ", options: .regularExpression)
        let secret = #"(?i)```|~~~|(?:passw(?:ort(?:e?s)?|örtern?)|passphrases?|passwords?|kennw(?:ort(?:e?s)?|örtern?)|zugangscodes?|zugangsdaten|api[ _-]?(?:keys?|schlüssel)|tokens?|secrets?|private key|schlüssel|\bpins?)\b|bearer\s+|\b(?:sk[-_]|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|AIza|glpat-|rk_live_|pk_live_|eyJ[\w-]+\.)[\w-]+"#
        return normalized.range(of: secret, options: .regularExpression) != nil
    }

    static func safe(_ text: String) -> String {
        let quotedPath = #"[\"'„“”‚‘’«»‹›]\s*(?:[/~\\]|\.{1,2}/|[A-Za-z]:\\|[\w.-]+[/\\])"#
        if confidential(text) ||
            text.range(of: quotedPath, options: .regularExpression) != nil { return detailsHint }
        let paths = #"(?<!\S)(?!(?i:und/oder)\b)\(?(?:[~/]|\.{1,2}/|[A-Za-z]:\\|[\w.-]+/(?:\S+/|\S+\.))\S+"#
        let ids = #"\b(?:[\w-]{32,}|(?i:[a-f0-9]{7,})|(?:toolu|call|msg)_[\w-]+)\b"#
        let excluded = #"`[^`]*`|https?://\S+|(?<!\S)\S+@\S+|"# + paths + "|" + ids
        let cleaned = text.replacingOccurrences(of: excluded, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[`*#>|]|\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? detailsHint : cleaned
    }
}
