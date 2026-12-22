import SwiftUI

struct SidebarUsageButton: View {
    @State private var isPresented = false
    @State private var relocation: ChatRelocation.Inventory?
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
            AccountUsagePopover {
                isPresented = false
                DispatchQueue.main.async { relocation = .current() }
            }
        }
        .sheet(item: $relocation) { inventory in
            ChatRelocationSheet(inventory: inventory)
        }
    }
}

private struct AccountUsagePopover: View {
    let moveChats: () -> Void
    private let overview = AccountUsageOverview.shared
    @Environment(\.dismiss) private var dismiss
    private let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 800, height: 760)

    var body: some View {
        // Offenes Popover: Verfallszeiten nachführen, ohne die Anbieter erneut abzufragen.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            AccountUsagePanel(snapshot: overview.snapshot, expiries: ClaudeLoginExpiryStore.shared.entries,
                              available: available, now: context.date,
                              moveChats: AppPreferences.shared.isAccountBulkMoveEnabled ? moveChats : nil,
                              refresh: { Task { await overview.load(renewExpired: true) } },
                              showAccounts: { WindowRequestCenter.shared.request(.settingsClaudeAccounts) })
        }
        .onExitCommand { dismiss() }
        .onAppear { Task { await overview.load(renewExpired: false) } }
    }
}
