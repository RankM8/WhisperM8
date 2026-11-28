import XCTest
@testable import WhisperM8

/// Auflagen zu Paket 1 des Antigravity-Chats (WM8-142): Solange kein Status
/// eine offene Freigabe in agy meldet, nimmt der Chat keine Aufträge über die
/// CLI oder die Warteschlange an, ein Diktat schickt kein Enter, und der
/// kopflose Lauf erreicht agy in keiner Schreibweise.
final class AntigravityGuardsTests: XCTestCase {
    private static var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    private func session(_ provider: AgentProvider) -> AgentChatSession {
        AgentChatSession(provider: provider, projectID: UUID(), title: "T", status: .running)
    }

    // MARK: send, enqueue, Zustellung, resume

    func testDeliveryRefusalOnlyForAntigravity() {
        XCTAssertEqual(AgentControlRequestHandler.cliDeliveryRefusal(for: session(.antigravity)),
                       AgentControlRequestHandler.antigravityDeliveryUnsupported)
        XCTAssertNil(AgentControlRequestHandler.cliDeliveryRefusal(for: session(.claude)))
        XCTAssertNil(AgentControlRequestHandler.cliDeliveryRefusal(for: session(.codex)))
    }

    /// `send` prüft die Sperre, bevor `--force` überhaupt gelesen wird —
    /// `--force` kann sie also nicht übergehen.
    func testSendRefusesBeforeForceIsConsidered() throws {
        let send = try source("WhisperM8/Services/AgentChats/AgentControlRequestHandler+Send.swift")
        let refusal = try XCTUnwrap(send.range(of: "Self.cliDeliveryRefusal(for: session)"))
        let force = try XCTUnwrap(send.range(of: "request.params[\"force\"]"))
        let paste = try XCTUnwrap(send.range(of: "controller.sendPrompt("))
        XCTAssertLessThan(refusal.lowerBound, force.lowerBound)
        XCTAssertLessThan(refusal.lowerBound, paste.lowerBound)
    }

    func testEnqueueRefusesBeforeStoring() throws {
        let queue = try source("WhisperM8/Services/AgentChats/AgentControlRequestHandler+Queue.swift")
        let refusal = try XCTUnwrap(queue.range(of: "Self.cliDeliveryRefusal(for: target)"))
        let store = try XCTUnwrap(queue.range(of: "try store.enqueue("))
        XCTAssertLessThan(refusal.lowerBound, store.lowerBound)
    }

    /// Ein vorgemerkter Auftrag an einen Antigravity-Chat wird nie zugestellt,
    /// sondern als gescheitert abgeschlossen (sonst wartete er ewig).
    @MainActor
    func testQueueNeverDeliversToAntigravity() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentPromptQueueStore(fileURL: url)
        let chat = session(.antigravity)
        let delivery = AgentPromptQueueDelivery(store: store, settleDelay: 0,
                                                sessionLookup: { $0 == chat.id ? chat : nil })
        let queued = try store.enqueue(sessionID: chat.id, prompt: "Mach weiter", by: "whisperm8/Test")

        delivery.deliverNow(for: chat.id)

