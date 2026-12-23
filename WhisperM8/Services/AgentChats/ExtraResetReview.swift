import Foundation
import Observation

/// Nur lesende Prüfung. Weder der Browser noch die Codex-CLI sind an das
/// gewählte App-Profil gebunden. Die letzte Bestätigung gehört dem Anbieter.
@MainActor @Observable
final class ExtraResetReview {
    enum Profile: Equatable {
        case claude(ClaudeAccountProfile)
        case gpt(GPTAccountProfile)

        var name: String {
            switch self {
            case .claude(let value): return value.name
            case .gpt(let value): return value.name
            }
        }
        var email: String {
            switch self {
            case .claude(let value): return value.emailAddress ?? ""
            case .gpt(let value): return value.emailAddress ?? ""
            }
        }
        var workspace: String? {
            switch self {
            case .claude(let value): return value.organizationName
            case .gpt(let value): return value.accountID
            }
        }
        var isGPT: Bool {
            if case .gpt = self { return true }
            return false
        }
        var valid: Bool {
            guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            switch self {
            case .claude: return name == "main" || ClaudeAccountProfiles.isValidProfileName(name)
            case .gpt:
                return workspace?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    && (name == "main" || GPTAccountProfiles.isValidProfileName(name))
            }
        }

        /// Auch bei erneuter Anmeldung unter gleichem Namen kein Wechsel zum
        /// Hauptkonto. Vor und nach dem Abruf die konkrete Zuordnung prüfen.
        func current() -> Profile {
            switch self {
            case .claude: return .claude(ClaudeAccountProfiles().profile(named: name))
            case .gpt: return .gpt(GPTAccountProfiles().profile(named: name))
            }
        }
    }

    enum Reading: Equatable {
        case claude(ClaudeAccountUsage)
        case gpt(CodexUsage)

        var date: Date? {
            switch self {
            case .claude(let value): return value.fetchedAt
            case .gpt(let value): return value.capturedAt
            }
        }

        var memberID: String? {
            if case .gpt(let usage) = self { return usage.memberID }
            return nil
        }

        func accepts(_ profile: Profile, now: Date) -> Bool {
            guard let date, (0..<60).contains(now.timeIntervalSince(date)) else { return false }
            switch (profile, self) {
            case (.claude, .claude(let value)):
                return value.isLive && value.liveFetchProblem == nil && value.limitResetsFetchedAt == nil
                    && value.modelWeeklyFetchedAt == nil && value.hasLimitData
            case (.gpt(let account), .gpt(let value)):
                return value.matches(account) && value.reportedAccountID == account.accountID
            default: return false
            }
        }

        func summary(now: Date) -> ExtraResetSummary? {
            switch self {
            case .claude(let value): return ExtraResetSummary(value, now: now)
            case .gpt(let value): return value.verifiedResetCount.map { .init(gptCount: $0, asOf: nil) }
            }
        }

        var windows: [UsageGaugeLine] {
            switch self {
            case .claude(let value):
                let week = String(localized: "Week")
                var lines = [UsageGaugeLine(label: String(localized: "5 hours"), percent: value.fiveHourPercent, resetsAt: value.fiveHourResetsAt),
                             UsageGaugeLine(label: week, percent: value.sevenDayPercent, resetsAt: value.sevenDayResetsAt)]
                if value.modelWeeklyLabel != nil || value.modelWeeklyPercent != nil || value.modelWeeklyResetsAt != nil {
                    let name = value.modelWeeklyLabel ?? String(localized: "Model")
                    lines.append(.init(label: name + " · " + week, percent: value.modelWeeklyPercent, resetsAt: value.modelWeeklyResetsAt))
                }
                return lines + value.additionalWindows.map { .init(label: $0.name + " · " + week, percent: $0.percent, resetsAt: $0.resetsAt) }
            case .gpt(let value):
                return [value.primary, value.secondary].compactMap { $0 }.map { UsageGaugeLine(window: $0) }
                    + value.scopedLimits.map { UsageGaugeLine(window: $0.window, model: $0.name) }
            }
        }

        /// Abrufzeit allein erfordert keine zweite Entscheidung. Auch das
        /// Verstreichen einer Sperre oder eines Ablaufs ändert die Vorschau.
        func sameTerms(as old: Reading) -> Bool {
            guard let date, let previous = old.date else { return false }
            let a = summary(now: date), b = old.summary(now: previous)
            guard a?.total == b?.total, a?.usable == b?.usable else { return false }
            switch (self, old) {
            case (.gpt(var value), .gpt(let prior)):
                value.capturedAt = prior.capturedAt
                return value == prior
            case (.claude(var value), .claude(let prior)):
                value.fetchedAt = prior.fetchedAt
                return value == prior && a?.items.map(\.usable) == b?.items.map(\.usable)
            default: return false
            }
        }
    }

