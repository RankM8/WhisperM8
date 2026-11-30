import Foundation

/// Wanduhr und stetige Uhr im selben Moment (WM8-142).
struct AntigravityClockReading: Equatable {
    var wall: Date
    /// Sekunden einer Uhr, die auch im Schlaf weiterläuft und sich nicht
    /// verstellen lässt.
    var steady: TimeInterval

    /// Ändert sich nur, wenn jemand die Wanduhr verstellt oder nachstellt.
    var offset: TimeInterval { wall.timeIntervalSince1970 - steady }

    /// Eine Pause zwischen den beiden Ablesungen sähe wie ein Uhrsprung aus.
    /// Deshalb steht die Wanduhr zwischen zwei Ablesungen der stetigen Uhr.
    /// `nil` = auch beim dritten Versuch lag zu viel dazwischen.
    static func take(now: () -> Date, steady: () -> TimeInterval) -> AntigravityClockReading? {
        for _ in 0..<3 {
            let before = steady()
            let wall = now()
            if steady() - before <= 0.1 { return AntigravityClockReading(wall: wall, steady: before) }
        }
        return nil
    }

    private static let start = ContinuousClock.now

    static func steadySeconds() -> TimeInterval {
        start.duration(to: .now) / .seconds(1)
    }
}

/// Stimmen die Zeiten seit agys letzter Statusmeldung noch? Läuft die Wanduhr
/// zurück, sieht eine spätere Schreibung älter aus als das „ruht“. Ein
/// erkannter Sprung bleibt gemerkt: Holt die Uhr wieder auf, stimmen die
/// Dateizeiten von dazwischen trotzdem nicht. Erst die nächste Meldung beginnt
/// neu. Ein Sprung hin und zurück zwischen zwei Messpunkten fällt nicht auf.
struct AntigravityClockWatch: Equatable {
    private(set) var isUnsure: Bool
    private var last: AntigravityClockReading?
    /// Messpunkt mit dem höchsten Abstand: fängt auch mehrere kleine Sprünge.
    private var highest: AntigravityClockReading?

    /// - Parameters:
    ///   - reading: `nil` = nicht messbar, dann gleich unsicher.
    ///   - statusAt: Zeit der Statusdatei, ungekürzt.
    init(reading: AntigravityClockReading?, statusAt: Date) {
        last = reading
        highest = reading
        isUnsure = reading.map { statusAt > $0.wall } ?? true
    }

    /// - Returns: den verglichenen Messpunkt, wenn hier ein Sprung neu
    ///   erkannt wurde (fürs Log).
    @discardableResult
    mutating func note(_ reading: AntigravityClockReading) -> AntigravityClockReading? {
        let before = [last, highest].compactMap { $0 }.first { Self.fellBack(from: $0, to: reading) }
        let found = isUnsure ? nil : before
        if before != nil { isUnsure = true }
        if reading.offset >= (highest?.offset ?? -.infinity) { highest = reading }
        last = reading
        return found
    }

    /// Spielraum 1 s, dazu 0,01 % der Zeit dazwischen, damit das normale
    /// Nachstellen der Uhr einen lange ruhenden Chat nicht sperrt.
    static func fellBack(from earlier: AntigravityClockReading, to later: AntigravityClockReading) -> Bool {
        earlier.offset - later.offset > 1 + max(0, later.steady - earlier.steady) * 0.0001
    }
}
