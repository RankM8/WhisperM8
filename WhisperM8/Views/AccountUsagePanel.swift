import SwiftUI

/// Nur der Listeninhalt scrollt. Die Werte kommen als gemeinsamer Stand aus
/// AccountUsageOverview; weder Umschalten noch Aufklappen löst einen Abruf aus.
struct AccountUsagePanel: View {
    typealias Row = AccountLimitComparison.Row
    let comparison: AccountLimitComparison
    let loading: Bool
    let available: CGSize
    let moveChats: (() -> Void)?
    let refresh: () -> Void
    let showAccounts: () -> Void
    @State private var expanded: Row.ID?
    @State private var remaining: Bool
    @State private var compact: Bool
    @State private var contentHeight: CGFloat = 586

    init(snapshot: AccountUsageSnapshot, expiries: [String: ClaudeLoginExpiry] = [:],
         available: CGSize = CGSize(width: 800, height: 820), compact: Bool = false,
         remaining: Bool = false, expanded: Row.ID? = nil, now: Date = Date(),
         moveChats: (() -> Void)? = nil, refresh: @escaping () -> Void, showAccounts: @escaping () -> Void) {
        self.comparison = AccountLimitComparison(snapshot: snapshot, expiries: expiries, now: now)
        self.loading = snapshot.isLoading
        self.available = available
        self.moveChats = moveChats
        self.refresh = refresh
        self.showAccounts = showAccounts
        _expanded = State(initialValue: expanded)
        _remaining = State(initialValue: remaining)
        _compact = State(initialValue: compact || available.width < 650)
    }

    private var inset: CGFloat { compact ? 12 : 16 }
    private var width: CGFloat { compact ? 460 : 612 }
    private var maxListHeight: CGFloat { min(compact ? 430 : 586, max(140, available.height - 170)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    AccountUsageList(comparison: comparison, compact: compact, remaining: remaining, expanded: expanded) {
                        expanded = expanded == $0 ? nil : $0
                    }
                        .id("account-list")
                        .overlayScrollers()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }) { contentHeight = $0 }
                }
                .frame(height: min(contentHeight, maxListHeight))
                .focusable()
                .focusEffectDisabled()
                .onKeyPress(keys: [.home, .end]) { press in
                    proxy.scrollTo("account-list", anchor: press.key == .home ? .top : .bottom)
                    return .handled
                }
                .onChange(of: expanded) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
            }
            Divider()
            footer
        }
        .onKeyPress(.escape) {
            guard expanded != nil else { return .ignored }
            expanded = nil
            return .handled
        }
        .font(.system(size: 12))
        .foregroundStyle(AppTheme.textPrimary)
        .frame(width: width)
        .background(AppTheme.panel)
    }

    private var toolbar: some View {
        HStack(spacing: 9) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 17)).foregroundStyle(AppTheme.accent).accessibilityHidden(true)
            Text("Account limits").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Picker("Limit display", selection: $remaining) {
                Text("Used").tag(false)
                Text("Remaining").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            if available.width >= 650 {
                Button { compact.toggle() } label: {
                    Image(systemName: compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }
                .accessibilityLabel(compact ? Text("Expand limits view") : Text("Compact limits view"))
                .help(compact ? Text("Expand limits view") : Text("Compact limits view"))
            }
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                    .frame(width: 24, height: 26).contentShape(Rectangle())
            }
            .disabled(loading)
            .accessibilityLabel(Text("Refresh limits"))
            .help("Live refresh — renews expired tokens via Claude CLI ping")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inset).padding(.vertical, compact ? 8 : 11)
        .background(AppTheme.header)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if comparison.loginWarnings > 0 {
                Button(action: showAccounts) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.statusAwaiting)
                    if comparison.loginWarnings == 1 { Text("1 login needs attention") }
                    else { Text("\(comparison.loginWarnings) logins need attention") }
                }.buttonStyle(.link).help("Review logins in account settings")
            } else {
                Button("Account settings…", action: showAccounts).buttonStyle(.link)
            }
            if let moveChats {
                Divider().frame(height: 13)
                Button("Move chats…", action: moveChats).buttonStyle(.link).fixedSize()
            }
            Spacer(minLength: 2)
            if loading { Text("Loading limits…") }
            else if let last = comparison.groups.flatMap(\.rows).compactMap(\.updatedAt).max() {
                let time = UsageResetDateFormat.past(last, now: comparison.now)
                Text("Latest data: \(time)")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(AppTheme.textSecondary)
        .frame(minHeight: 34).padding(.horizontal, inset).background(AppTheme.header)
    }

}

