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

    // MARK: send, enqueue, Zustellung (Paket 3: nur bei sicher „ruht“)

    func testSendRefusalFollowsTheRealStatus() {
        typealias H = AgentControlRequestHandler
        XCTAssertNil(H.antigravitySendRefusal(acceptsInput: true, lifecycle: .ready))
        XCTAssertEqual(H.antigravitySendRefusal(acceptsInput: false, lifecycle: .awaitingInput(.permission))?.code,
                       .approvalPending)
        XCTAssertEqual(H.antigravitySendRefusal(acceptsInput: false, lifecycle: .awaitingInput(.planApproval))?.code,
                       .approvalPending)
        XCTAssertEqual(H.antigravitySendRefusal(acceptsInput: false, lifecycle: .working)?.code, .notReady,
                       "notReady lässt die CLI vormerken")
        XCTAssertEqual(H.antigravitySendRefusal(acceptsInput: false, lifecycle: .ready)?.code, .notReady,
                       "„bereit“ ohne sicheres Lebenszeichen der Statuszeile")
        XCTAssertEqual(H.antigravitySendRefusal(acceptsInput: false, lifecycle: nil)?.code, .notReady)
    }

    /// `send` prüft agy nach dem Status-Guard (den `--force` übergeht) und vor
    /// dem Einfügen; `--force` kann die agy-Prüfung also nicht übergehen.
    func testSendChecksAgyAfterForceAndBeforePaste() throws {
        let send = try source("WhisperM8/Services/AgentChats/AgentControlRequestHandler+Send.swift")
        let force = try XCTUnwrap(send.range(of: "Self.statusGuardMessage(runtime, allowed: ifStatus, force: force)"))
        let refusal = try XCTUnwrap(send.range(of: "Self.antigravitySendRefusal(for: session)"))
        let paste = try XCTUnwrap(send.range(of: "controller.sendPrompt("))
        XCTAssertLessThan(force.lowerBound, refusal.lowerBound)
        XCTAssertLessThan(refusal.lowerBound, paste.lowerBound)
        // Die agy-Prüfung selbst kennt kein force und steht in keinem force-Zweig.
        let lineStart = send[..<refusal.lowerBound].lastIndex(of: "\n") ?? send.startIndex
        let lineEnd = send[refusal.upperBound...].firstIndex(of: "\n") ?? send.endIndex
        XCTAssertFalse(send[lineStart..<lineEnd].contains("force"))
        let windowStart = send.index(lineStart, offsetBy: -200, limitedBy: send.startIndex) ?? send.startIndex
        let before = String(send[windowStart..<lineStart])
        XCTAssertFalse(before.contains("if force"))
        XCTAssertFalse(before.contains("if !force"))
    }

    /// Zustellung aus der Warteschlange: ohne sicheres „ruht“ bleibt der
    /// Auftrag vorgemerkt, mit geht er an den Zustellweg weiter.
    @MainActor
    func testQueueDeliversOnlyWhenAgyRests() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentPromptQueueStore(fileURL: url)
        let chat = session(.antigravity)
        var accepts = false
        let delivery = AgentPromptQueueDelivery(store: store, settleDelay: 0,
                                                sessionLookup: { $0 == chat.id ? chat : nil },
                                                antigravityRefusal: { _, _ in
                                                    accepts ? nil : AgentPromptQueueDelivery.antigravityRefusal(verdict: .notReady)
                                                })
        let queued = try store.enqueue(sessionID: chat.id, prompt: "Mach weiter", by: "whisperm8/Test")

        delivery.deliverNow(for: chat.id)
        var after = try XCTUnwrap(store.all().first { $0.id == queued.id })
        XCTAssertEqual(after.state, .pending, "bleibt vorgemerkt")
        XCTAssertEqual(after.lastError, AgentControlRequestHandler.antigravityNotReadyMessage)

        accepts = true
        delivery.deliverNow(for: chat.id)
        after = try XCTUnwrap(store.all().first { $0.id == queued.id })
        XCTAssertNotEqual(after.lastError, AgentControlRequestHandler.antigravityNotReadyMessage,
                          "ruht agy sicher, geht es weiter (hier: kein Tab, also wieder vorgemerkt)")
    }

    // MARK: CLI-Status

    func testCLIStatusComesFromTheStatusFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("status.json")
        XCTAssertNil(ChatsStatusProbe.probeAntigravity(statusFile: file).status, "ohne Datei unbekannt")
        XCTAssertEqual(ChatsStatusProbe.probeAntigravity(statusFile: file).availability, .missingTranscript)
        for (raw, expected) in [
            (#"{"agent_state":"working"}"#, AgentSessionRuntimeStatus.working),
            (#"{"agent_state":"tool_use","tool_confirmation_pending":true}"#, .awaitingInput),
            (#"{"agent_state":"reviewing"}"#, .awaitingInput),
            (#"{"agent_state":"idle"}"#, .idle),
        ] {
            try Data(raw.utf8).write(to: file)
            let info = ChatsStatusProbe.probeAntigravity(statusFile: file)
            XCTAssertEqual(info.status, expected, raw)
            XCTAssertEqual(info.source, "agyStatusLine")
        }
        try Data(#"{"agent_state":"neu"}"#.utf8).write(to: file)
        XCTAssertNil(ChatsStatusProbe.probeAntigravity(statusFile: file).status, "unbekannt, nie arbeitet")
    }

    // MARK: Diktat

    func testDictationSubmitsIntoAgyOnlyWhenItRests() {
        XCTAssertFalse(LiveDictationChatWriter.submits(requested: true, profile: .antigravityChat,
                                                       antigravityAcceptsInput: false))
        XCTAssertTrue(LiveDictationChatWriter.submits(requested: true, profile: .antigravityChat,
                                                      antigravityAcceptsInput: true))
        XCTAssertFalse(LiveDictationChatWriter.submits(requested: false, profile: .antigravityChat,
                                                       antigravityAcceptsInput: true))
        XCTAssertTrue(LiveDictationChatWriter.submits(requested: true, profile: .codexChat,
                                                      antigravityAcceptsInput: false))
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
        XCTAssertEqual(command.arguments, ["--prompt-interactive=Auftrag der App", "--sandbox"])
        XCTAssertEqual(
            AgentCLIArgumentsPreview.droppedArguments(binary: "agy",
                                                      extraArguments: "--prompt-interactive \"aus den Einstellungen\""),
            ["--prompt-interactive", "aus den Einstellungen"])
    }

    // MARK: Fehlende Tests aus der Nachprüfung

    /// Auch ohne Enter: Eine offene Frage sieht aus wie ein laufendes Werkzeug.
    func testLiveAdapterSendsTextToAgyOnlyWhenItRests() {
        XCTAssertFalse(LiveControllerTerminals.allowsText(profile: .antigravityChat, antigravityAcceptsInput: false))
        XCTAssertTrue(LiveControllerTerminals.allowsText(profile: .antigravityChat, antigravityAcceptsInput: true))
        XCTAssertTrue(LiveControllerTerminals.allowsText(profile: .codexChat, antigravityAcceptsInput: false))
    }

    func testDroppedFilesReachAgyOnlyWhenItRestsAndNeverTyped() {
        typealias C = AgentTerminalController
        XCTAssertEqual(C.dropDelivery(profile: .antigravityChat) { false }, .refused)
        XCTAssertEqual(C.dropDelivery(profile: .antigravityChat) { true }, .pasteBlock)
        for profile in [TerminalKeyboardProfile.claudeCodeChat, .codexChat, .plainShell] {
            XCTAssertEqual(C.dropDelivery(profile: profile) { XCTFail("nur für agy"); return false }, .typed)
        }
        XCTAssertEqual(C.dropDelivery(profile: nil) { false }, .typed)
    }

    func testImagePasteKeyReachesAgyOnlyWhenItRests() {
        XCTAssertFalse(AgentTerminalController.antigravityKeyAllowed(.imagePaste, profile: .antigravityChat) { false })
        XCTAssertTrue(AgentTerminalController.antigravityKeyAllowed(.imagePaste, profile: .antigravityChat) { true })
        XCTAssertTrue(AgentTerminalController.antigravityKeyAllowed(.imagePaste, profile: .claudeCodeChat) { false })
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
