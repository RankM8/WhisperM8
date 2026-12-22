import AppKit
import Foundation

struct ImageResult: Equatable {
    var name: String
    var path: String?
    var seconds: Int
    var attempts: Int
    var error: String?
}

/// Ein Versuch für ein Bild. `final` heißt: Eine Wiederholung hilft nicht
/// (Limit erreicht, Bild abgelehnt).
enum ImageAttempt: Equatable {
    case image(String)
    case failed(String, final: Bool)
}

/// Startet alle Bilder einer Runde nebeneinander und wiederholt Fehlschläge einmal.
struct ImageBatch {
    var parallel: Int
    var generate: @Sendable (ImageJob) async -> ImageAttempt
    /// Übernimmt das fertige Bild in den Zielordner, nil = nicht gelungen.
    var store: @Sendable (_ source: String, _ name: String) -> String?
    var progress: @Sendable (ImageResult) -> Void = { _ in }

    func run(_ jobs: [ImageJob]) async -> [ImageResult] {
        await withTaskGroup(of: (Int, ImageResult).self) { group in
            var results = [ImageResult?](repeating: nil, count: jobs.count)
            var next = 0
            func start() {
                guard next < jobs.count else { return }
                let index = next
                next += 1
                group.addTask { (index, await one(jobs[index])) }
            }
            for _ in 0..<max(1, min(parallel, jobs.count)) { start() }
            while let (index, result) = await group.next() {
                results[index] = result
                progress(result)
                start()
            }
            return results.compactMap { $0 }
        }
    }

    private func one(_ job: ImageJob) async -> ImageResult {
        let begin = Date()
        var message = ""
        for attempt in 1...2 {
            func result(_ path: String?, _ error: String?) -> ImageResult {
                ImageResult(name: job.name, path: path, seconds: Int(Date().timeIntervalSince(begin).rounded()),
                            attempts: attempt, error: error)
            }
            switch await generate(job) {
            case .image(let source):
                if let path = store(source, job.name) { return result(path, nil) }
                return result(nil, "Bild erzeugt, aber nicht im Zielordner gespeichert")
            case .failed(let reason, let final):
                message = reason
                if final || attempt == 2 { return result(nil, message) }
            }
        }
        return ImageResult(name: job.name, path: nil, seconds: 0, attempts: 2, error: message)
    }
}

/// Ersatzweg ohne GPT-Backend: ein sehr kleiner Codex-Lauf, der nur das
/// eingebaute Bildwerkzeug benutzt. Der Normalfall ist `ImageProxyCall`.
struct CodexImageCall {
    var codexPath: String
    var workspace: String
    var codexHome: String
    /// Schlüssel, mit denen Codex am Abo vorbei nach Verbrauch abrechnen würde.
    static let billingKeys = ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"]

    static func instruction(_ job: ImageJob) -> String {
        let references = switch job.references.count {
        case 0: ""
        case 1: " Gib das angehängte Bild als Referenzbild mit."
        default: " Gib alle \(job.references.count) angehängten Bilder in dieser Reihenfolge als Referenzbilder mit."
        }
        return """
        Rufe das Werkzeug image_gen genau einmal auf. Gib den Text zwischen den Markierungen wörtlich und \
        vollständig als Prompt weiter.\(references) Nichts anderes tun: keine Dateien lesen, keine Skills laden, \
        nichts kopieren, nichts bewerten. Antworte danach nur mit: fertig
        Lehnt das Werkzeug ab oder fehlt es, antworte mit: FEHLER: und dem Grund in einem Satz.

        <<<
        \(job.prompt)
        >>>
        """
    }

    func arguments(_ job: ImageJob, lastMessage: String) -> [String] {
        var args = ["-a", "never", "exec", "--json", "--skip-git-repo-check",
                    // Ohne Nutzer-Config keine MCP-Server und Plugins, ohne Sitzung kein Eintrag in der Chatliste.
                    "--ignore-user-config", "--ephemeral",
                    "--sandbox", CodexSandboxMode.readOnly.rawValue, "--cd", workspace,
                    "-c", "model_reasoning_effort=low", "--output-last-message", lastMessage]
        for path in job.references { args += ["-i", path] }
        // `-i` nimmt beliebig viele Werte, erst `--` beendet die Liste.
        return args + ["--", "-"]
    }

