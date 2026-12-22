import AppKit
import SwiftUI

// MARK: - Auswahl „Ansichten“ (WM8-168)

/// Alle Ansichten des Workspaces unter dem Knopf „Ansichten“: Suchfeld,
/// Abschnitte (Reiter, Team, Persönlich, Workspace, andere Teams) und je Zeile
/// eine Stecknadel zum Anheften. ↑ ↓ wählen, Return zeigt, Esc leert erst die
/// Suche und schließt dann. Der Controller führt die Markierung über
/// `morePickerIndex`; dann bekommt das Suchfeld keinen Fokus.
///
/// Steht nur, solange sie offen ist. Kein `.contextMenu`, kein Hover: Stecknadel
/// und Markierung sind immer sichtbar.
struct TicketViewPicker: View {
    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 28
    static let headerHeight: CGFloat = 24
    static let maxListHeight: CGFloat = 360

    let model: TicketBoardViewModel

    var body: some View {
        let sections = model.viewPickerSections
        let marked = model.viewPickerMarked
        let starts = Self.startIndices(sections)
        let rows = TicketViewShelf.rows(sections)
        let markedID = rows.indices.contains(marked) ? rows[marked].id : nil
        VStack(alignment: .leading, spacing: 0) {
            TicketViewSearchField(
                text: model.viewPickerQuery,
                takesFocus: model.morePickerIndex == nil,
                onChange: { model.setViewPickerQuery($0) },
                onMove: { model.moveViewPickerMark($0) },
                onSubmit: { _ = model.chooseMarkedView() },
                onCancel: { model.cancelViewPicker() })
                .frame(height: 24)
                .padding(8)
            Rectangle().fill(AgentTheme.border).frame(height: 1)
            if sections.isEmpty {
                Text("No view matches “\(model.viewPickerQuery)”.")
                    .font(.system(size: 12))
                    .foregroundStyle(AgentTheme.textSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(sections.enumerated()), id: \.element.id) { number, section in
                                TicketViewPickerSectionHeader(kind: section.kind, count: section.views.count)
                                ForEach(Array(section.views.enumerated()), id: \.element.id) { offset, view in
                                    let index = starts[number] + offset
                                    TicketViewPickerRow(
                                        view: view,
                                        isActive: view.id == model.activeViewID,
                                        isMarked: index == marked,
                                        isTab: section.kind == .tabs || model.isTab(view),
                                        isDefault: view.id == model.catalog.defaultID,
                                        showsTeam: view.teamKey != nil && view.teamKey != model.boardTeam,
                                        choose: { model.chooseMoreViewByMouse(view.id) },
                                        togglePin: { model.togglePin(view.id) })
                                    // Dieselbe Position kann nach dem Filtern eine ganz andere Ansicht sein.
                                    .id(view.id)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(height: Self.listHeight(sections))
                    .onChange(of: markedID) { _, id in if let id { reader.scrollTo(id) } }
                    .onChange(of: marked) { _, _ in if let markedID { reader.scrollTo(markedID) } }
                    .onAppear { if let markedID { reader.scrollTo(markedID, anchor: .center) } }
                }
            }
            Rectangle().fill(AgentTheme.border).frame(height: 1)
            Text("↑ ↓ choose · Return shows · Esc closes")
                .font(.system(size: 11))
                .foregroundStyle(AgentTheme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
        }
        .frame(width: Self.width)
        .background(AgentTheme.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AgentTheme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Views"))
    }

    /// Erste Zeilennummer je Abschnitt, wie ▲ ▼ zählen.
    static func startIndices(_ sections: [TicketViewPickerSection]) -> [Int] {
        var result: [Int] = []
        var next = 0
        for section in sections {
            result.append(next)
            next += section.views.count
        }
        return result
    }

    /// So hoch wie der Inhalt, höchstens `maxListHeight`; dann scrollt die Liste.
    static func listHeight(_ sections: [TicketViewPickerSection]) -> CGFloat {
        let rows = CGFloat(sections.reduce(0) { $0 + $1.views.count })
        return min(rows * rowHeight + CGFloat(sections.count) * headerHeight + 8, maxListHeight)
    }
}

struct TicketViewPickerSectionHeader: View {
    let kind: TicketViewPickerSection.Kind
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            title
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AgentTheme.textSecondary)
            Text(verbatim: "\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(AgentTheme.textSecondary.opacity(0.8))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
        .frame(height: TicketViewPicker.headerHeight, alignment: .bottom)
        .accessibilityAddTraits(.isHeader)
    }

    private var title: Text {
        switch kind {
        case .tabs: return Text("As tabs")
        case .team(let team): return Text("Team \(team)")
        case .personal: return Text("Personal")
        case .workspace: return Text("Whole workspace")
        case .otherTeams: return Text("Other teams")
        }
    }
}

/// Eine Ansicht: Haken an der gezeigten, Stern für Favoriten in Linear, Team,
/// wenn es nicht das des Boards ist, rechts die Stecknadel.
struct TicketViewPickerRow: View {
    let view: TicketView
    let isActive: Bool
    let isMarked: Bool
    let isTab: Bool
    let isDefault: Bool
    let showsTeam: Bool
    let choose: () -> Void
    let togglePin: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: choose) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AgentTheme.accent)
                        .opacity(isActive ? 1 : 0)
                        .frame(width: 12)
                    Text(verbatim: view.name)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(AgentTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if view.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(AgentTheme.statusAwaiting)
                            .help(Text("Favorite in Linear"))
                    }
                    Spacer(minLength: 4)
                    if showsTeam, let team = view.teamKey {
                        Text(verbatim: team)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(AgentTheme.textSecondary)
                            .padding(.horizontal, 5)
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(AgentTheme.border, lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: view.name))
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
            TicketViewPinButton(isPinned: isTab, isDisabled: isDefault, toggle: togglePin)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: TicketViewPicker.rowHeight)
        .background {
            if isMarked {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AgentTheme.accent.opacity(0.14))
            }
        }
        .overlay {
            if isMarked {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(AgentTheme.accent, lineWidth: 1.5)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Suchfeld

/// `NSSearchField`, damit ↑ ↓, Return und Esc beim Tippen bei der Auswahl
/// ankommen: Das Board lässt Tasten in bearbeitbaren Feldern in Ruhe
/// (`TicketBoardKeyRouting`), die Befehle des Feldes landen hier im Delegate.
struct TicketViewSearchField: NSViewRepresentable {
    var text: String
    /// Beim Erscheinen den Fokus nehmen (nicht, wenn der Controller führt).
    var takesFocus: Bool
    var onChange: (String) -> Void
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "Search views")
        field.delegate = context.coordinator
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel(String(localized: "Search views"))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        guard takesFocus, !context.coordinator.didFocus else { return }
        context.coordinator.didFocus = true
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: TicketViewSearchField
        var didFocus = false

        init(_ parent: TicketViewSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
