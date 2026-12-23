import Foundation
import Observation

/// Welche GPT-Backend-Konten das Popover zeigt und live abfragt (pur, testbar).
/// Ausgeschaltetes Backend = keine Proxy-Konten und keine authentisierten
/// Abrufe bei chatgpt.com, auch wenn auf Disk noch ein alter Login liegt
/// (LR-GPT-007). Das Codex-CLI-Konto fragt das Popover unabhängig davon ab.
enum CodexUsagePopoverTargets {
    static func displayedProfiles(
        backendEnabled: Bool,
        profilesEnabled: Bool,
        all: () -> [GPTAccountProfile],
        main: () -> GPTAccountProfile?
    ) -> [GPTAccountProfile] {
        guard backendEnabled else { return [] }
        // Kill-Switch aus → nur das Hauptkonto, sonst listete das Popover
        // Zusatzkonten, die kein Chat nutzen kann.
        return profilesEnabled ? all() : [main()].compactMap { $0 }
    }

    static func fetchTargets(_ profiles: [GPTAccountProfile]) -> [GPTAccountProfile] {
        profiles.filter(\.isLoggedIn)
    }
}

/// Proxy und CLI haben unabhängige Logins. Ein alter Sitzungsstand, eine
/// gleichlautende Adresse oder dieselbe Team-ID allein belegen kein gemeinsames Limit.
struct AccountUsageSnapshot {
    enum Source: Hashable {
        case backend(String)
        case cli
    }

    struct ChatGPTAccount: Identifiable {
        var id: Source
        var profiles: [GPTAccountProfile]
        var includesCLI: Bool
        var usage: CodexUsage?
    }

    var claude: [ClaudeAccountProfile] = []
    var gpt: [GPTAccountProfile] = []
    var backendEnabled = false
    var activeClaude = ""
    var activeGPT = ""
    var claudeUsage: [String: ClaudeAccountUsage] = [:]
    var codexUsage: [Source: CodexUsage] = [:]
    var pending: Set<Source> = []
    /// nil = Labs-Schalter aus, kein agy-Aufruf.
    var gemini: GeminiUsageState?
    var isLoading = false

    private struct Identity: Hashable {
        let accountID: String
        let email: String
        let memberID: String?

        init?(_ usage: CodexUsage?) {
            guard let usage, usage.isLive,
                  let id = usage.accountID, !id.isEmpty,
                  let address = usage.emailAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !address.isEmpty else { return nil }
            accountID = id
            email = address.lowercased()
            memberID = usage.memberID
        }
    }

    /// Alle Profilnamen behalten, aber ein bestätigtes Kontingent nur einmal
    /// zeichnen. Die Reihenfolge richtet sich nie nach der Antwortzeit.
    var chatGPTAccounts: [ChatGPTAccount] {
        var accounts: [ChatGPTAccount] = []
        var index: [Identity: Int] = [:]
        func append(_ source: Source, profile: GPTAccountProfile?) {
            let usage = codexUsage[source]
            if let key = Identity(usage) {
                if let i = index[key] {
                    if let profile { accounts[i].profiles.append(profile) }
                    else { accounts[i].includesCLI = true }
                    if (usage?.capturedAt ?? .distantPast) > (accounts[i].usage?.capturedAt ?? .distantPast) {
                        accounts[i].usage = usage
                    }
                    return
                }
                index[key] = accounts.count
            }
            accounts.append(ChatGPTAccount(id: source, profiles: profile.map { [$0] } ?? [],
                                           includesCLI: source == .cli, usage: usage))
        }
        for profile in gpt { append(.backend(profile.name), profile: profile) }
        append(.cli, profile: nil)
        return accounts
    }
}

/// Fenster teilen den laufenden Abruf. Kein Timer und kein Laden beim Zeichnen
/// der Seitenleiste. Der Controller bekommt die Ergebnisse wie bisher mit.
@MainActor @Observable
final class AccountUsageOverview {
    static let shared = AccountUsageOverview()
    typealias Source = AccountUsageSnapshot.Source
    struct Context {
        var activeClaude: String
        var activeGPT: String
        var cliLoginModified: Date?
    }

    struct Dependencies {
        var selection: @MainActor () -> AccountUsageSnapshot
        var context: @Sendable (Bool) async -> Context
        var claude: ([String], Bool, @escaping @MainActor (String, ClaudeAccountUsage) -> Void) async -> Void
        var codex: @Sendable (Source) async -> CodexUsage?
        var gemini: @Sendable () async -> GeminiUsageState
        var limits: AccountLimitsStore

        @MainActor static var live: Self {
            Dependencies(selection: {
                let profiles = AccountProfileStore.shared
                let preferences = AppPreferences.shared
                let backend = preferences.claudeGPTBackendEnabled
                let shown = CodexUsagePopoverTargets.displayedProfiles(
                    backendEnabled: backend, profilesEnabled: preferences.isGPTAccountProfilesEnabled,
                    all: { profiles.gptProfiles }, main: { profiles.gptProfiles.first(where: \.isMain) })
                return AccountUsageSnapshot(claude: profiles.claudeProfiles.filter(\.isLoggedIn),
                                            gpt: CodexUsagePopoverTargets.fetchTargets(shown), backendEnabled: backend,
                                            gemini: preferences.isAntigravityChatsEnabled ? GeminiUsageState() : nil)
            }, context: { hasGPT in
                let auth = CodexUsageFetcher().codexHome.appendingPathComponent("auth.json")
                return Context(activeClaude: ClaudeAccountProfiles().activeProfileName(),
                               activeGPT: hasGPT ? GPTAccountProfiles().activeProfileName() : GPTAccountProfiles.mainProfileName,
                               cliLoginModified: try? auth.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            }, claude: { names, renew, receive in
                _ = await ClaudeUsageUpdateFlow.run(profileNames: names, renewExpired: renew, onUsage: receive)
            }, codex: { source in
                switch source {
                case .backend(let name):
                    let url = GPTAccountProfiles().authFileURL(forProfile: name)
                    return await CodexUsageFetcher(proxyAuthFile: url).fetchLiveUsage()
                case .cli:
                    return await CodexUsageFetcher().fetchUsage()
                }
            }, gemini: { await GeminiUsageFetcher().fetch() }, limits: .shared)
        }
    }

