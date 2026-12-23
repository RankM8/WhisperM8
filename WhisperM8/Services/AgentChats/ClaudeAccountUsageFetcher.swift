import Foundation

/// Live-Limit-Stand eines Claude-Accounts (5h-Fenster + Wochen-Limit +
/// modell-spezifisches Wochen-Limit, z. B. Fable).
struct ClaudeAccountUsage: Equatable {
    var fiveHourPercent: Double?
    var fiveHourResetsAt: Date?
    var sevenDayPercent: Double?
    var sevenDayResetsAt: Date?
    /// Modell-gescoptes Wochen-Limit (`limits[].kind == "weekly_scoped"`),
    /// aktuell das Fable-Kontingent („halbes Wochen-Limit auf Fable 5").
    var modelWeeklyPercent: Double?
    var modelWeeklyResetsAt: Date?
    /// Anzeigename des gescopten Modells (`scope.model.display_name`).
    var modelWeeklyLabel: String?
    var fetchedAt: Date
    /// Stand des modellbezogenen Limits, falls älter als `fetchedAt`. Die
    /// Statuszeile frischt nur 5h und Woche auf (Claudes `rate_limits`); das
    /// `limits`-Array kommt allein vom oauth/usage-Abruf und ist so alt wie
    /// die Datei. `nil` = so frisch wie `fetchedAt`.
    var modelWeeklyFetchedAt: Date?
    /// `true` = frisch vom Endpoint, `false` = aus dem Statusline-Cache.
    var isLive: Bool
    /// Warum der Live-Abruf scheiterte (`nil` = live). Damit kann die UI
    /// „Login abgelaufen" von „Cache halt alt" unterscheiden, statt Fehler
    /// still als veralteten Cache-Stand auszugeben.
    var liveFetchProblem: ClaudeUsageFetchProblem?
    /// Kostenlose Limit-Zurücksetzungen (Block `cedar_ember`), `nil` =
    /// unbekannt (Endpoint lieferte nichts oder der Block war kaputt).
    var limitResets: ClaudeLimitResets? = nil
    /// Stand der Zurücksetzungen, falls älter als `fetchedAt` (Cache-Fallback
    /// aus `ClaudeLimitResetsFile`). `nil` = so frisch wie `fetchedAt`.
    var limitResetsFetchedAt: Date? = nil

    /// Weitere gemeldete Fenster für die Prüfung vor einem manuellen Reset.
    struct AdditionalWindow: Equatable {
        let name: String
        let percent: Double?
        let resetsAt: Date?
    }
    var additionalWindows: [AdditionalWindow] = []

    /// `false` = reiner Fehler-Stand ohne ein einziges Limit (kein Cache
    /// vorhanden) — dann lohnen sich keine Gauge-Zeilen.
    var hasLimitData: Bool {
        fiveHourPercent != nil || sevenDayPercent != nil || modelWeeklyPercent != nil
    }
}

/// Grund, warum kein Live-Stand vom oauth/usage-Endpoint geholt werden konnte.
enum ClaudeUsageFetchProblem: Equatable {
    /// Kein Keychain-Secret (nie eingeloggt oder Item entfernt).
    case noCredentials
    /// Der letzte CLI-Ping meldete einen toten Login (Refresh-Token
    /// abgelehnt) — der Account braucht einen neuen Browser-Login.
    case loginExpired
    /// Token abgelaufen, aber unter dem Profil läuft gerade eine Session —
    /// deren Claude-Prozess erneuert den Token selbst, WhisperM8 pingt
    /// dann bewusst nicht. Kein Handlungsbedarf, nur kurz warten.
    case refreshBlockedBySession
    /// Access-Token abgelaufen — erst der manuelle Update-Button erneuert
    /// ihn (per CLI-Ping, `ClaudeAccountLimitPinger`).
    case tokenExpired
    /// Ping-Cooldown aktiv (letzter Ping/Fehlversuch liegt kurz zurück) —
    /// nächster Versuch frühestens ab `until`.
    case refreshCoolingDown(until: Date)
    /// Endpoint erreichbar, aber Fehlerstatus (z. B. 429 Rate-Limit).
    case httpStatus(Int)
    /// Kein Response (offline, Timeout).
    case network

    /// Login weg oder abgelaufen: Was das Konto vorher hatte (etwa gemerkte
    /// Limit-Zurücksetzungen), sagt dann nichts mehr.
    var invalidatesAccountState: Bool {
        switch self {
        case .loginExpired, .noCredentials: return true
        default: return false
        }
    }
}

