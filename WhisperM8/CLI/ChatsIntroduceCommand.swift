import Foundation

/// `chats introduce <Name>`: Ein Chat der Claude-Desktop-App meldet sich an. Der
/// User bestätigt in WhisperM8 mit Touch ID oder Mac-Passwort; danach steht
/// statt „extern“ der Name als Absender an seinen Nachrichten.
enum ChatsIntroduceCommand {
    static let usage = "Usage: whisperm8 chats introduce <Name> [--json]"

    struct Environment {
        var perform: ([String: Any]) -> ChatsLiveSupport.PerformResult = {
            ChatsLiveSupport.perform(method: AgentControlRequestHandler.desktopIntroduceMethod, params: $0)
        }
        var pause: () -> Void = { Thread.sleep(forTimeInterval: 2) }
        /// Etwas länger als die Frage selbst (120 s).
        var attempts = 65
    }

    static func run(_ arguments: [String], environment: Environment = Environment()) -> Int32 {
        var name: String?
        var json = false
        for arg in arguments {
            switch arg {
            case "--json": json = true
            default:
                if arg.hasPrefix("-") { CLIIO.err("Unbekannte Option: \(arg)"); return ChatsCLIExit.usage }
                if name == nil { name = arg } else { CLIIO.err("Zu viele Argumente."); return ChatsCLIExit.usage }
            }
        }
        guard let name else { CLIIO.err(usage); return ChatsCLIExit.usage }

        for attempt in 0..<environment.attempts {
            if attempt > 0 { environment.pause() }
            switch environment.perform(["name": name, "start": attempt == 0]) {
            case .failed(let code): return code
            case .ok(let response):
                guard response.ok else { return ChatsLiveSupport.mapError(response) }
                let state = response.result?["state"]?.stringValue ?? ""
                if state == "waiting" { continue }
                let sender = response.result?["sender"]?.stringValue ?? name
                if json {
                    CLIIO.out(ChatsOutput.encodeJSON(["state": state, "sender": sender]))
                } else if state == "allowed" {
                    CLIIO.out("✓ freigegeben: Deine Nachrichten tragen jetzt den Absender „\(sender)“")
                }
                return exitCode(for: state)
            }
        }
        CLIIO.err("Keine Antwort. Der Absender bleibt „extern“.")
        return ChatsCLIExit.timeout
    }

    private static func exitCode(for state: String) -> Int32 {
        switch state {
        case "allowed": return ChatsCLIExit.ok
        case "declined": CLIIO.err("Vom User abgelehnt. Nicht erneut fragen; er kann dich unter Einstellungen › CLI & Skills freigeben.")
        case "busy": CLIIO.err("Eine andere Anmeldung wartet gerade auf Antwort.")
        case "expired", "none": CLIIO.err("Niemand hat geantwortet. Der Absender bleibt „extern“."); return ChatsCLIExit.timeout
        default: CLIIO.err("Dieser Mac kann den User gerade nicht bestätigen (Touch ID oder Passwort nötig).")
        }
        return ChatsCLIExit.conflict
    }
}
