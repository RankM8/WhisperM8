import Darwin
import Foundation
import Network
import XCTest
@testable import WhisperM8

/// Die Stapeltiefe beim Lesen darf nicht von der Größe der Anfrage abhängen
/// (WM8-151): Früher rief jeder Block den nächsten verschachtelt auf. Nach rund
/// 776 Blöcken ohne Pause (Release-Bau) lief der Stapel des Dispatch-Workers
/// über, bei vollen 64-KB-Blöcken also ab rund 48 MiB, bei kleineren früher.
final class ClaudeGPTRouterLargeRequestTests: XCTestCase {
    private static let blockSize = 64 * 1_024
    /// 960 volle Blöcke: über der alten Kippgrenze, unter `maximumBodyBytes`.
    private static let largeSize = 60 * 1_024 * 1_024

    /// Liest wie `ClientConnection.receiveMore()`: Der Abschluss fordert sofort
    /// den nächsten Block an. Zählt, wie tief die Abschlüsse verschachtelt sind,
    /// und hört bei `depthLimit` auf: Ein Rückfall lässt den Test scheitern,
    /// statt den Testlauf per Stapelüberlauf zu beenden.
    private final class ChainReader {
        private static let depthLimit = 16
        let transport: ClaudeGPTRouterClientTransport
        let blockSize: Int
        let expected: Int
        let onDone: () -> Void
        private(set) var received = Data()
        private(set) var reads = 0
        private(set) var maximumDepth = 0
        private(set) var didFail = false
        private var depth = 0

        init(
            _ transport: ClaudeGPTRouterClientTransport,
            blockSize: Int,
            expected: Int,
            onDone: @escaping () -> Void = {}
        ) {
            self.transport = transport
            self.blockSize = blockSize
            self.expected = expected
            self.onDone = onDone
        }

        func receiveMore() {
            transport.receive(maximumLength: blockSize) { [self] data, isComplete, failed in
                depth += 1
                defer { depth -= 1 }
                maximumDepth = max(maximumDepth, depth)
                if let data {
                    reads += 1
                    received.append(data)
                }
                if failed || isComplete || received.count >= expected || depth >= Self.depthLimit {
                    didFail = failed || depth >= Self.depthLimit
                    onDone()
                } else {
                    receiveMore()
                }
            }
        }
    }

    // MARK: - Tiefe je Transport

    /// Zählt die Tiefe, statt abzustürzen: 256 Blöcke liegen fertig im
    /// Socketpuffer, der alte Code käme hier auf Tiefe 256.
    func testSocketReadsStayFlatAndInOrderWhenDataIsAlreadyWaiting() throws {
        let (local, peer) = try Self.makeSocketPair(bufferSize: 1_024 * 1_024)
        defer { close(peer) }
        let payload = Self.pattern(256 * 1_024)
        try Self.writeAll(payload, to: peer)

        let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: local)
        transport.start(queue: DispatchQueue(label: "com.whisperm8.tests.large-request")) {}
        let reader = ChainReader(transport, blockSize: 1_024, expected: payload.count)
        reader.receiveMore()
        transport.cancel()

