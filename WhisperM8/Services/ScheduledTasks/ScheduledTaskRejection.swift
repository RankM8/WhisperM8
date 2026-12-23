import Foundation

/// Nur die eigene Sperre vor der Weiterleitung zählt. Keine Wiederholung auf
/// Grundlage eines freien Textes, eines fremden 401 oder eines Teilprotokolls.
enum ScheduledTaskRejection {
    static let message = "Failed to authenticate. API Error: 401 " + ClaudeGPTRouterToken.rejectionMessage

    private struct Result: Decodable {
        let type, terminal_reason, api_error_type, result: String
        let session_id: UUID
        let is_error: Bool
        let api_error_status, num_turns: Int
        let total_cost_usd: Double
        let modelUsage: [String: Int]
        let permission_denials: [String]
        let usage: Usage
        let queued_turn_count: Int?
        let subagent_stats, tool_calls, tool_use, safety_stops: Inactive?

        struct Usage: Decodable {
            let input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens: Int
            let server_tool_use: Inactive?
        }

        /// Zusätzliche Aktivitätszähler dürfen nur leer oder null sein. Ein
        /// unbekanntes Format verhindert die Wiederholung statt Arbeit zu riskieren.
        struct Inactive: Decodable {
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if value.decodeNil() || (try? value.decode(Int.self)) == 0 { return }
                if (try? value.decode([String: Inactive].self)) != nil { return }
                if (try? value.decode([Int].self))?.isEmpty == true { return }
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Activity not excluded")
            }
        }
    }

    /// Skill-Aufrufe können Befehle auswerten, bevor das Modell antwortet.
    /// Dann beweist auch ein leerer Verbrauch nicht, dass nichts passiert ist.
    static func permitsRetry(_ task: ScheduledTask) -> Bool {
        let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return task.permissions.disallowedTools.contains("Bash") && !prompt.hasPrefix("/")
            && !task.permissions.extraTools.contains { $0 == "Skill" || $0.hasPrefix("Skill(") }
    }

    static func canRetry(exitCode: Int32, data: Data?, session: UUID) -> Bool {
        guard exitCode == 1, let data, let result = try? JSONDecoder().decode(Result.self, from: data),
              result.session_id == session, result.type == "result", result.is_error,
              result.terminal_reason == "api_error", result.api_error_status == 401,
              result.api_error_type == "authentication_error", result.result == message,
              result.num_turns == 1, result.total_cost_usd == 0, result.modelUsage.isEmpty,
              (result.queued_turn_count ?? 0) == 0, result.permission_denials.isEmpty else { return false }
        let usage = result.usage
        return usage.input_tokens == 0 && usage.output_tokens == 0
            && usage.cache_creation_input_tokens == 0 && usage.cache_read_input_tokens == 0
    }
}