    struct Source {
        var current: (Profile) -> Profile
        var load: (Profile) async -> Reading?

        static let live = Source(current: { $0.current() }, load: { profile in
            guard !RegieExample.enabled else { return nil }
            switch profile {
            case .claude(let account):
                return await ClaudeAccountUsageFetcher().fetchForResetReview(account).map(Reading.claude)
            case .gpt(let account):
                guard AppPreferences.shared.claudeGPTBackendEnabled, AppPreferences.shared.isGPTAccountProfilesEnabled else { return nil }
                let url = GPTAccountProfiles().authFileURL(forProfile: profile.name)
                return await CodexUsageFetcher(proxyAuthFile: url).fetchLiveUsage(matching: account).map(Reading.gpt)
            }
        })

        func read(_ profile: Profile) async -> Reading? {
            guard profile.valid, current(profile) == profile, let value = await load(profile),
                  current(profile) == profile, value.accepts(profile, now: Date()) else { return nil }
            return value
        }
    }

    /// Unklare Ergebnisse bleiben auch nach Schließen des Fensters gesperrt.
    /// Profil-Aliase desselben Kontos teilen die Sperre. Keine Speicherung auf Disk.
    final class Gate {
        struct Key: Hashable {
            let gpt: Bool
            let email: String
            let workspace: String?
        }
        var owner: UUID?
        struct Pending {
            let count: Int
            let memberID: String?
        }
        var outstanding: [Key: Pending] = [:]
    }
    private static let sharedGate = Gate()
    private let gate: Gate
    private let owner = UUID()
    private var key: Gate.Key { .init(gpt: profile.isGPT, email: profile.email.lowercased(), workspace: profile.workspace) }
    private let source: Source
    let profile: Profile
    enum Stage: Hashable { case initial, preview, changed, guide, fewer, uncertain, unavailable, occupied }
    private(set) var stage: Stage = .initial
    private(set) var reading: Reading?
    private(set) var busy = false

    init(_ profile: Profile, source: Source = .live, gate: Gate? = nil) {
        self.profile = profile
        self.source = source
        self.gate = gate ?? Self.sharedGate
    }

    func close() {
        if gate.owner == owner { gate.owner = nil }
    }

    var canContinue: Bool {
        guard stage == .preview || stage == .changed, let reading, let date = reading.date,
              let summary = reading.summary(now: date), summary.total > 0 else { return false }
        guard !reading.windows.isEmpty,
              profile.workspace?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        return summary.isGPT || summary.usable > 0
    }

    /// Die Anleitung sendet nichts. Ein erneuter Klick kann nur nachlesen,
    /// niemals einen zweiten Verbrauch auslösen.
    func check(confirm: Bool = false, receive: (Reading?) -> Void = { _ in }) async {
        guard !busy, !confirm || canContinue, stage != .fewer else { return }
        guard gate.owner == nil || gate.owner == owner else { stage = .occupied; return }
        gate.owner = owner
        busy = true
        defer { busy = false }
        let fresh = await source.read(profile)
        guard gate.owner == owner, !Task.isCancelled else { return }
        let previous = reading
        if let fresh, previous.map({ $0.memberID != fresh.memberID }) == true
            || gate.outstanding[key].map({ $0.memberID != fresh.memberID }) == true {
            stage = gate.outstanding[key] == nil ? .unavailable : .uncertain
            reading = nil
            receive(nil)
            return
        }
        reading = fresh
        receive(fresh)
        guard let fresh, let date = fresh.date else {
            stage = gate.outstanding[key] == nil ? .unavailable : .uncertain
            return
        }
        let count = fresh.summary(now: date)?.total
        if let before = gate.outstanding[key] {
            guard let count, count < before.count else { stage = .uncertain; return }
            gate.outstanding[key] = nil
            stage = .fewer
        } else if confirm, let previous {
            guard fresh.sameTerms(as: previous), let count, count > 0 else { stage = .changed; return }
            gate.outstanding[key] = .init(count: count, memberID: fresh.memberID)
            stage = .guide
        } else { stage = .preview }
    }

    func didNotRedeem() {
        guard !busy, stage == .guide, gate.owner == owner else { return }
        gate.outstanding[key] = nil
        stage = .initial
        reading = nil
    }
}
