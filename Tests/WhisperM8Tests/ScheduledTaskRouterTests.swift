import XCTest
@testable import WhisperM8

final class ScheduledTaskRouterTests: XCTestCase {
    private var root: URL!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private let foreign = ["ANTHROPIC_BASE_URL": "https://example.invalid", "ANTHROPIC_CUSTOM_HEADERS": "Test: fremd",
                           "ANTHROPIC_MODEL": "gpt-fremd", "CLAUDE_CONFIG_DIR": "/fremd", "CCP_CONFIG_DIR": "/fremd"]

    override func setUpWithError() throws {
        let previous = ClaudeGPTModelAlias.catalogResolver
        addTeardownBlock { ClaudeGPTModelAlias.catalogResolver = previous }
        ClaudeGPTModelAlias.catalogResolver = { .fallback }
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func environment() -> ScheduledTaskScheduler.Environment {
        let date = now
        let base = foreign
        return .init(store: ScheduledTaskStore(root: root), now: { date }, calendar: { Calendar.current }, isEnabled: { true },
                     claudePath: { "/fake" }, accountEnvironment: { $0 == "main" ? [:] : ["CLAUDE_CONFIG_DIR": "/profil"] },
                     baseEnvironment: { base }, authStatus: { _, _, _ in .init(loggedIn: true) },
                     supportsNativeName: { false }, directoryExists: { _ in true }, spawn: { _ in 999_999 },
                     processStartTime: { _ in date }, isProcessAlive: { _, _ in false }, watchExit: { _, _ in })
    }

    private func draft(_ account: String = "main") -> ScheduledTaskDraft {
        .init(name: "Probe", prompt: "Test", directory: root.path, account: account,
              schedule: .init(kind: .daily, times: [ScheduledTaskClockTime(hour: 8, minute: 0)!]))
    }

    func testDisabledRouterDoesNotInheritForeignEndpointOrProfile() async throws {
        var env = environment()
        env.spawn = { plan in
            for key in self.foreign.keys { XCTAssertNil(plan.environment[key], key) }
            return 999_999
        }
        let scheduler = ScheduledTaskScheduler(environment: env)
        let task = try await scheduler.add(draft())
        let record = try await scheduler.runNow(id: task.id)
        XCTAssertNotNil(record.pid)
    }

    private func router(token: @escaping () -> String?, profile: String? = nil) -> ScheduledTaskRouter {
        var builder = AgentCommandBuilder()
        builder.gptBackendEnabledResolver = { true }
        builder.gptRouterPortResolver = { 19002 }
        builder.gptRouterTokenResolver = token
        builder.gptProfileHeaderResolver = { $0 ?? "main" }
        builder.gptFastModeEnabledResolver = { false }
        builder.gptContextWindowResolver = { 200_000 }
        builder.gptPickerModelResolver = { "" }
        builder.gptSubagentModelResolver = { "" }
        return ScheduledTaskRouter(builder: builder, activeProfile: { profile }, requiresToken: { true }, ensureReady: { _ in true })
    }

    func testLocalProgramReceivesFreshRouterAccessOnlyInEnvironment() async throws {
        let tool = root.appendingPathComponent("probe")
        try #"""
        #!/bin/sh
        test "$ANTHROPIC_BASE_URL" = http://127.0.0.1:19002 || exit 11
        case "$ANTHROPIC_CUSTOM_HEADERS" in
          "X-WhisperM8-GPT-Profile: Test"*"X-WhisperM8-Router-Token: "*) ;;
          *) exit 12 ;;
        esac
        case "$*" in *"X-WhisperM8"*|*"--model"*) exit 13;; esac
        printf '%s\n' "$ANTHROPIC_CUSTOM_HEADERS" >&2
        printf '{"type":"result","is_error":false,"result":"%s"}' "${ANTHROPIC_CUSTOM_HEADERS##* }"
        if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then exit 7; fi
        """#.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        var env = environment()
        var token = String(repeating: "a", count: 64)
        env.claudePath = { tool.path }
        env.router = router(token: { token }, profile: "Test")
        var checked = 0
        env.router?.ensureReady = { profile in
            XCTAssertEqual(profile, "Test")
            checked += 1
            token = String(repeating: checked == 1 ? "b" : "c", count: 64)
            return true
        }
        env.spawn = { plan in
            XCTAssertTrue(plan.environment["ANTHROPIC_CUSTOM_HEADERS"]?.hasSuffix(token) == true)
            XCTAssertEqual(plan.environment["CLAUDE_CONFIG_DIR"], checked == 1 ? nil : "/profil")
            XCTAssertFalse(plan.shellArguments.joined().contains(token))
            return try ScheduledTaskLauncher.spawnDetached(plan)
        }
        let scheduler = ScheduledTaskScheduler(environment: env)
        for account in ["main", "Beispiel"] {
            var spec = draft(account)
            spec.name = account
            let task = try await scheduler.add(spec)
            let record = try await scheduler.runNow(id: task.id)
            let pid = try XCTUnwrap(record.pid)
            var status: Int32 = 0
            XCTAssertEqual(waitpid(pid, &status, 0), pid)
            let expected: Int32 = account == "main" ? 0 : 7
            XCTAssertEqual(status, expected << 8)
            let files = try XCTUnwrap(env.store.latestStartedRun(for: task.id))
            XCTAssertEqual(files.exit?.code, expected)
            let result = try XCTUnwrap(files.result.flatMap(ScheduledTaskRunEvaluator.parseResult))
            XCTAssertEqual(result.text, "[redacted]")
            XCTAssertTrue(files.stderrTail?.contains("[redacted]") == true)
            for path in ["run.json", "result.json", "stderr.log"] {
                XCTAssertFalse(try String(contentsOf: files.directory.appendingPathComponent(path)).contains(token))
            }
        }
        XCTAssertEqual(checked, 2)
    }

    func testDueTasksReservedBeforeAwaitAndPauseCancelsQueuedLaunch() async throws {
        var env = environment()
        var time = ScheduledTaskCalendarTests.date("2026-11-16 12:00")
        env.now = { time }
        env.calendar = { ScheduledTaskCalendarTests.calendar }
        var scheduler: ScheduledTaskScheduler!
        var other: UUID!
        var checked = false
        var starts = 0
        env.authStatus = { _, base, _ in
            XCTAssertNil(base["ANTHROPIC_CUSTOM_HEADERS"])
            XCTAssertNil(base["ANTHROPIC_BASE_URL"])
            if !checked {
                checked = true
                do {
                    _ = try await scheduler.runNow(id: other)
                    XCTFail("Doppelstart")
                } catch ScheduledTaskScheduler.SchedulerError.conflict { }
                catch { XCTFail("Unerwarteter Fehler: \(error)") }
                _ = try? await scheduler.setPaused(id: other, paused: true)
            }
            return .init(loggedIn: true)
        }
        env.spawn = { _ in starts += 1; return 999_999 }
        scheduler = ScheduledTaskScheduler(environment: env)
        defer { scheduler = nil }
        _ = try await scheduler.add(draft())
        var second = draft()
        second.name = "Weitere Probe"
        other = try await scheduler.add(second).id
        time = ScheduledTaskCalendarTests.date("2026-11-17 08:01")
        await scheduler.evaluate(reason: "probe")
        XCTAssertTrue(checked)
        XCTAssertEqual(starts, 1)
    }

    func testUnreadyRouterAndMissingKeyBlockLaunch() async throws {
        for ready in [true, false] {
            var env = environment()
            env.router = router(token: { ready ? nil : String(repeating: "b", count: 64) })
            env.router?.ensureReady = { _ in ready }
            env.prepareRunConfig = { _, _ in .init(settingsFile: "/probe", usesGPT: true) }
            env.spawn = { _ in XCTFail("Ungeprüfter Start"); return 999_999 }
            let scheduler = ScheduledTaskScheduler(environment: env)
            var spec = draft()
            spec.name = String(ready)
            let task = try await scheduler.add(spec)
            let record = try await scheduler.runNow(id: task.id)
            XCTAssertEqual(record.notStarted, .launchFailed)
        }
    }

    func testUnambiguousRejectionRetriesOnceAfterRotationAndNotifiesOnlyOnFinalFailure() async throws {
        try await exerciseRetry(alreadyWorked: false)
    }

    func testNoRetryAfterWork() async throws {
        try await exerciseRetry(alreadyWorked: true)
    }

    func testSuccessfulSecondAttemptSuppressesFailureNotice() async throws {
        try await exerciseRetry(alreadyWorked: false, recovers: true)
    }

    func testBashGrantSuppressesRetry() async throws {
        try await exerciseRetry(alreadyWorked: false, unsafeTool: "Bash(date:*)")
    }

    func testSkillCommandSuppressesRetry() async throws {
        try await exerciseRetry(alreadyWorked: false, unsafeTool: "Skill")
    }

    private func exerciseRetry(alreadyWorked: Bool, recovers: Bool = false, unsafeTool: String? = nil) async throws {
        let shouldRetry = !alreadyWorked && unsafeTool == nil
        var env = environment()
        var time = ScheduledTaskCalendarTests.date("2026-11-16 12:00")
        env.now = { time }
        env.calendar = { ScheduledTaskCalendarTests.calendar }
        let firstExit = expectation(description: "Erster Versuch")
        let retryExit = expectation(description: "Zweiter Versuch")
        retryExit.isInverted = !shouldRetry
        let notice = expectation(description: "Nur abschließender Fehler")
        notice.isInverted = recovers
        var callbacks: [@Sendable () -> Void] = []
        var headers: [String] = []
        var token = String(repeating: "a", count: 64)
        env.router = router(token: { token })
        env.spawn = { plan in
            headers.append(plan.environment["ANTHROPIC_CUSTOM_HEADERS"] ?? "")
            let idIndex = try XCTUnwrap(plan.claudeArguments.firstIndex(of: "--session-id"))
            let session = try XCTUnwrap(UUID(uuidString: plan.claudeArguments[idIndex + 1]))
            let succeeds = recovers && headers.count == 2
            let data = succeeds ? Data(#"{"type":"result","is_error":false,"result":"OK"}"#.utf8)
                : try ScheduledTaskRejectionTests.rejection(session, replacing: alreadyWorked ? ["num_turns": 2] : [:])
            try data.write(to: plan.runDirectory.appendingPathComponent("result.json"))
            try "\(succeeds ? 0 : 1) 1794900000".write(to: plan.runDirectory.appendingPathComponent("exit"), atomically: true, encoding: .utf8)
            return 990_000 + Int32(headers.count)
        }
        env.watchExit = { _, callback in
            callbacks.append(callback)
            if callbacks.count == 1 { firstExit.fulfill() } else { retryExit.fulfill() }
        }
        env.notifyFailure = { failure in
            XCTAssertTrue(failure.outcome.isFailure)
            XCTAssertFalse(failure.body.contains(token))
            notice.fulfill()
        }
        let scheduler = ScheduledTaskScheduler(environment: env)
        var spec = draft()
        if let unsafeTool { spec.extraTools = [unsafeTool] }
        if unsafeTool == "Skill" { spec.prompt = "/probe" }
        let task = try await scheduler.add(spec)
        time = ScheduledTaskCalendarTests.date("2026-11-17 08:01")
        await scheduler.evaluate(reason: "probe")
        await fulfillment(of: [firstExit], timeout: 2)
        token = String(repeating: "b", count: 64)
        let first = try XCTUnwrap(callbacks.first)
        first()
        first()
        await fulfillment(of: [retryExit], timeout: shouldRetry ? 2 : 0.1)
        if shouldRetry {
            XCTAssertEqual(callbacks.count, 2)
            XCTAssertTrue(headers.last?.hasSuffix(token) == true)
            XCTAssertTrue(headers.last?.contains("X-WhisperM8-GPT-Profile: main") == true)
            callbacks.last?()
        }
        await fulfillment(of: [notice], timeout: recovers ? 0.15 : 2)
        await scheduler.evaluate(reason: "wake")
        let runs = env.store.recentRuns(for: task.id, limit: 5)
        XCTAssertEqual(runs.count, shouldRetry ? 2 : 1)
        XCTAssertEqual(Set(runs.compactMap(\.record.slot)).count, 1)
        XCTAssertEqual(Set(runs.compactMap(\.record.sessionID)).count, runs.count)
        let overview = ScheduledTaskOverviewLoader.load(store: env.store, now: time, calendar: env.calendar(), isProcessAlive: env.isProcessAlive)
        XCTAssertEqual(overview.overviews.first?.failureStreak, recovers ? 0 : 1)
        XCTAssertEqual(overview.overviews.first?.state, recovers ? .succeeded : .failed)
    }

    func testDisabledBackendRejectsGPTDefaultWithoutLaunching() async throws {
        var env = environment()
        env.router = router(token: { XCTFail("Kein Schlüssel bei deaktiviertem Backend"); return nil })
        env.router?.builder.gptBackendEnabledResolver = { false }
        let source = root.appendingPathComponent("profil")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try #"{"model":"gpt-probe"}"#.write(to: source.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        env.prepareRunConfig = { task, run in
            try ScheduledTaskRunConfigBuilder.prepare(task: task, sources: .init(configDirectory: source, claudeJSON: source.appendingPathComponent("fake.json")), runDirectory: run)
        }
        env.spawn = { _ in XCTFail("Kein direkter Versand ohne Router"); return 999_999 }
        let scheduler = ScheduledTaskScheduler(environment: env)
        let task = try await scheduler.add(draft())
        let record = try await scheduler.runNow(id: task.id)
        XCTAssertEqual(record.notStarted, .launchFailed)
        XCTAssertEqual(record.message, ScheduledTaskRouter.Failure.disabled.localizedDescription)
    }

    func testNativeModelDoesNotNeedAnAvailableRouter() async throws {
        for loggedIn in [true, false] {
            var env = environment()
            env.router = router(token: { nil }, profile: "Beispiel")
            env.router?.builder.gptProfileHeaderResolver = { loggedIn ? $0 : "main" }
            env.router?.ensureReady = { _ in false }
            env.spawn = { plan in
                XCTAssertNil(plan.environment["ANTHROPIC_BASE_URL"])
                XCTAssertNil(plan.environment["ANTHROPIC_CUSTOM_HEADERS"])
                return 999_999
            }
            let scheduler = ScheduledTaskScheduler(environment: env)
            var spec = draft()
            spec.name = String(loggedIn)
            let task = try await scheduler.add(spec)
            let record = try await scheduler.runNow(id: task.id)
            XCTAssertNotNil(record.pid)
        }
    }

    func testSignedOutGPTAccountNeverFallsBackWithGPTModelOrSubagent() async throws {
        for usesGPT in [true, false] {
            var env = environment()
            env.router = router(token: { nil }, profile: "Beispiel")
            env.router?.builder.gptSubagentModelResolver = { usesGPT ? "" : "gpt-probe" }
            env.router?.ensureReady = { _ in throw ScheduledTaskRouter.Failure.signedOut }
            env.prepareRunConfig = { _, _ in .init(settingsFile: "/probe", usesGPT: usesGPT) }
            env.spawn = { _ in XCTFail("Start ohne GPT-Zugang"); return 999_999 }
            var spec = draft()
            spec.name = String(usesGPT)
            let scheduler = ScheduledTaskScheduler(environment: env)
            let task = try await scheduler.add(spec)
            let record = try await scheduler.runNow(id: task.id)
            XCTAssertEqual(record.message, ScheduledTaskRouter.Failure.signedOut.localizedDescription)
        }
    }

    func testInheritedRouterWithoutHeadersIsNeverReused() async throws {
        for enabled in [false, true] {
            for gpt in [false, true] {
                var env = environment()
                let stale = ["ANTHROPIC_BASE_URL":"http://127.0.0.1:19002", "ANTHROPIC_MODEL":"gpt-fremd",
                             "ANTHROPIC_API_KEY":"demo", "CLAUDE_CODE_SESSION_ID":"other", "CLAUDECODE":"1",
                             "WHISPERM8_SESSION_ID":"other", "ANTHROPIC_CUSTOM_MODEL_OPTION":"gpt-fremd"]
                env.baseEnvironment = { stale }
                env.router = router(token: { String(repeating: "d", count: 64) })
                env.router?.builder.gptBackendEnabledResolver = { enabled }
                env.router?.ensureReady = { _ in gpt }
                env.prepareRunConfig = { _, _ in .init(settingsFile: "/probe", usesGPT: gpt) }
                env.authStatus = { _, base, _ in
                    for key in stale.keys { XCTAssertTrue(base[key] == nil, key) }
                    return .init(loggedIn: true)
                }
                env.spawn = { plan in
                    for (key, value) in stale where key != "ANTHROPIC_BASE_URL" { XCTAssertTrue(plan.environment[key] != value, key) }
                    XCTAssertEqual(plan.environment["ANTHROPIC_BASE_URL"] != nil, enabled && gpt)
                    XCTAssertEqual(plan.environment["ANTHROPIC_CUSTOM_HEADERS"] != nil, enabled && gpt)
                    return 999_999
                }
                let scheduler = ScheduledTaskScheduler(environment: env)
                var spec = draft()
                spec.name = "Probe \(enabled) \(gpt)"
                let task = try await scheduler.add(spec)
                let record = try await scheduler.runNow(id: task.id)
                XCTAssertEqual(record.pid != nil, enabled || !gpt)
            }
        }
    }

    func testDisabledBackendKeepsDirectCredentialsAndModel() async throws {
        var env = environment()
        env.router = router(token: { nil })
        env.router?.builder.gptBackendEnabledResolver = { false }
        env.baseEnvironment = { ["ANTHROPIC_API_KEY":"demo", "ANTHROPIC_MODEL":"claude-probe", "ANTHROPIC_CUSTOM_HEADERS":"stale"] }
        env.spawn = { plan in
            XCTAssertTrue(plan.environment["ANTHROPIC_API_KEY"] == "demo")
            XCTAssertEqual(plan.environment["ANTHROPIC_MODEL"], "claude-probe")
            XCTAssertNil(plan.environment["ANTHROPIC_CUSTOM_HEADERS"])
            return 999_999
        }
        let scheduler = ScheduledTaskScheduler(environment: env)
        let task = try await scheduler.add(draft())
        let record = try await scheduler.runNow(id: task.id)
        XCTAssertNotNil(record.pid)
    }

    func testManualStartSurvivesScheduledSlotDuringLogin() async throws {
        var env = environment()
        var time = ScheduledTaskCalendarTests.date("2026-11-17 07:59")
        env.now = { time }
        env.calendar = { ScheduledTaskCalendarTests.calendar }
        var scheduler: ScheduledTaskScheduler!
        env.authStatus = { _, _, _ in
            time = ScheduledTaskCalendarTests.date("2026-11-17 08:00")
            await scheduler.evaluate(reason: "timer")
            return .init(loggedIn: true)
        }
        scheduler = ScheduledTaskScheduler(environment: env)
        defer { scheduler = nil }
        let task = try await scheduler.add(draft())
        let record = try await scheduler.runNow(id: task.id)
        XCTAssertNotNil(record.pid)
        XCTAssertEqual(try env.store.load().tasks.first?.lastSlot, time)
        XCTAssertEqual(env.store.recentRuns(for: task.id, limit: 5).compactMap(\.record.pid).count, 1)
    }

    func testFilterEndsEvenWhenGrandchildHoldsBothPipes() throws {
        let token = String(repeating: "c", count: 64)
        let plan = ScheduledTaskLauncher.SpawnPlan(claudePath: "/bin/sh", claudeArguments: ["-c", #"""
            /bin/sleep 4 &
            printf '%s' "$ANTHROPIC_CUSTOM_HEADERS"
            printf '%s' "$ANTHROPIC_CUSTOM_HEADERS" >&2
            exit 7
            """#], environment: ["ANTHROPIC_CUSTOM_HEADERS":ClaudeGPTRouterToken.headerName + ": " + token],
            workingDirectory: root.path, runDirectory: root)
        let started = Date()
        let pid = try ScheduledTaskLauncher.spawnDetached(plan)
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, 0), pid)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(status, 7 << 8)
        for path in [plan.stdoutFile, plan.stderrFile] {
            let text = try String(contentsOfFile: path)
            XCTAssertFalse(text.contains(token))
            XCTAssertTrue(text.contains("[redacted]"))
        }
    }

    func testMissingFileKeepsExistingClientsAuthorized() throws {
        let url = root.appendingPathComponent("probe")
        let app = ClaudeGPTRouterToken(fileURL: url)
        let service = ClaudeGPTRouterToken(fileURL: url)
        let original = try XCTUnwrap(app.current())
        XCTAssertTrue(service.existing() == original)
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(service.existing() == original)
        XCTAssertTrue(app.current(refresh: true) == original)
        XCTAssertTrue(try String(contentsOf: url) == original)
        try Data().write(to: url)
        XCTAssertTrue(service.existing() == original)
    }

    func testReportPreservesContextAndRateLimitTime() throws {
        let token = String(repeating: "f", count: 64)
        let safe = ScheduledTaskRunEvaluator.safeText("Anfang \(ClaudeGPTRouterToken.headerName): \(token) Ende")
        XCTAssertTrue(safe.contains("Anfang") && safe.contains("Ende"))
        XCTAssertFalse(safe.contains(token))
        let data = try ScheduledTaskRejectionTests.rejection(UUID(), replacing: ["api_error_status":429, "result":"Limit reached, resets at 17:43 (Europe/Berlin)"])
        let outcome = ScheduledTaskRunEvaluator.finished(exitCode: 1, result: data, stderrTail: nil)
        XCTAssertTrue(ScheduledTaskTexts.failureText(outcome).contains("17:43"))
    }

    func testRestartAndRotatedFileUseNewKey() throws {
        let url = root.appendingPathComponent("probe")
        let app = ClaudeGPTRouterToken(fileURL: url)
        let service = ClaudeGPTRouterToken(fileURL: url)
        let initial = try XCTUnwrap(app.current(refresh: true))
        XCTAssertTrue(service.existing() == initial)
        XCTAssertTrue(ClaudeGPTRouterToken(fileURL: url).current(refresh: true) == initial)
        let replacement = String(repeating: "f", count: 64)
        try replacement.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(app.current(refresh: true) == replacement)
        XCTAssertTrue(service.existing() == replacement)
    }

    func testSettingsKeepProfileModelButCannotOverrideRouting() throws {
        let settings = ScheduledTaskRunConfigBuilder.sanitizedSettings(["model": "gpt-probe", "env": foreign.merging(["LANG":"de_DE"]) { a, _ in a }])
        XCTAssertEqual(settings["model"] as? String, "gpt-probe")
        XCTAssertEqual(settings["env"] as? [String:String], ["LANG":"de_DE"])
    }
}
