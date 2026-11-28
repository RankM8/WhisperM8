import Foundation

/// Läuft eine agy-Konversation schon? agy hält solange eine `flock`-Sperre auf
/// `~/.gemini/antigravity-cli/presence/<id>.lock`; die Datei selbst bleibt
/// nach dem Ende liegen (gemessen 28.11.2026). agy verhindert ein zweites
/// Fortsetzen derselben Konversation nicht, deshalb prüft WhisperM8 vorher.
/// Nur gelesen: geöffnet ohne Schreibrecht, die Probe-Sperre sofort gelöst.
enum AntigravitySessionLock {
    static func lockURL(conversationID: String, home: URL = AppInstance.home) -> URL {
        home.appendingPathComponent(".gemini/antigravity-cli/presence", isDirectory: true)
            .appendingPathComponent("\(conversationID).lock")
    }

    /// Hat agy die Konversation noch? (Sitzungsdatei, nur ihr Dasein geprüft.)
    static func conversationExists(conversationID: String, home: URL = AppInstance.home) -> Bool {
        FileManager.default.fileExists(atPath: home
            .appendingPathComponent(".gemini/antigravity-cli/conversations/\(conversationID).db").path)
    }

    /// `true`, wenn ein Prozess die Sperre hält. Keine Datei oder keine
    /// Berechtigung = läuft nicht (nichts, woran ein Start scheitern sollte).
    static func isHeld(conversationID: String, home: URL = AppInstance.home) -> Bool {
        let path = lockURL(conversationID: conversationID, home: home).path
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
