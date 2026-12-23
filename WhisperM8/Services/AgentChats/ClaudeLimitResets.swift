import Foundation

/// Kostenlose Limit-Zurücksetzungen eines Claude-Kontos („Limit wird
/// zurückgesetzt · 2 verfügbar“ auf claude.ai). Quelle ist der Block
/// `cedar_ember` der oauth/usage-Antwort, den der Endpoint nur mit
/// `?cedar_ember=1` liefert. Die Schnittstelle ist inoffiziell und kann sich
/// ändern: Der Parser folgt den Regeln, nach denen Claude Code 2.1.333 den
/// Block liest (Pflichtfelder `eligible` und je Eintrag `id` + `resets_left`,
/// alles andere mit Vorgabewert), und verwirft kaputte Einträge einzeln. Ein
/// kaputter Block ergibt `nil` und stört die übrigen Limits nie.
///
/// Nur Anzeige. WhisperM8 löst keine Zurücksetzung ein.
struct ClaudeLimitResets: Equatable {
    /// Art der Zurücksetzung, abgeleitet wie in Claude Code: `gives_back_weekly`
    /// = Fable, sonst `type`, sonst aus `clears`.
    enum Kind: String, Equatable, CaseIterable {
        case fiveHour = "session"
        case weekly
        case fable
        case full
    }

    struct Grant: Equatable {
        var id: String
        var label: String
        var kind: Kind
        var resetsLeft: Int
        var resetsTotal: Int
        var startsAt: Date?
        var endsAt: Date?
        var usableNow: Bool
        var useRequiresLimit: Bool
        var paused: Bool
        /// Bekannter Grund aus `unavailable_reason`, sonst `nil`.
        var unavailableReason: String?

        func isExpired(at now: Date) -> Bool {
            guard let endsAt else { return false }
            return endsAt <= now
        }
    }

    var eligible: Bool
    /// Bekannter Grund aus `ineligible_reason`; Unbekanntes wird `unknown`.
    var ineligibleReason: String?
    var atLimit: Bool
    var grants: [Grant]
    var weeklyResetsAt: Date?
    var cooldownUntil: Date?
    /// Fehlende oder beschädigte Einträge sind kein Beleg für einen leeren Vorrat.
    var countReliable = true

    // Wertelisten wie in Claude Code 2.1.333.
    static let knownIneligibleReasons: Set<String> = [
        "config_off", "tier", "seat", "mobile", "surface", "cli_version",
        "no_grant", "tenure", "other_experiment", "unavailable", "unknown",
    ]
    /// Limit-Fenster, die `clears` nennen darf; Unbekanntes fällt wie in
    /// Claude Code vor der Ableitung der Art weg.
    static let knownWindows: Set<String> = [
        "five_hour", "seven_day", "seven_day_overage_included", "seven_day_opus",
        "seven_day_sonnet", "seven_day_cowork", "seven_day_omelette", "seven_day_oauth_apps",
    ]
    static let knownUnavailableReasons: Set<String> = [
        "cooldown", "blocked_five_hour", "blocked_seven_day", "blocked_opus",
        "blocked_sonnet", "blocked_other", "cannot_clear", "needs_limit", "unavailable",
    ]

    // MARK: - Auswertung

    /// Einträge, die noch etwas bringen: Zurücksetzungen übrig und nicht
    /// abgelaufen, nach Ablauf sortiert (ohne Ablaufdatum zuletzt).
    func activeGrants(at now: Date) -> [Grant] {
        grants
            .filter { $0.resetsLeft > 0 && !$0.isExpired(at: now) }
            .sorted { ($0.endsAt ?? .distantFuture) < ($1.endsAt ?? .distantFuture) }
    }

    /// Anzahl verfügbarer Zurücksetzungen (Summe von `resets_left` wie in
    /// Claude Code), ohne abgelaufene Einträge; nicht berechtigt = 0.
    func availableCount(at now: Date) -> Int {
        guard eligible else { return 0 }
        // Sättigend: absurd große Werte vom Server dürfen nicht überlaufen.
        return activeGrants(at: now).reduce(0) { sum, grant in
            let (result, overflow) = sum.addingReportingOverflow(grant.resetsLeft)
            return overflow ? Int.max : result
        }
    }

    /// Frühester Ablauf unter den verfügbaren Einträgen.
    func nextExpiry(at now: Date) -> Date? {
        activeGrants(at: now).compactMap(\.endsAt).min()
    }

    // MARK: - Speichern