        XCTAssertEqual(reader.reads, 256)
        XCTAssertEqual(reader.received, payload, "Reihenfolge der Blöcke")
        XCTAssertEqual(reader.maximumDepth, 1, "Abschlüsse dürfen sich nicht verschachteln")
    }

    /// Schlimmster Fall auf einem Thread mit dem Stapel der Dispatch-Worker.
    /// Eine Datei liefert immer sofort Daten, die Kette reißt also nie ab
    /// (beim Socket hängt das vom Tempo des Senders ab).
    func testLargeReadWithoutPauseFitsIntoWorkerStack() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("router-large-\(UUID().uuidString)")
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return XCTFail("open: \(errno)") }
        unlink(url.path)
        guard ftruncate(fd, off_t(Self.largeSize)) == 0 else {
            close(fd)
            return XCTFail("ftruncate: \(errno)")
        }

        let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: fd)
        let reader = ChainReader(transport, blockSize: Self.blockSize, expected: Self.largeSize)
        let finished = expectation(description: "gelesen")
        let thread = Thread {
            transport.start(queue: DispatchQueue(label: "com.whisperm8.tests.large-request")) {}
            reader.receiveMore()
            transport.cancel()
            finished.fulfill()
        }
        thread.stackSize = 512 * 1_024
        thread.start()
        // Nach abgelaufener Frist liest der Thread noch: nichts mehr auswerten.
        guard XCTWaiter().wait(for: [finished], timeout: 60) == .completed else {
            return XCTFail("Frist abgelaufen")
        }

        XCTAssertFalse(reader.didFail)
        XCTAssertEqual(reader.received.count, Self.largeSize)
        XCTAssertEqual(reader.reads, Self.largeSize / Self.blockSize)
        XCTAssertEqual(reader.maximumDepth, 1)
    }

    /// Der Weg in der App: Auch `NWConnection` verschachtelt die Abschlüsse nicht.
    func testNetworkTransportCompletionsStayFlat() throws {
        let size = 8 * 1_024 * 1_024
        let queue = DispatchQueue(label: "com.whisperm8.tests.large-request.nw")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let ready = expectation(description: "Lauscher bereit")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        let finished = expectation(description: "gelesen")
        var reader: ChainReader?
        listener.newConnectionHandler = { connection in
            let transport = ClaudeGPTRouterNWTransport(connection)
            transport.start(queue: queue) {}
            let chain = ChainReader(transport, blockSize: Self.blockSize, expected: size) { finished.fulfill() }
            reader = chain
            chain.receiveMore()
        }
        listener.start(queue: queue)
        wait(for: [ready], timeout: 5)

        let fd = try Self.connect(port: Int(try XCTUnwrap(listener.port).rawValue))
        defer { close(fd) }
        try Self.writeAll(Data(count: size), to: fd)
        wait(for: [finished], timeout: 30)

        let result = try XCTUnwrap(queue.sync { reader })
        queue.sync { result.transport.cancel() }
        XCTAssertEqual(result.received.count, size)
        XCTAssertGreaterThan(result.reads, 1)
        XCTAssertEqual(result.maximumDepth, 1)
    }

    // MARK: - Abbruch, Schließen, Gegendruck

    /// `cancel()` im Abschluss: kein weiterer Block, ein späteres `receive`
    /// meldet sofort den Fehler, der Deskriptor geht zu.
    func testCancelInsideCompletionEndsReadingAndClosesDescriptor() throws {
        let (local, peer) = try Self.makeSocketPair(bufferSize: 64 * 1_024)
        defer { close(peer) }
        try Self.writeAll(Self.pattern(4_096), to: peer)

        let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: local)
        var closedCount = 0
        transport.start(queue: DispatchQueue(label: "com.whisperm8.tests.large-request")) { closedCount += 1 }
        var events: [String] = []
        transport.receive(maximumLength: 1_024) { data, _, _ in
            events.append("block \(data?.count ?? 0)")
            transport.cancel()
            transport.receive(maximumLength: 1_024) { data, _, failed in
                events.append("nach cancel data=\(data?.count ?? 0) failed=\(failed)")
            }
        }

        XCTAssertEqual(events, ["block 1024", "nach cancel data=0 failed=true"])
        XCTAssertEqual(closedCount, 1)
        XCTAssertTrue(Self.peerIsClosed(peer), "Deskriptor geschlossen")
    }

    /// Erst warten (EAGAIN), dann mehrere Blöcke aus der Dispatch-Quelle, dann
    /// `cancel()` mit schon vorgemerkter Anforderung: Sie bekommt genau eine
    /// Fehlermeldung, und der Deskriptor geht nach dem Ende der Quelle zu.
    func testCancelWithPendingRequestAfterWaitingForData() throws {
        let (local, peer) = try Self.makeSocketPair(bufferSize: 64 * 1_024)
        defer { close(peer) }
        let queue = DispatchQueue(label: "com.whisperm8.tests.large-request")
        let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: local)
        var events: [String] = []
        let cancelled = expectation(description: "abgebrochen")
        func receiveNext() {
            transport.receive(maximumLength: 1_024) { data, _, failed in
                guard !failed else {
                    events.append("failed")
                    return
                }
                events.append("block \(data?.count ?? 0)")
                let isLast = events.count == 3
                receiveNext()
                if isLast {
                    transport.cancel()
                    cancelled.fulfill()
                }
            }
        }
        queue.sync {
            transport.start(queue: queue) {}
            receiveNext()
            XCTAssertEqual(events, [], "noch keine Daten")
        }
        try Self.writeAll(Self.pattern(4_096), to: peer)
        wait(for: [cancelled], timeout: 5)

        XCTAssertEqual(queue.sync { events }, ["block 1024", "block 1024", "block 1024", "failed"])
        // Der Cancel-Handler der Quelle läuft nach der Schleife auf der Queue.
        let deadline = Date().addingTimeInterval(5)
        while !Self.peerIsClosed(peer), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(Self.peerIsClosed(peer), "Deskriptor geschlossen")
        withExtendedLifetime(transport) {}
    }

    /// `stop()` gibt die Verbindung frei, während ihre Queue noch beschäftigt
    /// ist. Der Abbruch muss den Transport trotzdem erreichen.
    func testStopCancelsTransportEvenWhenConnectionIsReleasedFirst() throws {
        let transport = BlockingTransport()
        let target = URL(string: "http://127.0.0.1:9")!
        let router = ClaudeGPTMixRouter(codexProxyURL: target, anthropicURL: target, listenerKind: .bsdSockets)
        XCTAssertTrue(router.accept(transport: transport) { true })
        XCTAssertEqual(transport.entered.wait(timeout: .now() + 5), .success)

        router.stop()
        transport.release.signal()

        XCTAssertEqual(transport.cancelled.wait(timeout: .now() + 5), .success)
    }

    /// Hält die Queue der Verbindung in `receive` an, bis `release` kommt.
    private final class BlockingTransport: ClaudeGPTRouterClientTransport {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)

        func start(queue: DispatchQueue, onClosed: @escaping () -> Void) {}
        func receive(maximumLength: Int, completion: @escaping (Data?, Bool, Bool) -> Void) {
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        func send(_ data: Data, completion: @escaping (Bool) -> Void) {}
        func cancel() { cancelled.signal() }
    }

    /// Ohne offene Anforderung liest der Transport nicht weiter: Der Rest
    /// bleibt im Socketpuffer (Gegendruck) und kommt mit der nächsten.
    func testTransportReadsOnlyOnRequest() throws {
        let (local, peer) = try Self.makeSocketPair(bufferSize: 64 * 1_024)
        defer { close(peer) }
        let payload = Self.pattern(3_072)
        try Self.writeAll(payload, to: peer)

        let transport = ClaudeGPTRouterSocketTransport(fileDescriptor: local)
        transport.start(queue: DispatchQueue(label: "com.whisperm8.tests.large-request")) {}
        defer { transport.cancel() }
        var blocks: [Data] = []
        transport.receive(maximumLength: 1_024) { data, _, _ in blocks.append(data ?? Data()) }
        XCTAssertEqual(blocks, [payload.prefix(1_024)])

        var waiting: Int32 = 0
        XCTAssertEqual(ioctl(local, UInt(0x4004_667F), &waiting), 0) // FIONREAD
        XCTAssertEqual(waiting, 2_048, "Rest bleibt im Socketpuffer")

        transport.receive(maximumLength: 4_096) { data, _, _ in blocks.append(data ?? Data()) }
        XCTAssertEqual(blocks.last, payload.suffix(2_048))
    }

    // MARK: - Ganzer Router

    /// Große Anfrage durch den echten BSD-Lauscher. `Content-Encoding: gzip`
    /// weist der Router erst ab, wenn der Body vollständig gelesen ist (415);
    /// so braucht der Test weder einen Upstream noch das Parsen von 60 MiB.
    func testRouterReadsLargeRequestOverSocketListener() throws {
        let target = URL(string: "http://127.0.0.1:9")!
        let router = ClaudeGPTMixRouter(codexProxyURL: target, anthropicURL: target, listenerKind: .bsdSockets)
        try router.start(port: 0).get()
        defer { router.stop() }

        let fd = try Self.connect(port: try XCTUnwrap(router.listeningPort))
        defer { close(fd) }
        var request = Data(
            "POST /v1/messages HTTP/1.1\r\nHost: localhost\r\nContent-Encoding: gzip\r\nContent-Length: \(Self.largeSize)\r\n\r\n".utf8
        )
        request.append(Data(count: Self.largeSize))
        try Self.writeAll(request, to: fd)

        let response = Self.readToEnd(fd)
        let text = String(decoding: response, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 415"), text)
    }

    // MARK: - Helfer

    /// Muster mit einer Periode, die in keine Blockgröße passt: Vertauschte
    /// Blöcke fallen im Vergleich auf.
    private static func pattern(_ count: Int) -> Data {
        Data((0..<count).map { UInt8($0 % 251) })
    }

    private static func makeSocketPair(bufferSize: Int32) throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw GPTRouterTestError.setup("socketpair \(errno)")
        }
        for fd in fds {
            var size = bufferSize
            setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            setClientOptions(fd)
        }
        return (fds[0], fds[1])
    }

    /// Schreiben scheitert erst, wenn die Gegenseite wirklich zu ist; ein
    /// `shutdown(SHUT_WR)` drüben reicht dafür nicht.
    private static func peerIsClosed(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        return Darwin.write(fd, &byte, 1) < 0 && errno == EPIPE
    }

    private static func connect(port: Int) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GPTRouterTestError.setup("socket \(errno)") }
        setClientOptions(fd)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw GPTRouterTestError.setup("connect \(errno)")
        }
        return fd
    }

    /// Kein SIGPIPE und eine Frist: Ein Fehler lässt den Test scheitern,
    /// statt den Lauf abzubrechen oder hängen zu lassen.
    private static func setClientOptions(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw GPTRouterTestError.setup("write \(errno)") }
                offset += written
            }
        }
    }

    private static func readToEnd(_ fd: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}
