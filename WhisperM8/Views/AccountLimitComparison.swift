import Foundation

/// Die Zeit neben einem Balken ist der reguläre Reset. Extra-Resets sind
/// dagegen einzelne, verfallende Ansprüche. Sie werden hier nur angezeigt.
struct ExtraResetSummary {
    struct Item: Identifiable {
        let grant: ClaudeLimitResets.Grant
        let usable: Bool
        let state: String
        var id: String { grant.id }
    }

    let items: [Item]
    let total: Int
    let usable: Int
    let olderStateAt: Date?

    init?(_ usage: ClaudeAccountUsage, now: Date, expired: Bool = false) {
        guard !expired, usage.liveFetchProblem?.invalidatesAccountState != true,
              let resets = usage.limitResets, resets.eligible, resets.countReliable else { return nil }
        let current = usage.isLive && usage.liveFetchProblem == nil && now.timeIntervalSince(usage.fetchedAt) < 60
        let older = usage.limitResetsFetchedAt ?? (current ? nil : usage.fetchedAt)
        olderStateAt = older
        total = resets.availableCount(at: now)
        items = resets.activeGrants(at: now).map { grant in
            let state: String
            var ready = false
            if older != nil {
                state = String(localized: "Last known count")
            } else if grant.paused {
                state = ClaudeLimitResetsText.status(grant)
            } else if let start = grant.startsAt, now < start {
                let date = start.formatted(date: .abbreviated, time: .shortened)
                state = String(localized: "From \(date)")
            } else if let until = resets.cooldownUntil, until > now {
                let date = until.formatted(date: .abbreviated, time: .shortened)
                state = String(localized: "Waiting until \(date)")
            } else {
                state = ClaudeLimitResetsText.status(grant)
                ready = grant.usableNow
            }
            return Item(grant: grant, usable: ready, state: state)
        }
        usable = items.filter(\.usable).reduce(0) { sum, item in
            let (count, overflow) = sum.addingReportingOverflow(item.grant.resetsLeft)
            return overflow ? Int.max : count
        }
    }

    init(gptCount: Int, asOf date: Date?) {
        items = []
        total = gptCount
        usable = 0
        olderStateAt = date
        isGPT = true
    }

    private(set) var isGPT = false
    var countText: String {
        if total == 0 { return String(localized: "No limit resets left") }
        if total == 1 { return String(localized: "1 extra reset left") }
        return String(localized: "\(total) extra resets left")
    }

    func availability(now: Date) -> String {
        if let olderStateAt { return ClaudeLimitResetsText.asOf(olderStateAt, now: now) }
        if total == 0 { return "" }
        if isGPT { return String(localized: "Check expiry in Codex") }
        if usable == 0 { return String(localized: "Not usable yet") }
        return String(localized: "\(usable) usable now")
    }
}

/// Ein Messwert bleibt auch dann seinem Fenster zugeordnet, wenn der
/// Anbieter andere Zeiträume oder nur eine Teilmenge liefert.
struct UsageGaugeLine: Equatable {
    let label: String
    let percent: Double?
    let resetsAt: Date?
    var stale = false

    init(label: String, percent: Double?, resetsAt: Date?, stale: Bool = false) {
        self.label = label
        self.percent = percent.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.resetsAt = resetsAt
        self.stale = stale
    }

    init(window: CodexUsage.Window, model: String? = nil, stale: Bool = false) {
        let period: String
        switch window.windowMinutes {
        case 300: period = String(localized: "5 hours")
        case 10080: period = String(localized: "Week")
        case let minutes where minutes.isMultiple(of: 60): period = String(localized: "\(minutes / 60) h")
        default: period = String(localized: "\(window.windowMinutes) min")
        }
        self.init(label: (model.map { $0 + " · " } ?? "") + period,
                  percent: window.usedPercent, resetsAt: window.resetsAt, stale: stale)
    }

    func value(remaining: Bool) -> Double? {
        guard let percent else { return nil }
        if remaining { return stale ? nil : max(0, 100 - percent) }
        return percent
    }

    func formatted(remaining: Bool) -> String? {
        value(remaining: remaining).map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) }
    }

    var valueText: String? { formatted(remaining: false) }
    var spokenValue: String { spoken(remaining: false) }

    func spoken(remaining: Bool) -> String {
        let amount = formatted(remaining: remaining) ?? String(localized: "Unknown")
        let reset = resetsAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Unknown")
        if remaining { return String(localized: "Remaining: \(amount). Resets: \(reset).") }
        return String(localized: "Used: \(amount). Resets: \(reset).")
    }
}