    /// Nur die angezeigten Felder, in der Form des Server-Blocks, damit
    /// `parse` sie wieder liest. Die Art steckt in `type` bzw.
    /// `gives_back_weekly`; `event_props` und unbekannte Felder fallen weg.
    var storageBlock: [String: Any] {
        var block: [String: Any] = ["eligible": eligible, "at_limit": atLimit]
        if !countReliable { block["count_incomplete"] = true }
        block["ineligible_reason"] = ineligibleReason
        block["weekly_resets_at"] = weeklyResetsAt.map(Self.isoString)
        block["cooldown_until"] = cooldownUntil.map(Self.isoString)
        block["grants"] = grants.map { grant -> [String: Any] in
            var dict: [String: Any] = [
                "id": grant.id, "label": grant.label,
                "resets_left": grant.resetsLeft, "resets_total": grant.resetsTotal,
                "usable_now": grant.usableNow, "use_requires_limit": grant.useRequiresLimit,
                "paused": grant.paused, "gives_back_weekly": grant.kind == .fable,
            ]
            if grant.kind != .fable { dict["type"] = grant.kind.rawValue }
            dict["starts_at"] = grant.startsAt.map(Self.isoString)
            dict["ends_at"] = grant.endsAt.map(Self.isoString)
            dict["unavailable_reason"] = grant.unavailableReason
            return dict
        }
        return block
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    // MARK: - Parsen

    /// Parst den Block `cedar_ember` aus der oauth/usage-Antwort. `nil` bei
    /// fehlendem, `null` oder kaputtem Block.
    static func parse(_ value: Any?) -> ClaudeLimitResets? {
        guard let block = value as? [String: Any], let eligible = bool(block["eligible"]) else { return nil }
        let reason: String? = {
            guard let raw = block["ineligible_reason"] as? String else { return nil }
            return knownIneligibleReasons.contains(raw) ? raw : "unknown"
        }()
        let rawGrants = block["grants"] as? [Any] ?? []
        // Doppelte IDs: der erste Eintrag gilt (die Ansicht braucht eindeutige IDs).
        var seen = Set<String>()
        let parsed = rawGrants.compactMap(parseGrant)
        let grants = parsed.filter { seen.insert($0.id).inserted }
        return ClaudeLimitResets(
            eligible: eligible,
            ineligibleReason: reason,
            atLimit: bool(block["at_limit"]) ?? false,
            grants: grants,
            weeklyResetsAt: ClaudeAccountUsageFetcher.parseResetDate(block["weekly_resets_at"]),
            cooldownUntil: ClaudeAccountUsageFetcher.parseResetDate(block["cooldown_until"]),
            countReliable: block["grants"] is [Any] && parsed.count == rawGrants.count
                && bool(block["count_incomplete"]) != true
        )
    }

    static func parseGrant(_ value: Any) -> Grant? {
        guard let dict = value as? [String: Any],
              let id = dict["id"] as? String, !id.isEmpty,
              let resetsLeft = nonNegativeInt(dict["resets_left"]) else { return nil }
        let clears = ((dict["clears"] as? [Any])?.compactMap { $0 as? String } ?? []).filter(knownWindows.contains)
        let type = (dict["type"] as? String).flatMap(Kind.init(rawValue:)).flatMap { $0 == .fable ? nil : $0 }
        return Grant(
            id: id,
            label: dict["label"] as? String ?? "",
            kind: kind(givesBackWeekly: bool(dict["gives_back_weekly"]) ?? false, type: type, clears: clears),
            resetsLeft: resetsLeft,
            resetsTotal: nonNegativeInt(dict["resets_total"]) ?? 0,
            startsAt: ClaudeAccountUsageFetcher.parseResetDate(dict["starts_at"]),
            endsAt: ClaudeAccountUsageFetcher.parseResetDate(dict["ends_at"]),
            usableNow: bool(dict["usable_now"]) ?? false,
            useRequiresLimit: bool(dict["use_requires_limit"]) ?? true,
            paused: bool(dict["paused"]) ?? false,
            unavailableReason: (dict["unavailable_reason"] as? String).flatMap {
                knownUnavailableReasons.contains($0) ? $0 : nil
            }
        )
    }

    /// Wie Claude Code: Fable vor `type`, sonst nur das 5-Stunden-Fenster =
    /// 5 Stunden, nur andere Fenster = Woche, sonst (auch leer) = voll.
    static func kind(givesBackWeekly: Bool, type: Kind?, clears: [String]) -> Kind {
        if givesBackWeekly { return .fable }
        if let type { return type }
        let clearsFiveHour = clears.contains("five_hour")
        let clearsOther = clears.contains { $0 != "five_hour" }
        if clearsFiveHour, !clearsOther { return .fiveHour }
        if clearsOther, !clearsFiveHour { return .weekly }
        return .full
    }

    /// JSON-Bool, aber keine Zahl (`JSONSerialization` liefert beide als NSNumber).
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Ganze Zahl ≥ 0, kein Bool, keine Kommazahl.
    private static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double >= 0, double.rounded() == double, double < Double(Int.max) else { return nil }
        return Int(double)
    }
}
