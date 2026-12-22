import XCTest
import os
@testable import WhisperM8

final class RegiePreviewTests: XCTestCase {
    private var root: URL!
    private var project: URL { root.appendingPathComponent("Test") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func file(_ name: String, in folder: URL? = nil) throws -> URL {
        let path = (folder ?? project).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Inhalt".utf8).write(to: path)
        return path
    }

    func testCLIResolvesOneLocalPathWithoutGuessing() {
        let parse = { ChatsPreviewCommand.parse($0, cwd: "/projekt") }
        XCTAssertEqual(parse(["--json", "--", "Zwei Wörter.md"]), .init(path: "/projekt/Zwei Wörter.md", json: true))
        XCTAssertEqual(parse(["--", "-Bild.png"])?.path, "/projekt/-Bild.png")
        XCTAssertEqual(parse(["/ab/Datei.html"])?.path, "/ab/Datei.html")
        for args in [[], ["--json"], ["--chat", "anderer"], ["a", "b"], [""], ["https://example.invalid"], ["~/a"], ["a\nb"]] {
            XCTAssertNil(parse(args))
        }
    }

    func testOrdinaryFilesOpenRegardlessOfProjectAndUnsafePathsAreRejected() throws {
        func prepare(_ url: URL) throws -> RegiePreviewPlan {
            try RegiePreviewPlan.prepare(path: url.path)
        }
        for name in ["Plan.md", "Entwurf.HTML", "Bild.png", "docs/Notizen.txt", "Vergleich.csv", "Daten.json"] {
            XCTAssertTrue(try prepare(file(name)).supported)
        }
        for name in [".env", ".private/Bild.png", "credentials.txt", "Zugang.key", "auth.json", "id_ed25519.txt", "Adresse.webloc", "Ordner.alias", "Server.url"] {
            XCTAssertThrowsError(try prepare(file(name)))
        }
        let external = try file("Plan.md", in: root.appendingPathComponent("Test-fremd"))
        XCTAssertTrue(try prepare(external).supported)
        let link = project.appendingPathComponent("Verweis.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        XCTAssertThrowsError(try prepare(link))
        let hardLink = project.appendingPathComponent("Kopie.md")
        try FileManager.default.linkItem(at: external, to: hardLink)
        XCTAssertThrowsError(try prepare(hardLink))
        XCTAssertThrowsError(try prepare(project))
        XCTAssertThrowsError(try prepare(project.appendingPathComponent("fehlt.md")))
        XCTAssertFalse(RegiePreviewPlan.validPath("/a\u{0}/b"))
    }

    @MainActor func testHandlerRejectsExternalCallsAndArbitraryTargets() async {
        let handler = AgentControlRequestHandler()
        let anonymous = ChatsControlRequest(actor: .init(), method: "session.preview", params: .object(["path": .string("/a")]))
        let denied = await handler.handle(anonymous)
        XCTAssertEqual(denied.error?.code, "conflict")
        let id = UUID()
        let token = AgentSessionTokenRegistry.shared.issueToken(for: id)
        defer { AgentSessionTokenRegistry.shared.revoke(sessionID: id) }
        let request = ChatsControlRequest(actor: .init(sessionID: id.uuidString, token: token), method: "session.preview",
            params: .object(["path": .string("/a"), "targetSessionID": .string(UUID().uuidString)]))
        let response = await handler.handle(request)
        XCTAssertEqual(response.error?.code, "invalid")
    }

    @MainActor func testPreviewOnlyTargetsTheCallingChatOnce() async throws {
        let chat = UUID(), path = try file("Entwurf.html").path
        let request = ChatsControlRequest(actor: .init(sessionID: chat.uuidString, token: "test"),
                                          method: "session.preview", params: .object(["path": .string(path)]))
        var delivered: RegieFileRequest?
        let response = await AgentControlRequestHandler.preview(request, shelf: ChatFileShelf(base: root), verify: { $0 == chat && $1 == "test" },
            projectPath: { _ in self.project.path }, present: { offer in
                XCTAssertNil(offer.accept(activeChat: UUID(), projectPath: self.project.path, isKeyWindow: true))
                XCTAssertNil(offer.accept(activeChat: chat, projectPath: "/anderes", isKeyWindow: true))
                XCTAssertNil(offer.accept(activeChat: chat, projectPath: self.project.path, isKeyWindow: false))
                delivered = offer.accept(activeChat: chat, projectPath: self.project.path, isKeyWindow: true)
                XCTAssertNil(offer.accept(activeChat: chat, projectPath: self.project.path, isKeyWindow: true))
            })
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.result?["confirmationRequired"]?.boolValue, false)
        XCTAssertEqual(delivered?.chat, chat)
        let plan = try XCTUnwrap(delivered?.plan)
        XCTAssertEqual(try RegieLocalText.read(plan.target.url, expected: plan.target), "Inhalt")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains("Inhalt"))
    }

    @MainActor func testUnsupportedCLIReportsReasonWithoutSendingBytesOrStartingAnApp() async throws {
        let chat = UUID(), url = try file("Datei.pdf", in: root)
        let request = ChatsControlRequest(actor: .init(sessionID: chat.uuidString, token: "test"),
            method: "session.preview", params: .object(["path": .string(url.path)]))
        var delivered: RegieFileRequest?
        let response = await AgentControlRequestHandler.preview(request, shelf: ChatFileShelf(base: root),
            verify: { _, _ in true }, projectPath: { _ in self.project.path }, present: { offer in
                delivered = offer.accept(activeChat: chat, projectPath: self.project.path, isKeyWindow: true)
            })
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.message.contains("Dateityp") == true)
        XCTAssertTrue(response.error?.message.contains("Finder") == true)
        XCTAssertNil(delivered?.page?.content)
        XCTAssertEqual(delivered?.page?.finderTarget?.url.lastPathComponent, "Datei.pdf")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains("Inhalt"))
    }

    @MainActor func testInactiveStoresExternalFileWithoutOpeningAWindowAndExpiredRequestsFail() async throws {
        let outside = try file("Plan.txt", in: root)
        var request = ChatsControlRequest(actor: .init(sessionID: UUID().uuidString, token: "test"),
            method: "session.preview", params: .object(["path": .string(outside.path)]))
        let inactive = await AgentControlRequestHandler.preview(request, shelf: ChatFileShelf(base: root), verify: { _,_ in true },
            projectPath: { _ in self.project.path }, present: { offer in XCTAssertFalse(offer.accepted) })
        XCTAssertTrue(inactive.ok)
        XCTAssertEqual(inactive.result?["confirmationRequired"]?.boolValue, false)
        XCTAssertEqual(inactive.result?["presented"]?.boolValue, false)
        XCTAssertEqual(inactive.result?["stored"]?.boolValue, true)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let revoked = await AgentControlRequestHandler.preview(request, shelf: ChatFileShelf(base: root), verify: { _,_ in calls.withLock { $0 += 1; return $0 == 1 } },
            projectPath: { _ in self.project.path }, present: { _ in XCTFail("Token widerrufen") })
        XCTAssertEqual(revoked.error?.code, "expired")
        request.sentAt = 1
        let expired = await AgentControlRequestHandler.preview(request, shelf: ChatFileShelf(base: root), verify: { _,_ in true },
            projectPath: { _ in self.project.path }, present: { _ in XCTFail("Frist abgelaufen") })
        XCTAssertEqual(expired.error?.code, "expired")
    }
}
