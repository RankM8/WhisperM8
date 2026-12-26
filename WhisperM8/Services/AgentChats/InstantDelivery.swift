import CryptoKit
import Foundation

/// Sofort-Zustellung an arbeitende Chats (`MidTurnDelivery`): ab Werk an, ohne
/// Schalter in der Oberfläche (Entscheidung des Users, 26.12.2026). Die Notbremse
/// bedienen die Chats selbst: `whisperm8 chats delivery queue` bzw. `instant`.
///
/// Dafür trägt die App ihre Tastenfolge selbst in Claudes `keybindings.json` ein
/// (`ClaudeQuietSubmitKey`): beim Start und beim Einschalten. Vorhandene Einträge
/// bleiben, der Stand davor wird gesichert. Ausschalten entfernt den Eintrag wieder,
/// aber nur, wenn die App ihn angelegt hat und die Datei seitdem unverändert ist.
/// Sonst bleibt er stehen; ohne die App bewirkt er nichts.
enum InstantDelivery {
    /// Gilt sie für diesen Zielchat?
    static func isOn(for sessionID: UUID, preferences: AppPreferences = .shared) -> Bool {
        guard preferences.isInstantDeliveryEnabled else { return false }
        guard let only = preferences.instantDeliveryOnly else { return true }
        return UUID(uuidString: only) == sessionID
    }

    enum KeyProblem: String {
        case taken, unreadable, changedMeanwhile

        init(_ error: Error) {
            switch error as? ClaudeQuietSubmitKey.WriteError {
            case .taken: self = .taken
            case .changedMeanwhile: self = .changedMeanwhile
            case .unreadable, nil: self = .unreadable
            }
        }
    }

    private static let lock = NSLock()

    /// Pfad und Inhalt: Eine andere oder inzwischen geänderte Datei gehört dem User.
    private static func fingerprint(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map {
            path + "\n" + SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Bringt die Tastendatei auf den gewünschten Stand. `nil` = alles in Ordnung.
    /// Dateizugriff: nicht auf dem Main Thread aufrufen.
    @discardableResult
    static func syncKey(
        preferences: AppPreferences = .shared, profiles: ClaudeAccountProfiles = ClaudeAccountProfiles(),
        backupDir: URL = AppInstance.applicationSupport.appendingPathComponent("WhisperM8/claude-backups", isDirectory: true)
    ) -> KeyProblem? {
        lock.lock()
        defer { lock.unlock() }
        let main = profiles.configDir(forProfile: ClaudeAccountProfiles.mainProfileName)
        let file = ClaudeQuietSubmitKey.fileURL(configDir: main).resolvingSymlinksInPath().path
        // Eine Test-Instanz schreibt nie durch einen Link nach draußen.
        if let root = AppInstance.testRoot, !file.hasPrefix(root.resolvingSymlinksInPath().path + "/") { return .unreadable }
        do {
            if preferences.isInstantDeliveryEnabled {
                if try ClaudeQuietSubmitKey.setEnabled(true, configDir: main, backupDir: backupDir) {
                    preferences.instantDeliveryKeyFile = fingerprint(file)
                    // Gab es die Datei bisher nicht, fehlt den Profilen noch der Link darauf.
                    _ = profiles.healSharedItems(backupRoot: backupDir, items: ["keybindings.json"])
                }
            } else if let owned = preferences.instantDeliveryKeyFile {
                // Gerade kein gültiges JSON: später noch einmal ansehen, nichts vergessen.
                if let data = FileManager.default.contents(atPath: file),
                   (try? JSONSerialization.jsonObject(with: data)) == nil { throw ClaudeQuietSubmitKey.WriteError.unreadable }
                if owned == fingerprint(file) { try ClaudeQuietSubmitKey.setEnabled(false, configDir: main, backupDir: backupDir) }
                preferences.instantDeliveryKeyFile = nil
            }
            return nil
        } catch {
            let problem = KeyProblem(error)
            Logger.agentStore.error("instant_delivery_key_failed problem=\(problem.rawValue, privacy: .public)")
            return problem
        }
    }
}

// MARK: - Socket

extension AgentControlRequestHandler {
    /// Ohne `mode` nur der Stand. `only`: Sitzung, für die allein sie gilt.
    static let deliveryModeMethod = "chats.delivery"

    func deliveryMode(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        let preferences = AppPreferences.shared
        var problem: InstantDelivery.KeyProblem?
        if let mode = request.params["mode"]?.stringValue {
            let only = request.params["only"]?.stringValue
            if let refusal = Self.setDeliveryMode(mode, only: only, preferences: preferences) {
                return .failure(requestID: request.requestID, code: .invalid, message: refusal)
            }
            problem = await Task.detached(priority: .userInitiated) { InstantDelivery.syncKey() }.value
            await audit(request.actor, method: "delivery", target: only, outcome: problem?.rawValue ?? mode, prompt: nil)
        }
        return .success(requestID: request.requestID, result: .object([
            "mode": .string(preferences.isInstantDeliveryEnabled ? "instant" : "queue"),
            "only": preferences.instantDeliveryOnly.map { .string($0) } ?? .null,
            "keyReady": .bool(ClaudeQuietSubmitKey.isBound(
                configDir: ClaudeAccountProfiles().configDir(forProfile: ClaudeAccountProfiles.mainProfileName))),
            "problem": problem.map { .string($0.rawValue) } ?? .null,
        ]))
    }

    /// Setzt den Wunsch. - Returns: Grund der Ablehnung, dann ist nichts geändert.
    static func setDeliveryMode(_ mode: String, only: String?, preferences: AppPreferences) -> String? {
        switch mode {
        case "queue" where only == nil:
            // Erst aus, dann die Beschränkung weg: sonst gälte sie kurz für alle.
            preferences.isInstantDeliveryEnabled = false
            preferences.instantDeliveryOnly = nil
        case "instant" where only == nil || UUID(uuidString: only ?? "") != nil:
            preferences.instantDeliveryOnly = only
            preferences.isInstantDeliveryEnabled = true
        case "queue", "instant": return "--only geht nur mit instant und der vollen ID eines Chats"
        default: return "mode ist instant oder queue"
        }
        return nil
    }
}
