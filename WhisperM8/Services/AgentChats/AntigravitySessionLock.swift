import Foundation

/// Konversations-IDs von agy sind UUIDs (gemessen, z. B. in `presence/` und
/// `conversations/`). Die ID kommt aus einer Datei, die ein fremdes Programm
/// schreibt, und landet im Workspace, in Pfaden und als `--conversation`:
/// Alles, was nicht genau eine UUID ist, wird verworfen.
enum AntigravityConversationID {
    /// Die ID unverändert, wie agy sie meldet, oder `nil`.
    static func validated(_ raw: String?) -> String? {
        guard let raw, raw.count == 36, UUID(uuidString: raw) != nil else { return nil }
        return raw
    }

    /// Heimatordner, in dem agy seine Dateien schreibt: der echte des Nutzers.
    /// Nicht `AppInstance.home` — die Test-Instanz lenkt das um, agy läuft dort
    /// aber mit dem echten `HOME` (`scripts/test-instance.sh`). Nur gelesen.
    static var agyHome: URL { FileManager.default.homeDirectoryForCurrentUser }
}

/// Läuft eine agy-Konversation schon? agy hält solange eine `flock`-Sperre auf
/// `~/.gemini/antigravity-cli/presence/<id>.lock`; die Datei selbst bleibt
/// nach dem Ende liegen (gemessen 28.11.2026). agy verhindert ein zweites
/// Fortsetzen derselben Konversation nicht, deshalb prüft WhisperM8 vorher.
/// Nur gelesen: geöffnet ohne Schreibrecht, die Probe-Sperre sofort gelöst.
enum AntigravitySessionLock {
    /// `nil` für alles, was keine gültige ID ist (nie ein Pfad mit `../`).
    static func lockURL(conversationID: String, home: URL = AntigravityConversationID.agyHome) -> URL? {
        guard let id = AntigravityConversationID.validated(conversationID) else { return nil }
        return home.appendingPathComponent(".gemini/antigravity-cli/presence", isDirectory: true)
            .appendingPathComponent("\(id).lock")
    }

    /// Hat agy die Konversation noch? (Sitzungsdatei, nur ihr Dasein geprüft.)
    static func conversationExists(conversationID: String, home: URL = AntigravityConversationID.agyHome) -> Bool {
        guard let id = AntigravityConversationID.validated(conversationID) else { return false }
        return FileManager.default.fileExists(atPath: home
            .appendingPathComponent(".gemini/antigravity-cli/conversations/\(id).db").path)
    }

    /// `true`, wenn ein Prozess die Sperre hält. Keine Datei oder keine
    /// Berechtigung = läuft nicht (nichts, woran ein Start scheitern sollte).
    static func isHeld(conversationID: String, home: URL = AntigravityConversationID.agyHome) -> Bool {
        guard let path = lockURL(conversationID: conversationID, home: home)?.path else { return false }
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_SH | LOCK_NB) == 0 {
            flock(descriptor, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }
}
