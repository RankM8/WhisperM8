import Darwin
import Foundation
import XCTest
@testable import WhisperM8

final class ClaudeGPTStreamTests: XCTestCase {
    private let delta = "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"abc\"}}\n\n"
    private let stop = "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
    private let failure = "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"api_error\",\"message\":\"failed\"}}\n\n"
    private let end = Data("0\r\n\r\n".utf8)

    override func setUp() {
        super.setUp()
        let previous = ClaudeGPTModelAlias.catalogResolver
        addTeardownBlock { ClaudeGPTModelAlias.catalogResolver = previous }
        let astra = CodexCatalogModel(slug: "gpt-6.3-astra", displayName: "Astra", detail: nil,
                                      defaultEffort: "medium", efforts: [], priority: 1, maxContextWindow: 872_000)
        ClaudeGPTModelAlias.catalogResolver = {
            CodexModelCatalog(models: [astra] + CodexModelCatalog.fallback.models, fetchedAt: nil)
        }
    }

    private func exchange(_ chunks: [String], listener: ClaudeGPTMixRouter.ListenerKind = .network,
                          model: String = "gpt-6.3-astra", delay: TimeInterval = 0.01,
                          limits: GPTStreamLimits = .production, completion: LocalHTTPMockServer.Completion = .clean,
                          halfClose: Bool = false) throws -> Data {
        let mock = try LocalHTTPMockServer(status: 200, responseChunks: chunks.map { Data($0.utf8) },
                                           chunkDelay: delay, completion: completion)
        defer { mock.stop() }
        let url = URL(string: "http://127.0.0.1:\(mock.port)")!
        let router = ClaudeGPTMixRouter(codexProxyURL: url, anthropicURL: url, listenerKind: listener)
        router.streamLimits = limits
        try router.start(port: 0).get()
        defer { router.stop() }
        return try ClaudeGPTMixRouterTests.exchange(port: XCTUnwrap(router.listeningPort),
                                                     request: request(model: model), halfCloseAfterSend: halfClose)
    }

    private func request(model: String) -> Data {
        let body = #"{"model":"\#(model)","stream":true,"messages":[]}"#
        let request = "POST /v1/messages?beta=true HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        return Data(request.utf8)
    }

    func testActiveAstraStreamOutlivesOriginalResourceDeadline() throws {
        let raw = try exchange(Array(repeating: delta, count: 7) + [stop], delay: 0.2,
                               limits: GPTStreamLimits(idle: 1, total: 3))
        XCTAssertNotNil(raw.range(of: Data(stop.utf8)))
        XCTAssertTrue(raw.suffix(end.count) == end)
    }

    func testOnlySemanticProgressExtendsTheDeadline() {
        var watch = GPTStreamWatch(limits: .production, start: 0)
        for ignored in [": ping\n\n", "event: ping\ndata: {\"type\":\"ping\"}\n\n",
                        "data: {\"type\":\"message_start\"}\n\n", "data: broken\n\n",
                        delta.replacingOccurrences(of: "abc", with: ""),
                        delta.replacingOccurrences(of: "\"delta\":", with: "\"_ccp_synthetic\":true,\"delta\":")] {
            watch.ingest(Data(ignored.utf8), at: 580)
        }
        XCTAssertEqual(watch.expiration(at: 600), .idle)
        let event = delta.replacingOccurrences(of: "abc", with: "größer").replacingOccurrences(of: "\n", with: "\r\n")
        for byte in event.utf8 { watch.ingest(Data([byte]), at: 590) }
        XCTAssertEqual(watch.outputBytes, "größer".utf8.count)
        XCTAssertEqual(watch.deltas, 1)
        XCTAssertNil(watch.expiration(at: 610))
        XCTAssertEqual(watch.expiration(at: 1_190), .idle)
        watch.ingest(Data(delta.utf8), at: 1_180)
        XCTAssertEqual(watch.firstProgress, 590)
        XCTAssertEqual(watch.expiration(at: 1_200), .total)
        watch.ingest(Data(stop.utf8), at: 1_201)
        XCTAssertEqual(watch.eof, .total)
    }

    func testMultilineToolAndThinkingDeltasButNotCommentsOrOversizedFrames() {
        var watch = GPTStreamWatch(limits: .production, start: 0)
        let huge = delta.replacingOccurrences(of: "abc", with: String(repeating: "a", count: 70_000))
        let tool = "data: {\"type\":\"content_block_delta\",\ndata: \"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{}\"}}\n\n"
        let thinking = "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"x\"}}\r\r"
        watch.ingest(Data((huge + tool + thinking + ": message_stop\n\n").utf8), at: 500)
        XCTAssertEqual(watch.deltas, 2)
        XCTAssertEqual(watch.outputBytes, 0)
        XCTAssertEqual(watch.eof, .incomplete)
        watch.ingest(Data(stop.utf8), at: 620)
        XCTAssertEqual(watch.eof, .completed)
    }

    func testOutputLimitAndOverflowAreNotNormalCompletion() {
        for (reason, outcome) in [("max_tokens", GPTStreamWatch.Outcome.outputLimit),
                                  ("model_context_window_exceeded", .contextLimit)] {
            var watch = GPTStreamWatch(limits: .production, start: 0)
            let event = "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"\(reason)\"}}\n\n"
            watch.ingest(Data((delta + event + stop).utf8), at: 10)
            XCTAssertEqual(watch.eof, outcome)
        }
    }

