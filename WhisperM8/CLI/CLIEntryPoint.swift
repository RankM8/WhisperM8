import Foundation

// MARK: - Prozess-Entry-Point (Multiplex CLI ↔ GUI)

/// Einziger `@main`-Einstieg des Binaries. Wird das Binary als CLI aufgerufen
/// (Symlink `whisperm8` oder ein bekanntes Subcommand), läuft der CLI-Pfad und
/// `exit()`-et; andernfalls startet die normale SwiftUI-App.
///
/// **Warum ein gemeinsames Binary?** Der CLI-Symlink zeigt auf dasselbe,
/// identisch signierte App-Binary — dadurch liest die CLI denselben
/// Keychain-Eintrag (`groq_apikey`) ohne erneuten macOS-Prompt.
@main
enum WhisperM8EntryPoint {
    static func main() {
        let arguments = CommandLine.arguments
        guard CLIModeDetector.shouldRunCLI(arguments) else {
            if let message = GUILaunchGuard.refusalMessage(
                bundleURL: Bundle.main.bundleURL,
                bundleIdentifier: Bundle.main.bundleIdentifier
            ) {
                FileHandle.standardError.write(Data((message + "\n").utf8))
                exit(GUILaunchGuard.refusalExitCode)
            }
            // Vor allem anderen: ein SIGPIPE hat die App am 23.09.2026 samt
            // aller Chats wortlos beendet (Details in SigpipeGuard).
            SigpipeGuard.install()
            WhisperM8App.main()
            return
        }
        let exitCode = CLIRuntime.runBlocking(arguments: Array(arguments.dropFirst()))
        exit(exitCode)
    }
}

// MARK: - Startsperre ohne App-Bundle

/// Verweigert den GUI-Start, wenn das Binary nicht aus einem `.app`-Bundle
/// läuft (z. B. `swift run` ohne Argumente oder `.build/debug/WhisperM8`).
///
/// Vorfall 23.09.2026: Ein Agent-Chat rief `swift run --skip-build` auf —
/// die nackte Debug-Instanz starb in `applicationDidFinishLaunching` an
/// `UNUserNotificationCenter.current()` (NSAssertion: kein Bundle) mit
/// SIGABRT. macOS zeigte „WhisperM8 wurde unerwartet beendet", und
/// „Erneut öffnen" startete dasselbe Binary über Terminal.app gleich wieder.
/// Der CLI-Pfad (`swift run WhisperM8 chats list` usw.) bleibt unberührt.
enum GUILaunchGuard {
    /// EX_USAGE — falscher Aufruf, kein Absturz.
    static let refusalExitCode: Int32 = 64

    static func refusalMessage(
        bundleURL: URL,
        bundleIdentifier: String?,
        isTestInstance: Bool = AppInstance.isTestInstance
    ) -> String? {
        // Das Test-Bundle ohne Test-Wurzel liefe auf den echten Daten des Nutzers.
        if bundleIdentifier == AppInstance.testBundleIdentifier, !isTestInstance {
            return "WhisperM8 Test: nur über scripts/test-instance.sh starten (setzt \(AppInstance.rootEnvironmentKey))."
        }
        guard bundleIdentifier == nil || bundleURL.pathExtension != "app" else { return nil }
        return """
        WhisperM8: Die App-Oberfläche startet nur aus dem .app-Bundle \
        (make dev bzw. /Applications/WhisperM8.app).
        Ohne Bundle nur als CLI, z. B.: swift run WhisperM8 --help \
        oder swift run WhisperM8 chats list. Tests: swift test
        """
    }
}

// MARK: - CLI-Erkennung

