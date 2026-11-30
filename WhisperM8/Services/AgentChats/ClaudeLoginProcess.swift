import Foundation

/// Ergebnis eines `claude auth login`-Laufs.
struct ClaudeLoginProcessResult: Equatable {
    enum End: Equatable {
        case exited
        case cancelled
        case timedOut
        case launchFailed(String)
    }

    var end: End
    var exitCode: Int32
    /// stdout und stderr zusammen — enthält die Login-Adresse, nie Tokens.
    var output: String
}

/// Griff auf den laufenden Login: abbrechen oder den Code nachreichen, den
/// claude.ai anzeigt, wenn die Rückleitung in die CLI nicht klappt.
final class ClaudeLoginProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelHandler: (() -> Void)?
    private var codeHandler: ((String) -> Void)?
    private var noticeHandler: ((String) -> Void)?
    private var cancelled = false
    private var finished = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let handler = cancelHandler
        lock.unlock()
        handler?()
    }

    /// `false`, wenn gerade keine CLI zuhört (noch nicht angedockt oder schon
    /// beendet) — der Code ginge sonst stumm verloren.
    @discardableResult
    func submit(code: String) -> Bool {
        lock.lock()
        let handler = codeHandler
        lock.unlock()
        guard let handler else { return false }
        handler(code)
        return true
    }

    /// Wer Hinweise der CLI sehen will, solange der Login wartet (der Dialog).
    /// Bleibt über das Prozessende hinaus gesetzt: die letzten Zeilen kommen
    /// erst nach `detach()` aus der Leitung.
    func onNotice(_ handler: @escaping (String) -> Void) {
        lock.lock()
        noticeHandler = handler
        lock.unlock()
    }

    /// Vom Runner: eine lesbare Zeile der CLI, nie eine Adresse.
    func report(notice: String) {
        lock.lock()
        let handler = noticeHandler
        lock.unlock()
        handler?(notice)
    }

    /// Vom Runner aufgerufen, sobald der Prozess läuft. Wurde vorher schon
    /// abgebrochen, greift der Abbruch sofort.
    func attach(cancel: @escaping () -> Void, submitCode: @escaping (String) -> Void) {
        lock.lock()
        // Der Prozess kann schon beendet sein, bevor der Runner andockt.
        guard !finished else { lock.unlock(); return }
        cancelHandler = cancel
        codeHandler = submitCode
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { cancel() }
    }

    func detach() {
        lock.lock()
        finished = true
        cancelHandler = nil
        codeHandler = nil
        lock.unlock()
    }
}

/// Seam für Tests — die echte Implementierung startet die Claude-CLI.
protocol ClaudeLoginProcessRunning {
    func run(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        workingDirectory: String,
        timeout: TimeInterval,
        control: ClaudeLoginProcessControl,
        onLoginURL: @escaping @Sendable (URL) -> Void
    ) async -> ClaudeLoginProcessResult
}

