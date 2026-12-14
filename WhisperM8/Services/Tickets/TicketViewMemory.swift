import Foundation

// MARK: - Reiter und zuletzt gezeigte Ansicht merken (WM8-168)

/// Merkt je Team im Workspace die angehefteten bzw. gelösten Reiter und die
/// zuletzt gezeigte Ansicht. Liegt in den UserDefaults der App unter einem
/// Schlüssel; nichts davon geht nach Linear. Ohne `defaults` nur im Speicher
/// (Tests, Bilder).
///
/// Kosten: ein kleines JSON, gelesen einmal beim Erzeugen, geschrieben nur bei
/// einem Reiterwechsel oder beim Anheften, nie beim Zeichnen. Nur vom Main
/// Thread benutzt (Board-Controller).
final class TicketViewMemory {
    static let defaultsKey = "ticketViewMemory"

    struct Workspace: Codable, Equatable {
        var pinsByTeam: [String: TicketViewPins] = [:]
        /// Team → zuletzt gezeigte Ansicht.
        var lastViewByTeam: [String: String] = [:]
    }

    private let defaults: UserDefaults?
    private(set) var workspaces: [String: Workspace]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Workspace].self, from: data) {
            workspaces = decoded
        } else {
            workspaces = [:]
        }
    }

    @MainActor static let standard = TicketViewMemory(defaults: .standard)

    func pins(workspace: String, team: String) -> TicketViewPins {
        workspaces[workspace]?.pinsByTeam[team] ?? TicketViewPins()
    }

    func setPins(_ pins: TicketViewPins, workspace: String, team: String) {
        guard pins != self.pins(workspace: workspace, team: team) else { return }
        workspaces[workspace, default: Workspace()].pinsByTeam[team] = pins
        save()
    }

    func lastView(workspace: String, team: String) -> String? {
        workspaces[workspace]?.lastViewByTeam[team]
    }

    func setLastView(_ id: String?, workspace: String, team: String) {
        guard id != lastView(workspace: workspace, team: team) else { return }
        workspaces[workspace, default: Workspace()].lastViewByTeam[team] = id
        save()
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(workspaces) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
