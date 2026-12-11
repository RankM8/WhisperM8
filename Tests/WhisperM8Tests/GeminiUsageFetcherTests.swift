import XCTest
@testable import WhisperM8

final class GeminiUsageFetcherTests: XCTestCase {
    /// Erfundene Fenster und Werte im Format von `agy usage --json`.
    private let sample = """
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"window":"weekly","remaining_fraction":0.22,"reset_time":"2031-05-20T12:00:00Z"},
        {"window":"5h","remaining_fraction":0.65,"reset_time":"2031-05-18T14:15:00.250Z"}]},
      {"name":"Claude and GPT models","buckets":[
        {"window":"weekly","remaining_fraction":1},
        {"window":"5h","remaining_fraction":0}]}]}}}
    """

    func testGroupsWindowOrderAndFractionAreIndependent() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let usage = try XCTUnwrap(GeminiUsageFetcher.parse(Data(sample.utf8), fetchedAt: date))
        XCTAssertEqual(usage.groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
        XCTAssertEqual(usage.fetchedAt, date)
        let windows = usage.groups[0].orderedBuckets
        XCTAssertEqual(windows.map(\.window), ["5h", "weekly"])
        XCTAssertEqual(try XCTUnwrap(windows[0].usedPercent), 35, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(windows[1].usedPercent), 78, accuracy: 0.01)
        XCTAssertNotNil(windows[0].resetsAt)
        XCTAssertEqual(windows[1].resetsAt, ISO8601DateFormatter().date(from: "2031-05-20T12:00:00Z"))
        XCTAssertEqual(usage.groups[1].orderedBuckets.map(\.usedPercent), [100, 0])
        XCTAssertNil(usage.groups[1].orderedBuckets[1].resetsAt)
    }

    func testMissingOrInvalidFractionKeepsWindowAndResetButNotANumber() throws {
        let input = """
        {"status":"SUCCESS","command":{"data":{"groups":[{"name":"Demo","buckets":[
            {"window":"weekly","reset_time":"2031-05-20T12:00:00Z"},
            {"window":"5h","remaining_fraction":null}, {"window":"custom","remaining_fraction":false},
            {"window":"custom2","remaining_fraction":-1}, {"window":"custom3","remaining_fraction":1.2}]}]}}}
        """
        let usage = try XCTUnwrap(GeminiUsageFetcher.parse(Data(input.utf8), fetchedAt: Date()))
        let buckets = try XCTUnwrap(usage.groups.first?.orderedBuckets)
        XCTAssertEqual(buckets.count, 5)
        XCTAssertTrue(buckets.allSatisfy { $0.usedPercent == nil })
        XCTAssertNotNil(buckets[1].resetsAt)
        XCTAssertEqual(buckets[2].period, "custom")
    }

    func testMalformedOrEmptyResponseNeverClearsFailure() {
        for data in ["{}", "not json", #"{"command":{"data":{"groups":[]}}}"#,
                     sample.replacingOccurrences(of: "\"name\":\"usage\"", with: "\"status\":\"ERROR\"")] {
            XCTAssertNil(GeminiUsageFetcher.parse(Data(data.utf8), fetchedAt: Date()))
        }
    }

    func testOnlyReadOnlyCommandsWithOneCallEach() async throws {
        let runner = RecordingRunner(usage: sample)
        let result = await GeminiUsageFetcher(runner: runner, commandResolver: { _ in "/demo/agy" }).fetch()
        XCTAssertEqual(result.email, "demo@example.invalid")
        XCTAssertEqual(result.usage?.groups.count, 2)
        XCTAssertNil(result.problem)
        XCTAssertEqual(runner.arguments, [["login", "--status"], ["usage", "--json"]])
    }

    func testErrorStatusAtExitZeroWinsOverNumbers() async {
        let runner = RecordingRunner(usage: sample.replacingOccurrences(of: "SUCCESS", with: "ERROR"))
        let result = await GeminiUsageFetcher(runner: runner, commandResolver: { _ in "/demo/agy" }).fetch()
        XCTAssertEqual(result.problem, .failed)
        XCTAssertNil(result.usage)
    }

