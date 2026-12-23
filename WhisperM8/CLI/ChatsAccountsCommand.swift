import Foundation

/// `whisperm8 chats accounts [--json]`: Claude-Konten mit letztem bekanntem
/// Limit-Stand und den kostenlosen Limit-Zurücksetzungen — damit der
/// Supervisor bei einem Konto am Limit zwischen Kontowechsel und
/// Zurücksetzung abwägen kann.
///
/// Liest nur von Disk wie alle Lese-Befehle der CLI: Profile aus den
/// Config-Ordnern, Limits aus dem Statusline-Cache im TMPDIR, Zurücksetzungen
/// aus `claude-limit-resets.json` (letzter Live-Abruf der App). Kein Netz,
/// kein Schlüsselbund, kein Einlösen. Frischer wird der Stand über
/// Einstellungen → Konten oder die Limits-Popover der App.
enum ChatsAccountsCommand {
    static let usage = "Usage: whisperm8 chats accounts [--json]"

    struct Row {
        var profile: ClaudeAccountProfile
        var isActive: Bool
        var usage: ClaudeAccountUsage?
    }

    static func run(_ arguments: [String]) -> Int32 {
        var json = false
        for argument in arguments {
            switch argument {
            case "--json": json = true
            default:
                CLIIO.err("Unbekannte Option: \(argument)")
                CLIIO.err(usage)
                return ChatsCLIExit.usage
            }
        }
        let rows = loadRows()
        let now = Date()
        CLIIO.out(json ? ChatsOutput.encodeJSON(accountsJSON(rows, now: now)) : text(rows, now: now))
        return ChatsCLIExit.ok
    }

    static func loadRows(
        profiles service: ClaudeAccountProfiles = ClaudeAccountProfiles(),
        fetcher: ClaudeAccountUsageFetcher = ClaudeAccountUsageFetcher()
    ) -> [Row] {
        let active = service.activeProfileName()
        return service.profiles().map { profile in
            Row(profile: profile, isActive: profile.name == active,
                usage: profile.isLoggedIn ? fetcher.lastKnownUsage(forProfile: profile.name) : nil)
        }
    }

    // MARK: - JSON (wm8.accounts/1)

    static func accountsJSON(_ rows: [Row], now: Date) -> [String: Any] {
        [
            "schema": "wm8.accounts/1",
            "generatedAt": ChatsOutput.iso(now),
            "source": "cache",
            "accounts": rows.map { accountJSON($0, now: now) },
        ]
    }

    static func accountJSON(_ row: Row, now: Date) -> [String: Any] {
        var dict: [String: Any] = [
            "name": row.profile.name,
            "active": row.isActive,
            "loggedIn": row.profile.isLoggedIn,
            "plan": row.profile.planDisplayName ?? NSNull(),
        ]
        guard let usage = row.usage else {
            dict["limits"] = NSNull()
            dict["limitResets"] = NSNull()
            return dict
        }
        func window(_ percent: Double?, _ resetsAt: Date?) -> Any {
            guard let percent else { return NSNull() }
            return ["percent": percent, "resetsAt": resetsAt.map(ChatsOutput.iso) ?? NSNull()] as [String: Any]
        }
        dict["limitResets"] = usage.limitResets.map {
            resetsJSON($0, fetchedAt: usage.limitResetsFetchedAt ?? usage.fetchedAt, now: now)
        } ?? NSNull()
        guard usage.hasLimitData else {
            dict["limits"] = NSNull()
            return dict
        }
        var limits: [String: Any] = [
            "fetchedAt": ChatsOutput.iso(usage.fetchedAt),
            "fiveHour": window(usage.fiveHourPercent, usage.fiveHourResetsAt),
            "week": window(usage.sevenDayPercent, usage.sevenDayResetsAt),
        ]
        if let percent = usage.modelWeeklyPercent {
            limits["modelWeekly"] = [
                "label": usage.modelWeeklyLabel ?? NSNull(),
                "percent": percent,
                "resetsAt": usage.modelWeeklyResetsAt.map(ChatsOutput.iso) ?? NSNull(),
            ] as [String: Any]
        } else {
            limits["modelWeekly"] = NSNull()
        }
        dict["limits"] = limits
        return dict
    }

    static func resetsJSON(_ resets: ClaudeLimitResets, fetchedAt: Date, now: Date) -> [String: Any] {
        func date(_ value: Date?) -> Any { value.map(ChatsOutput.iso) ?? NSNull() }
        return [
            "fetchedAt": ChatsOutput.iso(fetchedAt),
            "eligible": resets.eligible,
            "ineligibleReason": resets.ineligibleReason ?? NSNull(),
            "atLimit": resets.atLimit,
            // `null` = nicht abrufbar (eligible false), nie als 0 lesen.
            "available": resets.eligible && resets.countReliable ? resets.availableCount(at: now) : NSNull(),
            "nextExpiresAt": resets.eligible && resets.countReliable ? date(resets.nextExpiry(at: now)) : NSNull(),
            "weeklyResetsAt": date(resets.weeklyResetsAt),
            "cooldownUntil": date(resets.cooldownUntil),
            "grants": resets.grants.map { grant -> [String: Any] in
                [
                    "id": grant.id,
                    "label": grant.label,
                    "kind": grant.kind.rawValue,
                    "resetsLeft": grant.resetsLeft,
                    "resetsTotal": grant.resetsTotal,
                    "startsAt": date(grant.startsAt),
                    "endsAt": date(grant.endsAt),
                    "expired": grant.isExpired(at: now),
                    "usableNow": grant.usableNow,
                    "useRequiresLimit": grant.useRequiresLimit,
                    "paused": grant.paused,
                    "unavailableReason": grant.unavailableReason ?? NSNull(),
                ]
            },
        ]
    }