    func generate(_ job: ImageJob) async -> ImageAttempt {
        let last = (workspace as NSString).appendingPathComponent(".\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(atPath: last) }
        let request = CodexTurnRequest(codexPath: codexPath, cwd: workspace, prompt: Self.instruction(job),
                                       outputSchemaPath: "", outputLastMessagePath: last,
                                       idleTimeout: ImageLimits.silence,
                                       arguments: arguments(job, lastMessage: last),
                                       removedEnvironment: Self.billingKeys)
        do {
            return Self.outcome(try await CodexExecRunner().run(request: request) { _, _ in }, codexHome: codexHome)
        } catch {
            return .failed(error.localizedDescription, final: true)
        }
    }

    static func outcome(_ turn: CodexTurnResult, codexHome: String) -> ImageAttempt {
        // Das Bild zählt, nicht die Antwort: Es liegt im Archiv unter der Thread-ID.
        if let id = turn.threadID, UUID(uuidString: id) != nil,
           let image = newest(in: (codexHome as NSString).appendingPathComponent("generated_images/\(id)")) {
            return .image(image)
        }
        let words = (turn.turnFailedMessage ?? turn.lastMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if turn.stalled { return .failed("Vier Minuten ohne Antwort", final: false) }
        let all = (words + " " + turn.stderrTail).lowercased()
        if ["usage limit", "rate limit reached", "quota"].contains(where: all.contains) {
            return .failed("ChatGPT-Limit erreicht: \(String(words.prefix(200)))", final: true)
        }
        if words.hasPrefix("FEHLER:") {
            return .failed(String(words.dropFirst(7).prefix(300)).trimmingCharacters(in: .whitespaces), final: false)
        }
        return .failed(words.isEmpty ? "Codex endete ohne Bild (Exit \(turn.exitCode))" : "Kein Bild: \(words.prefix(300))", final: false)
    }

    private static func newest(in folder: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { ["png", "webp", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) }
            .map { (folder as NSString).appendingPathComponent($0) }
            .max { date($0) < date($1) }
    }

    private static func date(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
    }

    /// `codex login status`, nur mit ChatGPT-Abo weitermachen. Alles andere
    /// (API-Schlüssel, abgemeldet, unklar) würde Geld kosten oder scheitern.
    static func subscriptionProblem(status: String) -> String? {
        let text = status.lowercased()
        if text.contains("chatgpt"), !text.contains("api key"), !text.contains("not logged in") { return nil }
        if text.contains("api key") {
            return "Codex ist mit einem API-Schlüssel angemeldet, das kostet je Bild. Mit dem ChatGPT-Abo anmelden: codex login"
        }
        return "Codex ist nicht mit dem ChatGPT-Abo angemeldet: codex login"
    }

    static func loginStatus(codexPath: String) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: codexPath)
        process.arguments = ["login", "status"]
        var environment = LoginShellEnvironment.shared.processEnvironment()
        billingKeys.forEach { environment[$0] = nil }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        // Je nach Version steht die Antwort auf stdout oder stderr.
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return "" }
        let timer = DispatchWorkItem { [weak process] in process?.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }
}

enum ImageOutput {
    /// Vorhandene Dateien bleiben unberührt, das neue Bild bekommt dann eine Nummer.
    static func store(_ source: String, name: String, folder: String) -> String? {
        let ext = (source as NSString).pathExtension.lowercased()
        for number in 1...99 {
            let file = number == 1 ? "\(name).\(ext)" : "\(name)-\(number).\(ext)"
            let target = (folder as NSString).appendingPathComponent(file)
            do {
                try FileManager.default.copyItem(atPath: source, toPath: target)
                return target
            } catch CocoaError.fileWriteFileExists { continue } catch { return nil }
        }
        return nil
    }

    /// Alle Bilder einer Runde auf einem Blatt, mit Namen darunter.
    static func overview(_ results: [ImageResult], folder: String) -> String? {
        let images = results.compactMap { result in result.path.flatMap { NSImage(contentsOfFile: $0) }.map { (result.name, $0) } }
        guard images.count > 1 else { return nil }
        let columns = images.count <= 4 ? 2 : images.count <= 9 ? 3 : 4
        let rows = (images.count + columns - 1) / columns
        let cell = NSSize(width: 640, height: 392), gap: CGFloat = 16
        let size = NSSize(width: CGFloat(columns) * (cell.width + gap) + gap, height: CGFloat(rows) * (cell.height + gap) + gap)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        NSColor(white: 0.96, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .medium),
                                                    .foregroundColor: NSColor(white: 0.15, alpha: 1)]
        for (index, (name, image)) in images.enumerated() {
            let x = gap + CGFloat(index % columns) * (cell.width + gap)
            let y = size.height - CGFloat(index / columns + 1) * (cell.height + gap)
            let area = NSRect(x: x, y: y + 32, width: cell.width, height: cell.height - 32)
            let scale = min(area.width / max(1, image.size.width), area.height / max(1, image.size.height))
            let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: area.midX - drawn.width / 2, y: area.midY - drawn.height / 2,
                                  width: drawn.width, height: drawn.height))
            (name as NSString).draw(in: NSRect(x: x, y: y, width: cell.width, height: 26), withAttributes: label)
        }
        context.flushGraphics()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        for number in 1...99 {
            let target = (folder as NSString).appendingPathComponent(number == 1 ? "Übersicht.png" : "Übersicht-\(number).png")
            do {
                try data.write(to: URL(fileURLWithPath: target), options: .withoutOverwriting)
                return target
            } catch CocoaError.fileWriteFileExists { continue } catch { return nil }
        }
        return nil
    }
}
