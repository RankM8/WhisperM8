import XCTest
@testable import WhisperM8

/// Paket 1 des Antigravity-Chats (Plan docs/plans/antigravity-chat.md):
/// Typ, Start, Schalter, Tastatur. Status und Bindung kommen später; bis
/// dahin verhält sich der Chat dort wie ein Terminal.
final class AntigravityChatTypeTests: XCTestCase {
    private let project = AgentProject(name: "Repo", path: FileManager.default.temporaryDirectory.path)

    private func builder(extra: [String] = [], resolves: Bool = true) -> AgentCommandBuilder {
        var builder = AgentCommandBuilder(commandResolver: { command in
            resolves ? "/Users/x/.local/bin/\(command)" : nil
        })
        builder.extraArgumentsResolver = { provider in provider == .antigravity ? extra : ["--falsch"] }
        return builder
    }

    // MARK: Start

    func testNewChatStartsAgyInProjectWithInitialPrompt() throws {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A",
                                       initialPrompt: "Erster Auftrag")
        let command = try builder(extra: ["--mode", "accept-edits"]).command(for: session, project: project)

        XCTAssertEqual(command.executablePath, "/Users/x/.local/bin/agy")
        XCTAssertEqual(command.workingDirectory, project.path)
        // Eigene Argumente vor den Zusatz-Argumenten (ein `--` dort ließe sie sonst frei stehen).
        XCTAssertEqual(command.arguments, ["--prompt-interactive=Erster Auftrag", "--mode", "accept-edits"])
        XCTAssertEqual(command.keyboardProfile, .antigravityChat)
        XCTAssertTrue(command.sendsInterruptOnStop)
    }

    func testNoForcedModeModelOrHeadlessFlags() throws {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A",
                                       initialPrompt: "x")
        let arguments = try builder().command(for: session, project: project).arguments
        for forbidden in ["-p", "--print", "--prompt", "--mode", "--model", "--effort",
                          "--dangerously-skip-permissions", "--continue", "-c"] {
            XCTAssertFalse(arguments.contains(forbidden), "\(forbidden) darf nie von WhisperM8 kommen")
        }
    }

    func testRelaunchStartsWithoutRepeatingThePrompt() throws {
        var session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A",
                                       initialPrompt: "Erster Auftrag")
        session.hasLaunchedInitialPrompt = true
        let command = try builder().command(for: session, project: project)
        XCTAssertEqual(command.arguments, [])
    }

    func testMissingAgyIsReportedAsAntigravity() {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A")
        XCTAssertThrowsError(try builder(resolves: false).command(for: session, project: project)) { error in
            XCTAssertEqual(error as? AgentCommandError, .commandNotFound("Antigravity"))
        }
        // Kein geführter Installationsweg: weder Claude- noch Codex-Panel.
        XCTAssertNil(AgentChatStartGate.cli(forCommandName: "Antigravity"))
        XCTAssertNil(AgentChatStartGate.missingCLI(provider: .antigravity, kind: nil, commandResolver: { _ in nil }))
    }

    // MARK: Schalter und Menü

    func testMenuEntryOnlyWithSwitch() {
        XCTAssertFalse(NewChatMenuPlan.items(advancedEnabled: true, gptBackendEnabled: true)
            .contains(.antigravityChat))
        XCTAssertFalse(NewChatMenuPlan.items(advancedEnabled: false, gptBackendEnabled: false, antigravityEnabled: false)
            .contains(.antigravityChat))
        XCTAssertEqual(NewChatMenuPlan.items(advancedEnabled: false, gptBackendEnabled: false, antigravityEnabled: true),
                       [.claudeChat, .codexChat, .antigravityChat])
    }

    func testSwitchIsOffByDefault() {
        let suite = "antigravity-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(AppPreferences(defaults: defaults).isAntigravityChatsEnabled)
        XCTAssertEqual(AppPreferences(defaults: defaults).antigravityExtraArguments, "")
    }

    // MARK: Tastatur und Einfügen

    func testShiftEnterSendsControlJ() {
        let bytes = TerminalShortcut.bytes(keyCode: TerminalShortcut.KeyCode.returnKey, modifiers: [.shift],
                                           characters: nil, profile: .antigravityChat)
        XCTAssertEqual(bytes, [0x0a])
    }

    func testOptionPKeepsTheTypedCharacter() {
        XCTAssertNil(TerminalShortcut.bytes(keyCode: TerminalShortcut.KeyCode.p, modifiers: [.option],
                                            characters: nil, profile: .antigravityChat))
    }

    func testPasteIsAlwaysBracketed() {
        let payload = TerminalPasteSanitizer.payload("a\nb", profile: .antigravityChat, bracketedPasteMode: false)
        XCTAssertTrue(payload.hasPrefix("\u{1B}[200~"))
        XCTAssertTrue(payload.hasSuffix("\u{1B}[201~"))
    }

    // MARK: Status, Bindung, Neustart

    func testSkipsIndexBindingLikeTerminal() {
        XCTAssertTrue(AgentChatSession(provider: .antigravity, projectID: project.id, title: "A").skipsIndexBinding)
        XCTAssertFalse(AgentChatSession(provider: .codex, projectID: project.id, title: "C").skipsIndexBinding)
        XCTAssertFalse(AgentChatSession(provider: .claude, projectID: project.id, title: "K").skipsIndexBinding)
    }

    func testHandedOverLikeTerminalAndFallbackRestartsFresh() {
        let command = AgentLaunchCommand(executablePath: "/x/agy", arguments: [], workingDirectory: "/tmp",
                                         keyboardProfile: .antigravityChat)
        let kind = HandoverChatKind.of(kind: .chat, provider: .antigravity, command: command)
        XCTAssertEqual(kind, .antigravity)
        // Wird übergeben, nicht als „Art nicht übergeben“ ausgeschlossen.
        let id = UUID()
        XCTAssertEqual(
            HandoverPlanning.quitPlan(featureEnabled: true, trigger: .restartRequest, keeper: .none,
                                      candidates: [HandoverQuitCandidate(sessionID: id, kind: kind, hasLiveProcess: true)]),
            .restart(handOver: [id], excluded: [:]))
        XCTAssertEqual(HandoverLaunchCommandSnapshot.profile(named: HandoverLaunchCommandSnapshot.name(of: .antigravityChat)),
                       .antigravityChat)

        var session = AgentChatSession(provider: .antigravity, projectID: UUID(), title: "A", status: .running)
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(HandoverFallbackStart.decide(for: session, hadTurn: true, claudeRecoverable: false), .resume)
    }

    private func startNew(account: String? = nil, enabled: Bool) async -> (AgentControlRequestHandler.SessionNewStart, Int) {
        var launches = 0
        let start = await AgentControlRequestHandler.startSessionNew(
            provider: .antigravity, requestedAccount: account,
            resolveAccount: { _ in XCTFail("kein Konto für agy"); return .init(profileName: nil, source: .active) },
            antigravityEnabled: { enabled },
            launch: { selection in
                launches += 1
                XCTAssertEqual(selection, .explicit(nil), "kein Claude-Konto")
                return .success(.init(id: UUID(), title: "T", projectName: "p", profileName: nil))
            })
        return (start, launches)
    }

    func testCLIStartFollowsTheLabsSwitch() async {
        let (off, offLaunches) = await startNew(enabled: false)
        XCTAssertEqual(offLaunches, 0)
        guard case .rejected(let code, let message, _) = off else { return XCTFail("erwartet: abgelehnt") }
        XCTAssertEqual(code, .unsupported)
        XCTAssertTrue(message.contains("Labs"), "klarer Hinweis auf den Schalter")

        let (on, onLaunches) = await startNew(enabled: true)
        XCTAssertEqual(onLaunches, 1)
        guard case .launched = on else { return XCTFail("erwartet: gestartet") }

        let (withAccount, accountLaunches) = await startNew(account: "main", enabled: true)
        XCTAssertEqual(accountLaunches, 0)
        guard case .rejected(let accountCode, _, _) = withAccount else { return XCTFail("erwartet: abgelehnt") }
        XCTAssertEqual(accountCode, .invalid)
    }

    func testCLIParserAcceptsAntigravityWithoutAccount() {
        guard case .success(let parsed) = ChatsNewArguments.parse(
            ["--project", "p", "--provider", "antigravity", "--prompt", "-beginnt mit Strich"]) else {
            return XCTFail("erwartet: gültig")
        }
        XCTAssertEqual(parsed.provider, "antigravity")
        XCTAssertEqual(ChatsNewArguments.parse(["--project", "p", "--provider", "antigravity", "--account", "main"]),
                       .failure(.accountRequiresClaude))
    }

    func testStartTaskWithLeadingDashStaysOneArgument() throws {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A",
                                       initialPrompt: "-p ist hier nur Text")
        XCTAssertEqual(try builder().command(for: session, project: project).arguments,
                       ["--prompt-interactive=-p ist hier nur Text"])
    }

    func testHeadlessFlagsNeverReachAgy() throws {
        XCTAssertEqual(AgentCommandBuilder.withoutHeadlessFlags(["-p", "--mode", "plan", "--print", "--prompt=x",
                                                                 "--prompt-interactive", "y"]),
                       ["--mode", "plan"])
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A")
        let arguments = try builder(extra: ["--print", "--sandbox"]).command(for: session, project: project).arguments
        XCTAssertEqual(arguments, ["--sandbox"])
    }

    func testCLIShowsNeitherCodexModelNorCodexRecapNote() {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A")
        XCTAssertNotEqual(ChatsOutput.modelDisplay(session: session, transcriptModel: nil).model, session.model)
        XCTAssertEqual(ChatsRecapOutput.note(provider: .antigravity, isEmpty: true),
                       "Antigravity-Chats schreiben keinen Rückblick.")
        XCTAssertNil(AgentProvider.antigravity.assetName)
    }

    // MARK: Controller (Paket 3): Enter und Shift+Tab nur im Ruhezustand

    func testControllerKeysOnlyWhileIdle() {
        XCTAssertFalse(TerminalControlKey.controllerAllows(.sendNow, status: .idle, profile: .antigravityChat,
                                                           choiceListOpen: false), "„Jetzt senden“ ist in agy nie gemessen")
        for key in [TerminalControlKey.enter, .backTab, .newline, .space] {
            XCTAssertTrue(TerminalControlKey.controllerAllows(key, status: .idle, profile: .antigravityChat,
                                                              choiceListOpen: false), "\(key) bei idle")
            for status: AgentSessionRuntimeStatus? in [nil, .working, .awaitingInput, .stopped] {
                XCTAssertFalse(TerminalControlKey.controllerAllows(key, status: status, profile: .antigravityChat,
                                                                   choiceListOpen: false),
                               "\(key) bei \(String(describing: status))")
            }
        }
        XCTAssertTrue(TerminalControlKey.controllerAllows(.escape, status: .awaitingInput,
                                                          profile: .antigravityChat, choiceListOpen: false))
    }

    func testCrossIsEnterOnlyWhileIdle() {
        let idle = ControllerChatState(status: .idle, profile: .antigravity)
        XCTAssertTrue(ControllerBindingResolver.confirmAllowed(idle))
        XCTAssertEqual(ControllerBindingResolver.action(for: .press(.cross), in: .chat(idle)), .chatKey(.enter))
        for status: ControllerChatState.Status in [.working, .awaitingInput, .unknown] {
            let state = ControllerChatState(status: status, profile: .antigravity)
            XCTAssertFalse(ControllerBindingResolver.confirmAllowed(state), "\(status)")
            XCTAssertEqual(ControllerBindingResolver.action(for: .press(.cross), in: .chat(state)), .rejected)
        }
    }

    func testQuickCrossOnlyWhenNotBusy() {
        XCTAssertNil(ControllerQuickDrawSlots.crossAction(profile: .antigravity, busy: true, dialogOpen: false,
                                                          viewOpen: false, fieldHasText: false, queuedOwnPrompts: 0))
        XCTAssertNil(ControllerQuickDrawSlots.crossAction(profile: .antigravity, busy: false, dialogOpen: true,
                                                          viewOpen: false, fieldHasText: false, queuedOwnPrompts: 0))
        XCTAssertEqual(ControllerQuickDrawSlots.crossAction(profile: .antigravity, busy: false, dialogOpen: false,
                                                            viewOpen: false, fieldHasText: false, queuedOwnPrompts: 0),
                       .continueWork)
    }

    /// Die Neuprüfung unmittelbar vor der Taste bzw. dem verzögerten Enter.
    func testLastCheckBeforeKeyAndDelayedEnter() {
        for key in [TerminalControlKey.enter, .sendNow, .backTab, .newline, .space] {
            XCTAssertFalse(AgentTerminalController.antigravityKeyAllowed(key, profile: .antigravityChat,
                                                                         acceptsInput: { false }), "\(key)")
            XCTAssertTrue(AgentTerminalController.antigravityKeyAllowed(key, profile: .antigravityChat,
                                                                        acceptsInput: { true }), "\(key)")
            XCTAssertTrue(AgentTerminalController.antigravityKeyAllowed(key, profile: .codexChat,
                                                                        acceptsInput: { false }), "\(key)")
        }
        XCTAssertTrue(AgentTerminalController.antigravityKeyAllowed(.escape, profile: .antigravityChat,
                                                                    acceptsInput: { false }), "Esc unterbricht immer")
        XCTAssertFalse(DelayedEnterGuard.allowsEnterIncludingAntigravity(
            profile: .antigravityChat, antigravityAcceptsInput: { false }, generalAllows: { true }))
        XCTAssertTrue(DelayedEnterGuard.allowsEnterIncludingAntigravity(
            profile: .antigravityChat, antigravityAcceptsInput: { true }, generalAllows: { true }))
        XCTAssertFalse(DelayedEnterGuard.allowsEnterIncludingAntigravity(
            profile: .antigravityChat, antigravityAcceptsInput: { true }, generalAllows: { false }))
        XCTAssertTrue(DelayedEnterGuard.allowsEnterIncludingAntigravity(
            profile: .claudeCodeChat, antigravityAcceptsInput: { false }, generalAllows: { true }))
    }

    func testCloseStopSendsEscapeFirstOnlyToAgy() {
        XCTAssertEqual(AgentTerminalController.stopSequence(profile: .antigravityChat),
                       [.bytes([0x1B]), .wait(150_000), .bytes([0x03]), .wait(80_000), .bytes([0x03]), .wait(180_000)])
        XCTAssertEqual(AgentTerminalController.stopSequence(profile: .codexChat),
                       [.bytes([0x03]), .wait(80_000), .bytes([0x03]), .wait(180_000)])
    }

    func testRuntimeTextAndColor() {
        let session = AgentChatSession(provider: .antigravity, projectID: project.id, title: "A")
        XCTAssertEqual(session.runtimeDisplayText, "Antigravity · agy")
        XCTAssertEqual(AgentChatColor.fallback(for: session), "#0A84FF")
        XCTAssertEqual(AgentProvider.antigravity.cliCommandName, "agy")
    }
}
