import Foundation

/// Der direkte Weg: Beschreibung und Vorlagen gehen über den GPT-Proxy ohne
/// Sprachmodell dazwischen an `gpt-image-2` des ChatGPT-Abos.
///
/// Dafür laufen eigene, kurzlebige Proxys. Die Instanzen der App starten ohne
/// die Bild-Route, und sie neu zu starten würde laufende GPT-Chats abreißen.
final class ImageProxyPool: @unchecked Sendable {
    static let routeEnvironmentKey = "CCP_CODEX_IMAGES_API"
    /// So viele Bilder nimmt ein Proxy gleichzeitig an, weitere lehnt er mit 429 ab.
    static let perInstance = 2

    private let lock = NSLock()
    private var instances: [Process] = []
    private var free: [Int] = []
    private var waiting: [CheckedContinuation<Int, Never>] = []

    /// Startet genug Instanzen für `parallel` Bilder. `nil` = keine wurde bereit.
    static func start(binary: String, environment: [String: String], parallel: Int,
                      timeout: TimeInterval = 10) async -> ImageProxyPool? {
        let pool = ImageProxyPool()
        var environment = environment
        environment[routeEnvironmentKey] = "1"
        let count = max(1, (parallel + perInstance - 1) / perInstance)
        var ports: [Int] = []
        for _ in 0..<count {
            guard let port = freePort(), let process = launch(binary: binary, port: port, environment: environment) else { continue }
            pool.instances.append(process)
            ports.append(port)
        }
        let deadline = Date().addingTimeInterval(timeout)
        var pending = ports
        while !pending.isEmpty, Date() < deadline {
            var still: [Int] = []
            for port in pending {
                if await healthy(port) { pool.free += Array(repeating: port, count: perInstance) } else { still.append(port) }
            }
            pending = still
            if !pending.isEmpty { try? await Task.sleep(for: .milliseconds(80)) }
        }
        if pool.free.isEmpty { pool.stop(); return nil }
        return pool
    }

    deinit { stop() }

    func stop() {
        lock.withLock {
            for process in instances {
                // Ende der Leitung beendet den Proxy, siehe `launch`.
                try? (process.standardInput as? Pipe)?.fileHandleForWriting.close()
            }
            instances = []
        }
    }

    func withPort<T>(_ work: (Int) async -> T) async -> T {
        let port = await withCheckedContinuation { continuation in
            lock.lock()
            if free.isEmpty { waiting.append(continuation); lock.unlock(); return }
            let port = free.removeFirst()
            lock.unlock()
            continuation.resume(returning: port)
        }
        let result = await work(port)
        let next: CheckedContinuation<Int, Never>? = lock.withLock {
            if waiting.isEmpty { free.append(port); return nil }
            return waiting.removeFirst()
        }
        next?.resume(returning: port)
        return result
    }

    /// Eine kleine Shell hält den Proxy nur, solange unsere Leitung offen ist.
    /// Stirbt der Befehl, auch per `kill -9`, bleibt kein Proxy ohne Aufsicht zurück.
    private static func launch(binary: String, port: Int, environment: [String: String]) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #""$0" serve --no-monitor --port "$1" </dev/null >/dev/null 2>&1 & p=$!; cat >/dev/null; kill "$p"; wait "$p" 2>/dev/null"#,
                             binary, String(port)]
        process.environment = environment
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) == nil ? nil : process
    }

    private static func freePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        return ok ? Int(UInt16(bigEndian: address.sin_port)) : nil
    }

    private static func healthy(_ port: Int) async -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/healthz")!)
        request.timeoutInterval = 1
        return ((try? await ImageProxyCall.session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
    }
}

struct ImageProxyCall {
    let pool: ImageProxyPool
    let folder: String

