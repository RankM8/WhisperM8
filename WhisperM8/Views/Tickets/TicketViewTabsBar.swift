import SwiftUI

// MARK: - Reiter mit den Ansichten aus Linear (WM8-125, WM8-168)

/// Die Reiterzeile unter dem Kopf: Standard, Favoriten aus Linear und
/// angeheftete Ansichten, wie im Entwurf als Textreiter mit Unterstrich. Alle
/// übrigen Ansichten (auch Dutzende je Team) stehen in der Auswahl
/// „Ansichten“ am Ende der Zeile: durchsuchbar, gruppiert, mit Anheften. Was
/// bei schmaler Breite nicht in die Zeile passt, findet sich dort ebenfalls.
///
/// Kosten: liest Katalog, Reiter, gezeigte Ansicht und die gemessene Breite.
/// Ein Abruf der Tickets ändert keins davon; nur ein Reiterwechsel zeichnet
/// die Zeile neu.
struct TicketViewTabsBar: View {
    let model: TicketBoardViewModel

    var body: some View {
        let tabs = model.tabs
        let temporary = model.isActiveViewTemporary
        HStack(spacing: TicketViewTabs.spacing) {
            ForEach(tabs.shown) { view in
                TicketViewTabButton(name: view.name, isActive: view.id == model.activeViewID) {
                    model.selectView(view.id)
                }
                .ticketHeaderRing(.view(view.id), model: model)
                if temporary, view.id == model.activeViewID {
                    // Aus der Auswahl gezeigt: steht nur vorübergehend hier.
                    TicketViewPinButton(isPinned: false) { model.togglePin(view.id) }
                }
            }
            if model.hasViewPicker {
                TicketViewPickerButton(model: model, count: model.catalog.views.count)
                    .ticketHeaderRing(.moreViews, model: model)
                    .anchorPreference(key: TicketMorePickerAnchorKey.self, value: .bounds) { $0 }
                    .padding(.leading, 4)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(AgentTheme.border).frame(height: 1) }
        // Gemessen wird die ganze Zeile, nicht die Reiter: So ändert das
        // Verschieben in die Auswahl die Messung nicht (keine Schleife).
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { model.setTabsWidth($0) }
        .overlayPreferenceValue(TicketMorePickerAnchorKey.self) { anchor in
            GeometryReader { geometry in
                if model.isViewPickerOpen, let anchor {
                    let rect = geometry[anchor]
                    // Bündig unter dem Knopf, aber nie über den rechten Rand hinaus.
                    let x = min(rect.minX, max(0, geometry.size.width - TicketViewPicker.width))
                    TicketViewPicker(model: model)
                        .offset(x: x, y: rect.maxY + 4)
                }
            }
        }
        .zIndex(1)
    }
}

/// Ein Reiter wie im Entwurf: Text, die gezeigte Ansicht in der Akzentfarbe
/// mit Unterstrich.
struct TicketViewTabButton: View {
    let name: String
    let isActive: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Text(verbatim: name)
                .font(.system(size: TicketViewTabMetrics.fontSize, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? AgentTheme.accent : AgentTheme.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, TicketViewTabMetrics.horizontalPadding)
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) {
                    if isActive { Rectangle().fill(AgentTheme.accent).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
    }
}

/// Stecknadel: Ansicht als Reiter behalten oder aus der Zeile nehmen.
struct TicketViewPinButton: View {
    let isPinned: Bool
    var isDisabled = false
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isPinned ? AgentTheme.accent : AgentTheme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .help(help)
        .accessibilityLabel(help)
    }

    private var help: Text {
        if isDisabled { return Text("Default view, always a tab") }
        return isPinned ? Text("Remove from tabs") : Text("Pin as tab")
    }
}

/// „Ansichten 60 ▾“: öffnet die Auswahl mit allen Ansichten des Workspaces.
struct TicketViewPickerButton: View {
    let model: TicketBoardViewModel
    let count: Int

    var body: some View {
        let isOpen = model.isViewPickerOpen
        Button { model.toggleViewPicker() } label: {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 11, weight: .medium))
                Text("Views")
                    .font(.system(size: TicketViewTabMetrics.fontSize, weight: .medium))
                Text(verbatim: "\(count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(AgentTheme.textSecondary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(isOpen ? AgentTheme.accent : AgentTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isOpen ? AgentTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(AgentTheme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(Text("All views from Linear: search, pin as tab, show"))
        .accessibilityLabel(Text("Views, \(count)"))
    }
}

/// Unter den Reitern: was die Ansicht tut, ihre Zahl, ein Link nach Linear
/// und, falls nötig, der Hinweis auf eine Gruppierung, die WhisperM8 nicht kennt.
struct TicketViewInfoLine: View {
    let model: TicketBoardViewModel
    let load: TicketBoardLoad
    let openURL: (URL) -> Void

    var body: some View {
        let presentation = model.presentation
        HStack(spacing: 6) {
            if let view = model.activeView {
                Text(verbatim: TicketBoardText.viewSummary(view, count: presentation.visibleCount))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let url = view.url.flatMap(URL.init(string:)), url.scheme == "https" {
                    Button { openURL(url) } label: { Text("Open in Linear") }
                        .buttonStyle(.link)
                        .fixedSize()
                }
            } else {
                // Ohne gezeigte Ansicht (keine Favoriten, Fehler): alle offenen Tickets des Teams.
                Text("All open tickets · grouped by status · \(presentation.visibleCount) tickets")
                    .lineLimit(1)
            }
            if let problem = load.viewProblem {
                Text(verbatim: "· " + problem)
                    .foregroundStyle(AgentTheme.statusError)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .foregroundStyle(AgentTheme.textSecondary)
    }
}
