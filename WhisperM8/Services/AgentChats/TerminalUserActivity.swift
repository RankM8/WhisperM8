import Foundation

/// Zählt jede Eingabe des Users in einem Terminal: Tasten, Einfügen, Controller und
/// Text direkt vom System (Diktierfunktion des Macs, Eingabehilfen). Auch Kürzel,
/// die die Entwurfs-Schätzung (`TerminalComposerDraftTracker`) bewusst übergeht:
/// Ctrl+S holt einen Entwurf zurück, Ctrl+Minus macht rückgängig. Ändert sich der
/// Zähler zwischen Einfügen und Abschicken, schickt die Zustellung mitten in der
/// Arbeit nichts ab; kurz nach einer Eingabe beginnt sie gar nicht erst.
struct TerminalUserActivity {
    private(set) var events = 0
    private(set) var lastAt: Date?

    mutating func record(at now: Date = Date()) {
        events &+= 1
        lastAt = now
    }
}
