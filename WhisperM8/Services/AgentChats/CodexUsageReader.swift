import Foundation

/// Rate-Limit-Stand eines Codex-/ChatGPT-Accounts, gelesen aus den lokalen
/// Session-JSONLs: Codex schreibt in jedes `token_count`-Event ein
/// `rate_limits`-Objekt (verifiziert 2026-07-12, codex 0.144): `primary`/
/// `secondary` mit `used_percent`, `window_minutes` (300 = 5h-Fenster,
/// 10080 = Woche) und `resets_at` (Epoch) plus `plan_type`. Kein Endpoint,
/// keine Tokens — reine Datei-Lektüre.
struct CodexUsage: Equatable {
    struct Window: Equatable {
        var usedPercent: Double
        var windowMinutes: Int
        var resetsAt: Date?

        /// „5h", „Woche" oder „Xh" — abgeleitet aus der Fensterlänge.
        var label: String {
            switch windowMinutes {
            case 300: return "5h"
            case 10080: return "wk"
            default: return "\(windowMinutes / 60)h"
            }
        }
    }

    /// Modell-gescoptes Zusatz-Limit (z. B. „GPT-5.3-Codex-Spark") aus
    /// `additional_rate_limits` — das Codex-Pendant zum Fable-Wochen-Limit.
    struct ScopedLimit: Equatable {
        var name: String
        var window: Window
    }

    var primary: Window?
    var secondary: Window?
    var scopedLimits: [ScopedLimit] = []
    var planType: String?
    var emailAddress: String?
    /// `rate_limit.limit_reached` bzw. `allowed == false` der Live-Antwort:
    /// das Konto nimmt gerade KEINE Requests an. Ohne dieses Feld sah ein
    /// gesperrtes Konto aus wie eines bei 100 % (Befund 2026-09-16).
    var isLimitReached = false
    /// Zeitstempel des Events — die Daten sind so frisch wie der letzte
    /// Codex-Turn (JSONL) bzw. der Abruf (live).
    var capturedAt: Date?
    /// `true` = frisch vom wham/usage-Endpoint, `false` = JSONL-Snapshot.
    var isLive = false
    /// ID des tatsächlich abgefragten Kontos. Lokale Sitzungsstände haben keine gesicherte Zuordnung.
    var accountID: String?
    // Anders als der angefragte Account stammt diese ID aus der Antwort.
    var reportedAccountID: String?
    var memberID: String?
    var extraResetCount: Int?

    func matches(_ profile: GPTAccountProfile) -> Bool {
        guard isLive, let id = accountID, !id.isEmpty, profile.accountID == id,
              reportedAccountID == nil || reportedAccountID == id else { return false }
        guard let expected = profile.emailAddress else { return true }
        return expected.caseInsensitiveCompare(emailAddress ?? "") == .orderedSame
    }

    /// Kein Vorrat aus lokalen Sitzungen oder aus einem unbestätigten Arbeitsbereich.
    var verifiedResetCount: Int? {
        guard isLive, let id = accountID, !id.isEmpty, reportedAccountID == id,
              let emailAddress, !emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return extraResetCount
    }
}

struct CodexUsageReader {
    var sessionsRoot: URL = AppInstance.home
        .appendingPathComponent(".codex/sessions", isDirectory: true)
    var fileManager: FileManager = .default

    /// Jüngster bekannter Rate-Limit-Stand: durchsucht die neuesten
    /// Session-Dateien (mtime-sortiert) von hinten nach dem letzten
    /// `rate_limits`-Event. Tail-Read (256 KB) statt Voll-Parse — die
    /// JSONLs können > 50 MB groß sein.
    func latestUsage(maxFiles: Int = 6) -> CodexUsage? {
        for fileURL in newestSessionFiles(limit: maxFiles) {
            if let usage = latestUsage(inFile: fileURL) {
                return usage
            }
        }
        return nil
    }

    private func newestSessionFiles(limit: Int) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [(URL, Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            files.append((url, mtime))
        }
        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    func latestUsage(inFile fileURL: URL) -> CodexUsage? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let tailLength: UInt64 = 256 * 1024
        let offset = fileSize > tailLength ? fileSize - tailLength : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }

