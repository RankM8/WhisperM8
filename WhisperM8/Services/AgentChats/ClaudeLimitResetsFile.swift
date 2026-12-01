import Foundation

/// Letzter live abgerufener Stand der Limit-Zurücksetzungen je Claude-Konto,
/// abgelegt in `Application Support/WhisperM8/claude-limit-resets.json`.
///
/// Warum eine eigene Datei: Der Statusline-Cache im TMPDIR wird alle
/// 30 Minuten vom Statuszeilen-Skript ersetzt, das ohne `cedar_ember=1`
/// abfragt — der Block wäre dann wieder `null`. Hier bleibt der letzte
/// bekannte Stand stehen, für den Cache-Fallback der Konten-Ansicht und für
/// `whisperm8 chats accounts`, das ohne Netz und ohne Schlüsselbund nur von
/// Disk liest. Gespeichert wird der rohe Block, geparst wird beim Lesen —
/// eine Parser-Regel, kein zweites Format.
///
/// Inhalt: Anzahl, Art und Ablauf der Zurücksetzungen, keine Tokens.
struct ClaudeLimitResetsFile {
    struct Entry: Equatable {
        var fetchedAt: Date
        var resets: ClaudeLimitResets
    }

    var url: URL

    /// - Parameter applicationSupport: `~/Library/Application Support`. Der
    ///   Abruf leitet ihn aus dem Home seiner Profile ab, damit Tests mit
    ///   eigenem Home nie die echte Datei berühren.
    init(applicationSupport: URL = AppInstance.applicationSupport) {
        url = applicationSupport
            .appendingPathComponent("WhisperM8", isDirectory: true)
            .appendingPathComponent("claude-limit-resets.json")
    }

    init(url: URL) {
        self.url = url
    }

    /// Schreibvorgänge der parallelen Abrufe (je Konto ein Task) nacheinander.
    private static let writeLock = NSLock()

    func entry(forProfile name: String) -> Entry? {
        guard let raw = readProfiles()[name] as? [String: Any],
              let epoch = (raw["fetchedAt"] as? NSNumber)?.doubleValue,
              let resets = ClaudeLimitResets.parse(raw["block"]) else { return nil }
        return Entry(fetchedAt: Date(timeIntervalSince1970: epoch), resets: resets)
    }

    /// Merkt sich den rohen Block eines Live-Abrufs. Ein Block, den der Parser
    /// nicht versteht, wird nicht gespeichert (der alte Stand bleibt).
    func save(rawBlock: Any, fetchedAt: Date, forProfile name: String) {
        guard ClaudeLimitResets.parse(rawBlock) != nil else { return }
        update { profiles in
            profiles[name] = ["fetchedAt": fetchedAt.timeIntervalSince1970, "block": rawBlock]
        }
    }

    /// Vergisst den Stand eines Kontos. Ohne Eintrag wird nichts geschrieben.
    func remove(profile name: String) {
        guard readProfiles()[name] != nil else { return }
        update { profiles in profiles[name] = nil }
    }

    /// Umbenanntes Konto: Der Stand zieht unter den neuen Namen um (ein
    /// alter Eintrag unter dem neuen Namen fällt weg).
    func rename(profile oldName: String, to newName: String) {
        guard oldName != newName else { return }
        update { profiles in
            profiles[newName] = profiles.removeValue(forKey: oldName)
        }
    }

    // MARK: - Datei

    private func readProfiles() -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return root["profiles"] as? [String: Any] ?? [:]
    }

    private func update(_ change: (inout [String: Any]) -> Void) {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var profiles = readProfiles()
        change(&profiles)
        let root: [String: Any] = ["version": 1, "profiles": profiles]
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Erst eine Nachbardatei mit 0600 anlegen, dann per rename(2) tauschen:
        // die Datei ist nie, auch nicht kurz, mit Standardrechten sichtbar.
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(
            atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if Darwin.rename(temporary.path, url.path) != 0 {
            try? FileManager.default.removeItem(at: temporary)
        }
    }
}
