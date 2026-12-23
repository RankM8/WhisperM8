import Foundation

// MARK: - `whisperm8 speak` (gesprochene Ansage über die laufende App)

/// Pure Argument-Auswertung — testbar ohne Socket.
enum SpeakCLIArguments: Equatable {
    case help
    /// `-` = Text von stdin.
    case speak(text: String?)
    case mode(String)
    case configure

    enum ParseError: Error, Equatable {
        case usage(String)
    }

    static func parse(_ arguments: [String]) throws -> SpeakCLIArguments {
        guard let first = arguments.first else { throw ParseError.usage("Text fehlt") }
        if ["help", "--help", "-h"].contains(first), arguments.count == 1 { return .help }
        if arguments == ["--configure", "-"] { return .configure }
        if first == "--mode", arguments.count == 2 {
            let mode = arguments[1]
            guard ["jarvis", "legacy-off", "legacy-on", "pulse-tool", "pulse-idle", "pulse-check", "pulse-work", "pulse-task", "pulse-failed", "pulse-cancel", "pulse-promote"].contains(mode) || ChatCalloutMode(rawValue: mode) != nil else {
                throw ParseError.usage("Unbekannter Ansagemodus")
            }
            return .mode(mode)
        }
        if arguments == ["-"] { return .speak(text: nil) }
        if let option = arguments.first(where: { $0.hasPrefix("--") }) {
            throw ParseError.usage("Unbekannte Option: \(option)")
        }
        return .speak(text: arguments.joined(separator: " "))
    }
}

enum SpeakCLICommand {
    static let help = """
    whisperm8 speak — kurze Ansage über die laufende App vorlesen

    VERWENDUNG
      whisperm8 speak "<text>"      höchstens zwei Sätze, ohne Pfade, Code oder IDs
      echo "<text>" | whisperm8 speak -
      whisperm8 speak --mode status   nur abfragen, auch für ältere Mods
      whisperm8 speak --mode immer|fragen|wichtig|smart|zuruf|aus   nur im eigenen Chat
      whisperm8 speak --configure -   JSON über stdin: {"mode":"status","minutes":10,"wish":"Nur Fortschritt"}

    Die App stellt den Namen des Chats voran („Jarvis: …“), spricht nie zwei
    Ansagen gleichzeitig und nie während einer Diktat-Aufnahme. Kehrt sofort
    zurück, ohne auf das Ende der Ansage zu warten.

    Ausgabe: JSON auf stdout, bei --mode der aktuelle `mode`, sonst
    `status` = queued | replaced | muted | debounced | aus.
    Exit: 0 angenommen (auch stumm/entprellt), 1 Aufruf oder abgeschaltet,
    5 App nicht erreichbar.
    """

    static func run(arguments: [String]) async -> Int32 {
        let parsed: SpeakCLIArguments
        do {
            parsed = try SpeakCLIArguments.parse(arguments)
        } catch SpeakCLIArguments.ParseError.usage(let message) {
            CLIIO.err("Fehler: \(message)")
            CLIIO.err("Hilfe: whisperm8 speak --help")
            return ChatsCLIExit.usage
        } catch {
            return ChatsCLIExit.usage
        }

        let params: [String: String]
        switch parsed {
        case .help:
            CLIIO.out(help)
            return ChatsCLIExit.ok
        case .speak(let given?):
            params = ["text": given]
        case .configure:
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard data.count <= 8192, let json = String(data: data, encoding: .utf8) else { return ChatsCLIExit.usage }
            params = ["configuration": json]
        case .mode(let value):
            params = ["mode": value]
        case .speak(nil):
            params = ["text": String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)]
        }

        let response: ChatsControlResponse
        do {
            response = try ChatsControlClient.send(method: "speech.speak", params: params)
        } catch ChatsControlClient.ClientError.appUnreachable(let message) {
            CLIIO.err(message)
            return ChatsCLIExit.appUnreachable
        } catch {
            CLIIO.err("Fehler: \(error)")
            return ChatsCLIExit.appUnreachable
        }
        guard response.ok else {
            CLIIO.err("Fehler: \(response.error?.message ?? "unbekannt")")
            if response.error?.message.hasPrefix("Unbekannte Methode") == true {
                CLIIO.err("Die laufende App kennt `speak` noch nicht — App neu starten (make dev).")
            }
            return response.error.flatMap { ChatsControlErrorCode(rawValue: $0.code) }?.exitCode ?? ChatsCLIExit.conflict
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(response.result ?? .null) {
            CLIIO.out(String(decoding: data, as: UTF8.self))
        }
        return ChatsCLIExit.ok
    }
}
