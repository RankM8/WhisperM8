import Foundation

// MARK: - `whisperm8 image` (Bilder über das ChatGPT-Abo)

enum ImageCLICommand {
    enum Exit {
        static let ok: Int32 = 0
        static let usage: Int32 = 1
        /// Mindestens ein Bild fehlt; fertige Bilder sind trotzdem abgelegt.
        static let incomplete: Int32 = 2
        static let environment: Int32 = 4
    }

    static let help = """
    whisperm8 image — Bilder mit dem Bildmodell des ChatGPT-Abos erzeugen

    VERWENDUNG
      whisperm8 image "<beschreibung>" [--ref <bild>]… [optionen]
      whisperm8 image --plan <plan.json> [--only <name>,<name>] [optionen]
      echo "<beschreibung>" | whisperm8 image -

    Geht direkt an gpt-image-2, über das in WhisperM8 gewählte GPT-Konto und nie
    über einen API-Schlüssel. Ohne GPT-Konto springt die Codex CLI ein. Ein Bild
    dauert meist 20 bis 60 Sekunden. Eine Runde läuft gleichzeitig, ein
    vorübergehender Fehler wird einmal wiederholt. In einem Chat der App liegen die
    Bilder danach unter „Dateien“, bei mehreren samt Übersicht auf einem Blatt.

    OPTIONEN
      --ref <bild>       Vorlage, wiederholbar, höchstens \(ImageLimits.references) je Bild. Auch zum Bearbeiten eines Bilds.
      --plan <datei>     mehrere Bilder, höchstens \(ImageLimits.images) je Lauf
      --only <namen>     nur diese Bilder aus dem Plan, mit Komma getrennt
      --name <name>      Dateiname ohne Endung (Standard: bild)
      --out <ordner>     Zielordner. Standard: Ablage des Chats, sonst der aktuelle Ordner.
                         Vorhandene Dateien werden nie überschrieben.
      --jobs <n>         gleichzeitige Bilder (Standard: \(ImageLimits.parallel))
      --no-show          nicht unter „Dateien“ ablegen
      --json             Ergebnis als JSON auf stdout

    PLANDATEI
      {
        "common": "Text, der für jedes Bild gilt",
        "refs": ["layout.png"],
        "images": [
          {"name": "01-ruhig", "prompt": "…"},
          {"name": "02-dicht", "prompt": "…", "refs": ["tabelle.png"]}
        ]
      }
      Pfade gelten ab dem Ordner der Plandatei. Gemeinsame und eigene Vorlagen
      zählen zusammen. Fehler im Plan meldet der Befehl vor dem ersten Bild.

    EXIT-CODES
      0  alle Bilder fertig     2  mindestens ein Bild fehlt
      1  Aufruf oder Plan       4  kein ChatGPT-Abo angemeldet
    """

    static func run(arguments: [String]) async -> Int32 {
        if arguments.isEmpty || ["help", "--help", "-h"].contains(arguments[0]) {
            CLIIO.out(help)
            return arguments.isEmpty ? Exit.usage : Exit.ok
        }
        let cwd = FileManager.default.currentDirectoryPath
        let options: ImageOptions, jobs: [ImageJob]
        do {
            options = try ImagePlan.parse(arguments)
            let prompt = options.prompt == "-"
                ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : options.prompt
            jobs = try ImagePlan.jobs(options, prompt: prompt, cwd: cwd)
        } catch let error as ImagePlanError {
            error.problems.forEach { CLIIO.err("Fehler: \($0)") }
            CLIIO.err("Kein Bild gestartet. Hilfe: whisperm8 image --help")
            return Exit.usage
        } catch { return Exit.usage }

        let inChat = ProcessInfo.processInfo.environment["WHISPERM8_SESSION_ID"]?.isEmpty == false
        let folder = options.output.map { ImagePlan.absolute($0, in: cwd) }
            ?? (inChat && options.show ? chatFolder() : nil) ?? cwd
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("wm8-image-\(UUID().uuidString)").path
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            CLIIO.err("Fehler: Zielordner nicht beschreibbar: \(folder)")
            return Exit.usage
        }
        defer { try? FileManager.default.removeItem(atPath: workspace) }

