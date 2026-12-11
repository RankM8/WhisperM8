import Foundation
import XCTest
@testable import WhisperM8

final class ChatsStartModelTests: XCTestCase {
    private let astra = "gpt-6.3-astra"

    override func setUp() {
        super.setUp()
        let previous = ClaudeGPTModelAlias.catalogResolver
        addTeardownBlock { ClaudeGPTModelAlias.catalogResolver = previous }
        let fixture = CodexCatalogModel(slug: astra, displayName: "Astra", detail: nil,
                                        defaultEffort: "medium", efforts: [], priority: 1, maxContextWindow: 1_000_000)
        ClaudeGPTModelAlias.catalogResolver = {
            CodexModelCatalog(models: [fixture] + CodexModelCatalog.fallback.models, fetchedAt: nil)
        }
    }

    private func builder() -> AgentCommandBuilder {
        var builder = AgentCommandBuilder(commandResolver: { _ in "/usr/local/bin/claude" })
        builder.gptBackendEnabledResolver = { true }
        builder.proxyModelsResolver = { ["gpt-6.3-astra", "gpt-5.5"] }
        builder.gptContextWindowResolver = { 900_000 }
        builder.gptFastModeEnabledResolver = { true }
        builder.claudePluginEnvironmentResolver = { [:] }
        builder.claudeProfileEnvironmentResolver = { _ in [:] }
        builder.gptProfileHeaderResolver = { $0 }
        builder.gptRouterTokenResolver = { nil }
        builder.extraArgumentsResolver = { _ in [] }
        builder.nativeNameEnabled = false
        return builder
    }

    func testModelUsesDedicatedMethodAndDoesNotReplaceAccountOrPrompt() throws {
        let args = try ChatsNewArguments.parse(["--project", "/demo", "--model", astra,
            "--account", "work", "--prompt", "Los", "--json"]).get()
        XCTAssertEqual(args.controlMethod, "session.newWithModel")
        XCTAssertEqual(args.controlParams as? [String: String], ["project": "/demo", "provider": "claude",
            "account": "work", "prompt": "Los", "model": astra])
        let normal = try ChatsNewArguments.parse(["--project", "/demo"]).get()
        XCTAssertEqual(normal.controlMethod, "session.new")
        XCTAssertNil(normal.controlParams["model"])
    }

    func testRejectsAmbiguousOrNonClaudeRequests() {
        let base = ["--project", "/demo", "--model"]
        for flags in [[], [""], ["--help"], ["auto"], ["opus --resume"], [astra, "--model", "opus"],
                      [astra, "--provider", "codex"], [astra, "--provider", "terminal"], [astra, "--provider", "antigravity"]] {
            XCTAssertThrowsError(try ChatsNewArguments.parse(base + flags).get(), "\(flags)")
        }
    }

    func testSocketRejectsMissingModelAndWrongProviderBeforeLaunch() async {
        for params in [["project": "/demo"], ["project": "/demo", "model": astra, "provider": "terminal"],
                       ["project": "/demo", "model": "--help"], ["project": "/demo", "model": astra, "provider": "codex"]] {
            let request = ChatsControlRequest(actor: .init(), method: "session.newWithModel", params: .object(params))
            let result = await AgentControlRequestHandler().handle(request)
            XCTAssertEqual(result.error?.code, ChatsControlErrorCode.invalid.rawValue)
        }
    }

