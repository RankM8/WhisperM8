import Darwin
import Foundation
import XCTest
@testable import WhisperM8

/// Der Router muss jeden angenommenen Socket wieder schließen (WM8-152).
/// Früher blieb er offen, wenn der Transport nach `cancel()` freigegeben war,
/// bevor der Cancel-Handler seiner Quelle lief.
final class ClaudeGPTRouterDescriptorTests: XCTestCase {
    private typealias Sockets = ClaudeGPTRouterLargeRequestTests

    // MARK: - Transport

    /// Die Queue ist belegt, die Cancel-Handler können also noch nicht gelaufen
    /// sein: Bis dahin bleibt der Deskriptor offen, danach geht er zu, auch
    /// wenn es den Transport nicht mehr gibt. Mit Lesequelle, mit beiden
    /// Quellen und nur mit Schreibquelle (der Sendepuffer ist voll): Im
    /// letzten Fall hält ihn allein deren Handler offen.
    func testDescriptorClosesAfterHandlersWhenTransportIsReleasedFirst() throws {
        for (reads, fillsSendBuffer) in [(true, false), (true, true), (false, true)] {
            let (local, peer) = try Sockets.makeSocketPair(bufferSize: 64 * 1_024)
            defer { close(peer) }
            let queue = DispatchQueue(label: "com.whisperm8.tests.descriptor")
            weak var released: ClaudeGPTRouterSocketTransport?
            var sendFailures: [Bool] = []
            queue.sync {
                autoreleasepool {
                    let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: local)
                    released = transport
                    transport.start(queue: queue) {}
                    if reads {
                        transport.receive(maximumLength: 1_024) { _, _, _ in }
                    }
                    if fillsSendBuffer {
                        transport.send(Data(count: 4 * 1_024 * 1_024)) { sendFailures.append($0) }
                        XCTAssertEqual(sendFailures, [], "Senden wartet auf Platz")
                    }
                    transport.cancel()
                }
                XCTAssertNil(released, "Transport ist freigegeben (kein Zyklus)")
                XCTAssertFalse(Sockets.peerIsClosed(peer), "vor den Cancel-Handlern nicht schließen")
            }
            XCTAssertEqual(sendFailures, fillsSendBuffer ? [true] : [])
            XCTAssertTrue(
                Self.waitUntil { Sockets.peerIsClosed(peer) },
                "Deskriptor bleibt offen, reads=\(reads) fillsSendBuffer=\(fillsSendBuffer)"
            )
        }
    }

    /// Ganz ohne `cancel()` freigegeben, mit wartender und mit angehaltener
    /// Lesequelle. Letzteres brach früher in libdispatch ab: Ein Rückfall
    /// beendet hier den Testprozess, im selben Prozess geht es nicht anders.
    func testTransportReleasedWithoutCancelClosesDescriptor() throws {
        for readsBlockFirst in [false, true] {
            let (local, peer) = try Sockets.makeSocketPair(bufferSize: 64 * 1_024)
            defer { close(peer) }
            let queue = DispatchQueue(label: "com.whisperm8.tests.descriptor")
            let blockRead = DispatchSemaphore(value: 0)
            var transport: ClaudeGPTRouterSocketTransport? = .init(fileDescriptor: local)
            weak var released: ClaudeGPTRouterSocketTransport?
            released = transport
            queue.sync {
                transport?.start(queue: queue) {}
                transport?.receive(maximumLength: 1_024) { _, _, _ in blockRead.signal() }
            }
            if readsBlockFirst {
                try Sockets.writeAll(Sockets.pattern(16), to: peer)
                XCTAssertEqual(blockRead.wait(timeout: .now() + 5), .success)
            }
            queue.sync { transport = nil }
            XCTAssertNil(released, "kein Zyklus, readsBlockFirst=\(readsBlockFirst)")
            XCTAssertTrue(Self.waitUntil { Sockets.peerIsClosed(peer) }, "readsBlockFirst=\(readsBlockFirst)")
        }
    }

    /// Wie oben, aber nur mit Schreibquelle: Sie wartet noch auf Platz oder ist
    /// angehalten, weil alles geschrieben ist. Auch hier beendet ein Rückfall
    /// im zweiten Fall den Testprozess.
    func testWriteOnlyTransportReleasedWithoutCancelClosesDescriptor() throws {
        for peerReadsAll in [false, true] {
            let (local, peer) = try Sockets.makeSocketPair(bufferSize: 64 * 1_024)
            defer { close(peer) }
            ClaudeGPTRouterWire.setTimeout(peer, 5)
            let queue = DispatchQueue(label: "com.whisperm8.tests.descriptor")
            let payload = Sockets.pattern(1_024 * 1_024)
            let sent = DispatchSemaphore(value: 0)
            var transport: ClaudeGPTRouterSocketTransport? = .init(fileDescriptor: local)
            weak var released: ClaudeGPTRouterSocketTransport?
            released = transport
            queue.sync {
                transport?.start(queue: queue) {}
                transport?.send(payload) { _ in sent.signal() }
            }
            XCTAssertEqual(sent.wait(timeout: .now()), .timedOut, "Senden wartet auf Platz")
            if peerReadsAll {
                XCTAssertEqual(Self.readExactly(payload.count, from: peer), payload)
                XCTAssertEqual(sent.wait(timeout: .now() + 5), .success)
            }
            queue.sync { transport = nil }
            XCTAssertNil(released, "kein Zyklus, peerReadsAll=\(peerReadsAll)")
            XCTAssertTrue(Self.waitUntil { Sockets.peerIsClosed(peer) }, "peerReadsAll=\(peerReadsAll)")
        }
    }

    // MARK: - Ganzer Router

    /// Die Antwort (rund 40 KB) passt ganz in die Kernel-Puffer. Der Client
    /// liest erst, wenn der Router geschlossen hat, und bekommt trotzdem alles
    /// samt 0-Chunk. Auf Loopback liegt sie dann meist schon ganz bei ihm: Ein
    /// Reset fiele an den Bytes nicht auf, deshalb zusätzlich `SO_ERROR`.
    func testCompleteResponseStaysReadableAfterClose() throws {
        let chunkCount = 2_000
        let upstream = try SlowStreamUpstream(chunkCount: chunkCount, chunkDelay: 0)
        defer { upstream.stop() }
        let (router, port) = try Self.makeRouter(upstreamPort: upstream.port)
        defer { router.stop() }

        let fd = try Sockets.connect(port: port)
        defer { close(fd) }
        ClaudeGPTRouterWire.setTimeout(fd, 2)
        try Sockets.writeAll(Self.request(gzip: false), to: fd)
        // Vor dem Annehmen steht der Zähler auch auf 0: erst die Anfrage abwarten.
        guard Self.waitUntil({ upstream.requests == 1 }) else { return XCTFail("keine Anfrage am Upstream") }
        guard Self.waitUntil({ router.activeConnectionCount == 0 }) else {
            return XCTFail("Antwort endet nicht, dauert zu lange oder passt nicht in die Puffer")
        }
        Self.assertNoOpenSockets(port: port)
        // Der Deskriptor verschwindet kurz vor dem Abbau des Sockets: Ein Reset
        // soll noch ankommen können.
        usleep(20_000)
        var socketError: Int32 = -1
        var length = socklen_t(MemoryLayout<Int32>.size)
        XCTAssertEqual(getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length), 0)
        XCTAssertEqual(socketError, 0, "kein Reset")

        let response = Sockets.readToEnd(fd)
        XCTAssertTrue(response.starts(with: Data("HTTP/1.1 200".utf8)))
        XCTAssertEqual(response.suffix(7), Data("\r\n0\r\n\r\n".utf8), "0-Chunk am Ende")
        let head = try XCTUnwrap(response.range(of: Data("\r\n\r\n".utf8)))
        XCTAssertEqual(
            try GPTRouterTestClient.decodeChunked(Data(response[head.upperBound...])),
            SlowStreamUpstream.expectedBody(chunkCount: chunkCount)
        )
    }

    /// Normales Ende: Der Router antwortet und schließt. Durch die Pause vor
    /// dem Senden wartet er in der Regel über die Lesequelle auf Daten; ohne
    /// Quelle konnte der Deskriptor nicht offen bleiben.
    func testNormalRequestsLeaveNoOpenSockets() throws {
        let upstream = try SlowStreamUpstream(chunkCount: 1, chunkDelay: 0)
        defer { upstream.stop() }
        let (router, port) = try Self.makeRouter(upstreamPort: upstream.port)
        defer { router.stop() }

        for index in 0..<80 {
            let fd = try Sockets.connect(port: port)
            defer { close(fd) }
            usleep(2_000)
            // Jede zehnte Anfrage läuft bis zum Upstream, die übrigen weist der
            // Router selbst ab (415).
            let forwarded = index.isMultiple(of: 10)
            try Sockets.writeAll(Self.request(gzip: !forwarded), to: fd)
            let status = String(decoding: Sockets.readToEnd(fd).prefix(12), as: UTF8.self)
            let expected = forwarded ? "HTTP/1.1 200" : "HTTP/1.1 415"
            // Beim ersten Fehler aufhören: Jede weitere Anfrage könnte auf ihre Frist warten.
            guard status == expected else { return XCTFail("\(index): \(status) statt \(expected)") }
        }

        Self.assertNoOpenSockets(port: port)
    }

    /// Der Client bricht ab: mitten im Kopf der Anfrage oder während die
    /// Antwort läuft.
    func testClientAbortsLeaveNoOpenSockets() throws {
        let upstream = try SlowStreamUpstream(chunkCount: 40, chunkDelay: 0.01)
        defer { upstream.stop() }
        let (router, port) = try Self.makeRouter(upstreamPort: upstream.port)
        defer { router.stop() }

        for index in 0..<80 {
            let fd = try Sockets.connect(port: port)
            defer { close(fd) }
            usleep(2_000)
            if index.isMultiple(of: 10) {
                try Sockets.writeAll(Self.request(gzip: false), to: fd)
                var byte: UInt8 = 0
                guard read(fd, &byte, 1) == 1 else { return XCTFail("\(index): keine Antwort") }
            } else {
                try Sockets.writeAll(Data("POST /v1/messages HTTP/1.1\r\nHo".utf8), to: fd)
            }
        }
        try Self.assertEarlierConnectionsAccepted(port: port)

        Self.assertNoOpenSockets(port: port)
    }

    /// Frühe Ablehnung (413), während der Client noch sendet. Ob er sie lesen
    /// kann, ist nicht garantiert: Beim Schließen können ungelesene Daten die
    /// Verbindung zurücksetzen. Die Clients bleiben bis nach der Zählung offen
    /// und senden nie den ganzen Body. Ohne Ablehnung hätte der Router also
    /// keinen Grund, zu schließen.
    func testEarlyRejectionWhileClientSendsLeavesNoOpenSockets() throws {
        let (router, port) = try Self.makeRouter(upstreamPort: 9)
        defer { router.stop() }
        let contentLength = ClaudeGPTMixRouter.maximumBodyBytes + 1
        let block = Data(count: 256 * 1_024)
        let start = Data("POST /v1/messages HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(contentLength)\r\n\r\n".utf8) + block
        // Bleiben alle Sockets offen, warten die Clients zusammen höchstens rund 8 s:
        // Die Zählung unten kommt auch dann noch dran.
        let deadline = Date().addingTimeInterval(10)

        var clients: [Int32] = []
        defer { clients.forEach { close($0) } }
        for index in 0..<10 {
            guard Date() < deadline else { return XCTFail("\(index): Gesamtfrist abgelaufen") }
            let fd = try Sockets.connect(port: port)
            clients.append(fd)
            ClaudeGPTRouterWire.setTimeout(fd, 0.25)
            // Wie oben: Der Router soll über die Lesequelle warten.
            usleep(2_000)
            // Bis zum Schreibfehler, zur Frist oder zur halben Länge.
            let clientDeadline = Date().addingTimeInterval(0.25)
            var next = start
            var sent = 0
            while sent < contentLength / 2, Date() < clientDeadline,
                  (try? Sockets.writeAll(next, to: fd)) != nil {
                sent += next.count
                next = block
            }
        }
        try Self.assertEarlierConnectionsAccepted(port: port)

        Self.assertNoOpenSockets(port: port)
    }

    /// `stop()` bei offenen Verbindungen: noch ohne Daten, mitten in der
    /// Anfrage und mitten in der Antwort.
    func testStopLeavesNoOpenSockets() throws {
        let upstream = try SlowStreamUpstream(chunkCount: 1_000, chunkDelay: 0.05)
        defer { upstream.stop() }
        let (router, port) = try Self.makeRouter(upstreamPort: upstream.port)
        defer { router.stop() }

        var clients: [Int32] = []
        defer { clients.forEach { close($0) } }
        for index in 0..<30 {
            let fd = try Sockets.connect(port: port)
            clients.append(fd)
            switch index % 3 {
            case 0: break
            case 1: try Sockets.writeAll(Data("POST /v1/messages HTTP/1.1\r\nHo".utf8), to: fd)
            default:
                try Sockets.writeAll(Self.request(gzip: false), to: fd)
                var byte: UInt8 = 0
                guard read(fd, &byte, 1) == 1 else { return XCTFail("\(index): keine Antwort") }
            }
        }
        XCTAssertTrue(Self.waitUntil { router.activeConnectionCount == 30 })
        XCTAssertEqual(Self.openSockets(port: port), 30, "die Zählung sieht die Verbindungen")

        router.stop()

        Self.assertNoOpenSockets(port: port)
    }

    // MARK: - Helfer

    private static func makeRouter(upstreamPort: Int) throws -> (ClaudeGPTMixRouter, Int) {
        let url = URL(string: "http://127.0.0.1:\(upstreamPort)")!
        let router = ClaudeGPTMixRouter(codexProxyURL: url, anthropicURL: url, listenerKind: .bsdSockets)
        try router.start(port: 0).get()
        return (router, try XCTUnwrap(router.listeningPort))
    }

    private static func request(gzip: Bool) -> Data {
        let body = #"{"model":"claude-fable-5","messages":[]}"#
        let encoding = gzip ? "Content-Encoding: gzip\r\n" : ""
        return Data("POST /v1/messages HTTP/1.1\r\nHost: localhost\r\n\(encoding)Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }

    /// Liest genau `count` Bytes, weniger nur bei Ende, Fehler oder Frist.
    private static func readExactly(_ count: Int, from fd: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while result.count < count {
            let got = Darwin.read(fd, &buffer, min(buffer.count, count - result.count))
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            result.append(contentsOf: buffer.prefix(got))
        }
        return result
    }

    /// Der Router nimmt der Reihe nach an: Ist diese Anfrage beantwortet,
    /// wartet keine frühere Verbindung mehr ungezählt im Kernel.
    private static func assertEarlierConnectionsAccepted(
        port: Int, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let fd = try Sockets.connect(port: port)
        defer { close(fd) }
        ClaudeGPTRouterWire.setTimeout(fd, 5)
        try Sockets.writeAll(request(gzip: true), to: fd)
        let status = String(decoding: Sockets.readToEnd(fd).prefix(12), as: UTF8.self)
        XCTAssertEqual(status, "HTTP/1.1 415", file: file, line: line)
    }

    private static func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return true }
            usleep(10_000)
        }
        return condition()
    }

    /// Das Schließen läuft auf den Queues der Verbindungen nach, deshalb mit Frist.
    private static func assertNoOpenSockets(port: Int, file: StaticString = #filePath, line: UInt = #line) {
        var open = -1
        let allClosed = waitUntil {
            open = openSockets(port: port)
            return open == 0
        }
        XCTAssertTrue(allClosed, "\(open) offene Sockets am Router-Port", file: file, line: line)
    }

    /// Angenommene Sockets dieses Prozesses mit `port` als eigenem Port, ohne
    /// den Lauscher. Zählt auch den Zustand CLOSED, den `getsockname` nicht
    /// mehr sieht. Die Gesamtzahl der Deskriptoren taugt nicht: Im Testprozess
    /// schwankt sie auch ohne den Router.
    private static func openSockets(port: Int) -> Int {
        let pid = getpid()
        let listSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard listSize > 0 else { return -1 }
        let capacity = Int(listSize) / MemoryLayout<proc_fdinfo>.size + 64
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(capacity * MemoryLayout<proc_fdinfo>.size))
        guard got > 0 else { return -1 }
        return fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.size).filter { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { return false }
            let tcp = info.psi.soi_proto.pri_tcp
            let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
            return Int(localPort) == port && tcp.tcpsi_state != Int32(TSI_S_LISTEN)
        }.count
    }
}
