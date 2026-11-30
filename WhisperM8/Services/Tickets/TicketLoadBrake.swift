import Foundation

// MARK: - Obergrenze je Stunde für das Verzeichnis (WM8-145)

/// Begrenzt, wie oft das Verzeichnis der Verknüpfungen einen Workspace abruft.
///
/// Der Mindestabstand allein ließe bei Dauerfeuer 360 Abrufe je Stunde zu:
/// `tickets.linksChanged` darf jeder Prozess des Nutzers schicken. Gezählt wird
/// deshalb jeder Abruf, gleich aus welchem Grund. Nach `burst` Abrufen in einer
/// Stunde gilt ein größerer Abstand, bis genug ältere herausfallen.
///
/// In jeder Stunde beginnen so höchstens 35 selbsttätige Abrufe (24 schnelle,
/// danach alle fünf Minuten einer), mit Klicks höchstens 83.
///
/// Alle Zeiten sind Sekunden einer Uhr, die nur vorwärts läuft (`uptime`).
/// Die Uhrzeit taugt dafür nicht: Vorgestellt leerte sie den Zähler,
/// zurückgestellt hielte sie Abrufe zu lange auf.
struct TicketLoadBrake {
    static let window: TimeInterval = 60 * 60
    /// So viele Abrufe je Stunde dürfen im kurzen Abstand aufeinander folgen.
    static let burst = 24

    private var starts: [TimeInterval] = []

    /// Ein Abruf beginnt.
    mutating func started(at uptime: TimeInterval) {
        starts.removeAll { uptime - $0 >= Self.window }
        starts.append(uptime)
    }

    /// Wie lange der nächste Abruf noch warten muss; 0, wenn die Bremse nicht greift.
    func wait(gap: TimeInterval, at uptime: TimeInterval) -> TimeInterval {
        let recent = starts.filter { uptime - $0 < Self.window }
        guard recent.count >= Self.burst, let last = recent.last else { return 0 }
        // Fällt dieser Abruf aus der Stunde, sind es wieder weniger als `burst`.
        let released = recent[recent.count - Self.burst] + Self.window
        return max(0, min(last + gap, released) - uptime)
    }

    /// Sekunden seit einem festen Zeitpunkt, auch im Ruhezustand weitergezählt
    /// und unabhängig von der Uhrzeit.
    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}