    func testPingOnlyAfterTextAndEndlessActiveStreamAreBounded() throws {
        let limits = GPTStreamLimits(idle: 0.6, total: 1.3)
        let ping = ": keepalive\n\n"
        for chunk in [ping, delta] {
            let raw = try exchange([delta] + Array(repeating: chunk, count: 12) + [stop], delay: 0.15, limits: limits)
            XCTAssertTrue(raw.starts(with: "HTTP/1.1 200".utf8))
            XCTAssertNil(raw.range(of: Data(stop.utf8)))
            XCTAssertFalse(raw.suffix(end.count) == end)
            let count = String(decoding: raw, as: UTF8.self).components(separatedBy: chunk).count - 1
            if chunk == ping { XCTAssertLessThan(count, 7) } else { XCTAssertGreaterThan(count, 5) }
        }
    }

    func testTimeoutWhileProbingReturnsOneErrorInsteadOf200() throws {
        let raw = try exchange(Array(repeating: ": keepalive\n\n", count: 8), delay: 0.1,
                               limits: GPTStreamLimits(idle: 0.4, total: 1))
        XCTAssertTrue(raw.starts(with: "HTTP/1.1 502".utf8))
        XCTAssertEqual(String(decoding: raw, as: UTF8.self).components(separatedBy: "HTTP/1.1 ").count, 2)
    }

    func testNormalGPTAndNativeRequestOnSameRoutingCode() throws {
        let gpt = try exchange([delta, stop], model: "gpt-5.6-sol")
        XCTAssertNotNil(gpt.range(of: Data(delta.utf8)))
        XCTAssertTrue(gpt.suffix(end.count) == end)
        let native = try exchange([delta], model: "claude-fable-5", delay: 0.2,
                                  limits: GPTStreamLimits(idle: 0.05, total: 0.1))
        XCTAssertTrue(native.suffix(end.count) == end)
    }

    func testStreamSwitchIsTopLevelOnlyAndDoesNotRewriteHistory() {
        let nested = #"{"model":"gpt-6.3-astra","messages":[{"stream":true,"content":"/compact"}]}"#
        for (body, expected) in [(nested, false), (nested.dropLast() + ",\"stream\" : true}", true),
                                 (#"{"stream":false,"model":"gpt-6.3-astra"}"#, false)] {
            let bytes = Data(body.utf8)
            let before = ClaudeGPTMixRouter.bodyParseCounter.count
            let prepared = ClaudeGPTMixRouter.prepareRequestBody(bytes)
            XCTAssertEqual(prepared.stream, expected)
            XCTAssertEqual(prepared.body, bytes)
            XCTAssertEqual(ClaudeGPTMixRouter.bodyParseCounter.count, before)
        }
    }

    func testClientResetCancelsSilentStreamButWriteHalfCloseStillReadsResponse() throws {
        typealias Sockets = ClaudeGPTRouterLargeRequestTests
        for listener in [ClaudeGPTMixRouter.ListenerKind.network, .bsdSockets] {
            let response = try exchange([delta, stop], listener: listener, halfClose: true)
            XCTAssertTrue(response.suffix(end.count) == end)

            let mock = try LocalHTTPMockServer(status: 200, responseChunks: [Data(delta.utf8)], firstChunkDelay: 10)
            defer { mock.stop() }
            let url = URL(string: "http://127.0.0.1:\(mock.port)")!
            let router = ClaudeGPTMixRouter(codexProxyURL: url, anthropicURL: url, listenerKind: listener)
            try router.start(port: 0).get()
            defer { router.stop() }
            let fd = try Sockets.connect(port: XCTUnwrap(router.listeningPort))
            do {
                defer { close(fd) }
                var reset = linger(l_onoff: 1, l_linger: 0)
                XCTAssertEqual(setsockopt(fd, SOL_SOCKET, SO_LINGER, &reset, socklen_t(MemoryLayout<linger>.size)), 0)
                try Sockets.writeAll(request(model: "gpt-6.3-astra"), to: fd)
                let received = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in mock.lastRequest != nil }, object: nil)
                wait(for: [received], timeout: 3)
                XCTAssertEqual(router.activeConnectionCount, 1)
            }
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in router.activeConnectionCount == 0 }, object: nil)
            wait(for: [closed], timeout: 3)
        }
    }

    func testRealOverflowOnlyRewritesBeforeSemanticOutput() throws {
        let overflow = failure.replacingOccurrences(of: "failed", with: "Prompt is too long")
        let early = try exchange([overflow])
        XCTAssertTrue(early.starts(with: "HTTP/1.1 400".utf8))
        let splitCRLF = try exchange([String(overflow.dropLast()) + "\r", "\n"])
        XCTAssertTrue(splitCRLF.starts(with: "HTTP/1.1 400".utf8))
        let late = try exchange([delta, overflow])
        XCTAssertTrue(late.starts(with: "HTTP/1.1 200".utf8))
        XCTAssertNotNil(late.range(of: Data(overflow.utf8)))
        XCTAssertFalse(late.suffix(end.count) == end)
    }

    func testTransportFailureEvenAfterStopDoesNotComplete() throws {
        let raw = try exchange([delta, stop], completion: .malformedChunk)
        XCTAssertNotNil(raw.range(of: Data(stop.utf8)))
        XCTAssertFalse(raw.suffix(end.count) == end)
    }

    func testLateSSEErrorAndMissingStopNeverGetSuccessTerminator() throws {
        for listener in [ClaudeGPTMixRouter.ListenerKind.network, .bsdSockets] {
            for chunks in [[delta], [delta, failure]] {
                let raw = try exchange(chunks, listener: listener)
                XCTAssertTrue(raw.starts(with: "HTTP/1.1 200".utf8))
                XCTAssertNotNil(raw.range(of: Data(chunks.last!.utf8)))
                XCTAssertFalse(raw.suffix(end.count) == end, "\(listener), \(chunks.count) Blöcke")
            }
        }
    }
}
