import SwiftUI

/// Gemeinsames Zeilenmaß für den Stapel. Trennlinien gehören zwischen zwei
/// Abschnitte, nie als Overlay in die Trefferfläche einer Überschrift.
struct RegieSectionHeader<Accessory: View>: View {
    let title: LocalizedStringKey
    let count: Int
    @Binding var collapsed: Bool
    let help: String
    var selection: String? = nil
    var failures: Int = 0
    var example = false
    var showZero = false
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { collapsed.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(AgentTheme.textTertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 12)
                    Text(title).font(.system(size: 12, weight: .medium)).fixedSize()
                    if count > 0 || showZero {
                        Text(verbatim: String(count)).font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(AgentTheme.textTertiary).fixedSize()
                    }
                    Spacer(minLength: 0)
                    if failures > 0 {
                        Text("\(failures) failed").foregroundStyle(AgentTheme.statusError).fixedSize()
                    } else if example {
                        Text("Examples").foregroundStyle(AgentTheme.textTertiary)
                    } else if collapsed, let selection {
                        Text(verbatim: selection).foregroundStyle(AgentTheme.accent).truncationMode(.tail)
                    }
                }
                .font(.system(size: 11)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                .contentShape(Rectangle())
            }.help(help)
            accessory
        }
        .buttonStyle(.plain)
        .foregroundStyle(AgentTheme.textSecondary)
        .padding(.horizontal, 11)
        .frame(height: 28)
    }
}

struct RegieSectionDivider: View {
    var body: some View {
        Rectangle().fill(AgentTheme.border).frame(height: 1)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}
