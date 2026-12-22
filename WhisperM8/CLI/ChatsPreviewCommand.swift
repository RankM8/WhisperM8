import Foundation

/// Eine Datei im eigenen Chat zeigen. Keine frei wählbare Zielsession und kein
/// Rückkanal für den Inhalt. Relative Pfade gehören zum Arbeitsordner des Aufrufers.
enum ChatsPreviewCommand {
    struct Options: Equatable {
        let path: String
        let json: Bool
    }

    static func parse(_ arguments: [String], cwd: String) -> Options? {
        var filename: String?
        var json = false
        var literal = false
        for argument in arguments {
            if !literal, argument == "--" { literal = true; continue }
            if !literal, argument == "--json" { json = true; continue }
            guard filename == nil, literal || !argument.hasPrefix("-"), !argument.isEmpty,
                  !argument.contains("://"), !argument.hasPrefix("~"),
                  argument.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            filename = argument
        }
        guard let filename, cwd.hasPrefix("/") else { return nil }
        let path = filename.hasPrefix("/") ? filename : (cwd as NSString).appendingPathComponent(filename)
        guard path.utf8.count < Int(PATH_MAX) else { return nil }
        return Options(path: path, json: json)
    }

    static func run(_ arguments: [String]) -> Int32 {
        guard let options = parse(arguments, cwd: FileManager.default.currentDirectoryPath) else {
            CLIIO.err("Usage: whisperm8 chats preview [--json] -- <Dateipfad>")
            return ChatsCLIExit.usage
        }
        switch ChatsLiveSupport.perform(method: "session.preview", params: ["path": options.path]) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: options.json) { result in
                if result["confirmationRequired"]?.boolValue == true {
                    return "Die ältere App benötigt noch eine Freigabe unter „Dateien“."
                }
                return result["presented"]?.boolValue == false
                    ? "Unter „Dateien“ abgelegt, ohne ein Fenster zu öffnen."
                    : "Vorschau im aktuellen Chat unter „Dateien“ angefordert."
            }
            return ChatsCLIExit.ok
        }
    }
}
