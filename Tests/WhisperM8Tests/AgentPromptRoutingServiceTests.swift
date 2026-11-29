import XCTest
@testable import WhisperM8

@MainActor
final class AgentPromptRoutingServiceTests: XCTestCase {
    // MARK: - promptText (pure)

    func testReportPromptTextContainsAllSections() throws {
        let report = try XCTUnwrap(AgentReport.parse(lastMessage: """
        {"status":"partial","summary":"Fast fertig.","filesChanged":["a.swift"],
         "commits":[{"sha":"abc1234","message":"feat: x"}],
         "testsRun":{"command":"swift test","passed":false},
         "openQuestions":["Edge-Case Y?"]}
        """))
        let text = report.promptText(shortId: "a3f81c2e")
        XCTAssertTrue(text.contains("Subagent-Report a3f81c2e"))
        XCTAssertTrue(text.contains("partial"))
        XCTAssertTrue(text.contains("a.swift"))
        XCTAssertTrue(text.contains("abc1234"))
        XCTAssertTrue(text.contains("FAILED"))
        XCTAssertTrue(text.contains("Edge-Case Y?"))
    }

    // MARK: - route: Ziel-PTY läuft schon

    func testRouteInjectsImmediatelyWhenControllerIsRunning() {
        let sessionID = UUID()
        let controller = FakeTerminal(running: true, started: true)

        var focused: [UUID] = []
        var sent: [String] = []
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { focused.append($0) },
            sessionStarter: { _ in XCTFail("Start nicht nötig — PTY läuft") },
            textSender: { _, text in sent.append(text); return true },
            schedule: { _, _ in XCTFail("Kein Staging nötig") }
        )

        service.route(text: "der Report", toLocalSessionID: sessionID)

        XCTAssertEqual(focused, [sessionID])
        XCTAssertEqual(sent, ["der Report"])
    }

    // MARK: - route: Ziel nimmt gerade nichts an (agy, Auflage E)

    func testWithheldTextIsReportedImmediately() {
        let controller = FakeTerminal(running: true, started: true)
        var withheld = 0
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { _ in XCTFail("Bei Zurückhaltung bleibt die Ansicht stehen (Hinweis sichtbar)") },
            sessionStarter: { _ in },
            textSender: { _, _ in false },
            schedule: { _, _ in XCTFail("Kein Staging nötig") }
        )
        var reason: AgentPromptRoutingWithheld?
        service.route(text: "Bericht", toLocalSessionID: UUID(), onWithheld: { withheld += 1; reason = $0 })
        XCTAssertEqual(withheld, 1)
        XCTAssertEqual(reason, .notAccepted)
    }

    func testWithheldTextIsReportedAfterStaging() {
        let controller = FakeTerminal(running: false, started: false)
        var withheld = 0
        var accepted = 0
        var work: [@MainActor () -> Void] = []
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { _ in },
            sessionStarter: { _ in },
            textSender: { _, _ in accepted += 1; return false },
            schedule: { _, item in work.append(item) }
        )
        service.route(text: "Bericht", toLocalSessionID: UUID(), onWithheld: { _ in withheld += 1 })
        controller.isRunning = true
        controller.hasStarted = true
        while !work.isEmpty { work.removeFirst()() }
        XCTAssertEqual(accepted, 1)
        XCTAssertEqual(withheld, 1)
    }

    func testGivingUpIsReported() {
        let controller = FakeTerminal(running: false, started: false)
        var withheld = 0
        var work: [@MainActor () -> Void] = []
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { _ in },
            sessionStarter: { _ in },
            textSender: { _, _ in XCTFail("nie gestartet"); return true },
            schedule: { _, item in work.append(item) }
        )
        var reasons: [AgentPromptRoutingWithheld] = []
        service.route(text: "Bericht", toLocalSessionID: UUID(), maxAttempts: 2, onWithheld: {
            withheld += 1
            reasons.append($0)
        })
        while !work.isEmpty { work.removeFirst()() }
        XCTAssertEqual(withheld, 1, "der Bericht ginge sonst still verloren")
        // Gilt für jeden Chat-Typ (Claude, Codex, agy): eigener Grund, eigener Text.
        XCTAssertEqual(reasons, [.notStarted])
    }

    func testDeliveredTextIsNotReportedAsWithheld() {
        let controller = FakeTerminal(running: true, started: true)
        var withheld = 0
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { _ in },
            sessionStarter: { _ in },
            textSender: { _, _ in true },
            schedule: { _, _ in }
        )
        service.route(text: "Bericht", toLocalSessionID: UUID(), onWithheld: { _ in withheld += 1 })
        XCTAssertEqual(withheld, 0)
    }

    // MARK: - route: Kaltstart mit Staging

    func testRouteStagesSendUntilControllerStarts() {
        let sessionID = UUID()
        let controller = FakeTerminal(running: false, started: false)

        var started: [UUID] = []
        var sent: [String] = []
        // Synchroner Fake-Scheduler: führt geplante Arbeit sofort aus und
        // lässt den Controller nach 2 "Ticks" hochkommen.
        var tick = 0
        var scheduledWork: [@MainActor () -> Void] = []
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in controller },
            focusRequester: { _ in },
            sessionStarter: { started.append($0) },
            textSender: { _, text in sent.append(text); return true },
            schedule: { _, work in
                tick += 1
                if tick == 3 {
                    controller.isRunning = true
                    controller.hasStarted = true
                }
                scheduledWork.append(work)
            }
        )

        service.route(text: "später", toLocalSessionID: sessionID)
        // Geplante Arbeit sequenziell abspulen (max. Sicherheitsgrenze).
        var safety = 0
        while !scheduledWork.isEmpty, safety < 30 {
            let work = scheduledWork.removeFirst()
            work()
            safety += 1
        }

        XCTAssertEqual(started, [sessionID])
        XCTAssertEqual(sent, ["später"])
    }

    func testRouteGivesUpAfterMaxAttempts() {
        let sessionID = UUID()
        var sent: [String] = []
        var scheduledWork: [@MainActor () -> Void] = []
        let service = AgentPromptRoutingService(
            controllerResolver: { _ in nil }, // Controller kommt nie
            focusRequester: { _ in },
            sessionStarter: { _ in },
            textSender: { _, text in sent.append(text); return true },
            schedule: { _, work in scheduledWork.append(work) }
        )

        service.route(text: "verloren", toLocalSessionID: sessionID, maxAttempts: 3)
        var safety = 0
        while !scheduledWork.isEmpty, safety < 30 {
            scheduledWork.removeFirst()()
            safety += 1
        }

        XCTAssertTrue(sent.isEmpty)
        XCTAssertLessThanOrEqual(safety, 3)
    }

}

// MARK: - Fake

@MainActor
private final class FakeTerminal: PromptRoutableTerminal {
    var isRunning: Bool
    var hasStarted: Bool
    private(set) var sentTexts: [String] = []

    init(running: Bool, started: Bool) {
        self.isRunning = running
        self.hasStarted = started
    }

    func sendUserText(_ text: String) -> Bool {
        sentTexts.append(text)
        return true
    }
}
