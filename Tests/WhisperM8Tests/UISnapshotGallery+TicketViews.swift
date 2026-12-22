import SwiftUI
@testable import WhisperM8

/// WM8-168: Board mit vielen gespeicherten Ansichten (Beispieldaten der
/// Regie-Testversion, alles erfunden). Reiterzeile bei 0, 1, 5, 20 und 60
/// Ansichten, die offene Auswahl „Ansichten“ und eine Suche darin.
extension UISnapshotGallery {
    @MainActor
    static func ticketViewsFixtures() -> [Fixture] {
        let source = RegieTicketSource()
        let snapshot = TicketBoardSnapshot(team: "BUCH", statuses: RegieTicketSource.statuses,
                                           tickets: source.examples.filter { $0.key.hasPrefix("BUCH-") },
                                           fetchedAt: Date(timeIntervalSince1970: 1_796_000_000),
                                           viewerID: RegieTicketSource.viewer.id)
        let chats = RegieExample.examples.indices.map { i in
            TicketChat(id: RegieExample.id(i), title: RegieExample.examples[i].0, projectName: "Nordgrat",
                       projectPath: "/demo/Nordgrat", state: i == 0 ? .needsYou : .idle, isRunning: true)
        }
        let status = TicketChatStatusSource.fixed(Dictionary(uniqueKeysWithValues: chats.compactMap { chat in
            chat.state.map { (chat.id, $0) }
        }))
        /// Die 44 Beispielansichten, für 60 um erfundene Teamansichten ergänzt;
        /// für weniger die ersten n (Favoriten zuerst).
        func catalog(_ count: Int) -> TicketViewCatalog {
            var all = RegieTicketSource.views.map(\.view)
            all += (0..<max(0, count - all.count)).map { n in
                TicketView(id: "buch-z\(n)", name: "Auswertung \(n + 1)", teamKey: n.isMultiple(of: 3) ? "SHOP" : "BUCH",
                           grouping: .status, ordering: .priority, showsSubIssues: true, url: nil, isFavorite: false)
            }
            let favorites = RegieTicketSource.favoriteIDs.compactMap { id in all.first { $0.id == id } }
            let rest = all.filter { !RegieTicketSource.favoriteIDs.contains($0.id) }
            let chosen = Array((favorites + rest).prefix(count))
            let chosenFavorites = favorites.filter { view in chosen.contains { $0.id == view.id } }
            return TicketViewCatalog.make(favorites: chosenFavorites, candidates: chosen,
                                          viewerName: RegieTicketSource.viewer.name)
        }
        func board(_ count: Int, width: CGFloat? = nil, active: String? = nil,
                   configure: (TicketBoardViewModel) -> Void = { _ in }) -> AnyView {
            let catalog = catalog(count)
            let shown = active ?? catalog.defaultID
            var model = TicketBoardBuilder.build(snapshot: snapshot, chats: chats, projectPath: "/demo/Nordgrat",
                                                 rule: RegieTicketSource.rule)
            model.view = catalog.views.first { $0.id == shown }
            let viewModel = TicketBoardViewModel(model: model, documents: .immediate)
            viewModel.setViews(catalog, active: shown, isLoading: false, team: "BUCH")
            if let width { viewModel.setTabsWidth(width) }
            configure(viewModel)
            let load = TicketBoardLoad(fetchedAt: snapshot.fetchedAt)
            return AnyView(TicketBoardView(title: "Tickets · Nordgrat", model: viewModel, load: load, source: status,
                                           actions: snapshotTicketActions))
        }
        let wide = CGSize(width: 1340, height: 760)
        let medium = CGSize(width: 860, height: 640)
        return [
            Fixture(name: "tickets-ansichten-0", size: medium) { board(0) },
            Fixture(name: "tickets-ansichten-1", size: medium) { board(1) },
            Fixture(name: "tickets-ansichten-5", size: medium) { board(5) },
            Fixture(name: "tickets-ansichten-20", size: medium) { board(20) },
            Fixture(name: "tickets-ansichten-60", size: wide) { board(60) },
            // Aus der Auswahl gezeigt: steht vorübergehend als Reiter, mit Stecknadel.
            Fixture(name: "tickets-ansichten-60-vorlaeufig", size: wide) { board(60, active: "buch-x1") },
            // Schmal: Reiter, die nicht passen, findet die Auswahl.
            Fixture(name: "tickets-ansichten-60-schmal", size: CGSize(width: 620, height: 640)) {
                board(60, width: 592, active: "buch-x1")
            },
            Fixture(name: "tickets-ansichten-auswahl", size: wide) {
                board(60) { model in
                    model.togglePin("buch-x0")
                    model.openViewPicker()
                    model.moveViewPickerMark(3)
                }
            },
            Fixture(name: "tickets-ansichten-auswahl-suche", size: wide) {
                board(60) { model in
                    model.openViewPicker()
                    model.setViewPickerQuery("druck")
                }
            },
            Fixture(name: "tickets-ansichten-auswahl-leer", size: CGSize(width: 860, height: 420)) {
                board(60) { model in
                    model.openViewPicker()
                    model.setViewPickerQuery("Zyklus 12")
                }
            },
        ]
    }
}
