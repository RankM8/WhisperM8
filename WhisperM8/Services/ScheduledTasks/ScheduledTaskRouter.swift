import Foundation

/// Das Aufgaben-Konto bestimmt das CLI-Profil. Das GPT-Konto ist davon unabhängig,
/// genau wie bei einem neuen Chat. Nur die App darf Ziel und Header zusammen setzen.
struct ScheduledTaskRouter {
    var builder: AgentCommandBuilder
    var activeProfile: () -> String?
    var requiresToken: () -> Bool
    var ensureReady: (String?) async throws -> Bool

    static var live: Self {
        var builder = AgentCommandBuilder()
        builder.gptRouterTokenResolver = {
            guard AppInstance.isAppBundleProcess, AppPreferences.shared.isGPTRouterAuthEnabled else { return nil }
            return ClaudeGPTRouterToken.shared.current(refresh: true)
        }
        return Self(builder: builder, activeProfile: {
            guard AppPreferences.shared.isGPTAccountProfilesEnabled else { return nil }
            return GPTAccountProfiles().activeProfileNameOrNil()
        }, requiresToken: { AppPreferences.shared.isGPTRouterAuthEnabled }, ensureReady: { profile in
            // Wie beim Chat auf den Start von Proxy und Router warten, nicht den Planer blockieren.
            try await Task.detached(priority: .utility) {
                switch ClaudeCodeProxyManager.shared.ensureForScheduledTask(profile: profile) {
                case .success: return true
                case .failure(.profileNotLoggedIn): throw Failure.signedOut
                case .failure: return false
                }
            }.value
        })
    }

    static func directSetting(_ key: String) -> Bool {
        key == "ANTHROPIC_API_KEY" || key == "ANTHROPIC_MODEL" || key == "ANTHROPIC_BASE_URL"
            || (key.hasPrefix("ANTHROPIC_DEFAULT_") && key.hasSuffix("_MODEL"))
    }

    static func usesGPT(_ model: String) -> Bool {
        ClaudeGPTMixRouter.upstream(forModel: model) == .codexProxy || ClaudeGPTModelAlias.isAutoModel(model)
    }

    static func owns(_ key: String) -> Bool {
        switch key {
        case "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
             "CLAUDE_EFFORT", "CLAUDE_PID", "AI_AGENT", "CLAUDE_CODE_MAX_CONTEXT_TOKENS", "CLAUDE_CODE_AUTO_COMPACT_WINDOW",
             "CLAUDE_CODE_ALWAYS_ENABLE_EFFORT", "WHISPERM8_SCHEDULED_TASK_ID", "WHISPERM8_SCHEDULED_RUN_ID",
             "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS", "ANTHROPIC_MODEL", "ANTHROPIC_AUTH_TOKEN",
             "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR",
             "CCP_CONFIG_DIR", "_CLAUDE_CODE_ASSUME_FIRST_PARTY_BASE_URL", "CLAUDE_CODE_SUBAGENT_MODEL",
             "WHISPERM8_GPT56_CONTEXT_WINDOW", "WHISPERM8_SESSION_ID", "WHISPERM8_SESSION_TOKEN": return true
        default: return key.hasPrefix("ANTHROPIC_CUSTOM_MODEL_OPTION") || key.hasPrefix("ANTHROPIC_DEFAULT_")
        }
    }

    struct Snapshot {
        var profile: String?
        var environment: [String: String]
    }

    enum Failure: LocalizedError {
        case disabled, unavailable, rejected, changed, signedOut
        var errorDescription: String? {
            switch self {
            case .signedOut: return String(localized: "The selected GPT account is signed out. Sign in under Settings › GPT backend before starting the task again.")
            case .disabled: return String(localized: "The profile uses GPT. Turn on the GPT backend in Settings or choose a different profile model.")
            case .unavailable: return String(localized: "The GPT backend is not ready. Check its status in Settings before starting the task again.")
            case .rejected: return String(localized: "The local GPT router rejected access. Check the GPT backend in Settings before starting the task again.")
            case .changed: return String(localized: "The task or its account changed during startup. Check the task before starting it again.")
            }
        }
    }

    func prepare(usesGPT: Bool) async throws -> Snapshot? {
        guard builder.gptBackendEnabledResolver() else { return nil }
        let subagent = builder.gptSubagentModelResolver().trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            return try await checkedSnapshot()
        } catch {
            let decision = ClaudeGPTLaunchGuard.decision(for: .unavailable, hasGPTModelStamp: usesGPT,
                                                          hasGPTSubagentModel: !subagent.isEmpty)
            if decision.presentsGPTFallbackAlert { throw error }
            return nil
        }
    }

    private func checkedSnapshot() async throws -> Snapshot {
        let selected = activeProfile()
        let profile = builder.gptProfileHeaderResolver(selected)
        if let selected, selected != profile { throw Failure.signedOut }
        guard profile.map({ $0 == GPTAccountProfiles.mainProfileName || GPTAccountProfiles.isValidProfileName($0) }) ?? true
        else { throw Failure.changed }
        let port = builder.gptRouterPortResolver()
        guard try await ensureReady(profile), port == builder.gptRouterPortResolver(),
              builder.gptBackendEnabledResolver() else { throw Failure.unavailable }
        guard selected == activeProfile(), profile == builder.gptProfileHeaderResolver(selected) else { throw Failure.changed }
        var resolved = builder
        resolved.gptRouterPortResolver = { port }
        let token = builder.gptRouterTokenResolver()
        if requiresToken(), token.map(ClaudeGPTRouterToken.isWellFormed) != true { throw Failure.rejected }
        resolved.gptRouterTokenResolver = { token }
        guard var environment = resolved.gptRouterCoreEnvironment() else { throw Failure.unavailable }
        environment[AgentCommandBuilder.customHeadersEnvironmentKey] = resolved.customHeadersValue(profile: profile)
        return Snapshot(profile: profile, environment: environment)
    }
}