        // Direkt über den GPT-Proxy. Fehlt er oder dessen Login, über die Codex CLI.
        let setup = ImageProxySetup.resolve()
        var pool: ImageProxyPool?
        if let setup {
            pool = await ImageProxyPool.start(binary: setup.binary, environment: setup.environment,
                                              parallel: min(options.parallel, jobs.count))
        }
        defer { pool?.stop() }
        let generate: @Sendable (ImageJob) async -> ImageAttempt
        if let pool {
            let call = ImageProxyCall(pool: pool, folder: workspace)
            generate = { await call.generate($0) }
        } else {
            switch await codexCall(workspace: workspace) {
            case .failure(let problem):
                CLIIO.err("Fehler: \(problem.text)")
                return Exit.environment
            case .success(let call):
                CLIIO.err("Hinweis: GPT-Backend nicht verfügbar, es geht langsamer über die Codex CLI.")
                generate = { await call.generate($0) }
            }
        }
        CLIIO.err(jobs.count == 1 ? "Bild wird erzeugt …" : "\(jobs.count) Bilder werden erzeugt …")
        let results = await ImageBatch(
            parallel: options.parallel,
            generate: generate,
            store: { ImageOutput.store($0, name: $1, folder: folder) },
            progress: { CLIIO.err(line($0)) }
        ).run(jobs)
        pool?.stop()

        let overview = ImageOutput.overview(results, folder: folder)
        let shown = inChat && options.show ? show(results.compactMap(\.path) + [overview].compactMap { $0 }) : 0
        if options.json {
            CLIIO.out(ChatsOutput.encodeJSON(payload(results, overview: overview, shown: shown,
                                                       via: pool == nil ? "codex" : "gpt-backend", account: setup?.account)))
        } else {
            results.compactMap(\.path).forEach { CLIIO.out($0) }
            if let overview { CLIIO.out(overview) }
        }
        return results.allSatisfy { $0.path != nil } ? Exit.ok : Exit.incomplete
    }

    struct Problem: Error { var text: String }

    private static func codexCall(workspace: String) async -> Result<CodexImageCall, Problem> {
        let path: String
        switch await CodexAgentPreflight().check() {
        case .ok(let found, _, _), .versionUnparseable(let found, _): path = found
        case .codexMissing:
            return .failure(.init(text: "Kein angemeldetes GPT-Konto in WhisperM8 und keine Codex CLI gefunden."))
        case .versionTooOld(let found, let minimum):
            return .failure(.init(text: "Codex \(found) ist zu alt, nötig ist mindestens \(minimum)."))
        }
        if let problem = CodexImageCall.subscriptionProblem(status: CodexImageCall.loginStatus(codexPath: path)) {
            return .failure(.init(text: problem))
        }
        let home = LoginShellEnvironment.shared.processEnvironment()["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        return .success(CodexImageCall(codexPath: path, workspace: workspace, codexHome: home))
    }

    static func line(_ result: ImageResult) -> String {
        let retry = result.attempts > 1 ? ", zweiter Versuch" : ""
        return result.path != nil ? "✓ \(result.name) (\(result.seconds) s\(retry))"
            : "✗ \(result.name): \(result.error ?? "unbekannt")"
    }

    static func payload(_ results: [ImageResult], overview: String?, shown: Int, via: String, account: String? = nil) -> [String: Any] {
        var payload: [String: Any] = [
            "schema": "wm8.image/1", "via": via, "ok": results.allSatisfy { $0.path != nil }, "storedInChat": shown,
            "images": results.map { result -> [String: Any] in
                var item: [String: Any] = ["name": result.name, "seconds": result.seconds, "attempts": result.attempts]
                if let path = result.path { item["path"] = path }
                if let error = result.error { item["error"] = error }
                return item
            },
        ]
        // Der unabhängige Codex-Login belegt kein WhisperM8-Profil.
        if via == "gpt-backend", let account { payload["account"] = account }
        else { payload["account"] = NSNull() }
        if let overview { payload["overview"] = overview }
        return payload
    }

    private static func chatFolder() -> String? {
        guard let response = try? ChatsControlClient.send(method: "session.files", params: ["action": "folder"]),
              response.ok else { return nil }
        return response.result?["folder"]?.stringValue
    }

    /// Reihenfolge zählt: Das zuletzt Abgelegte ist ausgewählt, bei einer Runde die Übersicht.
    private static func show(_ paths: [String]) -> Int {
        var count = 0
        for path in paths {
            guard let response = try? ChatsControlClient.send(method: "session.preview", params: ["path": path]), response.ok else {
                CLIIO.err("Hinweis: nicht unter „Dateien“ abgelegt: \(path)")
                continue
            }
            count += 1
        }
        return count
    }
}
