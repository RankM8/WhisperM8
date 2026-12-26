import CryptoKit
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
/// Der Eintrag steht in Claudes `keybindings.json`. Ihn setzt und entfernt
/// `InstantDelivery`. Laufende Chats übernehmen ihn ohne Neustart.
/// Ohne Eintrag schreibt `send` nicht in arbeitende Chats.
enum ClaudeQuietSubmitKey {
    static let context = "Chat"
    static let chord = "ctrl+x ctrl+q"
    static let action = "chat:submit"
    /// Ctrl+X, Ctrl+Q.
    static let bytes: [UInt8] = [0x18, 0x11]

    /// Pur: Schickt die Folge im Eingabefeld ab, und bedeutet sie sonst nirgends
    /// etwas? Der letzte Eintrag gilt. Wer sie (oder eine ihrer Tasten) in einem
    /// anderen Kontext belegt, etwa mit `confirm:yes`, könnte damit eine Freigabe
    /// bestätigen: dann lieber gar nicht benutzen.
    static func isBound(_ data: Data) -> Bool {
        guard let blocks = parse(data)?["bindings"] as? [[String: Any]] else { return false }
        return !hasForeignUse(blocks) && ownValue(blocks) as? String == action
    }

    private static func ownValue(_ blocks: [[String: Any]]) -> Any? {
        entries(blocks).last { $0.context == context && $0.keys == chord }?.value
    }

    private static func hasForeignUse(_ blocks: [[String: Any]]) -> Bool {
        let strokes = chord.split(separator: " ").map(String.init)
        return entries(blocks).contains { entry in
            guard !(entry.value is NSNull) else { return false }
            // Im Eingabefeld darf Ctrl+Q allein belegt sein, nicht aber der Anfang der Folge.
            if entry.context == context { return entry.keys == strokes[0] }
            return entry.keys == chord || strokes.contains(entry.keys)
        }
    }

    private static func entries(_ blocks: [[String: Any]]) -> [(context: String, keys: String, value: Any)] {
        blocks.flatMap { block in
            ((block["bindings"] as? [String: Any]) ?? [:]).map {
                (block["context"] as? String ?? "", normalized($0.key), $0.value)
            }
        }
    }

    /// „Control + X  control+q“ und „ctrl+x ctrl+q“ sind dieselbe Folge.
    static func normalized(_ keys: String) -> String {
        keys.lowercased().replacingOccurrences(of: "control", with: "ctrl")
            .replacingOccurrences(of: #"\s*\+\s*"#, with: "+", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
            root = parsed
        } else {
            guard enabled else { return nil }
            root = ["$schema": "https://www.schemastore.org/claude-code-keybindings.json",
                    "$docs": "https://code.claude.com/docs/en/keybindings"]
        }
        var blocks = root["bindings"] as? [[String: Any]] ?? []
        if enabled {
            guard !hasForeignUse(blocks) else { throw WriteError.taken }
            if let value = ownValue(blocks) {
                guard value as? String == action else { throw WriteError.taken }
                return nil
            }
            blocks.append(["context": context, "bindings": [chord: action]])
        } else {
            // Nur der Block, wie ihn die App anlegt. Hat der User die Folge selbst in
            // einen seiner Blöcke geschrieben, bleibt sie dort.
            guard let own = blocks.lastIndex(where: {
                ($0 as NSDictionary).isEqual(to: ["context": context, "bindings": [chord: action]])
            }) else { return nil }
            blocks.remove(at: own)
        }
        root["bindings"] = blocks
        return try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Schreibt die Datei des Hauptkontos (Profile verlinken darauf). Sichert den
    /// Stand davor im App-Ordner und folgt einem Symlink.
    /// - Parameter onlyIfUnchangedSince: Fingerabdruck von damals. Passt er nicht
    ///   mehr zu Datei und Inhalt, bleibt alles, wie es ist.
    /// - Returns: Fingerabdruck des geschriebenen Stands, `nil` = nichts geändert.
    ///   Beim Einschalten heißt das: Den Eintrag hatte der User schon selbst.
    @discardableResult
    static func setEnabled(
        _ enabled: Bool, configDir: URL, backupDir: URL, onlyIfUnchangedSince fingerprint: String? = nil, now: Date = Date()
    ) throws -> String? {
        let url = fileURL(configDir: configDir).resolvingSymlinksInPath()
        let fm = FileManager.default
        let before = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let after = try updated(before, enabled: enabled)
        // Verglichen wird genau der Stand, aus dem `after` entstand.
        if let fingerprint, before.map({ Self.fingerprint(of: $0, at: url) }) != fingerprint { return nil }
        guard let after else { return nil }
        if let before {
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
            try before.write(to: backupDir.appendingPathComponent("keybindings-\(stamp)-\(UUID().uuidString.prefix(4)).json"), options: .atomic)
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        guard (fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil) == before else {
            throw WriteError.changedMeanwhile
        }
        let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try after.write(to: url, options: .atomic)
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        return Self.fingerprint(of: after, at: url)
    }

    /// Pfad und Inhalt: Eine andere oder inzwischen geänderte Datei gehört dem User.
    private static func fingerprint(of data: Data, at url: URL) -> String {
        url.path + "\n" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