        // Letztes rate_limits-Event gewinnt (Events sind chronologisch).
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            if let usage = Self.parseRateLimitsLine(String(line)) {
                return usage
            }
        }
        return nil
    }

    /// Parst eine `token_count`-Event-Zeile. Pure + testbar.
    static func parseRateLimitsLine(_ line: String) -> CodexUsage? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = obj["payload"] as? [String: Any],
              let rateLimits = payload["rate_limits"] as? [String: Any] else {
            return nil
        }

        func window(_ key: String) -> CodexUsage.Window? {
            guard let dict = rateLimits[key] as? [String: Any],
                  let percent = (dict["used_percent"] as? Double) ?? (dict["used_percent"] as? Int).map(Double.init),
                  let minutes = dict["window_minutes"] as? Int else {
                return nil
            }
            let resets = (dict["resets_at"] as? Double) ?? (dict["resets_at"] as? Int).map(Double.init)
            return CodexUsage.Window(
                usedPercent: percent,
                windowMinutes: minutes,
                resetsAt: resets.map { Date(timeIntervalSince1970: $0) }
            )
        }

        let primary = window("primary")
        let secondary = window("secondary")
        guard primary != nil || secondary != nil else { return nil }

        var capturedAt: Date?
        if let timestamp = obj["timestamp"] as? String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            capturedAt = formatter.date(from: timestamp)
            if capturedAt == nil {
                formatter.formatOptions = [.withInternetDateTime]
                capturedAt = formatter.date(from: timestamp)
            }
        }

        return CodexUsage(
            primary: primary,
            secondary: secondary,
            planType: rateLimits["plan_type"] as? String,
            capturedAt: capturedAt
        )
    }
}

/// Live-Abfrage der Codex-/ChatGPT-Limits: Access-Token + Account-ID aus
/// `auth.json` des Codex-Homes, dann `GET chatgpt.com/backend-api/wham/usage`
/// (der Endpoint der offiziellen Codex-TUI; live verifiziert 2026-07-13).
/// Fallback bei Fehlern: JSONL-Snapshot via `CodexUsageReader`. Token bleibt
/// in-process, wird nie geloggt oder persistiert.
struct CodexUsageFetcher {
    /// Access-Token + Konto-ID fuer den Endpoint, aus einem der beiden
    /// Stores auf dieser Maschine gelesen (siehe `Credentials`).
    struct Credentials: Equatable {
        var accessToken: String
        var accountID: String?
    }

    var codexHome: URL = AppInstance.home
        .appendingPathComponent(".codex", isDirectory: true)
    /// Test-Injektion: URL-Request ausfuehren, Antwort-Body liefern.
    var httpBody: (URLRequest) async -> Data? = { request in
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url else { return nil }
        return data
    }
    /// Woher die Credentials kommen. Default: `~/.codex/auth.json` der
    /// Codex-CLI (Diktat, `whisperm8 agent`, ChatGPT.app). Fuer das
    /// GPT-Backend ist das die FALSCHE Quelle — der Proxy hat einen eigenen
    /// Grant (Befund 2026-09-16: Popover zeigte das neue CLI-Konto, GPT lief
    /// weiter gegen das gesperrte Proxy-Konto); dafuer `init(proxyAuthFile:)`.
    var credentialsResolver: () -> Credentials?
    /// Proxy-Store-Fetcher: kein JSONL-Fallback — der beschriebe das
    /// Codex-CLI-Konto, nicht das des Proxy-Grants.
    private var usesProxyStore = false
    /// `auth.json` des Proxy-Stores, nur für den Kontoschlüssel der Statistik.
    private var proxyAuthFile: URL?

    init(
        codexHome: URL? = nil,
        httpBody: ((URLRequest) async -> Data?)? = nil
    ) {
        if let codexHome { self.codexHome = codexHome }
        if let httpBody { self.httpBody = httpBody }
        let home = self.codexHome
        self.credentialsResolver = {
            Self.codexCLICredentials(at: home.appendingPathComponent("auth.json"))
        }
    }

    /// Usage des Kontos, das hinter einem Proxy-Store steht
    /// (`<CCP_CONFIG_DIR>/codex/auth.json`, Schema `access`/`accountId`).
    /// Der JSONL-Fallback bleibt der der Codex-CLI — fuer ein Proxy-Konto gibt
    /// es keine lokalen Session-Dateien.
    init(
        proxyAuthFile: URL,
        codexHome: URL? = nil,
        httpBody: ((URLRequest) async -> Data?)? = nil
    ) {
        self.init(codexHome: codexHome, httpBody: httpBody)
        self.credentialsResolver = { Self.proxyStoreCredentials(at: proxyAuthFile) }
        self.usesProxyStore = true
        self.proxyAuthFile = proxyAuthFile
    }

    func fetchUsage() async -> CodexUsage? {
        if let live = await fetchLiveUsage() {
            return live
        }
        guard !usesProxyStore else { return nil }
        let snapshot = CodexUsageReader(
            sessionsRoot: codexHome.appendingPathComponent("sessions", isDirectory: true)
        ).latestUsage()
        if let snapshot {
            StatisticsLimitRecorder.recordCodex(snapshot, account: statisticsAccount)
        }
        return snapshot
    }

    /// Kontoschlüssel im Limit-Verlauf der Statistik: `chatgpt:<profil>` für
    /// Proxy-Konten, `codex` für die Codex-CLI.
    var statisticsAccount: String {
        guard let proxyAuthFile else { return StatisticsLimitMapping.codexCLIAccount }
        return StatisticsLimitMapping.gptAccountKey(proxyAuthFile: proxyAuthFile)
    }