/// Dieselbe Liste wird auch ohne ScrollView für den Accessibility-Test gerendert.
struct AccountUsageList: View {
    typealias Row = AccountLimitComparison.Row
    typealias Group = AccountLimitComparison.Group
    let comparison: AccountLimitComparison
    let compact: Bool
    let remaining: Bool
    let expanded: Row.ID?
    let toggle: (Row.ID) -> Void
    private var inset: CGFloat { compact ? 12 : 16 }
    private var gap: CGFloat { compact ? 10 : 18 }
    private var nameWidth: CGFloat { compact ? 146 : 196 }

    var body: some View {
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(comparison.groups) { group in
                let columns = group.columns
                Section {
                    groupRows(group, columns: columns)
                } header: {
                    heading(group, columns: columns).background(AppTheme.panel)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func groupRows(_ group: Group, columns: [String]) -> some View {
        VStack(spacing: 0) {
            if let message = group.message {
                Text(verbatim: message).font(.system(size: 12)).foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inset).padding(.vertical, 8)
            }
            ForEach(group.rows) { row in
                rowView(row, columns: columns).id(row.id)
            }
        }
    }

    private func heading(_ group: Group, columns: [String]) -> some View {
        HStack(spacing: gap) {
            HStack(spacing: 6) {
                Text(verbatim: group.title).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                if group.rows.count > 1 { Text(verbatim: String(group.rows.count)) }
            }
            .frame(width: nameWidth, alignment: .leading)
            ForEach(columns, id: \.self) { name in
                HStack(spacing: gap) {
                    Text(verbatim: name).lineLimit(2).multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing).help(name)
                    if columns.count == 1 {
                        Text("Resets").frame(width: compact ? 97 : 115, alignment: .trailing)
                    }
                }.frame(maxWidth: .infinity)
            }
            if columns.isEmpty { Spacer() }
        }
        .font(.system(size: compact ? 11 : 12, weight: .medium))
        .foregroundStyle(AppTheme.textSecondary)
        .padding(.horizontal, inset).padding(.vertical, 4)
        .frame(minHeight: compact ? 27 : 29).background(AppTheme.selection)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func rowView(_ row: Row, columns: [String]) -> some View {
        let open = expanded == row.id
        let split = row.split(columns: columns)
        let summary = row.accessibleSummary(remaining: remaining, now: comparison.now)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle(row.id)
            } label: {
                HStack(spacing: gap) {
                    identity(row, open: open).frame(width: nameWidth, alignment: .leading)
                    ForEach(split.cells.indices, id: \.self) { index in
                        UsageCell(line: split.cells[index], remaining: remaining,
                                  single: columns.count == 1, compact: compact, now: comparison.now)
                            .frame(maxWidth: .infinity)
                    }
                    if columns.isEmpty { Spacer() }
                }
                .frame(minHeight: compact ? 46 : 48)
                .padding(.horizontal, inset).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: summary))
            .accessibilityValue(open ? Text("Details shown") : Text("Details hidden"))
            .accessibilityHint(Text("Toggle account details"))
            .help(summary)
            if open {
                details(row, extra: split.extra)
                    .padding(.horizontal, inset).padding(.leading, 16).padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(open ? AppTheme.accentTint : Color.clear)
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, inset) }
    }

    private func identity(_ row: Row, open: Bool) -> some View {
        HStack(spacing: compact ? 4 : 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary).frame(width: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                HStack(spacing: 3) {
                    if row.active {
                        if !compact || row.warning != nil || row.resets == nil {
                            Image(systemName: "checkmark.circle").foregroundStyle(AppTheme.accent)
                        }
                        if row.warning == nil && (!compact || row.resets != nil) {
                            Text("Active").foregroundStyle(AppTheme.accent)
                        }
                    }
                    if let warning = row.warning {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(AppTheme.statusAwaiting)
                        Text(verbatim: warning)
                    } else if !row.subtitle.isEmpty {
                        if row.active && (!compact || row.resets != nil) { Text(verbatim: "·") }
                        Text(verbatim: row.subtitle)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.showsResetCount && row.resets == nil {
                Label { Text(verbatim: "—") } icon: { Image(systemName: "ticket") }
                    .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
            } else if let resets = row.resets {
                let ready = resets.usable > 0
                HStack(spacing: 3) {
                    if resets.isGPT || compact || resets.olderStateAt != nil || resets.total > 99 {
                        Image(systemName: resets.olderStateAt == nil ? "ticket" : "clock")
                        Text(verbatim: String(resets.total))
                    } else {
                        if ready { Image(systemName: "ticket") }
                        if resets.total == 1 { Text("1 reset") }
                        else { Text("\(resets.total) resets") }
                    }
                }
                .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .padding(.horizontal, 5).padding(.vertical, 2)
                .foregroundStyle(ready ? AppTheme.accent : AppTheme.textSecondary)
                .background(ready ? AppTheme.accentTint : AppTheme.selection, in: RoundedRectangle(cornerRadius: 5))
                .lineLimit(1).frame(maxWidth: compact ? 45 : 76, alignment: .trailing).layoutPriority(1)
            }
        }
    }

    private func details(_ row: Row, extra: [UsageGaugeLine]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: row.contact ?? row.name).fontWeight(.medium)
                Spacer(minLength: 8)
                Label("Automatic reset", systemImage: "arrow.clockwise").foregroundStyle(AppTheme.textSecondary)
            }
            if let contact = row.contact, contact != row.name, row.name.count > (compact ? 9 : 13) {
                Text(verbatim: row.name)
            }
            ForEach(row.details.indices, id: \.self) { index in
                Text(verbatim: row.details[index]).foregroundStyle(AppTheme.textSecondary)
            }
            if let resets = row.resets { resetDetails(resets) }
            ForEach(extra.indices, id: \.self) { i in
                Text(verbatim: extra[i].label + ": " + extra[i].spoken(remaining: remaining))
            }
        }
        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }

    private func resetDetails(_ resets: ExtraResetSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Image(systemName: "ticket").foregroundStyle(AppTheme.accent)
                Text(verbatim: resets.countText).fontWeight(.semibold)
                Spacer(minLength: 8)
                Text(verbatim: resets.availability(now: comparison.now)).foregroundStyle(AppTheme.textSecondary)
            }
            ForEach(resets.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(item.grant.resetsLeft) × " + ClaudeLimitResetsText.kindName(item.grant.kind))
                        .fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if item.usable { Image(systemName: "checkmark.circle").foregroundStyle(AppTheme.accent) }
                        Text(verbatim: item.state)
                    }
                    .foregroundStyle(item.usable ? AppTheme.textPrimary : AppTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let end = item.grant.endsAt {
                        let date = end.formatted(.dateTime.day().month(.abbreviated).hour().minute())
                        Text("until \(date)").foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private extension AccountLimitComparison.Row {
    func accessibleSummary(remaining: Bool, now: Date) -> String {
        var parts = [name]
        if active { parts.append(String(localized: "Active")) }
        parts += [subtitle, warning ?? ""]
        if let resets { parts += [resets.countText, resets.availability(now: now)] }
        else if showsResetCount { parts.append(String(localized: "Extra resets: no current data")) }
        parts += lines.map { $0.label + ". " + $0.spoken(remaining: remaining) }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

private struct UsageCell: View {
    let line: UsageGaugeLine
    let remaining: Bool
    let single: Bool
    let compact: Bool
    let now: Date

    private var color: Color {
        if line.stale { return AppTheme.textSecondary }
        let value = line.percent ?? 0
        if value >= 80 { return AppTheme.statusError }
        if value >= 50 { return AppTheme.statusAwaiting }
        return AppTheme.statusWorking
    }

    var body: some View {
        let layout = single ? AnyLayout(HStackLayout(spacing: compact ? 10 : 18)) : AnyLayout(VStackLayout(alignment: .trailing, spacing: 2))
        layout {
            HStack(spacing: compact ? 4 : 6) {
                if remaining && !line.stale && (line.percent ?? 0) >= 100 {
                    Spacer(minLength: 0)
                    Image(systemName: "exclamationmark.circle").foregroundStyle(AppTheme.statusError)
                } else if let value = line.value(remaining: remaining) {
                    GeometryReader { geo in
                        Capsule().fill(AppTheme.selectionStrong)
                        Capsule().fill(color).frame(width: geo.size.width * min(value, 100) / 100)
                    }.frame(height: 5)
                } else { Spacer(minLength: 0) }
                Text(verbatim: line.formatted(remaining: remaining) ?? "—")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(line.stale ? AppTheme.textSecondary : AppTheme.textPrimary)
                    .frame(minWidth: compact ? 38 : 43, alignment: .trailing)
            }
            if let date = line.resetsAt {
                let time = Calendar.current.isDate(date, inSameDayAs: now)
                    ? date.formatted(date: .omitted, time: .shortened)
                    : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
                HStack(spacing: 3) {
                    Image(systemName: line.stale ? "clock" : "arrow.clockwise").font(.system(size: 11))
                    Text(verbatim: time).font(.system(size: 11))
                }
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: single ? (compact ? 97 : 115) : nil, alignment: .trailing)
            } else if single || line.percent != nil {
                Text(verbatim: "—").font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                    .frame(width: single ? (compact ? 97 : 115) : nil, alignment: .trailing)
            }
        }
        .monospacedDigit().lineLimit(1)
        .help(line.label + ": " + line.spoken(remaining: remaining))
    }
}
