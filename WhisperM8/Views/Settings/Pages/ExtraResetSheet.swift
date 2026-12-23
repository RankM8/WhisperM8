import SwiftUI

struct GPTResetLine: View {
    let usage: CodexUsage?
    let profile: GPTAccountProfile

    var body: some View {
        let count = usage.flatMap { $0.matches(profile) ? $0.verifiedResetCount : nil }
        let text = count.map { ExtraResetSummary(gptCount: $0, asOf: nil).countText }
        Label { Text(verbatim: text ?? String(localized: "Extra resets: no current data")) }
            icon: { Image(systemName: "ticket") }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ExtraResetButton: View {
    let profile: ExtraResetReview.Profile
    let update: (ExtraResetReview.Reading?) -> Void
    @State private var presented = false

    var body: some View {
        Button("Review extra reset…") { presented = true }
            .buttonStyle(.link).font(.system(size: 12))
            .accessibilityHint(Text(verbatim: profile.name))
            .sheet(isPresented: $presented) {
                ExtraResetSheet(profile: profile, update: update)
            }
    }
}

private struct ExtraResetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var review: ExtraResetReview
    let update: (ExtraResetReview.Reading?) -> Void

    @MainActor init(profile: ExtraResetReview.Profile, update: @escaping (ExtraResetReview.Reading?) -> Void) {
        _review = State(initialValue: ExtraResetReview(profile))
        self.update = update
    }

    var body: some View {
        ExtraResetPanel(profile: review.profile, reading: review.reading, stage: review.stage,
                        busy: review.busy, canContinue: review.canContinue,
                        cancel: { dismiss() }, unused: { review.didNotRedeem(); dismiss() },
                        check: { confirm in Task { await check(confirm) } })
            .task { await check(false) }
            .onDisappear { review.close() }
            .interactiveDismissDisabled(review.busy)
            .onExitCommand { if !review.busy { dismiss() } }
    }

    @MainActor private func check(_ confirm: Bool) async {
        await review.check(confirm: confirm) { reading in
            update(reading)
            AccountUsageOverview.shared.receiveReview(reading, for: review.profile)
        }
    }
}

/// Reine Ansicht für Vorschau, manuelle Einlösung und Nachkontrolle.
struct ExtraResetPanel: View {
    let profile: ExtraResetReview.Profile
    let reading: ExtraResetReview.Reading?
    let stage: ExtraResetReview.Stage
    let busy: Bool
    let canContinue: Bool
    let cancel: () -> Void
    let unused: () -> Void
    let check: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Review extra reset").font(.title3.bold())
                Spacer()
                if let date = reading?.date {
                    let time = date.formatted(date: .omitted, time: .standard)
                    Text("Checked at \(time)").font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: (profile.isGPT ? "ChatGPT" : "Claude") + " · " + profile.name).fontWeight(.semibold)
                Text(verbatim: profile.email.isEmpty ? String(localized: "Unknown") : profile.email)
                if let workspace = profile.workspace { Text("Workspace: \(workspace)").foregroundStyle(.secondary) }
            }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if stage == .changed {
                        Text("The limits or resets changed. Review the new values before continuing.").bold()
                    }
                    if stage == .uncertain {
                        Text("Redemption not confirmed. Do not try again. Check the provider’s history and refresh the limits.").bold()
                    }
                    if stage == .fewer {
                        Text("Fewer resets remain. Only the provider can confirm whether one was used or expired. Do not repeat the action.").bold()
                    }
                    if stage == .guide { instructions }
                    if stage == .preview || stage == .changed { reason }
                    if let reading, let date = reading.date {
                        facts(reading, now: date)
                        Text("Automatic resets happen on schedule. Extra resets are separate from paid credits. Do not buy credits or enable paid usage.")
                            .foregroundStyle(.secondary)
                    }
                    if stage == .occupied {
                        Text("Another window is already reviewing a reset. Close that review first.")
                    } else if stage == .unavailable {
                        Text("Cannot verify this profile or load current limits. No reset was requested. Check the account in Settings.")
                    }
                    if busy { Text("Checking this account…").foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }.id(stage).focusEffectDisabled()
            Divider()
            HStack {
                Button(action: cancel) {
                    if stage == .fewer || stage == .uncertain || stage == .guide { Text("Close") }
                    else { Text("Cancel") }
                }
                .keyboardShortcut(.defaultAction)
                Spacer()
                if stage == .guide {
                    Button("I did not redeem", action: unused)
                }
                if canContinue {
                    Button("Recheck and show steps") { check(true) }
                } else if stage != .occupied && stage != .fewer {
                    Button("Check limits again") { check(false) }
                }
            }.disabled(busy)
        }
        .padding(20).frame(width: 530, height: stage == .occupied || stage == .unavailable || (stage == .uncertain && reading == nil) ? 335 : 534)
        .background(AppTheme.panel)
    }

    private func facts(_ reading: ExtraResetReview.Reading, now: Date) -> some View {
        let lines = reading.windows
        let summary = reading.summary(now: now)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Usage")
                Spacer()
                Label("Automatic reset", systemImage: "arrow.clockwise")
            }.font(.callout).foregroundStyle(.secondary)
            if lines.isEmpty { Text("Unknown").foregroundStyle(.secondary) }
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: line.label)
                    Text(verbatim: line.valueText ?? String(localized: "Unknown")).fontWeight(.medium)
                    Spacer(minLength: 8)
                    Text(verbatim: line.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown"))
                }.monospacedDigit().accessibilityElement(children: .combine)
            }
            Divider().padding(.vertical, 3)
            Label { Text(verbatim: summary?.countText ?? String(localized: "Extra resets: no current data")) }
                icon: { Image(systemName: "ticket") }.fontWeight(.semibold)
            if let summary {
                ForEach(summary.items) { item in
                    let grant = item.grant
                    let expiry = grant.endsAt?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "\(grant.resetsLeft) × " + ClaudeLimitResetsText.kindName(grant.kind) + " · " + item.state)
                        Text("Expires: \(expiry)").foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
                if summary.isGPT && summary.total > 0 {
                    Text("Expiry and affected limits are not in the count. Verify both in Codex before confirming.")
                }
            }
        }
    }

    @ViewBuilder private var reason: some View {
        if profile.isGPT {
            Text("Direct redemption is off: Codex may use a different login. Check /usage only in the matching ChatGPT account and workspace.")
        } else {
            Text("Direct redemption is off: the usage report does not verify the signed-in account. Check /limit-reset in Claude Code or Settings → Usage on claude.ai.")
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Confirm only with the provider").fontWeight(.semibold)
            if profile.isGPT {
                Text("In Codex, compare /status with the email and workspace above. If both match, open /usage → Redeem reset.")
            } else {
                Text("In Claude Code, compare /status with the email and organization above. If both match, open /limit-reset.")
            }
            Text("Check the count, expiry, effect and every usage window there. If anything differs or is unclear, cancel. Otherwise confirm exactly one reset there, then check the limits here. Never retry an uncertain result.")
        }.padding(12).background(AppTheme.selection, in: RoundedRectangle(cornerRadius: 8))
    }
}
