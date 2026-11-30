import Foundation

/// Zustand eines Antigravity-Chats aus agys Statuszeile (Plan
/// docs/plans/antigravity-chat.md, Paket 2). agy ruft das Statuszeilen-Skript
/// bei jedem Zustandswechsel auf und gibt ihm den Zustand als JSON. Gelesen
/// werden nur die Felder, die die App braucht; die Datei enthält mehr (etwa
/// Modell, Kontingent), die Konto-Adresse leert schon das Skript.
struct AntigravityStatusLine: Equatable {
    /// `idle`, `working`, `tool_use`, `reviewing`, `authenticating`,
    /// `initializing`, `error` (agy 1.5.19); `nil` = Feld fehlt.
    var agentState: String?
    /// Leer bis zum ersten Auftrag einer neuen Sitzung.
    var conversationID: String?
    /// Ein Freigabe-Dialog ist offen.
    var toolConfirmationPending: Bool
    /// Laufende Hintergrund-Befehle.
    var taskCount: Int
    /// Nachrichten, die agy für nach dem Turn vorgemerkt hat.
    var pendingInputCount: Int
    /// `tool_confirmation_pending` war da, aber kein Bool (etwa nach einem
    /// agy-Update): dann gilt der Zustand als unbekannt, nie als „keine Freigabe“.
    var confirmationFieldInvalid: Bool = false
    /// agy meldete eine Konversations-ID, die keine UUID ist (Formatwechsel):
    /// gilt als gebunden ohne lesbare Datei, also nie als bereit.
    var conversationIDInvalid: Bool = false
    /// Nur für Hinweise (Aufbau des Eingabefelds nicht erkannt).
    var version: String? = nil

    /// Nur die gebrauchten Felder; `nil`, wenn kein JSON-Objekt.
    static func parse(_ data: Data) -> AntigravityStatusLine? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let confirmation = object["tool_confirmation_pending"]
        let rawConversation = object["conversation_id"]
        let conversation = AntigravityConversationID.validated(rawConversation as? String)
        // Leer oder fehlend heißt „noch keine Konversation“; alles andere muss passen.
        let conversationGiven = !(rawConversation == nil || rawConversation is NSNull
            || (rawConversation as? String)?.isEmpty == true)
        return AntigravityStatusLine(
            agentState: object["agent_state"] as? String,
            // Nur eine gültige UUID; alles andere wird nie gebunden.
            conversationID: conversation,
            toolConfirmationPending: object["tool_confirmation_pending"] as? Bool ?? false,
            taskCount: object["task_count"] as? Int ?? 0,
            pendingInputCount: object["pending_input_count"] as? Int ?? 0,
            confirmationFieldInvalid: confirmation != nil && !(confirmation is Bool)
                // JSONSerialization liefert Zahlen 0/1 auch als Bool-fähige NSNumber:
                // nur echte JSON-Wahrheitswerte zählen.
                || (confirmation as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() } == true,
            conversationIDInvalid: conversationGiven && conversation == nil,
            version: object["version"] as? String
        )
    }

    /// Was der Zustand für den Status-Punkt heißt.
    var observation: AntigravityStatusObservation {
        if confirmationFieldInvalid { return .unknown }
        if toolConfirmationPending { return .waitingForPermission }
        switch agentState {
        case "working", "tool_use":
            return .busy
        // Gemessen: Ein Turn endete mit einem Plan-Artefakt, agy wartet auf
        // die Durchsicht (normales Eingabefeld, kein Auswahl-Dialog).
        case "reviewing":
            return .waitingForPlanReview
        case "idle":
            return .idle
        case "authenticating", "initializing":
            return .starting
        // `error` und alles Unbekannte (etwa nach einem agy-Update): nie Grün.
        default:
            return .unknown
        }
    }
}

enum AntigravityStatusObservation: Equatable {
    case starting
    case busy
    case waitingForPermission
    /// Plan-Artefakt wartet auf die Durchsicht durch den Nutzer.
    case waitingForPlanReview
    case idle
    /// Kein verwertbarer Zustand: der Chat zeigt keinen Lauf.
    case unknown
}

/// Ablage der Brücke in den eigenen Daten der App (Ordner 0700, Dateien 0600).
struct AntigravityStatusPaths {
    let rootDirectory: URL

    init(rootDirectory: URL = AntigravityStatusPaths.defaultRoot()) {
        self.rootDirectory = rootDirectory
    }

    static func defaultRoot() -> URL {
        AppInstance.applicationSupport.appendingPathComponent("WhisperM8", isDirectory: true)
    }

    var settingsDirectory: URL { rootDirectory.appendingPathComponent("agy-settings", isDirectory: true) }
    var statusDirectory: URL { rootDirectory.appendingPathComponent("agy-status", isDirectory: true) }

    func settingsFileURL(localSessionID: UUID) -> URL {
        settingsDirectory.appendingPathComponent("\(localSessionID.uuidString).json")
    }

    func statusFileURL(localSessionID: UUID) -> URL {
        statusDirectory.appendingPathComponent("\(localSessionID.uuidString).json")
    }
}

/// Inhalt der Settings-Datei, die ein Antigravity-Chat per `--settings`
/// bekommt (gilt nur für diese Sitzung, agy speichert sie nie).
enum AntigravitySettingsBuilder {
    /// Shell-Befehl der Statuszeile: leert jede Konto-Adresse (Schlüssel mit
    /// `email` im Namen, ohne Rücksicht auf Groß- und Kleinschreibung, und
    /// jeden Text mit `@`, auch unter fremdem Schlüssel), schreibt den Zustand in eine eigene Zwischendatei
    /// (`mktemp`, 0600; überlappende Aufrufe kommen sich nicht in die Quere)
    /// und ersetzt die Datei atomar. Gibt nichts aus, agys eigene Statuszeile
    /// bleibt sichtbar (`stack_with_default`).
    static func statusLineCommand(statusFile: URL) -> String {
        let final = shellQuoted(statusFile.path)
        let template = shellQuoted(statusFile.deletingLastPathComponent().path + "/.agy-status.XXXXXX")
        let stripAddress = #"s/("[A-Za-z_]*email[A-Za-z_]*")[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"/\1:""/gI; "#
            + #"s/"([^"\\]|\\.)*@([^"\\]|\\.)*"/""/g"#
        // Scheitert ein Schritt, räumt der Befehl auf und meldet den Fehler
        // (agy zählt ihn; das Lebenszeichen der Sitzungsdatei fängt den Rest).
        return "umask 077; t=$(/usr/bin/mktemp \(template)) && /usr/bin/sed -E '\(stripAddress)' > \"$t\""
            + " && /bin/mv -f \"$t\" \(final) || { /bin/rm -f \"$t\"; exit 1; }"
    }

    static func settings(statusFile: URL) -> [String: Any] {
        [
            "statusLine": [
                "type": "command",
                "command": statusLineCommand(statusFile: statusFile),
                "stack_with_default": true,
            ] as [String: Any],
        ]
    }

    static func settingsData(statusFile: URL) throws -> Data {
        try JSONSerialization.data(withJSONObject: settings(statusFile: statusFile), options: [.sortedKeys])
    }

    /// Einfache Anführungszeichen für `sh -c`.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