/// Startet `claude auth login` ohne Terminal. Die CLI öffnet den Browser
/// selbst und wartet auf die Rückleitung an ihren lokalen Port; stdin bleibt
/// als Pipe offen, damit ein angezeigter Code nachgereicht werden kann
/// (geprüft an v2.1.322: mit geschlossenem stdin läuft der Befehl weiter und
/// wartet).
struct ClaudeLoginProcessRunner: ClaudeLoginProcessRunning {
    func run(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        workingDirectory: String,
        timeout: TimeInterval,
        control: ClaudeLoginProcessControl,
        onLoginURL: @escaping @Sendable (URL) -> Void
    ) async -> ClaudeLoginProcessResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ClaudeLoginProcessResult, Never>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)

            var environment = LoginShellEnvironment.shared.processEnvironment()
            environment["NO_COLOR"] = "1"
            environment["CLICOLOR"] = "0"
            environment.merge(environmentOverrides) { _, override in override }
            process.environment = environment

            let outputPipe = Pipe()
            let inputPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = outputPipe
            process.standardInput = inputPipe
            // Unsere Enden dürfen nicht in Chat-Shells landen, die während des
            // Logins starten (SwiftTerm forkt ohne Deskriptoren zu schließen).
            _ = fcntl(outputPipe.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
            _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
            // Ein Code für eine schon beendete CLI soll als Fehler zurückkommen
            // (EPIPE), nicht als SIGPIPE — unabhängig davon, ob der Prozess
            // dafür einen Handler gesetzt hat (Testläufe haben keinen).
            _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

            let state = RunState()
            outputPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                let news = state.append(chunk)
                if let url = news.loginURL { onLoginURL(url) }
                // Der Dialog zeigt nur einen Hinweis; aus einem Block zählt der letzte.
                if let notice = news.notices.last { control.report(notice: notice) }
            }

            // Beenden mit Nachdruck: reagiert die CLI nicht auf SIGTERM, hinge
            // der Lauf sonst für immer (die Continuation wartet auf das Prozessende).
            let stop: (ClaudeLoginProcessResult.End) -> Void = { reason in
                state.markEnd(reason)
                guard process.isRunning else { return }
                process.terminate()
                let pid = process.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGrace) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            // Wanduhr: der Dialog zeigt die Restzeit, und die soll auch nach dem
            // Ruhezustand stimmen. Ein gewöhnlicher Dispatch-Timer steht im Schlaf.
            timer.schedule(wallDeadline: .now() + timeout)
            timer.setEventHandler { stop(.timedOut) }

            process.terminationHandler = { finished in
                timer.cancel()
                control.detach()
                // Kurz warten, bis der Lese-Handler den Rest abgeholt hat. Ein
                // readToEnd könnte hängen, falls ein Kind der CLI die Pipe hält.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                    outputPipe.fileHandleForReading.readabilityHandler = nil
                    try? inputPipe.fileHandleForWriting.close()
                    let output = state.output
                    // Ein Login, der schon erfolgreich durch war, zählt — auch
                    // wenn Abbruch oder Timeout im selben Moment kamen.
                    let succeeded = finished.terminationReason == .exit
                        && finished.terminationStatus == 0
                        && output.contains("Login successful")
                    continuation.resume(returning: ClaudeLoginProcessResult(
                        end: succeeded ? .exited : (state.end ?? .exited),
                        exitCode: finished.terminationStatus,
                        output: output
                    ))
                }
            }

            // Vor dem Start aktivieren: eine nie aktivierte Dispatch-Quelle
            // darf nicht freigegeben werden.
            timer.resume()
            do {
                try process.run()
            } catch {
                timer.cancel()
                outputPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: ClaudeLoginProcessResult(
                    end: .launchFailed(error.localizedDescription),
                    exitCode: -1,
                    output: ""
                ))
                return
            }

            control.attach(
                cancel: { stop(.cancelled) },
                submitCode: { code in
                    let line = code.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
                    // SIGPIPE-Regel: nur das werfende write(contentsOf:).
                    try? inputPipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))
                }
            )
        }
    }

    /// Frist zwischen SIGTERM und SIGKILL.
    static let killGrace: TimeInterval = 3

    /// Die Adresse, die die CLI als Ausweich-Link druckt („If the browser
    /// didn't open, visit: …"). Sie ist als Terminal-Hyperlink verpackt
    /// (OSC 8), deshalb endet sie am ersten Steuerzeichen.
    static func extractLoginURL(from output: String) -> URL? {
        guard let marker = output.range(of: "visit:") else { return nil }
        let rest = output[marker.upperBound...]
        guard let start = rest.range(of: "https://") else { return nil }
        let candidate = rest[start.lowerBound...].prefix { character in
            !character.isWhitespace && character.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
        }
        return URL(string: String(candidate))
    }

    /// Zeilen der CLI, die einem Menschen etwas sagen: ohne Steuerzeichen, ohne
    /// die Eingabeaufforderung davor, ohne Adressen und ohne die festen Zeilen
    /// des Ablaufs. Adressen der Anmeldung dürfen weder in den Dialog noch ins Log.
    static func readableLines(in output: String) -> [String] {
        output.components(separatedBy: .newlines).compactMap { raw in
            var line = strippingControlSequences(raw).trimmingCharacters(in: .whitespaces)
            // Antworten der CLI landen hinter ihrer Aufforderung in derselben Zeile.
            if line.hasPrefix("Paste code"), let end = line.range(of: "> ") ?? line.range(of: ">") {
                line = String(line[end.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty,
                  !boilerplateLines.contains(line),
                  !boilerplatePrefixes.contains(where: { line.hasPrefix($0) }) else { return nil }
            guard let safe = redactingAddresses(in: line) else { return nil }
            return String(safe.prefix(200))
        }
    }

    /// Platzhalter für ein geschwärztes Stück einer Zeile.
    static let redactionMark = "[…]"

    /// Diese Sperre ist die einzige zwischen der Ausgabe der CLI und Dialog
    /// bzw. Fehlertext. Geschwärzt wird wortweise: jedes Wort, das eine
    /// Adresse, ein Stück davon oder einen langen Code tragen könnte. Der Rest
    /// der Zeile bleibt stehen — „connect ECONNREFUSED […]“ sagt dem Nutzer
    /// mehr als gar nichts. `nil`, wenn danach nichts Lesbares übrig ist
    /// (etwa der Rest einer umbrochenen Adresse).
    static func redactingAddresses(in line: String) -> String? {
        var redacted = false
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map { word -> String in
            guard carriesAddressOrCode(word) else { return String(word) }
            redacted = true
            return redactionMark
        }
        guard redacted else { return line }
        let hasText = words.contains { word in
            word != redactionMark && word.contains(where: { $0.isLetter || $0.isNumber })
        }
        return hasText ? words.joined(separator: " ") : nil
    }

    private static func carriesAddressOrCode(_ word: Substring) -> Bool {
        let lowered = word.lowercased()
        if alwaysRedacted.contains(where: { lowered.contains($0) }) { return true }
        // Ein nackter Rechnername („api.anthropic.com“) hilft bei Netzfehlern
        // und verrät nichts; mit Pfad oder Parametern ist es eine Adresse.
        if knownHosts.contains(where: { lowered.contains($0) }),
           lowered.contains("/") || lowered.contains("?") || lowered.contains("=") {
            return true
        }
        // Ein eingefügter langer Code, den die CLI wiederholt (viele
        // Code-Zeichen direkt vor einem `#`), und alles, was nach Token,
        // State-Wert oder Code ohne `#` aussieht: ein langer Lauf solcher
        // Zeichen. Eine Kennung der Anfrage fällt dabei mit weg.
        var run = 0
        for scalar in word.unicodeScalars {
            if scalar == "#", run >= 20 { return true }
            if isCodeCharacter(scalar) {
                run += 1
                if run >= 32 { return true }
            } else {
                run = 0
            }
        }
        return false
    }

    private static func isCodeCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2D: return true
        default: return false
        }
    }

    private static let alwaysRedacted = [
        "://", "localhost", "127.0.0.1", "[::1]",
        "code=", "state=", "redirect_uri=", "code_challenge=",
        // Felder eines Anfrage-Körpers, falls die CLI je einen ausgibt.
        "\"code\"", "\"state\"", "code_verifier", "access_token", "refresh_token", "sk-ant-",
    ]

    private static let knownHosts = ["claude.ai", "claude.com", "anthropic.com"]

    /// Entfernt Terminal-Steuerung als Ganzes: OSC (`ESC ] … BEL` oder
    /// `ESC \`), CSI (`ESC [ … Buchstabe`), die übrigen Escape-Folgen
    /// (`ESC 7`, `ESC ( B` …), dieselben Folgen mit einem C1-Zeichen am Anfang
    /// und die Steuerzeichen C0 und C1. Nur das Escape-Zeichen zu streichen
    /// ließe Reste wie `[2K` im Text stehen.
    static func strippingControlSequences(_ text: String) -> String {
        var result = text
        for pattern in controlSequencePatterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return String(result.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0x80...0x9F).contains(scalar.value)
        })
    }

    private static let controlSequencePatterns = [
        #"\x1B\][^\x07\x1B\x{9C}]*(?:\x07|\x1B\\|\x{9C})?"#,
        #"\x{9D}[^\x07\x1B\x{9C}]*(?:\x07|\x1B\\|\x{9C})?"#,
        #"\x1B\[[0-?]*[ -/]*[@-~]"#,
        #"\x{9B}[0-?]*[ -/]*[@-~]"#,
        #"\x1B[ -/]*[0-~]"#,
    ]

    /// Feste Zeilen des Ablaufs. Ganze Zeilen statt Anfänge, wo es geht:
    /// „Signing in failed: …“ wäre sonst mit verschluckt.
    private static let boilerplateLines: Set<String> = [
        "Opening browser to sign in…", "Opening browser to sign in...",
        "Signing in…", "Signing in...", "Login successful.", "Login successful",
    ]

    private static let boilerplatePrefixes = ["Paste code", "If the browser did", "Sign in at:"]

    /// Was ein Lese-Block Neues gebracht hat.
    struct OutputNews {
        var loginURL: URL?
        var notices: [String] = []
    }

    /// Gesammelte Ausgabe und Abbruchgrund, von Lese-Handler, Timer und
    /// Abbruch aus verschiedenen Threads beschrieben.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        /// Rohe Bytes: ein UTF-8-Zeichen kann über zwei Lese-Blöcke verteilt ankommen.
        private var buffer = Data()
        private var reportedURL = false
        /// Bis hierhin sind vollständige Zeilen schon als Hinweis gemeldet.
        private var noticedBytes = 0
        private var endReason: ClaudeLoginProcessResult.End?

        var output: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: buffer, as: UTF8.self)
        }

        var end: ClaudeLoginProcessResult.End? {
            lock.lock(); defer { lock.unlock() }
            return endReason
        }

        /// Hängt Text an; liefert die Login-Adresse genau einmal, sobald sie
        /// vollständig in der Ausgabe steht, und jede neue vollständige Zeile,
        /// die ein Hinweis ist.
        func append(_ chunk: Data) -> OutputNews {
            lock.lock(); defer { lock.unlock() }
            buffer.append(chunk)
            var news = OutputNews()
            // Nur abgeschlossene Zeilen: eine halbe könnte der Anfang einer Adresse sein.
            if let lastNewline = buffer.lastIndex(of: 0x0A), lastNewline >= noticedBytes {
                let fresh = String(decoding: buffer[noticedBytes...lastNewline], as: UTF8.self)
                news.notices = ClaudeLoginProcessRunner.readableLines(in: fresh)
                noticedBytes = lastNewline + 1
            }
            guard !reportedURL else { return news }
            let text = String(decoding: buffer, as: UTF8.self)
            // Vollständig ist sie erst, wenn danach noch etwas folgt.
            guard text.contains("Paste code"),
                  let url = ClaudeLoginProcessRunner.extractLoginURL(from: text) else { return news }
            reportedURL = true
            news.loginURL = url
            return news
        }

        /// Der erste Grund gewinnt (Abbruch vor Timeout oder umgekehrt).
        func markEnd(_ reason: ClaudeLoginProcessResult.End) {
            lock.lock(); defer { lock.unlock() }
            if endReason == nil { endReason = reason }
        }
    }
}
