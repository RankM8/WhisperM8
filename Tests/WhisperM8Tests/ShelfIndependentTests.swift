import XCTest
@testable import WhisperM8

final class ShelfIndependentTests: XCTestCase {
    let chat = UUID()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func make(_ name: String, _ contents: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url, options: .atomic)
        return url
    }

    func testExistingIndexWithoutNewPropertiesRoundTrips() async throws {
        let shelf = ChatFileShelf(base: root)
        let a = try make("Papier.md", "# Auswahl"), b = try make("Entwurf.html", "<p>Lokales Dokument</p>")
        let entry = try await shelf.page(chat, intent: .picked(a))
        _ = try await shelf.page(chat, intent: .picked(b))
        let oldID = try XCTUnwrap(entry.state.selected)
        _ = try await shelf.page(chat, intent: .select(oldID))
        let index = root.appendingPathComponent("chat-files/\(chat.uuidString)/files.json")
        let bytes = try Data(contentsOf: index)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String:Any])
        XCTAssertEqual(Set(legacy.keys), ["chat","files","revision","schema","selected"])
        let files = try XCTUnwrap(legacy["files"] as? [[String:Any]])
        XCTAssertEqual(Set(files[0].keys), ["id","path","date","stamp","digest","copy"])
        try FileManager.default.removeItem(at: a)
        let reopened = ChatFileShelf(base: root)
        let original = try await reopened.page(chat, intent: .restore)
        XCTAssertEqual(original.content?.text,"# Auswahl")
        let pinned = try await reopened.arrange(chat,.pin(oldID,true),revision:original.state.revision)
        let sorted = try await reopened.arrange(chat,.order(.name),revision:pinned.revision)
        XCTAssertEqual(sorted.listing("").first?.id,oldID)
        let restored = try await shelf.page(chat, intent: .restore)
        XCTAssertEqual(restored.state.selected,oldID)
        XCTAssertEqual(restored.state.files.count,2)
        XCTAssertEqual(restored.content?.text,"# Auswahl")
    }

    func testClearUndoRestoresOtherUniqueCopyEvenIfOnePathIsNewer() async throws {
        let shelf = ChatFileShelf(base: root)
        let a = try make("A.md", "Alt"), b = try make("B.md", "Einzige Kopie")
        _ = try await shelf.page(chat, intent:.picked(a))
        let second = try await shelf.page(chat, intent:.picked(b))
        let lastCopy = try await shelf.page(chat, intent:.restore)
        let copyURL = try XCTUnwrap(lastCopy.content?.target.url)
        try FileManager.default.removeItem(at:b)
        _ = try await shelf.remove(chat, id:nil, revision:second.state.revision, reversible:true)
        _ = try make("A.md", "Neu")
        let newer = try await shelf.page(chat, intent:.present(a.path))
        let undo = try XCTUnwrap(newer.state.undo?.id)
        do { _ = try await shelf.finishRemoval(chat, token:undo, restore:true) }
        catch { print("GEGENPROBE: Rücknahme meldet", error) }
        let after = try await shelf.state(chat)
        print("GEGENPROBE: Sofort nach Rückgängig", after.files.map(\.name))
        if after.undo?.id == undo { _ = try await shelf.finishRemoval(chat, token:undo, restore:false) }
        let final = try await shelf.state(chat)
        print("GEGENPROBE: Nach Ablauf", final.files.map(\.name),"Kopie B auf Platte", FileManager.default.fileExists(atPath:copyURL.path))
        let newID = try XCTUnwrap(newer.state.selected)
        let current = try await shelf.page(chat, intent:.select(newID))
        XCTAssertEqual(current.content?.text,"Neu")
        XCTAssertEqual(try String(contentsOf:a,encoding:.utf8),"Neu")
        XCTAssertTrue(final.files.contains(where:{$0.name=="B.md"}) && FileManager.default.fileExists(atPath:copyURL.path), "Rückgängig darf die unabhängige letzte Kopie von B nicht verlieren")
    }

    func testConcurrentPresentationDoesNotChangeWhatUserIsReadingWhenRestoringUnselectedItem() async throws {
        let shelf = ChatFileShelf(base:root)
        let a = try await shelf.page(chat,intent:.picked(make("A.md","Alt")))
        let b = try await shelf.page(chat,intent:.picked(make("B.md","Auswahl")))
        _ = try await shelf.remove(chat,id:a.state.selected,revision:b.state.revision,reversible:true)
        let c = try await shelf.page(chat,intent:.picked(make("C.md","Aktuell")))
        _ = try await shelf.finishRemoval(chat,token:try XCTUnwrap(c.state.undo?.id),restore:true)
        let final = try await shelf.page(chat,intent:.restore)
        print("GEGENPROBE: Aktiv nach Rücknahme von A", final.state.current?.name ?? "nichts")
        XCTAssertEqual(final.state.files.count,3)
        XCTAssertEqual(final.content?.text,"Aktuell", "Rücknahme eines nicht ausgewählten Eintrags darf die neuere Auswahl nicht ändern")
    }
}
