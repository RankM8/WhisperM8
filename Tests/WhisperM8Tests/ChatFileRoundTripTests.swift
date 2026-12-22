import XCTest
@testable import WhisperM8

/// Die Kombination aus Vorschau, erneuter Auswahl und Aufräumen über mehrere Sitzungen.
final class ChatFileRoundTripTests: XCTestCase {
    private let chat = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var base: URL { root.appendingPathComponent("Library/Application Support/WhisperM8", isDirectory: true) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func document(_ folder: String, _ text: String) throws -> URL {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Entwurf für März.md", isDirectory: false)
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    @MainActor func testSameNamesAndLateDeliveryAcrossFolders() async throws {
        let id = chat
        let shelf = ChatFileShelf(base: base, transient: { _ in false })
        let first = try document("Downloads", "# Frühling")
        let second = try document("Archiv/Anderes Projekt", "# Sommer")
        let project = root.appendingPathComponent("Projekt").path
        var pages: [ChatFileShelf.Page] = []
        for url in [first, second, first] {
            let request = ChatsControlRequest(actor: .init(sessionID: id.uuidString, token: "test"),
                method: "session.preview", params: .object(["path": .string(url.path)]))
            let result = await AgentControlRequestHandler.preview(request, shelf: shelf,
                verify: { $0 == id && $1 == "test" }, projectPath: { _ in project }, present: { offer in
                    if let ready = offer.accept(activeChat: id, projectPath: project, isKeyWindow: true)?.page { pages.append(ready) }
                })
            XCTAssertTrue(result.ok)
            XCTAssertEqual(result.result?["confirmationRequired"]?.boolValue, false)
            XCTAssertEqual(result.result?["presented"]?.boolValue, true)
        }
        XCTAssertEqual(pages.count, 3)
        guard pages.count == 3 else { return }
        XCTAssertEqual(pages[2].state.files.count, 2)
        XCTAssertEqual(pages[0].state.selected, pages[2].state.selected)
        XCTAssertNotEqual(pages[0].state.selected, pages[1].state.selected)
        let late = try await shelf.forDisplay(id, pending: pages[1])
        XCTAssertEqual(late.content?.text, "# Frühling")
        _ = try document("Downloads", "# Neue Fassung")
        let updated = try await shelf.forDisplay(id, pending: pages[2])
        XCTAssertEqual(updated.content?.text, "# Neue Fassung")
    }

    func testTwoIndependentSavedCopiesAfterSourceDisappears() async throws {
        let other = UUID(), shelf = ChatFileShelf(base: base)
        let file = try document("Bilder und Texte", "# Gesichert")
        let a = try await shelf.page(chat, intent: .present(file.path))
        let b = try await shelf.page(other, intent: .picked(file))
        XCTAssertNotNil(a.state.current?.copy)
        XCTAssertNotEqual(a.state.current?.copy, b.state.current?.copy)
        try FileManager.default.removeItem(at: file)
        let disk = ChatFileShelf(base: base)
        let fromA = try await disk.forDisplay(chat, pending: a)
        XCTAssertEqual(fromA.content?.text, "# Gesichert")
        let complete = try await disk.remove(chat, id: nil, revision: fromA.state.revision)
        XCTAssertTrue(complete)
        let stillThere = try await disk.page(other, intent: .restore)
        XCTAssertEqual(stillThere.content?.text, "# Gesichert")
        let cleared = try await disk.page(chat, intent: .restore)
        XCTAssertTrue(cleared.state.files.isEmpty)
        XCTAssertNil(cleared.content)
    }

    func testRemovingSelectedReferenceKeepsBothOriginalsAndRestoresPrevious() async throws {
        let shelf = ChatFileShelf(base: base, transient: { _ in false })
        let a = try document("Ordner A", "# Eins"), b = try document("Ordner B", "# Zwei")
        let first = try await shelf.page(chat, intent: .link(a))
        let second = try await shelf.page(chat, intent: .picked(b))
        let selected = try XCTUnwrap(second.state.selected)
        let complete = try await shelf.remove(chat, id: selected, revision: second.state.revision)
        XCTAssertTrue(complete)
        let restored = try await ChatFileShelf(base: base, transient: { _ in false }).page(chat, intent: .restore)
        XCTAssertEqual(restored.state.selected, first.state.selected)
        XCTAssertEqual(restored.content?.text, "# Eins")
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "# Eins")
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "# Zwei")
    }
}
