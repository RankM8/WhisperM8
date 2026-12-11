import Foundation

/// Ausdrückliche Wahl für einen einzigen Erststart. Kein `/model` und kein
/// Ausweichen auf die Projektvorgabe, wenn der Router nicht bereit ist.
enum ClaudeStartModel {
    enum Problem: LocalizedError {
        case invalid, unavailable, conflictingArguments

        var errorDescription: String? {
            switch self {
            case .invalid: return String(localized: "Use a specific GPT or Claude model ID for a new Claude Code chat.")
            case .unavailable: return String(localized: "The selected GPT model is unavailable for this backend or context window. The chat did not start.")
            case .conflictingArguments: return String(localized: "The extra Claude arguments already specify a model or resume a conversation.")
            }
        }
    }

    /// Native IDs prüft Claude Code selbst. Keine Optionen oder beliebigen
    /// Einstellungen über den Modellparameter einschleusen.
    static func validName(_ value: String) -> Bool {
        if ["opus", "sonnet", "fable", "haiku"].contains(value) { return true }
        guard value.utf8.count <= 128, !value.contains(where: { $0.isWhitespace }) else { return false }
        return value.range(of: #"^(gpt-[0-9][a-z0-9.\-]*|claude-(opus|sonnet|haiku|fable)-[0-9][a-z0-9.\-]*(\[1m\])?)$"#,
                           options: .regularExpression) != nil
    }

    static func checkArguments(_ arguments: [String]) throws {
        if AgentCommandBuilder.argumentsContainResumeFlag(arguments) || arguments.contains(where: {
            $0 == "--model" || $0.hasPrefix("--model=") || $0 == "--fallback-model" || $0.hasPrefix("--fallback-model=")
        }) { throw Problem.conflictingArguments }
    }

    static func validate(_ model: String, provider: String, builder: AgentCommandBuilder,
                         proxyModels: Set<String>? = ClaudeCodeProxyModelRegistry.shared.knownModels) throws {
        guard provider == "claude", validName(model) else { throw Problem.invalid }
        try checkArguments(builder.extraArgumentsResolver(.claude))
        guard model.hasPrefix("gpt-") else { return }
        guard builder.gptBackendEnabledResolver(), let proxyModels,
              ClaudeGPTModelAlias.isSupportedCanonicalModel(
                model, contextWindow: builder.normalizedGPTContextWindow(),
                catalog: ClaudeGPTModelAlias.catalog().restricted(toProxyModels: proxyModels)
              ) else { throw Problem.unavailable }
    }
}