struct AccountLimitComparison {
    struct Row: Identifiable {
        enum ID: Hashable { case claude(String), chatGPT(AccountUsageSnapshot.Source), gemini(Int) }
        let id: ID
        let name: String
        var subtitle: String = ""
        var active = false
        var lines: [UsageGaugeLine] = []
        var warning: String?
        var contact: String?
        var details: [String] = []
        var resets: ExtraResetSummary?
        var updatedAt: Date?
        var showsResetCount: Bool {
            if case .chatGPT = id { return true }
            return resets != nil
        }

        /// Unbekannte Zeiträume und zusätzliche Modellgrenzen nicht abschneiden.
        func split(columns: [String]) -> (cells: [UsageGaugeLine], extra: [UsageGaugeLine]) {
            var other = lines
            let cells = columns.map { label -> UsageGaugeLine in
                guard let i = other.firstIndex(where: { $0.label == label }) else {
                    return UsageGaugeLine(label: label, percent: nil, resetsAt: nil)
                }
                return other.remove(at: i)
            }
            return (cells, other)
        }
    }

    struct Group: Identifiable {
        var title: String
        var rows: [Row]
        var message: String?
        var id: String { title }
        var columns: [String] {
            let labels = rows.flatMap { $0.lines.map(\.label) }
            let priority = [String(localized: "5 hours"), String(localized: "Week")]
            var ordered = priority.filter(labels.contains)
            for label in labels where !ordered.contains(label) && ordered.count < 3 { ordered.append(label) }
            return ordered
        }
    }

    let groups: [Group]
    let loginWarnings: Int
    let now: Date

