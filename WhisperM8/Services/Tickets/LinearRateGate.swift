import Foundation

// MARK: - Gemeinsame Pause nach „Rate limited“

/// Das Stundenbudget gehört dem Key, also dem Workspace, nicht einem Fenster.
/// Meldet Linear „Rate limited“, ruhen deshalb alle selbsttätigen Abrufe
/// dieses Workspaces: jedes Board, jede Ansicht, die Kommentare und das
/// Verzeichnis der Verknüpfungen (WM8-145). „Aktualisieren“ im Ticket-Board
/// fragt trotzdem; der Knopf des Verzeichnisses wartet die Pause ab.
@MainActor
final class LinearRateGate {
    /// So lange ruhen die Abrufe.
    static let pause: TimeInterval = 15 * 60

    private(set) var pausedUntil: Date?
    private var limitedAt: Date?
    /// Wie oft Linear schon begrenzt hat.
    private var limits = 0

    /// Steht die Uhr vor dem Beginn der Pause, wurde sie zurückgestellt. Dann
    /// gilt die Pause nicht mehr, sonst dauerte sie womöglich Stunden.
    func isPaused(at now: Date) -> Bool {
        guard let pausedUntil, let limitedAt else { return false }
        return now >= limitedAt && now < pausedUntil
    }

    /// Vor jeder Anfrage holen und nach einem Erfolg an `succeeded` geben.
    func begin() -> Int { limits }

    /// Linear hat „Rate limited“ gemeldet.
    func limited(at now: Date) {
        limits += 1
        limitedAt = now
        pausedUntil = now.addingTimeInterval(Self.pause)
    }

    /// Eine Anfrage ist gelungen. Sie beendet die Pause nur, wenn Linear seit
    /// ihrem Beginn nicht begrenzt hat: Eine ältere, spät eingetroffene Antwort
    /// sagt nichts darüber, ob das Budget wieder reicht. Gezählt statt nach der
    /// Uhr verglichen, damit eine verstellte Uhr nichts durcheinanderbringt.
    func succeeded(begunAt token: Int) {
        guard token == limits else { return }
        limitedAt = nil
        pausedUntil = nil
    }
}

/// Eine Pause je Workspace, für die ganze App.
@MainActor
final class LinearRateGates {
    static let shared = LinearRateGates()
    private var gates: [String: LinearRateGate] = [:]

    func gate(for workspace: String) -> LinearRateGate {
        if let known = gates[workspace] { return known }
        let fresh = LinearRateGate()
        gates[workspace] = fresh
        return fresh
    }
}