        let after = try XCTUnwrap(store.all().first { $0.id == queued.id })
        XCTAssertEqual(after.state, .failed)
        XCTAssertEqual(after.lastError, AgentControlRequestHandler.antigravityDeliveryUnsupported)
    }

    func testResumeWithPromptIsRefusedBeforeStart() throws {
        XCTAssertNotNil(AgentControlRequestHandler.resumeRefusal(for: session(.antigravity), withPrompt: true))
        XCTAssertNil(AgentControlRequestHandler.resumeRefusal(for: session(.antigravity), withPrompt: false))
        XCTAssertNil(AgentControlRequestHandler.resumeRefusal(for: session(.codex), withPrompt: true))
        // Die Ablehnung steht vor dem Setzen des Start-Merkers.
        let handler = try source("WhisperM8/Services/AgentChats/AgentControlRequestHandler.swift")
        let refusal = try XCTUnwrap(handler.range(of: "Self.resumeRefusal(for: session"))
        let launch = try XCTUnwrap(handler.range(of: "$0.shouldLaunchOnOpen = true"))
        XCTAssertLessThan(refusal.lowerBound, launch.lowerBound)
        // Die CLI meldet den Auftrag beim Fortsetzen an.
        let cli = try source("WhisperM8/CLI/ChatsResumeSubmitCommands.swift")
        XCTAssertTrue(cli.contains("resumeParams[\"withPrompt\"] = true"))
    }

    // MARK: Diktat

    func testDictationNeverSubmitsIntoAntigravity() {
        XCTAssertFalse(LiveDictationChatWriter.submits(requested: true, profile: .antigravityChat))
        XCTAssertFalse(LiveDictationChatWriter.submits(requested: false, profile: .antigravityChat))
        XCTAssertTrue(LiveDictationChatWriter.submits(requested: true, profile: .codexChat))
        XCTAssertTrue(LiveDictationChatWriter.submits(requested: true, profile: .claudeCodeChat))
    }

    // MARK: Kopfloser Lauf (Auflage C)

    private func filter(_ arguments: [String]) -> AntigravityLaunchArguments.Result {
        AntigravityLaunchArguments.filter(arguments)
    }

    func testHeadlessFlagIsRemovedWithItsValue() {
        XCTAssertEqual(filter(["-p", "fix bug", "--sandbox"]),
                       .init(kept: ["--sandbox"], removed: ["-p", "fix bug"]))
        XCTAssertEqual(filter(["--print", "fix bug"]).kept, [])
        XCTAssertEqual(filter(["--prompt", "fix bug"]).kept, [])
        XCTAssertEqual(filter(["-print", "fix bug"]).kept, [])
        XCTAssertEqual(filter(["-prompt", "fix bug"]).kept, [])
    }

    func testInlineValueForms() {
        for form in ["-p=fix", "--print=fix", "--prompt=fix", "-print=fix", "-prompt=fix", "--print=", "-p=", "--p=x"] {
            XCTAssertEqual(filter([form, "--sandbox"]), .init(kept: ["--sandbox"], removed: [form]), form)
        }
    }

    func testFlagWithoutValueKeepsTheNextOption() {
        XCTAssertEqual(filter(["-p", "--mode", "plan"]), .init(kept: ["--mode", "plan"], removed: ["-p"]))
        XCTAssertEqual(filter(["--print"]), .init(kept: [], removed: ["--print"]))
    }

    /// agy kennt keine Bündel (gemessen: `-hz` ist „not defined“). Ein
    /// unbekanntes `-plan`, `-approve` oder `-skip x` bleibt also stehen, und
    /// `-pfix1` ist für agy ein Startfehler, kein kopfloser Lauf.
    func testNoBundleGuessing() {
        for unknown in [["-plan"], ["-approve"], ["-skip", "x"], ["-pfix1"], ["-xp", "y"]] {
            XCTAssertEqual(filter(unknown), .init(kept: unknown, removed: []), unknown.joined(separator: " "))
        }
    }

    func testLegitimateArgumentsStay() {
        let keep = ["--mode", "plan", "-project", "q", "--project", "p", "--model", "m", "--print-timeout", "3s",
                    "--effort", "high", "--sandbox", "--add-dir", "/tmp", "--dangerously-skip-permissions"]
        XCTAssertEqual(filter(keep), .init(kept: keep, removed: []))
        // Nach `--` ist alles Wert, nichts Schalter.
        XCTAssertEqual(filter(["--", "-p"]).kept, ["--", "-p"])
    }

    /// Startauftrag, Konversation und Einstellungen setzt die App; aus den
    /// Zusatz-Argumenten fallen sie samt Wert weg (der Startauftrag der App gewinnt).
    func testAppManagedFlagsAreRemoved() {
        XCTAssertEqual(filter(["--prompt-interactive", "anderer Auftrag", "--sandbox"]),
                       .init(kept: ["--sandbox"], removed: ["--prompt-interactive", "anderer Auftrag"]))
        XCTAssertEqual(filter(["-i", "x", "-i=y", "-prompt-interactive=z"]).kept, [])
        XCTAssertEqual(filter(["--conversation", "abc", "-r", "def", "--resume=ghi"]).kept, [])
        XCTAssertEqual(filter(["-c", "--mode", "plan"]), .init(kept: ["--mode", "plan"], removed: ["-c"]))
        XCTAssertEqual(filter(["--continue", "frei"]), .init(kept: ["frei"], removed: ["--continue"]))
        XCTAssertEqual(filter(["--settings", "{\"statusLine\":{}}"]).kept, [])
    }

    func testAppStartTaskWinsOverExtraArguments() throws {
        let project = AgentProject(name: "Repo", path: FileManager.default.temporaryDirectory.path)
        var builder = AgentCommandBuilder(commandResolver: { "/x/\($0)" })
        builder.extraArgumentsResolver = { _ in ["--prompt-interactive", "aus den Einstellungen", "--sandbox"] }
        var chat = session(.antigravity).withProject(project)
        chat.initialPrompt = "Auftrag der App"
        let command = try builder.command(for: chat, project: project)
        XCTAssertEqual(command.arguments, ["--prompt-interactive", "Auftrag der App", "--sandbox"])
        XCTAssertEqual(
            AgentCLIArgumentsPreview.droppedArguments(binary: "agy",
                                                      extraArguments: "--prompt-interactive \"aus den Einstellungen\""),
            ["--prompt-interactive", "aus den Einstellungen"])
    }

    // MARK: Fehlende Tests aus der Nachprüfung

    func testLiveAdapterNeverSendsTextWithEnterToAgy() {
        XCTAssertFalse(LiveControllerTerminals.allowsText(submit: true, profile: .antigravityChat))
        XCTAssertTrue(LiveControllerTerminals.allowsText(submit: false, profile: .antigravityChat))
        XCTAssertTrue(LiveControllerTerminals.allowsText(submit: true, profile: .codexChat))
    }

    func testInterruptClearInputIsRefusedForAgy() throws {
        XCTAssertNotNil(AgentControlRequestHandler.interruptRefusal(for: session(.antigravity), clearInput: true))
        XCTAssertNil(AgentControlRequestHandler.interruptRefusal(for: session(.antigravity), clearInput: false))
        XCTAssertNil(AgentControlRequestHandler.interruptRefusal(for: session(.claude), clearInput: true))
        let handler = try source("WhisperM8/Services/AgentChats/AgentControlRequestHandler+Interrupt.swift")
        let refusal = try XCTUnwrap(handler.range(of: "Self.interruptRefusal(for: session"))
        let escape = try XCTUnwrap(handler.range(of: "controller.sendInterrupt()"))
        XCTAssertLessThan(refusal.lowerBound, escape.lowerBound)
    }

    func testBuilderAndPreviewShowTheSameCommand() throws {
        let project = AgentProject(name: "Repo", path: FileManager.default.temporaryDirectory.path)
        var builder = AgentCommandBuilder(commandResolver: { "/x/\($0)" })
        builder.extraArgumentsResolver = { _ in ["-p", "fix bug", "--sandbox"] }
        let command = try builder.command(for: session(.antigravity).withProject(project), project: project)
        XCTAssertEqual(command.arguments, ["--sandbox"])

        XCTAssertEqual(AgentCLIArgumentsPreview.preview(binary: "agy", extraArguments: "-p \"fix bug\" --sandbox"),
                       "agy --sandbox")
        XCTAssertEqual(AgentCLIArgumentsPreview.droppedArguments(binary: "agy", extraArguments: "-p \"fix bug\" --sandbox"),
                       ["-p", "fix bug"])
        // Claude und Codex zeigen weiter alles, was eingetragen ist.
        XCTAssertEqual(AgentCLIArgumentsPreview.preview(binary: "codex", extraArguments: "-p x"), "codex -p x")
        XCTAssertTrue(AgentCLIArgumentsPreview.droppedArguments(binary: "claude", extraArguments: "-p x").isEmpty)
    }
}

private extension AgentChatSession {
    func withProject(_ project: AgentProject) -> AgentChatSession {
        var copy = self
        copy.projectID = project.id
        copy.status = .pending
        return copy
    }
}
