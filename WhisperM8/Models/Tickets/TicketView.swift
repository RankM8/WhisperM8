import Foundation

// MARK: - Gespeicherte Ansichten aus dem Ticket-Werkzeug (WM8-125)

/// Wonach eine Ansicht ihre Tickets gruppiert. Was WhisperM8 nicht kennt
/// (Zyklus, Meilenstein, Team …), zeigt die Liste nach Status und nennt den
/// eigentlichen Namen (`unsupported`).
enum TicketViewGrouping: Equatable {
    case status
    case project
    case priority
    case assignee
    case label
    case none
    case unsupported(String)

    /// Werte, wie Linear sie in `viewPreferencesValues.issueGrouping` führt.
    init(linear raw: String?) {
        switch raw ?? "workflowState" {
        case "workflowState": self = .status
        case "project": self = .project
        case "priority": self = .priority
        case "assignee": self = .assignee
        case "label", "labels": self = .label
        case "noGrouping", "none": self = .none
        case let other: self = .unsupported(other)
        }
    }
}

/// Wonach innerhalb einer Gruppe sortiert wird. Nur, was das Board am Ticket
/// hat; alles andere sortiert nach Priorität.
enum TicketViewOrdering: Equatable {
    case priority
    case updated

    init(linear raw: String?) {
        self = raw == "updatedAt" ? .updated : .priority
    }
}

/// Eine gespeicherte Ansicht (Linear: `CustomView`), als Reiter oben im Board.
/// Gefiltert wird bei Linear; WhisperM8 übernimmt nur Gruppierung, Sortierung
/// und ob Unteraufgaben unter ihrem Eltern-Ticket stehen.
struct TicketView: Equatable, Identifiable {
    var id: String
    var name: String
    /// Team der Ansicht; `nil` gilt für den ganzen Workspace.
    var teamKey: String?
    var grouping: TicketViewGrouping
    var ordering: TicketViewOrdering
    var showsSubIssues: Bool
    var url: String?
    /// Favorit in Linear: steht ab Werk als Reiter. Alles, was nur über die
    /// Auswahl „Ansichten“ erreichbar ist, setzt `false`. Ab Werk `true`, weil
    /// der Katalog früher nur Favoriten kannte (WM8-168).
    var isFavorite = true
    /// Für andere sichtbar (Linear `shared`); sonst eine persönliche Ansicht.
    var isShared = true
}

/// Die Reiter eines Workspaces und welcher davon zuerst steht.
struct TicketViewCatalog: Equatable {
    var views: [TicketView]
    /// Standard-Reiter; `nil` ohne Favorit und persönliche Standardansicht.
    var defaultID: String?

    static let empty = TicketViewCatalog(views: [], defaultID: nil)

    /// Nur in der Oberfläche: Rückweg zur Teamliste, wenn Linear keinen Standard liefert.
    static let openTeamID = "local:open-team"
    func includingTeamList(for team: String?) -> Self {
        guard !views.isEmpty, defaultID == nil else { return self }
        let open = TicketView(id: Self.openTeamID, name: String(localized: "All open tickets"), teamKey: team,
                              grouping: .status, ordering: .priority, showsSubIssues: true, url: nil, isFavorite: false)
        return Self(views: [open] + views, defaultID: open.id)
    }

    /// Namensanfänge der persönlichen „Als Nächstes“-Ansicht.
    static let nextPrefixes = ["als nächstes", "next", "up next"]

    /// Reiter sind die Favoriten des Nutzers in ihrer Reihenfolge (Entscheidung
    /// Giuliano, 16.11.2026). Standard ist die Ansicht „Als Nächstes: <Vorname>“;
    /// ist sie kein Favorit, steht sie trotzdem vorn. Ohne sie gilt der erste
    /// Favorit. Alle übrigen Ansichten des Workspaces folgen nach Namen, als
    /// `isFavorite == false`: Sie stehen nur in der Auswahl „Ansichten“ (WM8-168).
    /// - Parameters:
    ///   - favorites: Favoriten in der Reihenfolge des Werkzeugs, nur Ansichten über Tickets.
    ///   - candidates: alle weiteren Ansichten; daraus kommt auch der Standard.
    ///   - viewerName: voller Name des Nutzers; zählt wird der Vorname.
    static func make(favorites: [TicketView], candidates: [TicketView], viewerName: String) -> TicketViewCatalog {
        var seen = Set<String>()
        var views: [TicketView] = favorites.filter { seen.insert($0.id).inserted }.map { view -> TicketView in
            var view = view
            view.isFavorite = true
            return view
        }
        let firstName = viewerName.split(separator: " ").first.map { $0.lowercased() } ?? ""
        func isPersonalNext(_ view: TicketView) -> Bool {
            let name = view.name.lowercased()
            guard nextPrefixes.contains(where: { name.hasPrefix($0) }) else { return false }
            return !firstName.isEmpty && name.contains(firstName)
        }
        var defaultID = views.first(where: isPersonalNext)?.id
        if defaultID == nil, var personal = candidates.first(where: isPersonalNext), seen.insert(personal.id).inserted {
            personal.isFavorite = false
            views.insert(personal, at: 0)
            defaultID = personal.id
        }
        let rest: [TicketView] = candidates
            .filter { seen.insert($0.id).inserted }
            .map { view -> TicketView in
                var view = view
                view.isFavorite = false
                return view
            }
            .sorted { (lhs: TicketView, rhs: TicketView) in lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
        views += rest
        return TicketViewCatalog(views: views, defaultID: defaultID ?? favorites.first?.id)
    }
}