    func testAstraInDedicatedWorkingDirectorySurvivesPersistence() throws {
        let dir = try makeTempProjectDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let projectURL = dir.appendingPathComponent("Arbeitskopie mit Leerzeichen")
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        var store = AgentSessionStore(fileURL: dir.appendingPathComponent("workspace.json"),
                                      uiStateFileURL: dir.appendingPathComponent("ui.json"))
        store.activeGPTProfileResolver = { "office" }
        let session = try store.createSession(provider: .claude, projectPath: projectURL.path, title: "Test",
            initialPrompt: "Erster Auftrag", shouldLaunchOnOpen: true, claudeProfile: .explicit("work"),
            claudeBackendModel: astra, claudeStartModel: astra)
        let saved = try JSONDecoder().decode(AgentChatSession.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(saved.claudeProfileName, "work")
        XCTAssertEqual(saved.gptProfileName, "office")
        let project = try XCTUnwrap(store.loadWorkspace().projects.first { $0.id == saved.projectID })
        let command = try builder().command(for: saved, project: project)
        XCTAssertEqual(command.arguments, ["--model", astra, "Erster Auftrag"])
        XCTAssertEqual(command.workingDirectory, projectURL.path)
        XCTAssertNotNil(command.environmentOverrides["ANTHROPIC_BASE_URL"])
        XCTAssertTrue(command.environmentOverrides["ANTHROPIC_CUSTOM_HEADERS"]?.contains("office") == true)
    }

    func testNoSilentFallbackOrOverrideWhenBackendOrArgumentsChange() throws {
        let project = AgentProject(name: "Test", path: FileManager.default.temporaryDirectory.path)
        var session = AgentChatSession(provider: .claude, projectID: project.id, title: "Test", claudeBackendModel: astra)
        session.claudeStartModel = astra
        var command = builder()
        command.gptBackendEnabledResolver = { false }
        XCTAssertThrowsError(try command.command(for: session, project: project))
        command = builder()
        command.proxyModelsResolver = { nil }
        XCTAssertThrowsError(try command.command(for: session, project: project))
        command.proxyModelsResolver = { ["gpt-5.5"] }
        XCTAssertThrowsError(try command.command(for: session, project: project))
        command = builder()
        for extra in [["--model=opus"], ["--model", "opus"], ["--resume"], ["--fallback-model", "opus"]] {
            command.extraArgumentsResolver = { _ in extra }
            XCTAssertThrowsError(try command.command(for: session, project: project))
        }
        for invalid in ["gpt-5.5", "gpt-999-unknown"] {
            session.claudeStartModel = invalid
            session.claudeBackendModel = invalid
            XCTAssertThrowsError(try builder().command(for: session, project: project))
        }
    }

    func testObservedModelIsNotInferredFromTheRequestedModel() {
        var session = AgentChatSession(provider: .claude, projectID: UUID(), title: "Test", claudeBackendModel: astra)
        session.claudeStartModel = astra
        let entry = ChatsSessionEntry(session: session, projectName: "Demo", projectPath: "/demo")
        let initial = ChatsOutput.detailJSON(entry: entry)
        XCTAssertEqual(initial["startModel"] as? String, astra)
        XCTAssertTrue(initial["observedModel"] is NSNull)
        for observed in [astra, "claude-opus-5-5"] {
            let detail = ChatsOutput.detailJSON(entry: entry, transcriptModel: observed)
            XCTAssertEqual(detail["observedModel"] as? String, observed)
        }
    }

    func testNativeFirstStartAndResumeDoNotChangeDefault() throws {
        let project = AgentProject(name: "Test", path: FileManager.default.temporaryDirectory.path)
        var session = AgentChatSession(provider: .claude, projectID: project.id, title: "Test", initialPrompt: "--model=opus")
        var command = builder()
        command.gptBackendEnabledResolver = { false }
        command.backgroundAttachAllowed = false
        command.claudeTranscriptLocator = { _, _ in nil }
        XCTAssertEqual(try command.command(for: session, project: project).arguments, ["--model=opus"])
        session.claudeStartModel = "claude-fable-5-2"
        XCTAssertEqual(try command.command(for: session, project: project).arguments,
                       ["--model", "claude-fable-5-2", "--", "--model=opus"])
        session.externalSessionID = "demo"
        session.hasLaunchedInitialPrompt = true
        XCTAssertEqual(try command.command(for: session, project: project).arguments, ["--resume", "demo"])
    }
}
