import Foundation
import Darwin

// MARK: - Control-Socket-Client (CLI-Seite)

/// Verbindet sich mit dem `AgentControlServer` der laufenden App, sendet genau
/// einen Request und liest genau eine Response. Blockierend (die CLI ist
/// ohnehin ein kurzlebiger Prozess), mit connect- und read-Timeout.
enum ChatsControlClient {
    enum ClientError: Error {
        case appUnreachable(String)
        case protocolError(String)
        /// Anfrage geschickt, aber keine Antwort in der Frist (WM8-85): Die App
        /// hat sie vielleicht noch ausgeführt. Nicht „App nicht da“.
        case outcomeUnknown(String)
    }

    static let outcomeUnknownMessage = "Ausgang unklar: Die App hat nicht rechtzeitig geantwortet. Sie hat die "
        + "Anfrage vielleicht schon ausgeführt. Nicht wiederholen — erst "
        + "`whisperm8 chats queue <ref>` bzw. `chats tail <ref>` prüfen."

    static let connectTimeoutSeconds = 2
    /// Nur der Startwert; nach dem Senden gilt die Frist der Methode
    /// (`clientReadTimeoutSeconds`). Muss GRÖSSER sein als das Server-Handler-
    /// Fenster, sonst gibt der Client auf, während der Server noch antwortet
    /// (GPT-Review F: Timeout-Konsistenz).
    static let readTimeoutSeconds = 12

    /// Führt einen Request aus. Wirft `appUnreachable`, wenn der Socket fehlt
    /// oder die App nicht antwortet (→ CLI-Exit 5).
    static func send(method: String, params: [String: Any]) throws -> ChatsControlResponse {
        let socketPath = try resolveSocketPath()
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        // Vor dem Senden (Prompts, Token): Gegenstelle muss derselbe Benutzer sein.
        guard isPeerCurrentUser(fd) else {
            throw ClientError.appUnreachable("Gegenstelle des Control-Sockets gehört einem anderen Benutzer — nichts gesendet.")
        }

        let actor = ChatsControlActor(identity: .fromEnvironment())
        let request = ChatsControlRequest(actor: actor, method: method, params: .object(params),
                                          sentAt: Date().timeIntervalSince1970)
        let line = try ChatsControlCodec.encodeLine(request)
        try writeAll(fd, line)
        // Lang laufende Methoden (Kontowechsel) brauchen eine längere Lese-Frist.
        var readTimeout = timeval(tv_sec: ChatsControlProtocol.clientReadTimeoutSeconds(for: method), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, socklen_t(MemoryLayout<timeval>.size))

        guard let responseLine = readLine(fd) else {
            throw ClientError.outcomeUnknown(outcomeUnknownMessage)
        }
        do {
            return try ChatsControlCodec.decode(ChatsControlResponse.self, from: responseLine)
        } catch {
            throw ClientError.protocolError("Kaputte Response: \(error.localizedDescription)")
        }
    }

    /// `true`, wenn die App erreichbar ist (für den Live-Merge der Lese-Befehle).
    static func ping() -> Bool {
        (try? send(method: "ping", params: [:]))?.ok ?? false
    }

    // MARK: - Socket-Mechanik

    /// `getpeereid`: der Prozess am anderen Ende läuft unter unserer UID (LR-CLI-006).
    /// Schützt den /tmp-Fallback, in dem ein Fremder einen Socket hinlegen könnte.
    static func isPeerCurrentUser(_ fd: Int32) -> Bool {
        var euid: uid_t = 0
        var egid: gid_t = 0
        return getpeereid(fd, &euid, &egid) == 0 && euid == getuid()
    }

    private static func resolveSocketPath() throws -> String {
        let discovery = ChatsControlProtocol.discoveryFileURL()
        guard let path = try? String(contentsOf: discovery, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            throw ClientError.appUnreachable("WhisperM8-App nicht erreichbar (control.sock fehlt). Starte die App, dann erneut versuchen.")
        }
        return path
    }

    private static func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ClientError.appUnreachable("Socket konnte nicht erstellt werden (errno \(errno)).")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = path.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw ClientError.appUnreachable("Socket-Pfad zu lang.")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { dest in
            dest.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { destPtr in
                pathBytes.withUnsafeBufferPointer { src in
                    destPtr.update(from: src.baseAddress!, count: pathBytes.count)
                }
            }
        }

        // SO_NOSIGPIPE: verhindert, dass ein `write` auf einen server-seitig
        // geschlossenen Socket den CLI-Prozess per SIGPIPE killt.
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        // Read-Timeout setzen.
        var tv = timeval(tv_sec: readTimeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // Ein blockierendes AF_UNIX-connect besitzt auf Darwin keinen eigenen
        // Timeout. Bei einem stale Socket oder voller Listen-Queue konnte die
        // CLI deshalb trotz `connectTimeoutSeconds` unbegrenzt hängen. Kurz
        // non-blocking verbinden, per poll begrenzen und anschließend den
        // ursprünglichen Modus wiederherstellen.
        let originalFlags = fcntl(fd, F_GETFL, 0)
        guard originalFlags >= 0, fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            close(fd)
            throw ClientError.appUnreachable("Socket konnte nicht auf Timeout-Modus gesetzt werden.")
        }

        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, len)
            }
        }
        if result != 0, errno != EINPROGRESS {
            close(fd)
            throw ClientError.appUnreachable("WhisperM8-App nicht erreichbar (Socket antwortet nicht). Läuft die App?")
        }

        if result != 0 {
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pollResult = poll(&descriptor, 1, Int32(connectTimeoutSeconds * 1_000))
            guard pollResult > 0 else {
                close(fd)
                throw ClientError.appUnreachable("WhisperM8-App nicht erreichbar (Connect-Timeout). Läuft die App?")
            }

            var socketError: Int32 = 0
            var socketErrorLength = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &socketErrorLength) == 0,
                  socketError == 0 else {
                close(fd)
                throw ClientError.appUnreachable("WhisperM8-App nicht erreichbar (Socket antwortet nicht). Läuft die App?")
            }
        }

        guard fcntl(fd, F_SETFL, originalFlags) == 0 else {
            close(fd)
            throw ClientError.appUnreachable("Socket konnte nicht in den normalen Modus zurückgesetzt werden.")
        }
        return fd
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            let base = raw.baseAddress!
            while offset < raw.count {
                let n = write(fd, base + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                } else if n == -1 && errno == EINTR {
                    continue    // Signal unterbrach den Write — wiederholen (GPT-Review)
                } else {
                    throw ClientError.appUnreachable("Schreiben zum Socket fehlgeschlagen.")
                }
            }
        }
    }

    /// Liest blockweise bis zum ersten Zeilenende. Pro Verbindung kommt genau
    /// eine Antwortzeile, Bytes danach gibt es nicht. Vorher ein `read` je
    /// Byte: bei ~700 KB `sessions.live` über 1 s CPU und Hunderttausende
    /// Syscalls (gemessen 17.10.2026 in einem 16-s-Hänger von `chats list`).
    private static func readLine(_ fd: Int32) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while buffer.count <= ChatsControlCodec.maxLineBytes {
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n == -1 && errno == EINTR { continue }   // Signal — wiederholen
            if n <= 0 { return buffer.isEmpty ? nil : buffer }
            let received = chunk[0..<n]
            if let newline = received.firstIndex(of: 0x0A) {
                buffer.append(contentsOf: received[..<newline])
                return buffer
            }
            buffer.append(contentsOf: received)
        }
        return buffer
    }
}