    func testLogoutInEitherResponseDropsNumbersAndAddress() async {
        let old = GeminiUsageState(email: "demo@example.invalid", usage: GeminiUsage(groups: [], fetchedAt: Date()))
        let signedOut = RecordingRunner(status: "Not signed in", usage: sample)
        let denied = RecordingRunner(usage: #"{"status":"ERROR","response":"Please sign in"}"#)
        let exitError = RecordingRunner(usage: "", exitCode: 1, stderr: "Not signed in")
        let loginRequired = RecordingRunner(usage: #"{"status":"LOGIN_REQUIRED"}"#)
        for runner in [signedOut, denied, exitError, loginRequired] {
            let result = await GeminiUsageFetcher(runner: runner, commandResolver: { _ in "/demo/agy" }).fetch()
            XCTAssertEqual(result.keepingLastUsage(from: old), GeminiUsageState(problem: .notSignedIn))
        }
        XCTAssertEqual(signedOut.arguments, [["login", "--status"]])
    }

    func testNoCLIAndChangedLoginCannotInheritNumbers() async {
        let runner = RecordingRunner(usage: sample)
        let missing = await GeminiUsageFetcher(runner: runner, commandResolver: { _ in nil }).fetch()
        XCTAssertEqual(missing.problem, .notInstalled)
        XCTAssertTrue(runner.arguments.isEmpty)
        let old = GeminiUsageState(email: "old@example.invalid", usage: GeminiUsage(groups: [], fetchedAt: Date()))
        XCTAssertNil(missing.keepingLastUsage(from: old).usage)
        let other = GeminiUsageState(email: "new@example.invalid", problem: .failed)
        XCTAssertEqual(other.keepingLastUsage(from: old), other)
        let unknown = GeminiUsageState(problem: .failed).keepingLastUsage(from: old)
        XCTAssertEqual(unknown.usage, old.usage)
        XCTAssertEqual(unknown.problem, .failed)
        XCTAssertFalse(unknown.isFresh(at: Date()))
    }

    @MainActor func testSharedRequestFreshReopenRefreshFailureAndLogout() async throws {
        let usage = try XCTUnwrap(GeminiUsageFetcher.parse(Data(sample.utf8), fetchedAt: Date()))
        let source = SequenceSource(usage: usage)
        let model = AccountUsageOverview(dependencies: .init(selection: {
            AccountUsageSnapshot(gemini: GeminiUsageState())
        }, context: { _ in .init(activeClaude: "main", activeGPT: "main") },
        claude: { _, _, _ in XCTFail("Kein Profil ausgewählt") }, codex: { _ in nil },
        gemini: { await source.next() }, limits: AccountLimitsStore()))
        async let a: Void = model.load(renewExpired: false)
        async let b: Void = model.load(renewExpired: false)
        _ = await (a, b)
        await model.load(renewExpired: false)
        let count = await source.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(model.snapshot.gemini?.usage, usage)
        XCTAssertFalse(try XCTUnwrap(model.snapshot.gemini).isFresh(at: usage.fetchedAt.addingTimeInterval(60)))
        await model.load(renewExpired: true)
        XCTAssertEqual(model.snapshot.gemini?.usage, usage)
        XCTAssertEqual(model.snapshot.gemini?.problem, .failed)
        await model.load(renewExpired: false)
        XCTAssertEqual(model.snapshot.gemini, GeminiUsageState(problem: .notSignedIn))
    }

    @MainActor func testDisablingAntigravityDiscardsEvenFreshGeminiAndStartsNoProcess() async {
        let source = SequenceSource(usage: GeminiUsage(groups: [], fetchedAt: Date()))
        var enabled = true
        let model = AccountUsageOverview(dependencies: .init(selection: {
            AccountUsageSnapshot(gemini: enabled ? GeminiUsageState() : nil)
        }, context: { _ in .init(activeClaude: "main", activeGPT: "main") },
        claude: { _, _, _ in }, codex: { _ in nil }, gemini: { await source.next() }, limits: AccountLimitsStore()))
        await model.load(renewExpired: false)
        XCTAssertNotNil(model.snapshot.gemini?.usage)
        enabled = false
        await model.load(renewExpired: false)
        XCTAssertNil(model.snapshot.gemini)
        await model.load(renewExpired: true)
        XCTAssertNil(model.snapshot.gemini)
        let count = await source.count
        XCTAssertEqual(count, 1)
    }

    private actor SequenceSource {
        var count = 0
        let usage: GeminiUsage
        init(usage: GeminiUsage) { self.usage = usage }
        func next() -> GeminiUsageState {
            count += 1
            switch count {
            case 1: return GeminiUsageState(email: "demo@example.invalid", usage: usage)
            case 2: return GeminiUsageState(problem: .failed)
            default: return GeminiUsageState(problem: .notSignedIn)
            }
        }
    }
}

private final class RecordingRunner: ProcessRunner {
    private let status: String
    private let result: ProcessRunResult
    private(set) var arguments: [[String]] = []

    init(status: String = "Signed in as demo@example.invalid (Google OAuth).", usage: String,
         exitCode: Int32 = 0, stderr: String = "") {
        self.status = status
        result = ProcessRunResult(exitCode: exitCode, stdout: usage, stderr: stderr)
    }

    func run(executable: String, arguments: [String], workingDirectory: String,
             environmentOverrides: [String: String], timeout: TimeInterval) async throws -> ProcessRunResult {
        XCTAssertEqual(executable, "/demo/agy")
        XCTAssertTrue(environmentOverrides.isEmpty)
        self.arguments.append(arguments)
        if arguments == ["login", "--status"] { return ProcessRunResult(exitCode: 0, stdout: status, stderr: "") }
        XCTAssertEqual(arguments, ["usage", "--json"])
        return result
    }
}