    /// Nur der Live-Abruf, ohne JSONL-Fallback — fuer Proxy-Konten, deren
    /// Snapshot aus den CLI-Sessions das falsche Konto beschriebe.
    ///
    /// `profile` prüft streng: Arbeitsbereich, gemeldete Konto-ID und E-Mail
    /// müssen passen (Prüfung vor einem Extra-Reset). Die gewöhnliche
    /// Limitanzeige fragt ohne: Die Antwort gehört zum Login im Store, auch wenn
    /// dort inzwischen ein anderes Mitglied angemeldet ist. Ob der Reset-Vorrat
    /// belegt ist, entscheidet `verifiedResetCount`.
    func fetchLiveUsage(matching profile: GPTAccountProfile? = nil) async -> CodexUsage? {
        guard let credentials = credentialsResolver(),
              !usesProxyStore || credentials.accountID?.isEmpty == false else { return nil }

        if let profile {
            guard usesProxyStore, profile.accountID == credentials.accountID else { return nil }
        }
        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 6
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let accountID = credentials.accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-ID")
        }

        guard let body = await httpBody(request),
              var usage = Self.parseWhamUsage(body, fetchedAt: Date()),
              !usesProxyStore || credentialsResolver() == credentials else { return nil }
        usage.accountID = credentials.accountID
        if let profile, !usage.matches(profile) { return nil }
        // Statistik: Live-Stand ohne eigene Abfrage mitschreiben.
        StatisticsLimitRecorder.recordCodex(usage, account: statisticsAccount)
        return usage
    }

    /// `~/.codex/auth.json`: `tokens.access_token` + `tokens.account_id`.
    static func codexCLICredentials(at url: URL) -> Credentials? {
        guard let data = try? Data(contentsOf: url),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = auth["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        return Credentials(accessToken: token, accountID: tokens["account_id"] as? String)
    }

    /// Proxy-Store: `access` + `accountId` (flach, kein `tokens`-Objekt).
    static func proxyStoreCredentials(at url: URL) -> Credentials? {
        guard let data = try? Data(contentsOf: url),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = auth["access"] as? String, !token.isEmpty else {
            return nil
        }
        return Credentials(accessToken: token, accountID: auth["accountId"] as? String)
    }

    /// Parst die wham/usage-Antwort: `plan_type`, `email`,
    /// `rate_limit.primary_window/secondary_window` (`used_percent`,
    /// `limit_window_seconds`, `reset_at`-Epoch) und
    /// `additional_rate_limits[]` (modell-gescopte Limits mit `limit_name`).
    static func parseWhamUsage(_ data: Data, fetchedAt: Date) -> CodexUsage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil || obj["error"] is NSNull else { return nil }
        let rateLimit = obj["rate_limit"] as? [String: Any] ?? [:]

        func window(_ dict: Any?) -> CodexUsage.Window? {
            guard let dict = dict as? [String: Any],
                  let number = dict["used_percent"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  (0...100).contains(number.doubleValue),
                  let seconds = dict["limit_window_seconds"] as? Int, seconds >= 60 else {
                return nil
            }
            let resets = (dict["reset_at"] as? NSNumber).flatMap { value -> Double? in
                guard CFGetTypeID(value) != CFBooleanGetTypeID(), (1...253402300799).contains(value.doubleValue) else { return nil }
                return value.doubleValue
            }
            return CodexUsage.Window(
                usedPercent: number.doubleValue,
                windowMinutes: seconds / 60,
                resetsAt: resets.map { Date(timeIntervalSince1970: $0) }
            )
        }

        let primary = window(rateLimit["primary_window"])
        let secondary = window(rateLimit["secondary_window"])
        var scoped: [CodexUsage.ScopedLimit] = []
        for entry in (obj["additional_rate_limits"] as? [[String: Any]]) ?? [] {
            guard let name = entry["limit_name"] as? String,
                  let limits = entry["rate_limit"] as? [String: Any] else { continue }
            for key in ["primary_window", "secondary_window"] {
                if let value = window(limits[key]) { scoped.append(.init(name: name, window: value)) }
            }
        }

        // Codex 0.177.1: rate_limit_reset_credits ist NICHT credits (bezahltes Guthaben).
        let summary = obj["rate_limit_reset_credits"] as? [String: Any]
        var count: Int?
        if let value = summary?["available_count"] as? NSNumber,
           CFGetTypeID(value) != CFBooleanGetTypeID(), let exact = value as? Int,
           (0...Int(Int32.max)).contains(exact) { count = exact }
        guard primary != nil || secondary != nil || !scoped.isEmpty || count != nil else { return nil }
        let limitReached = (rateLimit["limit_reached"] as? Bool) == true
            || (rateLimit["allowed"] as? Bool) == false
        return CodexUsage(
            primary: primary,
            secondary: secondary,
            scopedLimits: scoped,
            planType: obj["plan_type"] as? String,
            emailAddress: obj["email"] as? String,
            isLimitReached: limitReached,
            capturedAt: fetchedAt,
            isLive: true,
            reportedAccountID: obj["account_id"] as? String,
            memberID: obj["user_id"] as? String,
            extraResetCount: count
        )
    }
}
