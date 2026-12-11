import SwiftUI

struct SidebarUsageButton: View {
    @State private var isPresented = false
    @AppStorage(PreferenceKeys.claudeLoginExpiryWarningEnabled) private var expiryWarningEnabled = true
    var attentionNames: () -> [String] = { ClaudeLoginExpiryStore.shared.attentionNames }

    var body: some View {
        let names = expiryWarningEnabled ? attentionNames() : []
        let help = names.isEmpty ? String(localized: "Account limits")
            : String(localized: "Account limits — login needs renewal: \(names.joined(separator: ", "))")
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                Text("Limits")
            }
            .font(.system(size: 12, weight: .medium))
            .fixedSize()
            .foregroundStyle(AppTheme.textPrimary)
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(isPresented ? AppTheme.accentTint : AppTheme.selection, in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                if !names.isEmpty {
                    Circle().fill(AppTheme.statusAwaiting).frame(width: 6, height: 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            AccountUsagePopover()
        }
    }
}

private struct AccountUsagePopover: View {
    private let overview = AccountUsageOverview.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AccountUsagePanel(snapshot: overview.snapshot, expiries: ClaudeLoginExpiryStore.shared.entries,
                          refresh: { Task { await overview.load(renewExpired: true) } },
                          showAccounts: { WindowRequestCenter.shared.request(.settingsClaudeAccounts) })
            .onExitCommand { dismiss() }
            .onAppear { Task { await overview.load(renewExpired: false) } }
    }
}