/// Prozessweiter Cooldown für Token-Erneuerungen (CLI-Pings), pro Profil.
/// Historie: hier stand der Cooldown des eigenen OAuth-POSTs — der ist
/// ausgebaut (0 % Erfolgsquote, siehe `ClaudeAccountLimitPinger`). Der Store
/// bleibt, damit Pings nicht im Minutentakt wiederholt werden und das
/// Ergebnis des letzten Versuchs (z. B. „Login tot") sichtbar bleibt.
final class ClaudeTokenRefreshThrottle: @unchecked Sendable {
    static let shared = ClaudeTokenRefreshThrottle()

    struct Entry {
        var nextAllowedAt: Date
        /// Ergebnis des letzten Versuchs — wird während des Cooldowns weiter
        /// ausgewiesen (z. B. „Login abgelaufen" statt generischem Warten).
        var problem: ClaudeUsageFetchProblem?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// Aktiver Cooldown-Eintrag, `nil` sobald `nextAllowedAt` erreicht ist.
    func blockedEntry(forProfile name: String, now: Date) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[name], entry.nextAllowedAt > now else { return nil }
        return entry
    }

    func record(profile: String, nextAllowedAt: Date, problem: ClaudeUsageFetchProblem?) {
        lock.lock(); defer { lock.unlock() }
        entries[profile] = Entry(nextAllowedAt: nextAllowedAt, problem: problem)
    }

    /// Vergisst den letzten Versuch — nach einer Login-Erneuerung soll der
    /// nächste Abruf sofort wieder live gehen.
    func clear(profile: String) {
        lock.lock(); defer { lock.unlock() }
        entries[profile] = nil
    }
}

/// Fragt die 5h-/Wochen-Limits eines Account-Profils ab: OAuth-Token aus dem
/// Keychain (Service-Name deterministisch aus dem Profil berechnet), dann
/// `GET api.anthropic.com/api/oauth/usage` — derselbe (inoffizielle) Endpoint,
/// den auch die Statusline und Community-Monitore nutzen. Der Zusatz
/// `?cedar_ember=1&skip_spend=1` (wie Claude Code 2.1.333 für dieselbe
/// Abfrage) bringt im selben Abruf die Limit-Zurücksetzungen mit; einen
/// zweiten Request gibt es dafür nicht, Drosselung und 401-Verhalten bleiben
/// dieselben.
///
/// Der Fetcher ist strikt PASSIV: er rotiert nie Tokens. Der frühere eigene
/// Refresh-POST auf den OAuth-Token-Endpoint ist ausgebaut — er wurde in der
/// Praxis zu null Prozent akzeptiert (streng pro IP gedrosselt, 429-Sperren
/// im 25+-Minuten-Bereich; Befund 2026-08-09) und riskierte, den
/// Refresh-Token einer parallel startenden CLI zu entwerten. Abgelaufene
/// Tokens erneuert ausschließlich der `ClaudeAccountLimitPinger` (manueller
/// Update-Button) über die Claude-CLI selbst, deren Refresh nachweislich
/// durchgeht.
///
/// Antworten werden in den Statusline-Cache gespiegelt, Fallback-Kette bei
/// Fehlern: Cache (mit `liveFetchProblem`) → leerer Fehler-Stand. Tokens
/// bleiben in-process und werden nie geloggt.
struct ClaudeAccountUsageFetcher {
    /// Kennung wie Claude Code beim selben Abruf (abgelesen an 2.1.333: der
    /// allgemeine API-Client setzt `User-Agent` aus `r9()` =
    /// `claude-cli/<version> (external, <entrypoint>)`, Entrypoint im Terminal
    /// `cli`). Mit der früheren Kennung `claude-code/<version>` meldete der
    /// Server für die Zurücksetzungen `ineligible_reason: surface`.
    static func userAgent(version: String) -> String {
        "claude-cli/\(version) (external, cli)"
    }

    /// Version, an der die Kennung abgelesen wurde; Untergrenze, damit der
    /// Server nie eine ältere Version sieht als die, die den Block kennt.
    static let minimumClaudeVersion = ClaudeCLIVersion(components: [2, 1, 333])

    /// Installierte Claude-Code-Version (gecacht, blockiert nie; in Tests und
    /// in der CLI `nil`).
    var installedClaudeVersion: () -> ClaudeCLIVersion? = { ClaudeCLIVersionProbe.shared.installedVersion() }