    // MARK: - Text

    static func text(_ rows: [Row], now: Date, timeZone: TimeZone = .current) -> String {
        var lines = ["Claude-Konten (letzter bekannter Stand, keine Live-Abfrage; * = aktiv für neue Chats)"]
        let width = max(8, rows.map(\.profile.name.count).max() ?? 8)
        for row in rows {
            let marker = row.isActive ? "*" : " "
            let name = row.profile.name.padding(toLength: width, withPad: " ", startingAt: 0)
            guard row.profile.isLoggedIn else {
                lines.append("\(marker) \(name)  nicht angemeldet")
                continue
            }
            var head = "\(marker) \(name)"
            if let plan = row.profile.planDisplayName { head += "  \(plan)" }
            guard let usage = row.usage else {
                lines.append(head + "  kein Limit-Stand bekannt")
                continue
            }
            lines.append(head + "  " + (usage.hasLimitData ? limitsLine(usage, now: now, timeZone: timeZone) : "kein Limit-Stand bekannt"))
            let indent = String(repeating: " ", count: width + 4)
            guard let resets = usage.limitResets else {
                lines.append(indent + "Zurücksetzungen: unbekannt (Einstellungen → Konten öffnen)")
                continue
            }
            var resetsHead = indent + "Zurücksetzungen: " + resetsSummary(resets, now: now, timeZone: timeZone)
            if let older = usage.limitResetsFetchedAt {
                resetsHead += " (Stand \(germanDate(older, timeZone: timeZone)))"
            }
            lines.append(resetsHead)
            for grant in resets.activeGrants(at: now) {
                lines.append(indent + "  - " + grantLine(grant, timeZone: timeZone))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func limitsLine(_ usage: ClaudeAccountUsage, now: Date, timeZone: TimeZone = .current) -> String {
        func part(_ label: String, _ percent: Double?, _ resetsAt: Date?) -> String? {
            guard let percent else { return nil }
            let reset = resetsAt.map { " → \(germanDate($0, timeZone: timeZone))" } ?? ""
            return "\(label) \(Int(percent.rounded())) %\(reset)"
        }
        var parts = [
            part("5h", usage.fiveHourPercent, usage.fiveHourResetsAt),
            part("Woche", usage.sevenDayPercent, usage.sevenDayResetsAt),
            part(usage.modelWeeklyLabel ?? "Modell", usage.modelWeeklyPercent, usage.modelWeeklyResetsAt),
        ].compactMap { $0 }
        if parts.isEmpty { parts = ["keine Limits"] }
        let minutes = Int(now.timeIntervalSince(usage.fetchedAt) / 60)
        return parts.joined(separator: " · ") + "  (Stand vor \(max(0, minutes)) min)"
    }

    static func resetsSummary(_ resets: ClaudeLimitResets, now: Date, timeZone: TimeZone = .current) -> String {
        // Nicht berechtigt heißt nicht „keine“: der Server sagt nur, dass er
        // für diese Abfrage nichts liefert (z. B. `surface`).
        guard resets.eligible else {
            return "nicht abrufbar (\(resets.ineligibleReason ?? "unknown"))"
        }
        guard resets.countReliable else { return "nicht abrufbar" }
        let count = resets.availableCount(at: now)
        guard count > 0 else { return "keine mehr" }
        let expiry = resets.nextExpiry(at: now).map { germanDate($0, timeZone: timeZone) }
        switch (count, expiry) {
        case (1, let expiry?): return "1 · gilt bis \(expiry)"
        case (_, let expiry?): return "\(count) · erste gilt bis \(expiry)"
        default: return "\(count)"
        }
    }

    static func grantLine(_ grant: ClaudeLimitResets.Grant, timeZone: TimeZone = .current) -> String {
        var parts = [grant.resetsLeft > 1 ? "\(grant.resetsLeft)× \(kindName(grant.kind))" : kindName(grant.kind)]
        if let endsAt = grant.endsAt { parts.append("bis \(germanDate(endsAt, timeZone: timeZone))") }
        parts.append(status(grant))
        return parts.joined(separator: " · ")
    }

    static func kindName(_ kind: ClaudeLimitResets.Kind) -> String {
        switch kind {
        case .fiveHour: return "5-Stunden-Zurücksetzung"
        case .weekly: return "Wochen-Zurücksetzung"
        case .fable: return "Fable-Zurücksetzung"
        case .full: return "volle Zurücksetzung"
        }
    }

    static func status(_ grant: ClaudeLimitResets.Grant) -> String {
        if grant.paused { return "pausiert" }
        if grant.usableNow { return "jetzt nutzbar" }
        if let reason = grant.unavailableReason { return "gerade nicht nutzbar (\(reason))" }
        return grant.useRequiresLimit ? "erst am Limit" : "gerade nicht nutzbar"
    }

    /// Lokale Zeit des Rechners; Tests geben eine feste Zeitzone vor.
    static func germanDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd.MM. HH:mm"
        return formatter.string(from: date)
    }
}