/// Reine Ansicht: kein Abruf aus einer Kontenzeile oder aus einer Snapshot-Fixture.
struct AccountUsagePanel: View {
    let snapshot: AccountUsageSnapshot
    var expiries: [String: ClaudeLoginExpiry] = [:]
    let refresh: () -> Void
    let showAccounts: () -> Void
    @State private var contentHeight: CGFloat = 454

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                HStack {
                    Text("Account limits")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if snapshot.isLoading {
                        Text("Loading limits…").foregroundStyle(AppTheme.textSecondary)
                    }
                    Button(action: refresh) {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(snapshot.isLoading)
                    .accessibilityLabel(Text("Refresh limits"))
                    .help("Live refresh — renews expired tokens via Claude CLI ping")
                }
                HStack(spacing: 8) {
                    Text("Period")
                    Spacer()
                    Text("Used").frame(width: UsageGaugeLine.valueWidth, alignment: .trailing)
                    Text("Resets").frame(width: UsageGaugeLine.resetWidth, alignment: .trailing)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 7)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    listContent
                        .id("account-list")
                        .overlayScrollers()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }) { contentHeight = $0 }
                }
                .frame(height: min(contentHeight, 454))
                .focusable()
                .onKeyPress(keys: [.home, .end]) { press in
                    proxy.scrollTo("account-list", anchor: press.key == .home ? .top : .bottom)
                    return .handled
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(AppTheme.textPrimary)
        .frame(width: 460)
    }

    var listContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Claude")
            if snapshot.claude.isEmpty {
                Text("No account signed in")
            }
            ForEach(snapshot.claude) { profile in
                claudeAccount(profile)
            }
            if expiries.values.contains(where: { $0.urgency(now: Date()) >= .soon }) {
                Button("Account settings…", action: showAccounts).buttonStyle(.link)
            }
            let accounts = snapshot.chatGPTAccounts
            if snapshot.backendEnabled {
                Divider()
                heading("GPT Backend")
                if snapshot.gpt.isEmpty {
                    Text("No GPT account signed in — Settings → GPT Backend.")
                }
            }
            ForEach(accounts) { account in
                if account.id == .cli {
                    Divider()
                    heading("Codex CLI / dictation")
                }
                chatGPTAccount(account)
            }
            if let gemini = snapshot.gemini {
                Divider()
                geminiSection(gemini)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
    }

    private func accountHeader(name: String?, active: Bool, plan: String?, email: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let name { Text(verbatim: name).fontWeight(.semibold) }
            if active {
                Label("Active", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon).fontWeight(.medium).fixedSize()
            }
            if let plan { Text(verbatim: plan).foregroundStyle(AppTheme.textSecondary) }
            Spacer(minLength: 0)
            if let email { Text(verbatim: email).foregroundStyle(AppTheme.textSecondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func claudeAccount(_ profile: ClaudeAccountProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            accountHeader(name: profile.name, active: profile.name == snapshot.activeClaude,
                          plan: profile.planDisplayName, email: profile.emailAddress)
            if let usage = snapshot.claudeUsage[profile.name] {
                if usage.hasLimitData {
                    UsageGaugeLine(label: String(localized: "5 hours"), percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt)
                    UsageGaugeLine(label: String(localized: "Week"), percent: usage.sevenDayPercent, resetsAt: usage.sevenDayResetsAt)
                    if usage.modelWeeklyPercent != nil || usage.modelWeeklyLabel != nil {
                        let model = usage.modelWeeklyLabel ?? String(localized: "Model")
                        UsageGaugeLine(label: model + " · " + String(localized: "Week"),
                                       percent: usage.modelWeeklyPercent, resetsAt: usage.modelWeeklyResetsAt)
                        if let date = usage.modelWeeklyFetchedAt, usage.fetchedAt.timeIntervalSince(date) >= 60 {
                            Text(verbatim: model + " · " + age(date)).foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    if !usage.isLive {
                        Text("Cache · \(age(usage.fetchedAt))").foregroundStyle(AppTheme.textSecondary)
                    }
                } else if usage.liveFetchProblem == nil {
                    Text("No data")
                }
                if let problem = usage.liveFetchProblem { warning(problem.displayText) }
            } else {
                if snapshot.isLoading { Text("Loading limits…") } else { Text("No data") }
            }
            if let expiry = expiries[profile.name], expiry.urgency(now: Date()) >= .soon {
                warning(expiry.summary(now: Date()))
            }
        }
    }

    private func chatGPTAccount(_ account: AccountUsageSnapshot.ChatGPTAccount) -> some View {
        let usage = account.usage
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(account.profiles) { profile in
                accountHeader(name: profile.name, active: profile.name == snapshot.activeGPT,
                              plan: GPTAccountProfiles.planDisplayName(usage?.planType) ?? profile.planDisplayName,
                              email: usage?.emailAddress ?? profile.emailAddress)
            }
            if account.id == .cli, let usage, usage.planType != nil || usage.emailAddress != nil {
                accountHeader(name: nil, active: false, plan: GPTAccountProfiles.planDisplayName(usage.planType),
                              email: usage.emailAddress)
            }
            if let usage {
                let windows = [usage.primary, usage.secondary].compactMap { $0 }
                ForEach(windows.indices, id: \.self) { i in
                    UsageGaugeLine(window: windows[i])
                }
                ForEach(usage.scopedLimits.indices, id: \.self) { i in
                    let scoped = usage.scopedLimits[i]
                    UsageGaugeLine(window: scoped.window, model: scoped.name)
                }
                if usage.isLimitReached { warning(String(localized: "Blocked — quota exhausted")) }
                if !usage.isLive {
                    if let date = usage.capturedAt {
                        Text("Snapshot of the last Codex session · \(age(date))")
                    } else {
                        Text("Last Codex session · age unknown")
                    }
                }
                if account.includesCLI && account.id != .cli {
                    Text("Also used by Codex CLI / dictation").fontWeight(.medium)
                }
            } else if snapshot.pending.contains(account.id) {
                Text("Loading limits…")
            } else if account.id == .cli {
                Text("No data — Codex is not signed in or no session has run yet.")
            } else {
                warning(AccountLimitsStore.Problem.gptFetchFailedText(hasNumbers: false))
            }
        }
    }

    private func geminiSection(_ state: GeminiUsageState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                heading("Gemini · Antigravity")
                if let email = state.email { Text(verbatim: email).foregroundStyle(AppTheme.textSecondary) }
                if let problem = state.problem {
                    if let usage = state.usage {
                        let timestamp = UsageResetDateFormat.past(usage.fetchedAt)
                        warning(String(localized: "Refresh failed — last known limits from \(timestamp)"))
                    } else {
                        warning(problem.displayText)
                    }
                } else if state.usage == nil {
                    Text("Loading limits…")
                }
            }
            if let usage = state.usage {
                ForEach(usage.groups.indices, id: \.self) { index in
                    let group = usage.groups[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: group.name).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                        let buckets = group.orderedBuckets
                        ForEach(buckets.indices, id: \.self) { i in
                            let bucket = buckets[i]
                            UsageGaugeLine(label: bucket.period, percent: bucket.usedPercent, resetsAt: bucket.resetsAt)
                        }
                    }
                }
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label { Text(verbatim: text) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.statusAwaiting)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func age(_ date: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
        if minutes < 60 { return String(localized: "\(minutes) min old") }
        return String(localized: "\(minutes / 60) h old")
    }
}

struct UsageGaugeLine: View {
    let label: String
    let percent: Double?
    let resetsAt: Date?
    static let valueWidth: CGFloat = 66
    static let resetWidth: CGFloat = 108

    init(label: String, percent: Double?, resetsAt: Date?) {
        self.label = label
        self.percent = percent.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.resetsAt = resetsAt
    }

    init(window: CodexUsage.Window, model: String? = nil) {
        let period: String
        switch window.windowMinutes {
        case 300: period = String(localized: "5 hours")
        case 10080: period = String(localized: "Week")
        case let minutes where minutes.isMultiple(of: 60): period = String(localized: "\(minutes / 60) h")
        default: period = String(localized: "\(window.windowMinutes) min")
        }
        self.init(label: (model.map { $0 + " · " } ?? "") + period,
                  percent: window.usedPercent, resetsAt: window.resetsAt)
    }

    private func color(_ value: Double) -> Color {
        if value >= 80 { return AppTheme.statusError }
        if value >= 50 { return AppTheme.statusAwaiting }
        return AppTheme.statusWorking
    }

    var valueText: String? {
        percent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) }
    }

    var spokenValue: String {
        let used = valueText ?? String(localized: "Unknown")
        let reset = resetsAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Unknown")
        return String(localized: "Used: \(used). Resets: \(reset).")
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: label).frame(width: 108, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(AppTheme.selectionStrong)
                if let percent, percent > 0 {
                    Capsule().fill(color(percent)).frame(width: geometry.size.width * min(percent, 100) / 100)
                }
            }
            .frame(height: 5)
            Text(verbatim: valueText ?? "—").fontWeight(.semibold)
                .frame(width: Self.valueWidth, alignment: .trailing)
            Text(verbatim: resetsAt.map { date in
                if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
                return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            } ?? "—")
                .frame(width: Self.resetWidth, alignment: .trailing)
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label + ". " + spokenValue))
        .accessibilityAddTraits(.isStaticText)
        .help(spokenValue)
    }
}