    /// Gesendete Version: die installierte, mindestens `minimumClaudeVersion`.
    var claudeVersionForUserAgent: String {
        max(installedClaudeVersion() ?? Self.minimumClaudeVersion, Self.minimumClaudeVersion).string
    }

    var profiles = ClaudeAccountProfiles()

    /// Test-Injektion: URL-Request ausführen → (Body, HTTP-Status).
    var httpResponse: (URLRequest) async -> (Data?, Int?) = { request in
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            return (nil, nil)
        }
        return (data, (response as? HTTPURLResponse)?.statusCode)
    }

    /// Profile, unter denen gerade eine Session läuft — deren Claude-Prozess
    /// hält den Token selbst frisch (kein Ping nötig, präzisere UI-Auskunft).
    var busyProfileNames: () async -> Set<String> = defaultBusyProfileNames

    /// Default: laufende PTYs der App gegen die Session-Stempel des Stores
    /// auflösen. Static, damit der `ClaudeAccountLimitPinger` dieselbe
    /// Definition nutzt.
    static func defaultBusyProfileNames() async -> Set<String> {
        await MainActor.run {
            let running = AgentTerminalRegistry.shared.activeSessionIDs
            guard !running.isEmpty else { return [] }
            let sessions = AgentSessionStore().loadWorkspace().sessions
            return Set(
                sessions
                    .filter { running.contains($0.id) }
                    .map { $0.claudeProfileName ?? ClaudeAccountProfiles.mainProfileName }
            )
        }
    }

    /// Cache-Basis wie in der Statusline: `${TMPDIR:-/tmp/}` — macOS' privates
    /// per-User-Temp-Verzeichnis, für App und Shells desselben Users identisch.
    var temporaryDirectory: String = ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp/"

    var now: () -> Date = Date.init

    /// Cooldown-Store — injizierbar, damit Tests nicht über das
    /// prozessweite Singleton koppeln.
    var refreshThrottle: ClaudeTokenRefreshThrottle = .shared

    /// Letzter Live-Stand der Zurücksetzungen. Ohne Vorgabe unter dem Home der
    /// Profile (`Library/Application Support`), damit Tests mit eigenem Home
    /// nie die echte Datei lesen oder schreiben.
    var limitResetsFileOverride: ClaudeLimitResetsFile?

    var limitResetsFile: ClaudeLimitResetsFile {
        limitResetsFileOverride ?? ClaudeLimitResetsFile(
            applicationSupport: profiles.homeDirectory
                .appendingPathComponent("Library/Application Support", isDirectory: true))
    }

    /// Holt Usage ausschließlich mit dem vorhandenen Access-Token;
    /// abgelaufen → Cache + präzises Problem, ohne irgendeinen Token-Endpoint
    /// zu berühren.
    func fetchUsage(forProfile name: String) async -> ClaudeAccountUsage? {
        switch await fetchLiveUsage(forProfile: name) {
        case .usage(let usage):
            return usage
        case .problem(let problem):
            if var cached = lastKnownUsage(forProfile: name) {
                cached.liveFetchProblem = problem
                return cached
            }
            // Kein Cache: leeren Stand mit Grund liefern — auch bei fehlendem
            // Token. Die Aufrufer fragen nur Profile mit `oauthAccount` ab;
            // fehlt dort das Secret (Logout, verworfener Refresh), braucht es
            // einen neuen Login, und genau das soll die UI sagen statt
            // „Keine Daten".
            return ClaudeAccountUsage(fetchedAt: now(), isLive: false, liveFetchProblem: problem)
        }
    }

    // MARK: - Live-Fetch

    private enum LiveResult {
        case usage(ClaudeAccountUsage)
        case problem(ClaudeUsageFetchProblem)
    }

    /// Keine Cache-Antwort und keine Zuordnung zum alten Profil nach einem
    /// Wechsel während des Abrufs. Die Prüfung startet keinen Login-Ping.
    func fetchForResetReview(_ profile: ClaudeAccountProfile) async -> ClaudeAccountUsage? {
        guard profiles.profile(named: profile.name) == profile,
              case .usage(let usage) = await fetchLiveUsage(forProfile: profile.name, verifying: profile) else { return nil }
        return usage
    }

    private func fetchLiveUsage(forProfile name: String, verifying profile: ClaudeAccountProfile? = nil) async -> LiveResult {
        guard let secret = readSecret(forProfile: name) else {
            return .problem(.noCredentials)
        }

        // Abgelaufenes Token würde garantiert 401en — gar nicht erst anfragen.
        if let expiresAt = secret.expiresAt, expiresAt.timeIntervalSince(now()) < 60 {
            return .problem(await expiredTokenProblem(forProfile: name))
        }

        var (body, status) = await httpResponse(usageRequest(token: secret.accessToken, url: Self.usageURL))
        // Lehnt der Server den inoffiziellen Zusatz einmal ab (400/422), sollen
        // die Limit-Balken nicht daran hängen: genau ein zweiter Versuch ohne
        // Zusatz, die Zurücksetzungen gelten dann als nicht abrufbar.
        let resetsRejected = status == 400 || status == 422
        if resetsRejected {
            (body, status) = await httpResponse(usageRequest(token: secret.accessToken, url: Self.plainUsageURL))
        }
        guard let status else { return .problem(.network) }
        guard (200..<300).contains(status) else {
            // 401 trotz (laut Stempel) gültigem Token: vorzeitig entwertet —
            // gleiche Auskunft wie „abgelaufen", der Update-Ping hilft auch hier.
            guard status != 401 else {
                return .problem(await expiredTokenProblem(forProfile: name))
            }
            return .problem(.httpStatus(status))
        }
        guard let body, let usage = Self.parseUsage(body, fetchedAt: now(), isLive: true) else {
            return .problem(.httpStatus(status))
        }
        if let profile {
            guard profiles.profile(named: name) == profile,
                  readSecret(forProfile: name)?.accessToken == secret.accessToken else { return .problem(.noCredentials) }
        }
        writeCache(body, forProfile: name)
        var shown = usage
        if resetsRejected {
            // Nicht abrufbar: nichts anzeigen, den gemerkten Stand nicht anfassen.
            shown.limitResets = nil
        } else {
            rememberLimitResets(body, fetchedAt: usage.fetchedAt, forProfile: name)
        }
        // Kaputter Block: der gemerkte Stand bleibt sichtbar, als älter markiert.
        if profile == nil, !resetsRejected, shown.limitResets == nil, let entry = limitResetsFile.entry(forProfile: name) {
            shown.limitResets = entry.resets
            shown.limitResetsFetchedAt = entry.fetchedAt
        }
        // Statistik: der Live-Stand landet ohne eigene Abfrage im Limit-Verlauf.
        StatisticsLimitRecorder.recordClaude(usage, profile: name) {
            profiles.profile(named: name).planDisplayName
        }
        return .usage(shown)
    }

    /// Präzise Auskunft bei abgelaufenem Token: ein Cooldown-Eintrag des
    /// letzten Ping-Versuchs (z. B. „Login abgelaufen") schlägt die Heuristik;
    /// läuft eine Session unter dem Profil, erneuert die den Token gleich
    /// selbst; sonst das generische „Update drücken".
    private func expiredTokenProblem(forProfile name: String) async -> ClaudeUsageFetchProblem {
        if let entry = refreshThrottle.blockedEntry(forProfile: name, now: now()) {
            return entry.problem ?? .refreshCoolingDown(until: entry.nextAllowedAt)
        }
        if await busyProfileNames().contains(name) {
            return .refreshBlockedBySession
        }
        return .tokenExpired
    }

    /// Live-Antwort: Block merken; fehlt er oder ist er `null`, gilt der alte
    /// Stand nicht mehr. Ein kaputter Block lässt den alten stehen.
    private func rememberLimitResets(_ body: Data, fetchedAt: Date, forProfile name: String) {
        let block = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["cedar_ember"]
        if let block, !(block is NSNull) {
            // Gespeichert wird nur, was die Anzeige braucht, nicht der rohe Block.
            if let resets = ClaudeLimitResets.parse(block) {
                limitResetsFile.save(resets, fetchedAt: fetchedAt, forProfile: name)
            }
        } else {
            limitResetsFile.remove(profile: name)
        }
    }

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    /// Rückfall bei 400/422 auf den Zusatz: der Abruf von früher.
    static let plainUsageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private func usageRequest(token: String, url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 6
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // Genau die Kopfzeilen, die Claude Code hier schickt: Authorization,
        // anthropic-beta (OAuth), Content-Type, User-Agent. Kein
        // anthropic-version und kein x-app (setzt der Client für diesen
        // Abruf nicht).
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(Self.userAgent(version: claudeVersionForUserAgent), forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: - Keychain-Secret (nur lesen — Rotation macht die CLI)

    private struct KeychainSecret {
        var accessToken: String
        var expiresAt: Date?
    }

    private func readSecret(forProfile name: String) -> KeychainSecret? {
        let service = profiles.keychainService(forProfile: name)
        let (status, secret) = profiles.readKeychainSecret(service: service)
        guard status == 0,
              let data = secret.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = raw["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        let millis = (oauth["expiresAt"] as? Double) ?? (oauth["expiresAt"] as? Int).map(Double.init)
        return KeychainSecret(
            accessToken: token,
            expiresAt: millis.map { Date(timeIntervalSince1970: $0 / 1000) }
        )
    }

    // MARK: - Cache

    /// Fallback: letzter Stand aus dem Statusline-Cache (gleiche Datei, die
    /// `statusline-command.sh` und `ccs status` schreiben). Liest zusätzlich
    /// den Alt-Pfad unter literal `/tmp/`, den frühere App-Versionen schrieben.
    /// Intern statt privat: der Statistik-Sammler liest denselben Cache.
    func cachedUsage(forProfile name: String) -> ClaudeAccountUsage? {
        for path in [cachePath(forProfile: name), legacyCachePath(forProfile: name)] {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            // `/tmp` teilen sich alle Benutzer: eine fremde Datei mit passendem
            // Namen zeigte sonst fremde oder manipulierte Limits (LR-KO-012).
            guard Self.isOwnedByCurrentUser(attributes),
                  let data = FileManager.default.contents(atPath: path) else { continue }
            let mtime = (attributes?[.modificationDate] as? Date) ?? Date()
            // Die Statuszeile frischt die Prozentwerte auf, lässt aber das
            // Änderungsdatum stehen (das steuert ihren eigenen Abruf-Takt) und
            // vermerkt den Zeitpunkt im Feld `statusline_captured_at`.
            let fetchedAt = max(mtime, Self.statuslineCapturedAt(data) ?? .distantPast)
            if var usage = Self.parseUsage(data, fetchedAt: fetchedAt, isLive: false) {
                // `statusline_captured_at` gilt nur für die Felder, die die
                // Statuszeile liefert. Das modellbezogene Limit ist so alt wie
                // der letzte Abruf, also wie das Änderungsdatum.
                if usage.modelWeeklyPercent != nil, mtime < fetchedAt {
                    usage.modelWeeklyFetchedAt = mtime
                }
                // Die Statuszeile fragt ohne `cedar_ember=1` ab, ihr Cache
                // trägt den Block meist nicht. Der eigene letzte Live-Stand
                // gilt dann, mit seinem Zeitpunkt.
                // Unter einer Minute Abstand gilt als derselbe Abruf (der
                // Cache entsteht Millisekunden nach dem Eintrag).
                // Der jüngere Stand gewinnt: Block im Cache (so alt wie das
                // Änderungsdatum) oder gemerkter Eintrag.
                let entry = limitResetsFile.entry(forProfile: name)
                if let entry, usage.limitResets == nil || entry.fetchedAt.timeIntervalSince(mtime) > -60 {
                    usage.limitResets = entry.resets
                    usage.limitResetsFetchedAt = fetchedAt.timeIntervalSince(entry.fetchedAt) >= 60 ? entry.fetchedAt : nil
                } else if usage.limitResets != nil, fetchedAt.timeIntervalSince(mtime) >= 60 {
                    usage.limitResetsFetchedAt = mtime
                }
                return usage
            }
        }
        return nil
    }

    /// Cache wie `cachedUsage`; fehlt er (TMPDIR nach Neustart geleert, Konto
    /// ohne Statuszeile), bleibt wenigstens der gemerkte Stand der
    /// Zurücksetzungen — ein Stand ohne Limits (`hasLimitData == false`).
    /// Der Statistik-Sammler nimmt bewusst `cachedUsage`.
    func lastKnownUsage(forProfile name: String) -> ClaudeAccountUsage? {
        if let cached = cachedUsage(forProfile: name) { return cached }
        guard let entry = limitResetsFile.entry(forProfile: name) else { return nil }
        return ClaudeAccountUsage(
            fetchedAt: entry.fetchedAt, isLive: false,
            limitResets: entry.resets, limitResetsFetchedAt: entry.fetchedAt)
    }

    static func isOwnedByCurrentUser(_ attributes: [FileAttributeKey: Any]?, uid: uid_t = getuid()) -> Bool {
        guard let owner = attributes?[.ownerAccountID] as? NSNumber else { return false }
        return owner.uint32Value == uid
    }

    private func cachePath(forProfile name: String) -> String {
        (temporaryDirectory as NSString).appendingPathComponent("claude-usage-cache-\(name).json")
    }

    private func legacyCachePath(forProfile name: String) -> String {
        "/tmp/claude-usage-cache-\(name).json"
    }

    /// Verwirft den Cache eines Profils — nach „Als Hauptkonto übernehmen"
    /// zeigte `main` sonst bis zum nächsten Live-Abruf die Limits des alten
    /// Kontos.
    func discardCache(forProfile name: String) {
        for path in [cachePath(forProfile: name), legacyCachePath(forProfile: name)] {
            try? FileManager.default.removeItem(atPath: path)
        }
        limitResetsFile.remove(profile: name)
    }

    private func writeCache(_ body: Data, forProfile name: String) {
        FileManager.default.createFile(atPath: cachePath(forProfile: name), contents: body)
    }

    /// Parst die Endpoint-Antwort (`five_hour`/`seven_day` mit `utilization`
    /// bzw. `used_percentage` und `resets_at` als ISO-String oder Epoch).
    static func parseUsage(_ data: Data, fetchedAt: Date, isLive: Bool) -> ClaudeAccountUsage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil || obj["error"] is NSNull else { return nil }

        func percentage(_ value: Any?) -> Double? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  (0...100).contains(number.doubleValue) else { return nil }
            return number.doubleValue
        }
        func window(_ key: String) -> (Double?, Date?) {
            guard let dict = obj[key] as? [String: Any] else { return (nil, nil) }
            let percent = percentage(dict["utilization"] ?? dict["used_percentage"])
            return (percent, parseResetDate(dict["resets_at"]))
        }

        let (fiveHour, fiveHourReset) = window("five_hour")
        let (sevenDay, sevenDayReset) = window("seven_day")

        // Modell-gescoptes Wochen-Limit aus dem limits-Array (z. B. Fable:
        // kind=weekly_scoped, scope.model.display_name="Fable").
        var modelPercent: Double?
        var modelReset: Date?
        var modelLabel: String?
        var additional: [ClaudeAccountUsage.AdditionalWindow] = []
        let limits = (obj["limits"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        for (i, scoped) in limits.filter({ $0["kind"] as? String == "weekly_scoped" }).enumerated() {
            let scope = scoped["scope"] as? [String: Any]
            let label = (scope?["model"] as? [String: Any])?["display_name"] as? String
            let percent = percentage(scoped["percent"])
            let reset = parseResetDate(scoped["resets_at"])
            if i == 0 {
                modelPercent = percent
                modelReset = reset
                modelLabel = label
            } else {
                additional.append(.init(name: label ?? String(localized: "Model"), percent: percent, resetsAt: reset))
            }
        }
        for key in obj.keys.sorted() where key.hasPrefix("seven_day_") && obj[key] is [String: Any] {
            let (percent, date) = window(key)
            let name = key.dropFirst("seven_day_".count).replacingOccurrences(of: "_", with: " ").capitalized
            additional.append(.init(name: name, percent: percent, resetsAt: date))
        }

        guard fiveHour != nil || sevenDay != nil || modelPercent != nil else { return nil }
        return ClaudeAccountUsage(
            fiveHourPercent: fiveHour,
            fiveHourResetsAt: fiveHourReset,
            sevenDayPercent: sevenDay,
            sevenDayResetsAt: sevenDayReset,
            modelWeeklyPercent: modelPercent,
            modelWeeklyResetsAt: modelReset,
            modelWeeklyLabel: modelLabel,
            fetchedAt: fetchedAt,
            isLive: isLive,
            // Inoffizieller Zusatz: kaputt oder fehlend ergibt `nil`, die
            // Limits oben bleiben davon unberührt.
            limitResets: ClaudeLimitResets.parse(obj["cedar_ember"]), additionalWindows: additional
        )
    }

    /// Zeitpunkt, zu dem die Statuszeile die Werte aus Claudes `rate_limits`
    /// in den Cache übernommen hat (Epoch-Sekunden), sonst `nil`.
    static func statuslineCapturedAt(_ data: Data) -> Date? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let epoch = (obj["statusline_captured_at"] as? Double)
            ?? (obj["statusline_captured_at"] as? Int).map(Double.init)
        return epoch.map { Date(timeIntervalSince1970: $0) }
    }

    static func parseResetDate(_ value: Any?) -> Date? {
        // Zahl = Epoch-Sekunden. JSON-`true`/`false` kommen ebenfalls als
        // NSNumber an und ergäben sonst 1970.
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
            return Date(timeIntervalSince1970: number.doubleValue)
        }
        guard let string = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}
