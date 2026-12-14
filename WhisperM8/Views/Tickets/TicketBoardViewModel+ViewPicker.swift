import Foundation

// MARK: - Auswahl „Ansichten“ und Anheften (WM8-168)

/// Alle Ansichten des Workspaces, durchsuchbar und gruppiert. Maus und
/// Tastatur öffnen sie über den Knopf „Ansichten“, der Controller über
/// denselben Knopf im Kopf (`morePickerIndex`). Nichts hier schreibt nach Linear.
extension TicketBoardViewModel {
    var viewPickerSections: [TicketViewPickerSection] {
        TicketViewShelf.sections(catalog, pins: viewPins, team: boardTeam, query: viewPickerQuery)
    }

    var viewPickerRows: [TicketView] { TicketViewShelf.rows(viewPickerSections) }

    /// Markierte Zeile: Führt der Controller, seine, sonst die von Maus und Tastatur.
    var viewPickerMarked: Int { morePickerIndex ?? viewPickerHighlight }

    /// Maus oder Tastatur öffnen; die Markierung steht auf der gezeigten Ansicht.
    func openViewPicker() {
        viewPickerQuery = ""
        viewPickerHighlight = viewPickerRows.firstIndex { $0.id == activeViewID } ?? 0
        isViewPickerOpen = true
    }

    /// Der Controller öffnet: Er führt die Markierung, bis die Maus eingreift.
    func openViewPickerByController() {
        viewPickerQuery = ""
        morePickerIndex = viewPickerRows.firstIndex { $0.id == activeViewID } ?? 0
        isViewPickerOpen = true
    }

    func toggleViewPicker() {
        if isViewPickerOpen { closeViewPicker() } else { openViewPicker() }
    }

    func closeViewPicker() {
        if isViewPickerOpen { isViewPickerOpen = false }
        if morePickerIndex != nil { morePickerIndex = nil }
        if !viewPickerQuery.isEmpty { viewPickerQuery = "" }
        if viewPickerHighlight != 0 { viewPickerHighlight = 0 }
    }

    /// Neuer Suchtext: Markierung auf den ersten Treffer.
    func setViewPickerQuery(_ query: String) {
        guard query != viewPickerQuery else { return }
        viewPickerQuery = query
        viewPickerHighlight = 0
        if morePickerIndex != nil { morePickerIndex = 0 }
    }

    /// ↑ ↓ im Suchfeld; ohne Umlauf.
    func moveViewPickerMark(_ delta: Int) {
        let count = viewPickerRows.count
        guard count > 0 else { return }
        let next = min(max(viewPickerMarked + delta, 0), count - 1)
        if morePickerIndex != nil { morePickerIndex = next } else { viewPickerHighlight = next }
    }

    /// Return im Suchfeld: zeigt die markierte Ansicht. Ohne Treffer nichts.
    @discardableResult
    func chooseMarkedView() -> Bool {
        let rows = viewPickerRows
        guard rows.indices.contains(viewPickerMarked) else { return false }
        chooseMoreViewByMouse(rows[viewPickerMarked].id)
        return true
    }

    /// Esc im Suchfeld: erst den Suchtext leeren, dann schließen.
    func cancelViewPicker() {
        if viewPickerQuery.isEmpty { closeViewPicker() } else { setViewPickerQuery("") }
    }

    // MARK: Anheften

    func isTab(_ view: TicketView) -> Bool {
        TicketViewShelf.isTab(view, catalog: catalog, pins: viewPins)
    }

    /// Die gezeigte Ansicht steht nur vorübergehend in der Zeile.
    var isActiveViewTemporary: Bool {
        TicketViewShelf.isTemporary(activeViewID, catalog: catalog, pins: viewPins)
    }

    /// Anheften oder lösen; gemerkt wird je Team in der App.
    func togglePin(_ id: String) {
        let fresh = TicketViewShelf.toggle(id, catalog: catalog, pins: viewPins)
        guard fresh != viewPins else { return }
        viewPins = fresh
        onPinsChange?(fresh)
        // Die Markierung bleibt auf derselben Ansicht, auch wenn sie den Abschnitt wechselt.
        if isViewPickerOpen, let index = viewPickerRows.firstIndex(where: { $0.id == id }) {
            if morePickerIndex != nil { morePickerIndex = index } else { viewPickerHighlight = index }
        }
    }

    /// Vom Controller beim Öffnen des Boards (gemerkter Stand), ohne Rückmeldung.
    func setPins(_ pins: TicketViewPins) {
        if pins != viewPins { viewPins = pins }
    }
}
