import Foundation

/// Eigene Kopie von `~/.codex/models_cache.json` unter Application Support, die
/// nie auf den Katalog einer älteren Codex-Version zurückfällt.
///
/// Vorfall 13.12.2026: Auf einem Mac schrieben zwei Codex-Versionen dieselbe
/// Datei — die ChatGPT-App bringt ihre eigene CLI mit (0.177.1), Homebrew hatte
/// 0.153.4. Der Server liefert jeder Version nur die Modelle, die sie kennt; ein
/// Start der alten Version ließ gpt-6.1 bis gpt-6.3 aus der Datei verschwinden.
/// Router (Katalog) und Proxys (`CODEX_HOME`) lasen genau diese Datei, also
/// lehnten beide laufende Chats mit „Invalid GPT model identifier“ ab.
///
/// Die Kopie übernimmt eine neue Quelldatei nur, wenn sie von derselben oder
/// einer neueren `client_version` stammt. Stammt sie von einer älteren, bleibt
/// die Kopie — außer die Kopie ist viel älter als die Quelle (`staleAfter`),
/// damit ein verwaister neuer Stand nicht ewig gilt (etwa nach dem Löschen der
/// ChatGPT-App). `~/.codex` wird nur gelesen.
struct CodexModelCacheMirror: Sendable {
    let sourceURL: URL
    let directory: URL

    var mirrorURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    static let fileName = "models_cache.json"

    /// Ab diesem Abstand der `fetched_at`-Stempel gewinnt auch die Datei einer
    /// älteren Codex-Version.
    static let staleAfter: TimeInterval = 14 * 24 * 60 * 60

    static let live = CodexModelCacheMirror(
        sourceURL: AppInstance.home.appendingPathComponent(".codex/\(fileName)", isDirectory: false),
        directory: AppInstance.applicationSupport
            .appendingPathComponent("WhisperM8", isDirectory: true)
            .appendingPathComponent("codex-home", isDirectory: true)
    )

    enum Decision: Equatable {
        case adopt
        case keep
    }

    /// Kopfdaten einer Katalog-Datei — mehr braucht die Entscheidung nicht.
    struct Header: Equatable {
        let clientVersion: String?
        let fetchedAt: Date?
        let modelCount: Int
    }

    static func header(_ data: Data) -> Header? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [Any] else { return nil }
        return Header(
            clientVersion: object["client_version"] as? String,
            fetchedAt: (object["fetched_at"] as? String).flatMap(parseDate),
            modelCount: models.count
        )
    }

    /// Pur: Soll `candidate` (die Quelle) die vorhandene Kopie ersetzen?
    static func decision(existing: Data?, candidate: Data) -> Decision {
        guard let new = header(candidate), new.modelCount > 0 else { return .keep }
        guard let existing, let old = header(existing), old.modelCount > 0 else { return .adopt }
        guard let oldVersion = old.clientVersion else { return .adopt }
        if let newVersion = new.clientVersion,
           compareVersions(newVersion, oldVersion) != .orderedAscending {
            return .adopt
        }
        // Ältere (oder unbekannte) Version: nur, wenn die Kopie verwaist ist.
        if let newFetched = new.fetchedAt, let oldFetched = old.fetchedAt,
           newFetched.timeIntervalSince(oldFetched) > staleAfter {
            return .adopt
        }
        return .keep
    }

    /// Gleicht die Kopie mit der Quelle ab und liefert die Datei, die gelesen
    /// werden soll: die Kopie, sonst (nichts zu spiegeln, Schreibfehler) die Quelle.
    /// `nil` nur, wenn es weder Kopie noch Quelle gibt.
    @discardableResult
    func sync() -> URL? {
        let fileManager = FileManager.default
        let existing = try? Data(contentsOf: mirrorURL)
        guard let candidate = try? Data(contentsOf: sourceURL) else {
            return existing != nil ? mirrorURL : nil
        }
        if existing == candidate { return mirrorURL }
        switch Self.decision(existing: existing, candidate: candidate) {
        case .keep:
            let old = existing.flatMap(Self.header)
            let new = Self.header(candidate)
            Logger.claudeGPTRouter.warning(
                "codex_model_cache_kept_newer mirror_version=\(old?.clientVersion ?? "?", privacy: .public) source_version=\(new?.clientVersion ?? "?", privacy: .public) mirror_models=\(old?.modelCount ?? 0) source_models=\(new?.modelCount ?? 0)"
            )
            return existing != nil ? mirrorURL : sourceURL
        case .adopt:
            do {
                try fileManager.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try candidate.write(to: mirrorURL, options: .atomic)
                return mirrorURL
            } catch {
                Logger.claudeGPTRouter.warning(
                    "codex_model_cache_mirror_write_failed error=\(error.localizedDescription, privacy: .public)"
                )
                return sourceURL
            }
        }
    }

    // MARK: Hilfen

    /// Numerischer Vergleich von `0.177.4`-artigen Versionen; Nicht-Ziffern
    /// trennen nur.
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ value: String) -> [Int] {
            value.split { !$0.isNumber }.compactMap { Int($0) }
        }
        let left = parts(lhs)
        let right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func parseDate(_ value: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
