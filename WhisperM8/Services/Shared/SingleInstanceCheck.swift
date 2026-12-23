import Foundation

/// Entscheidet beim Start, ob schon eine App läuft, und übergibt dann an sie.
enum SingleInstanceCheck {
    /// Erst mehr als ein Eintrag zählt als „läuft schon“: Der eigene Prozess ist
    /// so früh nicht immer gemeldet, und beim Neustart steht der alte manchmal
    /// noch kurz in der Liste. Ein einzelner Eintrag darf den Start nie abbrechen.
    static func run<App: Equatable>(
        running: [App],
        current: App,
        activate: (App) -> Void,
        notify: () -> Void,
        quit: () -> Void
    ) {
        guard running.count > 1 else { return }
        running.filter { $0 != current }.forEach(activate)
        notify()
        quit()
    }
}