    private(set) var snapshot = AccountUsageSnapshot()
    private let dependencies: Dependencies
    private var cliLoginModified: Date?
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    init(dependencies: Dependencies? = nil) {
        self.dependencies = dependencies ?? .live
    }

    /// Nur frische Live-Werte unveränderter Konten wiederverwenden. Die CLI
    /// hat kein Profil im Store; bei geänderter oder fehlender Auth-Datei neu lesen.
    private func reuseFreshValues(in next: inout AccountUsageSnapshot, previous: AccountUsageSnapshot,
                                 context: Context, now: Date) {
        func fresh(_ date: Date) -> Bool { (0..<60).contains(now.timeIntervalSince(date)) }
        for profile in next.claude where previous.claude.contains(profile) {
            if let usage = previous.claudeUsage[profile.name], usage.isLive, fresh(usage.fetchedAt) {
                next.claudeUsage[profile.name] = usage
            }
        }
        for source in next.pending {
            guard let usage = previous.codexUsage[source], usage.isLive,
                  let date = usage.capturedAt, fresh(date) else { continue }
            switch source {
            case .backend(let name):
                guard let profile = next.gpt.first(where: { $0.name == name }),
                      profile.accountID == usage.accountID, previous.gpt.contains(profile) else { continue }
            case .cli:
                guard let cliLoginModified, cliLoginModified == context.cliLoginModified else { continue }
            }
            next.codexUsage[source] = usage
            next.pending.remove(source)
        }
    }

    /// Die Nachkontrolle aktualisiert nur das geprüfte Profil. Keine erneute
    /// Sammelabfrage, keine Übernahme als CLI- oder Standardkonto.
    func receiveReview(_ reading: ExtraResetReview.Reading?, for profile: ExtraResetReview.Profile) {
        switch profile {
        case .claude(let account):
            guard snapshot.claude.contains(account) else { return }
            if case .claude(let usage) = reading {
                snapshot.claudeUsage[account.name] = usage
                dependencies.limits.record(claude: account.name, usage: usage)
            } else { snapshot.claudeUsage[account.name] = nil }
        case .gpt(let account):
            guard let shown = snapshot.gpt.first(where: { $0.name == account.name }),
                  shown.configDir == account.configDir, shown.accountID == account.accountID,
                  shown.emailAddress == nil || shown.emailAddress == account.emailAddress else { return }
            if case .gpt(let usage) = reading, usage.matches(account) {
                snapshot.codexUsage[.backend(account.name)] = usage
                dependencies.limits.record(gpt: account.name, usage: usage)
            } else { snapshot.codexUsage[.backend(account.name)] = nil }
        }
    }

    func load(renewExpired: Bool) async {
        if let inFlight { return await inFlight.value }
        let task = Task {
            await performLoad(renewExpired: renewExpired)
            inFlight = nil
        }
        inFlight = task
        await task.value
    }

    private func performLoad(renewExpired: Bool) async {
        let previous = snapshot
        var next = dependencies.selection()
        next.pending = Set(next.gpt.map { Source.backend($0.name) } + [.cli])
        next.isLoading = true
        let fetchGemini = next.gemini != nil && (renewExpired || previous.gemini?.isFresh(at: Date()) != true)
        if next.gemini != nil, !fetchGemini { next.gemini = previous.gemini }
        snapshot = next
        let context = await dependencies.context(!next.gpt.isEmpty)
        next.activeClaude = context.activeClaude
        next.activeGPT = next.gpt.contains { $0.name == context.activeGPT } ? context.activeGPT : GPTAccountProfiles.mainProfileName
        if !renewExpired { reuseFreshValues(in: &next, previous: previous, context: context, now: Date()) }
        cliLoginModified = context.cliLoginModified
        snapshot = next
        let names = next.claude.map(\.name).filter { next.claudeUsage[$0] == nil }
        async let claudeLoad: Void = loadClaude(names, renewExpired: renewExpired)
        async let geminiLoad: Void = loadGemini(ifNeeded: fetchGemini, previous: previous.gemini)
        let fetch = dependencies.codex
        await withTaskGroup(of: (Source, CodexUsage?).self) { group in
            for source in next.pending {
                group.addTask { (source, await fetch(source)) }
            }
            for await (source, usage) in group {
                snapshot.pending.remove(source)
                snapshot.codexUsage[source] = usage
                if case .backend(let name) = source {
                    if let usage { dependencies.limits.record(gpt: name, usage: usage) }
                    else { dependencies.limits.recordFailure(gpt: name) }
                }
            }
        }
        _ = await (claudeLoad, geminiLoad)
        snapshot.isLoading = false
    }

    private func loadGemini(ifNeeded: Bool, previous: GeminiUsageState?) async {
        guard ifNeeded else { return }
        let result = await dependencies.gemini()
        snapshot.gemini = result.keepingLastUsage(from: previous)
    }

    private func loadClaude(_ names: [String], renewExpired: Bool) async {
        guard !names.isEmpty else { return }
        await dependencies.claude(names, renewExpired) { [self] name, usage in
            snapshot.claudeUsage[name] = usage
            dependencies.limits.record(claude: name, usage: usage)
        }
    }
}
