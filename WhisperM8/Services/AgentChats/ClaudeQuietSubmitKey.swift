import Foundation

/// Eigene Tastenfolge zum Abschicken, die nur im Eingabefeld von Claude Code
/// belegt ist (`chat:submit` im Kontext „Chat“).
///
/// Enter bedeutet je nach Lage etwas anderes. Geht zwischen Einfügen und Enter
/// eine Rückfrage auf, beantwortet das Enter sie: gemessen an Claude Code 2.1.358
/// (25.12.2026), fünf von zehn Versuchen im Sekundenfenster, zwei davon mit der
/// ersten Auswahl. Diese Folge tat in Rückfragen und Freigaben nie etwas und
/// brach, anders als `chat:sendNow`, auch keine laufende Antwort ab.
///
/// Der Eintrag steht in Claudes `keybindings.json`. Ihn setzt und entfernt nur
/// der Schalter in den Einstellungen. Laufende Chats übernehmen ihn ohne Neustart.
/// Ohne Eintrag schreibt `send` nicht in arbeitende Chats.
enum ClaudeQuietSubmitKey {
    static let context = "Chat"
    static let chord = "ctrl+x ctrl+q"
    static let action = "chat:submit"
    /// Ctrl+X, Ctrl+Q.
    static let bytes: [UInt8] = [0x18, 0x11]

    /// Pur: Belegt diese Datei die Folge mit Abschicken? Der letzte Eintrag gilt.
    static func isBound(_ data: Data) -> Bool {
        guard let blocks = parse(data)?["bindings"] as? [[String: Any]] else { return false }
        var found: Any?
        for block in blocks where block["context"] as? String == context {
            if let value = (block["bindings"] as? [String: Any])?[chord] { found = value }
        }
        return found as? String == action
    }

    static func isBound(configDir: URL) -> Bool {
        (try? Data(contentsOf: fileURL(configDir: configDir))).map(isBound) ?? false
    }

    static func fileURL(configDir: URL) -> URL { configDir.appendingPathComponent("keybindings.json") }

    /// `<config>/projects/<Ordner>/<Sitzung>.jsonl` → `<config>`: Es zählt die
    /// Belegung des Kontos, in dem der Chat läuft.
    static func configDir(ofTranscript url: URL) -> URL {
        url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    enum WriteError: Error, Equatable {
        /// Kein gültiges JSON: nie überschreiben, der User schreibt sie von Hand.
        case unreadable
        /// Die Folge ist schon anders belegt.
        case taken
        /// Zwischen Lesen und Schreiben geändert.
        case changedMeanwhile
    }

    /// Pur: neuer Inhalt, `nil` = nichts zu tun. Alle fremden Einträge bleiben.
    static func updated(_ data: Data?, enabled: Bool) throws -> Data? {
        var root: [String: Any]
        if let data {
            guard let parsed = parse(data), parsed["bindings"] == nil || parsed["bindings"] is [[String: Any]] else {
                throw WriteError.unreadable
            }
            if isBound(data) == enabled { return nil }
            root = parsed
        } else {
            guard enabled else { return nil }
            root = ["$schema": "https://www.schemastore.org/claude-code-keybindings.json",
                    "$docs": "https://code.claude.com/docs/en/keybindings"]
        }
        var blocks = root["bindings"] as? [[String: Any]] ?? []
        let values = blocks.filter { $0["context"] as? String == context }
            .compactMap { ($0["bindings"] as? [String: Any])?[chord] }
        if enabled {
            guard values.isEmpty else { throw WriteError.taken }
            blocks.append(["context": context, "bindings": [chord: action]])
        } else {
            blocks = blocks.compactMap { block in
                guard block["context"] as? String == context, var keys = block["bindings"] as? [String: Any],
                      keys[chord] as? String == action else { return block }
                keys[chord] = nil
                var rest = block
                rest["bindings"] = keys
                return keys.isEmpty ? nil : rest
            }
        }
        root["bindings"] = blocks
        return try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Schreibt die Datei des Hauptkontos (Profile verlinken darauf). Sichert den
    /// Stand davor im App-Ordner und folgt einem Symlink.
    static func setEnabled(_ enabled: Bool, configDir: URL, backupDir: URL, now: Date = Date()) throws {
        let url = fileURL(configDir: configDir).resolvingSymlinksInPath()
        let fm = FileManager.default
        let before = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard let after = try updated(before, enabled: enabled) else { return }
        if let before {
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
            try before.write(to: backupDir.appendingPathComponent("keybindings-\(stamp).json"), options: .atomic)
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        guard (fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil) == before else {
            throw WriteError.changedMeanwhile
        }
        let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try after.write(to: url, options: .atomic)
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    }

    private static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
