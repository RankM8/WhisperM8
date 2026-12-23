import SwiftUI

/// Limit-Spalte einer Konto-Zeile in Einstellungen → Claude-Konten: drei
/// ausgerichtete Balken (5h-Fenster, Woche, modellbezogenes Wochen-Limit) mit
/// farbigem Prozentwert und Reset-Zeit, darunter die kostenlosen
/// Limit-Zurücksetzungen. Feste Spaltenbreiten, damit die Balken über alle
/// Konten eine vergleichbare Spalte bilden. Dauerhaft sichtbar (kein Hover);
/// Cache-Stände sind als solche markiert.
///
/// Reine Ansicht ohne Keychain- oder Datei-Zugriff, damit die Snapshot-Galerie
/// sie mit festen Werten rendern kann.
struct ClaudeAccountUsageColumn: View {
    let usage: ClaudeAccountUsage?
    let isLoading: Bool
    var now: Date = Date()

    var body: some View {
        if let usage {
            VStack(alignment: .leading, spacing: 5) {
                if usage.hasLimitData {
                    limitGauge(label: "5h", percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt)
                    limitGauge(label: "wk", percent: usage.sevenDayPercent, resetsAt: usage.sevenDayResetsAt)
                    if let modelPercent = usage.modelWeeklyPercent {
                        limitGauge(
                            label: usage.modelWeeklyLabel ?? "model",
                            percent: modelPercent,
                            resetsAt: usage.modelWeeklyResetsAt
                        )
                    }
                }
                if !usage.isLive, usage.hasLimitData {
                    Text(settingsLocalized: cacheAgeText(usage.fetchedAt))
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(AppTheme.textTertiary)
                    // Das Modell-Limit frischt die Statuszeile nicht auf.
                    if usage.modelWeeklyPercent != nil, let modelDate = usage.modelWeeklyFetchedAt,
                       usage.fetchedAt.timeIntervalSince(modelDate) >= 60 {
                        Text(verbatim: (usage.modelWeeklyLabel ?? "model") + " · " + cacheAgeText(modelDate))
                            .font(.system(size: 9.5, weight: .regular))
                            .foregroundStyle(AppTheme.textTertiary)
                    }
                }
                // Ohne gültigen Login keine alten Zurücksetzungen zeigen.
                if let resets = usage.limitResets, resets.eligible, resets.countReliable, usage.liveFetchProblem?.invalidatesAccountState != true {
                    limitResetsBlock(resets, olderStateAt: usage.limitResetsFetchedAt)
                } else {
                    Text("Extra resets: no current data").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let problem = usage.liveFetchProblem {
                    Text(settingsLocalized: AgentChatsClaudeAccountsTab.problemText(problem))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(AppTheme.statusAwaiting)
                }
            }
        } else if isLoading {
            Text("loading…")
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    // MARK: - Limit-Zurücksetzungen

    /// Kopfzeile mit Anzahl und frühestem Ablauf, darunter je Eintrag Art,
    /// Ablauf und ob er gerade nutzbar ist. Ohne Zurücksetzungen ein kurzer
    /// Hinweis, nie eine leere Kachel. Nur Anzeige — eingelöst wird auf
    /// claude.ai oder in Claude Code selbst.
    @ViewBuilder
    private func limitResetsBlock(_ resets: ClaudeLimitResets, olderStateAt: Date?) -> some View {
        if let summary = ClaudeLimitResetsText.summary(resets, now: now) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.statusWorking)
                    Text(verbatim: summary)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(resets.activeGrants(at: now), id: \.id) { grant in
                    Text(verbatim: ClaudeLimitResetsText.grantLine(grant, now: now))
                        .font(.system(size: 11))
                        .foregroundStyle(grant.usableNow && !grant.paused ? AppTheme.textSecondary : AppTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                }
                if let olderStateAt {
                    Text(verbatim: ClaudeLimitResetsText.asOf(olderStateAt, now: now))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textTertiary)
                        .padding(.leading, 16)
                }
            }
            .padding(.top, 3)
        } else if let hint = ClaudeLimitResetsText.hint(resets, now: now) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: hint)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                // Auch ein Hinweis kann aus einem älteren Stand stammen.
                if let olderStateAt {
                    Text(verbatim: ClaudeLimitResetsText.asOf(olderStateAt, now: now))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textTertiary)
                }
            }
            .padding(.top, 3)
        }
    }

    // MARK: - Balken

    private func limitGauge(label: String, percent: Double?, resetsAt: Date?) -> some View {
        let color: Color = {
            guard let percent else { return AppTheme.textTertiary }
            if percent >= 80 { return AppTheme.statusError }
            if percent >= 50 { return AppTheme.statusAwaiting }
            return AppTheme.statusWorking
        }()

        return HStack(spacing: 7) {
            Text(settingsLocalized: label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(1)
                .frame(width: 34, alignment: .leading)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(AppTheme.textTertiary.opacity(0.18))
                    .frame(width: gaugeWidth, height: 5)
                if let percent {
                    Capsule()
                        .fill(color)
                        .frame(width: max(3, gaugeWidth * min(percent, 100) / 100), height: 5)
                }
            }

            Text(settingsLocalized: percent.map { "\(Int($0.rounded())) %" } ?? "—")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(percent != nil ? color : AppTheme.textTertiary)
                .frame(width: 38, alignment: .trailing)

            Text(settingsLocalized: resetText(resetsAt))
                .font(.system(size: 10, weight: .regular).monospacedDigit())
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 66, alignment: .leading)
        }
    }

    private var gaugeWidth: CGFloat { 72 }

    /// „→ 23:09" (5h-Fenster) bzw. „→ Sa 19:00" (Reset liegt > 24 h voraus).
    private func resetText(_ resetsAt: Date?) -> String {
        guard let resetsAt else { return "" }
        return "→ \(UsageResetDateFormat.short(resetsAt, now: now))"
    }

    private func cacheAgeText(_ fetchedAt: Date) -> String {
        let minutes = Int(now.timeIntervalSince(fetchedAt) / 60)
        return minutes < 1 ? String(localized: "cache") : String(localized: "cache · \(minutes) min old")
    }
}
