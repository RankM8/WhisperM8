import XCTest
@testable import WhisperM8

final class ScheduledTaskRejectionTests: XCTestCase {
    private let session = UUID()

    func testRetryRequiresAnUnambiguousLocalFirstTurnRejection() throws {
        let data = try Self.rejection(session)
        XCTAssertTrue(ScheduledTaskRejection.canRetry(exitCode: 1, data: data, session: session))
        // Die lokale CLI meldet auch bei einer Ablehnung verschachtelte Nullzähler.
        let counters = try Self.rejection(session, replacing: [
            "subagent_stats": ["spawned": 0, "requested": ["background": 0, "foreground": 0, "unset": 0], "by_type": [:]] as [String: Any],
            "safety_stops": [], "queued_turn_count": 0,
            "usage": ["input_tokens": 0, "output_tokens": 0, "cache_creation_input_tokens": 0,
                      "cache_read_input_tokens": 0, "server_tool_use": ["web_search_requests": 0, "web_fetch_requests": 0]] as [String: Any]
        ])
        XCTAssertTrue(ScheduledTaskRejection.canRetry(exitCode: 1, data: counters, session: session))
        XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 0, data: data, session: session))
        XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 1, data: data, session: UUID()))
        XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 1, data: data + data, session: session))
        for evidence in [["tool_calls": 1], ["subagent_stats": ["count":1]], ["queued_turn_count":1],
                         ["usage": ["input_tokens":0, "output_tokens":0, "cache_creation_input_tokens":0,
                                    "cache_read_input_tokens":0, "server_tool_use":["web_search_requests":1]]]] as [[String: Any]] {
            let changed = try Self.rejection(session, replacing: evidence)
            XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 1, data: changed, session: session))
        }
        for (key, value) in ["num_turns": 2, "is_error": false, "api_error_status": 429,
                             "result": "Failed to authenticate. API Error: 401 Invalid login",
                             "permission_denials": [["tool_name":"Read"]], "modelUsage": ["gpt-probe":[:]],
                             "usage": ["input_tokens": 0, "output_tokens": 1], "total_cost_usd": 1,
                             "terminal_reason": "completed", "type": "assistant", "api_error_type": "other"] as [String: Any] {
            let changed = try Self.rejection(session, replacing: [key:value])
            XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 1, data: changed, session: session), key)
            let missing = try Self.rejection(session, removing: key)
            XCTAssertFalse(ScheduledTaskRejection.canRetry(exitCode: 1, data: missing, session: session), key)
        }
    }

    func testFailureHistoryDoesNotShowAccessHeadersAndSeparatesRateLimits() throws {
        let secret = String(repeating: "ace0", count: 16)
        let raw = ClaudeGPTRouterToken.headerName + ": " + secret
        let rejected = try Self.rejection(session)
        let limited = try Self.rejection(session, replacing: ["api_error_status":429, "result":raw])
        let unknown = ScheduledTaskRunEvaluator.finished(exitCode: 1, result: nil, stderrTail: raw)
        let rate = ScheduledTaskRunEvaluator.finished(exitCode: 1, result: limited, stderrTail: raw)
        let local = ScheduledTaskRunEvaluator.finished(exitCode: 1, result: rejected, stderrTail: raw)
        XCTAssertNotEqual(local, rate)
        XCTAssertEqual(local, .failed(message: ScheduledTaskRouter.Failure.rejected.localizedDescription))
        for failure in [unknown, rate, local] {
            XCTAssertFalse(ScheduledTaskTexts.failureText(failure).contains(secret))
            XCTAssertFalse(ScheduledTaskTexts.failureText(failure).contains(ClaudeGPTRouterToken.headerName))
        }
        XCTAssertTrue(ScheduledTaskRunEvaluator.finished(exitCode: 0, result: Data("{}".utf8), stderrTail: nil).isFailure)
    }

    func testStreakSkipsMissedSlotsAndStopsAtSuccess() {
        func run(_ id: String, _ outcome: ScheduledTaskRunOutcome) -> ScheduledTaskRunSummary {
            .init(id: id, createdAt: Date(), sessionID: nil, outcome: outcome)
        }
        let failure = ScheduledTaskRunOutcome.failed(message: "Test")
        let runs = [run("d-retry",failure), run("d",failure), run("c",.notStarted(.missed, message:nil)),
                    run("b",failure), run("a",.succeeded(summary:nil)), run("old",failure)]
        XCTAssertEqual(ScheduledTaskOverview.failureStreak(in: runs), 2)
    }

    static func rejection(_ session: UUID, replacing: [String:Any] = [:], removing: String? = nil) throws -> Data {
        var result: [String: Any] = [
            "type": "result", "subtype": "success", "is_error": true, "terminal_reason": "api_error",
            "api_error_status": 401, "api_error_type": "authentication_error", "num_turns": 1,
            "session_id": session.uuidString.lowercased(), "total_cost_usd": 0, "permission_denials": [],
            "modelUsage": [:], "usage": ["input_tokens":0, "output_tokens":0, "cache_creation_input_tokens":0, "cache_read_input_tokens":0],
            "result": "Failed to authenticate. API Error: 401 \(ClaudeGPTRouterToken.rejectionMessage)"
        ]
        result.merge(replacing) { _, new in new }
        if let removing { result.removeValue(forKey: removing) }
        return try JSONSerialization.data(withJSONObject: result)
    }
}
