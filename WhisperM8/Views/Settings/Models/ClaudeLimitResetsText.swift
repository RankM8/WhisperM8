import Foundation

/// Texte der Limit-Zurücksetzungen in der Konten-Ansicht (englisch im Code,
/// deutsch im Katalog). Die CLI hat eigene, deutsche Texte.
enum ClaudeLimitResetsText {
    /// Kopfzeile: „2 limit resets · first valid until Dec 10“. `nil`, wenn es
    /// nichts zu zeigen gibt (dann steht ein Hinweis oder gar nichts da).
    static func summary(_ resets: ClaudeLimitResets, now: Date) -> String? {
        guard resets.eligible, resets.countReliable else { return nil }
        let count = resets.availableCount(at: now)
        guard count > 0 else { return nil }
        let expiry = resets.nextExpiry(at: now).map { UsageResetDateFormat.day($0, now: now) }
        switch (count, expiry) {
        case (1, let expiry?):
            return String(localized: "1 limit reset · valid until \(expiry)")
        case (1, nil):
            return String(localized: "1 limit reset")
        case (_, let expiry?):
            return String(localized: "\(count) limit resets · first valid until \(expiry)")
        case (_, nil):
            return String(localized: "\(count) limit resets")
        }
    }

    /// Kurzer Hinweis statt leerer Kachel, nur wenn der Server das Konto als
    /// berechtigt meldet und nichts mehr übrig ist. `eligible: false` heißt
    /// nicht „keine“: Der Grund kann auch an der Abfrage liegen (`surface`),
    /// claude.ai zeigt dann trotzdem welche. Dann steht gar nichts da.
    static func hint(_ resets: ClaudeLimitResets, now: Date) -> String? {
        guard resets.eligible, resets.countReliable, resets.availableCount(at: now) == 0 else { return nil }
        return String(localized: "No limit resets left")
    }

    /// Eine Zeile je Eintrag: „Fable reset · until Dec 10 · usable now“.
    static func grantLine(_ grant: ClaudeLimitResets.Grant, now: Date) -> String {
        var parts = [grant.resetsLeft > 1 ? "\(grant.resetsLeft)× \(kindName(grant.kind))" : kindName(grant.kind)]
        if let endsAt = grant.endsAt {
            parts.append(String(localized: "until \(UsageResetDateFormat.day(endsAt, now: now))"))
        }
        parts.append(status(grant))
        return parts.joined(separator: " · ")
    }

    static func kindName(_ kind: ClaudeLimitResets.Kind) -> String {
        switch kind {
        case .fiveHour: return String(localized: "5-hour reset")
        case .weekly: return String(localized: "Weekly reset")
        case .fable: return String(localized: "Fable reset")
        case .full: return String(localized: "Full reset")
        }
    }

    /// Ob der Eintrag gerade nutzbar ist, sonst warum nicht.
    static func status(_ grant: ClaudeLimitResets.Grant) -> String {
        if grant.paused { return String(localized: "paused") }
        if grant.usableNow { return String(localized: "usable now") }
        switch grant.unavailableReason {
        case "cooldown": return String(localized: "waiting period running")
        case "needs_limit": return String(localized: "only when at a limit")
        case "cannot_clear": return String(localized: "nothing to reset")
        case "blocked_five_hour": return String(localized: "not usable now (5-hour limit)")
        case "blocked_seven_day": return String(localized: "not usable now (weekly limit)")
        case "blocked_opus": return String(localized: "not usable now (Opus limit)")
        case "blocked_sonnet": return String(localized: "not usable now (Sonnet limit)")
        case nil where grant.useRequiresLimit: return String(localized: "only when at a limit")
        default: return String(localized: "not usable now")
        }
    }

    /// Stand eines älteren Abrufs: „Resets as of 14:05“.
    static func asOf(_ date: Date, now: Date) -> String {
        String(localized: "Resets as of \(UsageResetDateFormat.past(date, now: now))")
    }
}