    /// Ohne System-Proxy und Cookies: Die Anfrage bleibt auf diesem Rechner.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpMaximumConnectionsPerHost = ImageProxyPool.perInstance
        configuration.timeoutIntervalForRequest = ImageLimits.silence
        configuration.timeoutIntervalForResource = ImageLimits.silence
        return URLSession(configuration: configuration)
    }()

    /// Größe und Qualität legt der Dienst selbst fest, Angaben dazu übergeht er.
    static func request(_ job: ImageJob, port: Int) throws -> URLRequest {
        var body: [String: Any] = ["prompt": job.prompt, "model": "gpt-image-2"]
        if !job.references.isEmpty {
            body["images"] = try job.references.map { path -> [String: String] in
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                return ["image_url": "data:\(mediaType(data));base64,\(data.base64EncodedString())"]
            }
        }
        let route = job.references.isEmpty ? "generations" : "edits"
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/images/\(route)")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func mediaType(_ data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), Array(head[8...]) == Array("WEBP".utf8) { return "image/webp" }
        return "image/png"
    }

    func generate(_ job: ImageJob) async -> ImageAttempt {
        await pool.withPort { port in
            do {
                let (data, response) = try await Self.session.data(for: Self.request(job, port: port))
                return Self.outcome(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, folder: folder)
            } catch let error as URLError where error.code == .timedOut {
                return .failed("Vier Minuten ohne Antwort", final: false)
            } catch {
                return .failed("Verbindung zum GPT-Proxy abgebrochen: \(error.localizedDescription)", final: false)
            }
        }
    }

    static func outcome(_ data: Data, status: Int, folder: String) -> ImageAttempt {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            let detail = ((json?["error"] as? [String: Any])?["message"] as? String).map { " (\($0.prefix(200)))" } ?? ""
            switch status {
            case 429: return .failed("ChatGPT-Limit für Bilder erreicht\(detail)", final: true)
            case 401, 403: return .failed("ChatGPT-Anmeldung wird für Bilder nicht akzeptiert\(detail)", final: true)
            case 400, 422: return .failed("Vom Bilddienst abgelehnt, Beschreibung oder Vorlage ändern\(detail)", final: true)
            default: return .failed("Bilddienst antwortet mit HTTP \(status)\(detail)", final: false)
            }
        }
        guard let text = ((json?["data"] as? [[String: Any]])?.first)?["b64_json"] as? String,
              let image = Data(base64Encoded: text), !image.isEmpty else {
            return .failed("Antwort ohne Bild", final: false)
        }
        let ext = mediaType(image).replacingOccurrences(of: "image/", with: "").replacingOccurrences(of: "jpeg", with: "jpg")
        let path = (folder as NSString).appendingPathComponent("\(UUID().uuidString).\(ext)")
        guard (try? image.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)) != nil else {
            return .failed("Bild konnte nicht gespeichert werden", final: true)
        }
        return .image(path)
    }
}

/// Was der direkte Weg braucht: Proxy-Programm, Umgebung und gültiger Login
/// des in der App gewählten GPT-Kontos.
struct ImageProxySetup {
    var binary: String
    var environment: [String: String]
    var account: String

    /// Restlaufzeit, unter der kein zweiter Proxy starten darf: Erneuerten zwei
    /// Prozesse denselben Login gleichzeitig, könnte einer ihn abmelden.
    static let minimumLifetime = 1_800

    /// Die CLI hat eine eigene Einstellungsdomain. Die Auswahl und beide
    /// Proxy-Aufrufe brauchen denselben Schalter, auch für das Hauptkonto.
    static func configure(_ manager: ClaudeCodeProxyManager, preferences: AppPreferences,
                          profiles: GPTAccountProfiles) -> String? {
        let enabled = preferences.isGPTAccountProfilesEnabled
        manager.profilesEnabledResolver = { enabled }
        manager.profileEnvironmentResolver = { enabled ? profiles.environmentOverrides(forProfile: $0) : [:] }
        manager.storedAccountIDResolver = { profiles.storedAccountID(forProfile: $0 ?? GPTAccountProfiles.mainProfileName) }
        manager.transcriptionsAPIEnabledResolver = { preferences.isChatGPTTranscriptionEnabled }
        return enabled ? profiles.activeProfileNameOrNil() : nil
    }

    static func resolve() -> ImageProxySetup? {
        let manager = ClaudeCodeProxyManager()
        let profile = configure(manager, preferences: AppPreferences.appDomain(), profiles: GPTAccountProfiles())
        guard let binary = manager.resolvedBinary(), binary.meetsMinimumVersion else { return nil }
        guard case .authenticated = manager.authStatus(profile: profile) else { return nil }
        let environment = manager.launchEnvironment(forProfile: profile)
        guard !manager.profilesEnabledResolver() || environment[GPTAccountProfiles.configDirEnvironmentKey] != nil else { return nil }
        guard let status = try? ClaudeCodeProxyManager.runCommand(executable: binary.path, arguments: ["codex", "auth", "status"],
                                                                 environment: environment),
              let seconds = remaining(status.stdout), seconds >= minimumLifetime else { return nil }
        return .init(binary: binary.path, environment: environment, account: profile ?? GPTAccountProfiles.mainProfileName)
    }

    /// Aus „Expires: 2026-12-29T02:47:54.629Z (in 615031s)“.
    static func remaining(_ status: String) -> Int? {
        guard let range = status.range(of: #"\(in (\d+)s\)"#, options: .regularExpression) else { return nil }
        return Int(status[range].filter(\.isNumber))
    }
}
