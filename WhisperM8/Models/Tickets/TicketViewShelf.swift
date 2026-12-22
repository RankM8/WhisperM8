import Foundation

// MARK: - Viele Ansichten: Reiter, Anheften und Auswahl (WM8-168)

/// Was der Nutzer an den Reitern eines Teams geändert hat. Nur lokal
/// (UserDefaults der App), nie nach Linear geschrieben.
struct TicketViewPins: Codable, Equatable {
    /// Von Hand angeheftete Ansichten, in der Reihenfolge des Anheftens.
    var pinned: [String] = []
    /// Favoriten aus Linear, die der Nutzer aus der Reiterzeile genommen hat.
    var hidden: [String] = []
}

/// Ein Abschnitt der Auswahl „Ansichten“.
struct TicketViewPickerSection: Equatable, Identifiable {
    enum Kind: Hashable {
        /// Was als Reiter in der Zeile steht (Standard, Favoriten, angeheftet).
        case tabs
        /// Geteilte Ansichten des Teams, dessen Board gerade offen ist.
        case team(String)
        /// Nur für den Nutzer sichtbar.
        case personal
        /// Geteilt, ohne Team: gilt für den ganzen Workspace.
        case workspace
        /// Geteilte Ansichten anderer Teams desselben Workspaces.
        case otherTeams
    }

    var kind: Kind
    var views: [TicketView]
    var id: Kind { kind }
}

/// Pur: Welche Ansichten Reiter sind, was Anheften ändert und wie die
/// Auswahl sucht und gruppiert. Die Reiterzeile bleibt so auch bei 60
/// Ansichten kurz; alles Übrige steht in der durchsuchbaren Auswahl.
enum TicketViewShelf {
    /// Steht ab Werk oder angeheftet in der Zeile (ohne die gerade gezeigte).
    static func isTab(_ view: TicketView, catalog: TicketViewCatalog, pins: TicketViewPins) -> Bool {
        if view.id == catalog.defaultID { return true }
        if view.isFavorite { return !pins.hidden.contains(view.id) }
        return pins.pinned.contains(view.id)
    }

    /// Reiter in ihrer Reihenfolge: Standard und Favoriten wie in Linear,
    /// dann die angehefteten, zuletzt die gezeigte Ansicht, falls sie keiner ist.
    static func tabs(_ catalog: TicketViewCatalog, pins: TicketViewPins, active: String?) -> [TicketView] {
        var result = catalog.views.filter { $0.id == catalog.defaultID || ($0.isFavorite && !pins.hidden.contains($0.id)) }
        var seen = Set(result.map(\.id))
        for id in pins.pinned where !seen.contains(id) {
            guard let view = catalog.views.first(where: { $0.id == id }), !view.isFavorite else { continue }
            result.append(view)
            seen.insert(id)
        }
        if let active, !seen.contains(active), let view = catalog.views.first(where: { $0.id == active }) {
            result.append(view)
        }
        return result
    }

    /// Die gezeigte Ansicht steht nur vorübergehend in der Zeile: Sie bekommt
    /// dort einen Knopf zum Anheften.
    static func isTemporary(_ id: String?, catalog: TicketViewCatalog, pins: TicketViewPins) -> Bool {
        guard let id, let view = catalog.views.first(where: { $0.id == id }) else { return false }
        return !isTab(view, catalog: catalog, pins: pins)
    }

    /// Anheften oder lösen. Der Standard bleibt immer Reiter.
    static func toggle(_ id: String, catalog: TicketViewCatalog, pins: TicketViewPins) -> TicketViewPins {
        guard id != catalog.defaultID, let view = catalog.views.first(where: { $0.id == id }) else { return pins }
        var pins = pins
        if view.isFavorite {
            if let index = pins.hidden.firstIndex(of: id) { pins.hidden.remove(at: index) } else { pins.hidden.append(id) }
        } else if let index = pins.pinned.firstIndex(of: id) {
            pins.pinned.remove(at: index)
        } else {
            pins.pinned.append(id)
        }
        return pins
    }

    /// Jedes Wort der Suche steht im Namen oder im Teamkürzel; ohne Groß- und
    /// Kleinschreibung und ohne Akzente („nachstes“ findet „Als Nächstes“).
    static func matches(_ view: TicketView, query: String) -> Bool {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = fold(view.name + " " + (view.teamKey ?? ""))
        return words.allSatisfy { haystack.contains($0) }
    }

    /// Abschnitte der Auswahl, leere weggelassen. Reiter zuerst in ihrer
    /// Reihenfolge; danach das eigene Team, persönliche, workspaceweite und
    /// die Ansichten anderer Teams, jeweils nach Namen.
    static func sections(_ catalog: TicketViewCatalog, pins: TicketViewPins, team: String?,
                         query: String = "") -> [TicketViewPickerSection] {
        let tabs = tabs(catalog, pins: pins, active: nil)
        let tabIDs = Set(tabs.map(\.id))
        let rest = catalog.views.filter { !tabIDs.contains($0.id) && matches($0, query: query) }
        let byName: (TicketView, TicketView) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var sections: [TicketViewPickerSection] = [
            TicketViewPickerSection(kind: .tabs, views: tabs.filter { matches($0, query: query) }),
        ]
        if let team {
            sections.append(TicketViewPickerSection(
                kind: .team(team), views: rest.filter { $0.isShared && $0.teamKey == team }.sorted(by: byName)))
        }
        sections.append(TicketViewPickerSection(kind: .personal, views: rest.filter { !$0.isShared }.sorted(by: byName)))
        sections.append(TicketViewPickerSection(
            kind: .workspace, views: rest.filter { $0.isShared && $0.teamKey == nil }.sorted(by: byName)))
        sections.append(TicketViewPickerSection(
            kind: .otherTeams,
            views: rest.filter { $0.isShared && $0.teamKey != nil && $0.teamKey != team }.sorted {
                ($0.teamKey ?? "", $0.name.lowercased()) < ($1.teamKey ?? "", $1.name.lowercased())
            }))
        return sections.filter { !$0.views.isEmpty }
    }

    /// Alle Zeilen der Auswahl hintereinander, wie ▲ ▼ sie durchlaufen.
    static func rows(_ sections: [TicketViewPickerSection]) -> [TicketView] {
        sections.flatMap(\.views)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