enum CLIModeDetector {
    /// Erste-Token, die den CLI-Modus auslösen (auch ohne Symlink testbar via
    /// `.build/.../WhisperM8 transcribe …`).
    static let recognizedCommands: Set<String> = [
        "transcribe", "modes", "help", "--help", "-h", "--version", "-v",
        // Codex-Subagents. "agent-supervise" ist der interne Detach-Modus —
        // dort ist argv0 das App-Binary (WhisperM8), nicht der Symlink,
        // deshalb muss das Keyword hier stehen.
        "agent", "agent-supervise",
        // Interner Modus: GPT-Router als eigener Dienst (Labs, Plan
        // neustart-ohne-chatverlust.md) — argv0 ist das App-Binary.
        "gpt-router",
        // Agent-Chats-Verwaltung (Jarvis-CLI) — docs/plans/whisperm8-chats-cli/.
        "chats",
        // Debug-Steuerkanal (UI-Tests ohne Computer Use) — docs/features/ui-testing.md.
        "debug",
        // Gesprochene Ansagen der Chats — docs/features/speech-callouts.md.
        "speak",
        // Zwischenablage-Verlauf für Agents, siehe docs/features/clipboard-history.md.
        "clipboard",
        // Tickets aus Linear und ihre Chats, siehe docs/features/tickets.md.
        "tickets",
        // Bilder über das ChatGPT-Abo, siehe docs/features/image-cli.md.
        "image",
        // Geplante Aufgaben (WM8-110), siehe docs/features/scheduled-tasks.md.
        "schedule",
        // Neustart ohne Chatverlust: `app handover-status`, und der interne
        // Modus des Aufbewahrers (argv0 ist dort das App-Binary).
        "app", "handover-keeper",
    ]

    static func shouldRunCLI(_ arguments: [String]) -> Bool {
        guard let program = arguments.first else { return false }
        // Der Symlink heißt exakt "whisperm8" (klein), das App-Binary "WhisperM8".
        // Case-sensitiver Vergleich verhindert, dass ein normaler GUI-Launch
        // (argv0 = …/MacOS/WhisperM8) fälschlich als CLI erkannt wird.
        if (program as NSString).lastPathComponent == "whisperm8" {
            return true
        }
        guard arguments.count > 1 else { return false }
        return recognizedCommands.contains(arguments[1])
    }
}

// MARK: - Async-Bridge

enum CLIRuntime {
    /// Führt den async-CLI-Befehl aus und blockiert den Main-Thread bis zum
    /// Ende (Semaphore). Reiner CLI-Kontext — kein SwiftUI-RunLoop nötig.
    static func runBlocking(arguments: [String]) -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ExitCodeBox()
        Task {
            box.code = await CLICommand.run(arguments: arguments)
            semaphore.signal()
        }
        semaphore.wait()
        return box.code
    }

    private final class ExitCodeBox {
        var code: Int32 = 0
    }
}

// MARK: - Befehls-Dispatch

enum CLICommand {
    static func run(arguments: [String]) async -> Int32 {
        guard let first = arguments.first else {
            CLIIO.out(CLIHelp.text)
            return 0
        }
        switch first {
        case "help", "--help", "-h":
            CLIIO.out(CLIHelp.text)
            return 0
        case "--version", "-v":
            CLIIO.out("whisperm8 \(CLIHelp.version)")
            return 0
        case "modes":
            return CLIModesCommand.run()
        case "transcribe":
            return await CLITranscribeCommand.run(arguments: Array(arguments.dropFirst()))
        case "agent":
            return await AgentCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "chats":
            return await AgentChatsCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "debug":
            return await DebugCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "speak":
            return await SpeakCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "clipboard":
            return await ClipboardCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "tickets":
            return await TicketsCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "image":
            return await ImageCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "schedule":
            return await ScheduleCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "gpt-router":
            // Interner Dienst-Modus — startet nur ClaudeGPTRouterServiceSupervisor.
            return await GPTRouterCommand.run(arguments: Array(arguments.dropFirst()))
        case "app":
            return await AppCLICommand.run(arguments: Array(arguments.dropFirst()))
        case "handover-keeper":
            // Interner Modus — startet nur die App beim Neustart ohne Chatverlust.
            return await HandoverKeeperCommand.run(arguments: Array(arguments.dropFirst()))
        case "agent-supervise":
            // Interner Detach-Modus — wird nur vom AgentSupervisorLauncher
            // gestartet, nie von Hand.
            return await AgentSuperviseCommand.run(arguments: Array(arguments.dropFirst()))
        default:
            CLIIO.err("Unbekannter Befehl: \(first)")
            CLIIO.out(CLIHelp.text)
            return 64 // EX_USAGE
        }
    }
}