    init(snapshot: AccountUsageSnapshot, expiries: [String: ClaudeLoginExpiry], now: Date) {
        self.now = now
        let loading = String(localized: "Loading limits…")
        let empty = String(localized: "No data")
        let five = String(localized: "5 hours"), week = String(localized: "Week")
        func age(_ date: Date) -> String {
            let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
            if minutes < 60 { return String(localized: "\(minutes) min old") }
            return String(localized: "\(minutes / 60) h old")
        }
        var attention = Set(expiries.filter { $0.value.urgency(now: now) >= .soon }.keys)
        let claude = snapshot.claude.map { profile -> Row in
            let expiry = expiries[profile.name]
            let expired = expiry?.urgency(now: now) == .ended
            var row = Row(id: .claude(profile.name), name: profile.name, subtitle: profile.planDisplayName ?? "",
                          active: profile.name == snapshot.activeClaude)
            row.contact = profile.emailAddress
            if let expiry, expiry.urgency(now: now) >= .soon {
                row.warning = expiry.summary(now: now)
                row.details.append(expiry.summary(now: now))
            }
            guard let usage = snapshot.claudeUsage[profile.name] else {
                row.subtitle = snapshot.isLoading ? loading : empty
                return row
            }
            let stale = !usage.isLive || usage.liveFetchProblem != nil || expired
            row.updatedAt = usage.fetchedAt
            row.resets = ExtraResetSummary(usage, now: now, expired: expired)
            row.lines = [UsageGaugeLine(label: five, percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt, stale: stale),
                         UsageGaugeLine(label: week, percent: usage.sevenDayPercent, resetsAt: usage.sevenDayResetsAt, stale: stale)]
            if usage.modelWeeklyPercent != nil || usage.modelWeeklyLabel != nil || usage.modelWeeklyResetsAt != nil {
                let model = usage.modelWeeklyLabel ?? String(localized: "Model")
                let older = usage.modelWeeklyFetchedAt.flatMap { usage.fetchedAt.timeIntervalSince($0) >= 60 ? $0 : nil }
                row.lines.append(UsageGaugeLine(label: model + " · " + week, percent: usage.modelWeeklyPercent,
                                                resetsAt: usage.modelWeeklyResetsAt, stale: stale || older != nil))
                if let older {
                    let message = model + " · " + age(older)
                    row.warning = row.warning ?? message
                    row.details.append(message)
                }
            }
            if !usage.isLive && usage.hasLimitData {
                let message = String(localized: "Cache · \(age(usage.fetchedAt))")
                row.warning = message
                row.details.append(message)
            } else if !usage.hasLimitData { row.subtitle = empty }
            if let issue = usage.liveFetchProblem {
                if issue.invalidatesAccountState {
                    attention.insert(profile.name)
                    row.warning = String(localized: "Sign-in required")
                } else { row.warning = row.warning ?? issue.displayText }
                row.details.append(issue.displayText)
            }
            if row.warning != nil, let plan = profile.planDisplayName { row.details.insert(plan, at: 0) }
            if row.resets == nil && !expired && usage.liveFetchProblem?.invalidatesAccountState != true && usage.limitResets == nil {
                row.details.append(String(localized: "Extra resets: no current data"))
            }
            return row
        }
        loginWarnings = attention.count
        var result = [Group(title: "Claude", rows: claude, message: claude.isEmpty ? String(localized: "No account signed in") : nil)]
        let cli = String(localized: "Codex CLI / dictation")
        let accounts = snapshot.chatGPTAccounts.map { account -> Row in
            let usage = account.usage
            let profiles = account.profiles
            let active = profiles.contains { $0.name == snapshot.activeGPT }
            let primary = profiles.first { $0.name == snapshot.activeGPT } ?? profiles.first
            let plan = GPTAccountProfiles.planDisplayName(usage?.planType) ?? primary?.planDisplayName
            let name = primary?.name ?? usage?.emailAddress ?? String(localized: "Codex CLI")
            var row = Row(id: .chatGPT(account.id), name: name, subtitle: plan ?? "", active: active)
            row.contact = usage?.emailAddress ?? primary?.emailAddress
            if profiles.count > 1 {
                let joined = profiles.map(\.name).joined(separator: ", ")
                row.details.append(String(localized: "Shared profiles: \(joined)"))
            }
            if account.includesCLI && account.id != .cli {
                row.subtitle = String(localized: "Codex · Dictation")
                row.details.append(String(localized: "Also used by Codex CLI / dictation"))
                if let plan { row.details.append(plan) }
            }
            guard let usage else {
                if snapshot.pending.contains(account.id) { row.subtitle = loading }
                else {
                    let issue = account.id == .cli ? String(localized: "No data — Codex is not signed in or no session has run yet.") : AccountLimitsStore.Problem.gptFetchFailedText(hasNumbers: false)
                    row.warning = empty
                    row.details.append(issue)
                }
                return row
            }
            if let count = usage.verifiedResetCount, profiles.allSatisfy(usage.matches), let date = usage.capturedAt {
                row.resets = ExtraResetSummary(gptCount: count, asOf: (0..<60).contains(now.timeIntervalSince(date)) ? nil : date)
            } else {
                row.details.append(String(localized: "Extra resets: no current data"))
            }
            row.updatedAt = usage.capturedAt
            row.lines = [usage.primary, usage.secondary].compactMap { $0 }.map { UsageGaugeLine(window: $0, stale: !usage.isLive) }
            row.lines += usage.scopedLimits.map { UsageGaugeLine(window: $0.window, model: $0.name, stale: !usage.isLive) }
            if !usage.isLive {
                let message = usage.capturedAt.map { String(localized: "Snapshot of the last Codex session · \(age($0))") }
                    ?? String(localized: "Last Codex session · age unknown")
                row.warning = usage.capturedAt.map { String(localized: "Cache · \(age($0))") } ?? message
                row.details.append(message)
            }
            if usage.isLimitReached {
                let message = String(localized: "Blocked — quota exhausted")
                row.warning = String(localized: "Quota exhausted")
                row.details.append(message)
            }
            return row
        }
        if snapshot.backendEnabled {
            let rows = accounts.filter { $0.id != .chatGPT(.cli) }
            result.append(Group(title: String(localized: "GPT Backend"), rows: rows,
                                message: rows.isEmpty ? String(localized: "No GPT account signed in — Settings → GPT Backend.") : nil))
        }
        if let separate = accounts.first(where: { $0.id == .chatGPT(.cli) }) {
            result.append(Group(title: cli, rows: [separate]))
        }
        if let state = snapshot.gemini {
            var rows: [Row] = []
            var message: String?
            if let usage = state.usage {
                if state.problem != nil {
                    let timestamp = UsageResetDateFormat.past(usage.fetchedAt, now: now)
                    message = String(localized: "Refresh failed — last known limits from \(timestamp)")
                }
                for (index, group) in usage.groups.enumerated() {
                    var row = Row(id: .gemini(index), name: group.name, subtitle: state.email ?? "")
                    row.contact = state.email
                    row.updatedAt = usage.fetchedAt
                    row.lines = group.orderedBuckets.map { UsageGaugeLine(label: $0.period, percent: $0.usedPercent,
                                                                         resetsAt: $0.resetsAt, stale: state.problem != nil) }
                    rows.append(row)
                }
            } else { message = state.problem?.displayText ?? loading }
            result.append(Group(title: String(localized: "Gemini · Antigravity"), rows: rows, message: message))
        }
        groups = result
    }
}
