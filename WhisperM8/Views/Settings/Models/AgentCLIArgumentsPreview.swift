import Foundation

enum AgentCLIArgumentsPreview {
    static func preview(binary: String, extraArguments: String) -> String {
        ([binary] + effectiveArguments(binary: binary, extraArguments: extraArguments))
            .map(renderArgument)
            .joined(separator: " ")
    }

    /// Was tatsächlich gestartet wird: bei agy ohne kopflosen Lauf.
    static func effectiveArguments(binary: String, extraArguments: String) -> [String] {
        let arguments = parseArguments(extraArguments)
        guard binary == AgentProvider.antigravity.cliCommandName else { return arguments }
        return AntigravityLaunchArguments.filter(arguments).kept
    }

    /// Argumente so, wie die Vorschau sie zeigt (mit Anführungszeichen, wo nötig).
    static func rendered(_ arguments: [String]) -> String {
        arguments.map(renderArgument).joined(separator: " ")
    }

    /// Bei agy: Argumente, die WhisperM8 beim Start weglässt (kopfloser Lauf).
    static func droppedArguments(binary: String, extraArguments: String) -> [String] {
        guard binary == AgentProvider.antigravity.cliCommandName else { return [] }
        return AntigravityLaunchArguments.filter(parseArguments(extraArguments)).removed
    }

    /// Beispiel im Eingabefeld — bewusst harmlos. Früher stand hier
    /// `--dangerously-skip-permissions`; Laien übernehmen Beispiele (LR-AU-032).
    static func placeholder(binary: String) -> String {
        switch binary {
        case "codex": return String(localized: "e.g. --search")
        case "agy": return String(localized: "e.g. --mode accept-edits")
        default: return String(localized: "e.g. --verbose")
        }
    }

    /// Argumente, die Rückfragen bzw. die Sandbox des Agenten für JEDEN Chat
    /// abschalten — die Seite zeigt dazu eine Warnung.
    static func dangerousArguments(in raw: String) -> [String] {
        let arguments = parseArguments(raw)
        var found: [String] = []
        for (index, argument) in arguments.enumerated() {
            let lowered = argument.lowercased()
            let next = index + 1 < arguments.count ? arguments[index + 1].lowercased() : ""
            if lowered.contains("dangerously") || lowered == "--yolo"
                || lowered.contains("bypasspermissions") || lowered.contains("bypass-approvals")
                || (lowered == "--permission-mode" && next == "bypasspermissions") {
                found.append(argument)
            }
        }
        return found
    }

    /// Gleiche kleine Parser-Semantik wie `AgentCommandBuilder.parseArguments`.
    /// Die Funktion ist hier nachgebaut, weil das Settings-Modell rein und
    /// separat testbar bleiben soll.
    private static func parseArguments(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var result: [String] = []
        var current = ""
        var quote: Character?

        for character in trimmed {
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
        }

        if !current.isEmpty {
            result.append(current)
        }

        return result
    }

    private static func renderArgument(_ argument: String) -> String {
        guard argument.contains(where: { $0.isWhitespace }) else {
            return argument
        }

        let escaped = argument
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