// MARK: - I/O

/// Strikte Trennung: Ergebnis (Transkript) nach stdout, alles andere
/// (Fortschritt, Warnungen, Fehler) nach stderr — so bleibt die Ausgabe für
/// Claude/Pipes sauber maschinenlesbar.
enum CLIIO {
    static func out(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// Ergebnis ohne abschließenden Zeilenumbruch (für exakte Datei-Inhalte
    /// nutzen wir `write(_:to:)`; stdout erhält genau einen Trailing-Newline).
    static func outRaw(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    static func err(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}

// MARK: - Hilfetext

enum CLIHelp {
    static let version = "1.0"

    static let text = """
    whisperm8 — Audio/Video-Transkription (WhisperM8)

    VERWENDUNG
      whisperm8 transcribe <datei> [optionen]
      whisperm8 modes
      whisperm8 agent run [optionen] "<prompt>"   (Codex-Subagents — siehe `whisperm8 agent help`)
      whisperm8 chats <befehl>                    (Agent-Sessions sehen/verwalten — siehe `whisperm8 chats help`)
      whisperm8 debug <befehl>                    (Debug-Steuerkanal der App — siehe `whisperm8 debug help`)
      whisperm8 speak "<text>"                    (kurze Ansage über die App vorlesen — siehe `whisperm8 speak --help`)
      whisperm8 clipboard <befehl>                (Zwischenablage-Verlauf lesen, siehe `whisperm8 clipboard --help`)
      whisperm8 tickets <befehl>                  (Tickets aus Linear und ihre Chats, siehe `whisperm8 tickets --help`)
      whisperm8 image "<beschreibung>"            (Bilder über das ChatGPT-Abo, siehe `whisperm8 image --help`)
      whisperm8 schedule <befehl>                 (geplante Claude-Läufe, Labs, siehe `whisperm8 schedule help`)
      whisperm8 app handover-status [--json]      (Stand des Aufbewahrers beim Neustart ohne Chatverlust)
      whisperm8 app handover [--json]             (Chats an den Aufbewahrer abgeben, App beendet sich; startet sie nicht neu, das macht make dev)
      whisperm8 --help | --version

    TRANSCRIBE
      Transkribiert eine Audio- oder Videodatei. Aus Videos wird die Audiospur
      automatisch extrahiert; lange Dateien werden transparent in Stücke
      zerlegt und wieder zusammengefügt.

    OPTIONEN
      -o, --output <pfad>       Ausgabe in Datei schreiben (Format aus Endung
                                ableitbar). Default: stdout.
      -f, --format <txt|json|srt|vtt>
                                Ausgabeformat. Default: txt.
      -l, --language <code>     Sprach-Hinweis (z. B. de, en).
          --provider <groq|openai>
                                Default: groq.
          --model <name>        Modell-Override (z. B. whisper-large-v3-turbo,
                                whisper-large-v3, gpt-4o-transcribe).
          --mode <id>           Transkript durch einen WhisperM8-OutputMode
                                nachbearbeiten (siehe `whisperm8 modes`).
          --api-key <key>       API-Key explizit (sonst env bzw. Keychain).
          --chunk-seconds <n>   Ziel-Chunk-Länge erzwingen (v. a. für Tests).
          --dry-run             Nur Datei-Infos + Schätzung, keine API-Calls.
          --force               Bei mehreren Eingaben vorhandene Ausgabedateien
                                (neben den Quelldateien) überschreiben. Ohne
                                --force bricht der Lauf vor dem ersten Schreiben ab.

    BEISPIELE
      whisperm8 transcribe vortrag.mp4
      whisperm8 transcribe interview.mov -f srt -o interview.srt
      whisperm8 transcribe memo.m4a --mode clean
      whisperm8 transcribe call.mp3 -f json -l de

    KEYS
      Reihenfolge der Key-Auflösung: --api-key  >  Umgebungsvariable
      (GROQ_API_KEY / OPENAI_API_KEY)  >  WhisperM8-Keychain.
    """
}
