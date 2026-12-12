import Darwin
import Foundation

/// Wer lauscht tatsaechlich auf dem Proxy-Port? (LR-GPT-002)
///
/// `/healthz` mit `{"ok":true}` kann jeder Prozess nachahmen; der Upstream-Proxy
/// (`raine/claude-code-proxy`) kennt kein Instanz-Token. Deshalb wird zusaetzlich
/// der lauschende Prozess selbst geprueft (libproc, kein Subprozess):
/// gleiche UID wie die App und Programmname `claude-code-proxy`. Ein Listener
/// eines anderen Benutzers ist fuer libproc gar nicht einsehbar und gilt damit
/// als fremd. Ein Prozess derselben UID, der sich so nennt, liegt innerhalb der
/// Vertrauensgrenze (er erreicht ohnehin `~/.gpt-profiles` und die Keychain).
enum ClaudeCodeProxyListenerIdentity {
    enum Verdict: Equatable {
        /// Einsehbarer Listener der eigenen UID mit dem erwarteten Programm.
        case trusted
        /// Auf dem Port lauscht niemand, den wir einsehen koennen.
        case noVisibleListener
        /// Ein Listener der eigenen UID, aber ein anderes Programm.
        case foreignProgram(String)
    }

    static let expectedProgramName = "claude-code-proxy"

    /// Rein: Entscheidung aus dem Programmpfad des Listeners.
    static func verdict(forListenerPath path: String?) -> Verdict {
        guard let path, !path.isEmpty else { return .noVisibleListener }
        let name = (path as NSString).lastPathComponent
        return name == expectedProgramName ? .trusted : .foreignProgram(name)
    }

    /// Fuer die Erreichbarkeit: nur ein nachgewiesener Proxy zaehlt.
    /// Kurz nach dem Start kann der Listener noch nicht einsehbar sein; dann
    /// abseits des Main Threads zweimal kurz nachfassen, bevor `ensureRunning`
    /// einen zweiten Proxy auf den belegten Port startet (Review W1).
    static func isTrustedListener(port: Int) -> Bool {
        var result = verdict(forListenerPath: listenerPath(port: port))
        if result == .noVisibleListener, !Thread.isMainThread {
            for _ in 0..<2 where result == .noVisibleListener {
                Thread.sleep(forTimeInterval: 0.2)
                result = verdict(forListenerPath: listenerPath(port: port, maxCacheAge: 0))
            }
        }
        return result == .trusted
    }

    /// Fuer den Direktweg (Audio an bekannten Port): nur ein nachweislich
    /// FREMDER Listener blockt; ohne einsehbaren Listener bleibt der
    /// „Connection refused"-Pfad (ein Start + ein Retry) unveraendert.
    static func isForeignListener(port: Int) -> Bool {
        if case .foreignProgram = verdict(forListenerPath: listenerPath(port: port)) { return true }
        return false
    }

    /// Pfad des Programms, das auf dem TCP-Port lauscht (nur Prozesse der
    /// eigenen UID sind einsehbar). `nil` = keiner gefunden.
    ///
    /// Kosten (Review W1): Der Scan läuft im Diktat-Prewarm und bei jedem
    /// `ensureRunning`. Deshalb nur die Prozesse der eigenen UID
    /// (`PROC_UID_ONLY`) und ein 5-s-Cache je Port.
    static func listenerPath(port: Int, maxCacheAge: TimeInterval = 5, now: Date = Date()) -> String? {
        guard (1...65_535).contains(port) else { return nil }
        cacheLock.lock()
        if let hit = cache[port], now.timeIntervalSince(hit.at) <= maxCacheAge {
            cacheLock.unlock()
            return hit.path
        }
        cacheLock.unlock()
        let path = scanListenerPath(port: port)
        cacheLock.lock()
        cache[port] = (now, path)
        cacheLock.unlock()
        return path
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [Int: (at: Date, path: String?)] = [:]

    private static func scanListenerPath(port: Int) -> String? {
        let ownUID = getuid()

        let pidBytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), ownUID, nil, 0))
        guard pidBytes > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: pidBytes / MemoryLayout<pid_t>.size + 16)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), ownUID, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return nil }
        let count = Int(bytes) / MemoryLayout<pid_t>.size

        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdinfo()
            let infoSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard infoSize == Int32(MemoryLayout<proc_bsdinfo>.size), info.pbi_uid == ownUID else { continue }
            guard listens(pid: pid, port: port) else { continue }
            var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let name = withUnsafeBytes(of: info.pbi_name) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if let program = programIdentifier(
                path: pathLength > 0 ? String(cString: pathBuffer) : nil,
                processName: name
            ) {
                return program
            }
        }
        return nil
    }

    /// Rein: Woran der Listener erkannt wird. Der Pfad fehlt, sobald die
    /// Programmdatei eines laufenden Prozesses ersetzt wurde (Auto-Update
    /// tauscht das Binary, der alte Proxy läuft weiter) — `proc_pidpath`
    /// liefert dann ENOENT. Ohne Rückfall auf den Prozessnamen galt der
    /// gesunde Proxy als „kein Listener“: Jeder Chat-Start startete einen
    /// zweiten Proxy auf den belegten Port und wartete alle Versuche ab
    /// (23.11.2026, 16 Starts in Reihe unter `ensureLock`).
    static func programIdentifier(path: String?, processName: String?) -> String? {
        if let path, !path.isEmpty { return path }
        if let processName, !processName.isEmpty { return processName }
        return nil
    }

    private static func listens(pid: pid_t, port: Int) -> Bool {
        let listSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard listSize > 0 else { return false }
        let fdCount = Int(listSize) / MemoryLayout<proc_fdinfo>.size + 8
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fdCount * MemoryLayout<proc_fdinfo>.size))
        guard got > 0 else { return false }
        for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.size)
        where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            let size = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, Int32(MemoryLayout<socket_fdinfo>.size))
            guard size == Int32(MemoryLayout<socket_fdinfo>.size),
                  socket.psi.soi_kind == Int32(SOCKINFO_TCP),
                  socket.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN)
            else { continue }
            let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))
            if Int(localPort) == port { return true }
        }
        return false
    }
}
