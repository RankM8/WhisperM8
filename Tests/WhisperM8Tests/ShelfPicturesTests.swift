import CoreGraphics
import ImageIO
import XCTest
@testable import WhisperM8

/// Ablage-Seite der Bildergalerie (WM8-184): Maße, „Neu“, volle Auflösung und
/// Aktionen für mehrere Dateien, alles in einem Wegwerf-Ordner.
final class ShelfPicturesTests: XCTestCase {
    private let chat = UUID(), other = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func picture(_ name: String, _ width: Int, _ height: Int, gray: CGFloat = 0.5) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: gray, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = root.appendingPathComponent(name)
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return url
    }
    private func text(_ name: String, _ contents: String = "Text") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url, options: .atomic)
        return url
    }

    func testSizeIsKnownBeforeAnyThumbnailAndSurvivesUndo() async throws {
        let shelf = ChatFileShelf(base: root)
        let page = try await shelf.page(chat, intent: .present(picture("Weg.png", 300, 200).path))
        let entry = try XCTUnwrap(page.state.files.first)
        XCTAssertEqual(entry.pixels, [300, 200])
        _ = try await shelf.remove(chat, id: entry.id, revision: page.state.revision, reversible: true)
        let removed = try await shelf.state(chat)
        let restored = try await shelf.finishRemoval(chat, token: XCTUnwrap(removed.undo?.id), restore: true)
        XCTAssertEqual(restored.state.files.first?.pixels, [300, 200])
    }

    func testOlderEntriesAreMeasuredOnceWithoutNewRevision() async throws {
        let shelf = ChatFileShelf(base: root)
        let page = try await shelf.page(chat, intent: .picked(picture("Alt.png", 90, 120)))
        // Index wie vor dem Umbau: ohne Maße.
        let index = root.appendingPathComponent("chat-files/\(chat.uuidString)/files.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        var files = try XCTUnwrap(json["files"] as? [[String: Any]])
        files[0]["pixels"] = nil; json["files"] = files
        let handle = try FileHandle(forWritingTo: index)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: json)); try handle.close()
        let before = try await shelf.state(chat)
        XCTAssertNil(before.files[0].pixels)
        let measured = try await shelf.measure(chat)
        XCTAssertEqual(measured?.files.first?.pixels, [90, 120])
        XCTAssertEqual(measured?.revision, page.state.revision, "Messen macht keine offene Rückfrage ungültig")
        let again = try await shelf.measure(chat)
        XCTAssertNil(again, "nichts mehr zu tun")
        // Die Ansicht hält noch den Eintrag ohne Maße: Er zeigt dieselbe Fassung.
        let image = try await shelf.picture(chat, file: before.files[0], maxPixels: 64)
        XCTAssertEqual(image.image.height, 64)
    }

    func testNewUntilSeenInThisChatAndNeverForOwnChoices() async throws {
        let shelf = ChatFileShelf(base: root)
        let a = try picture("A.png", 30, 20), b = try picture("B.png", 30, 20)
        _ = try await shelf.page(chat, intent: .present(a.path))
        _ = try await shelf.page(chat, intent: .picked(b))
        _ = try await shelf.page(chat, intent: .present(text("Plan.md").path))
        _ = try await shelf.page(other, intent: .present(a.path))
        var state = try await shelf.state(chat)
        let first = try XCTUnwrap(state.files.first { $0.name == "A.png" })
        XCTAssertEqual(state.unseen, [first.id], "nur aus dem Chat gezeigte Bilder")
        let revision = state.revision
        let seen = try await shelf.markSeen(chat, [first.id])
        XCTAssertEqual(seen?.unseen ?? [], [])
        XCTAssertEqual(seen?.revision, revision)
        let twice = try await shelf.markSeen(chat, [first.id])
        XCTAssertNil(twice)
        let elsewhere = try await shelf.state(other)
        XCTAssertEqual(elsewhere.unseen?.count, 1, "der andere Chat hat es noch nicht gesehen")
        // Noch einmal gezeigt: wieder neu.
        _ = try await shelf.page(chat, intent: .present(a.path))
        state = try await ChatFileShelf(base: root).state(chat)
        XCTAssertEqual(state.unseen, [first.id])
        _ = try await shelf.remove(chat, id: first.id, revision: state.revision)
        state = try await shelf.state(chat)
        XCTAssertEqual(state.unseen ?? [], [])
    }

    func testFullResolutionComesFromCheckedBytesOnly() async throws {
        let shelf = ChatFileShelf(base: root, transient: { _ in false })
        let url = try picture("Panorama.png", 3000, 1000)
        let page = try await shelf.page(chat, intent: .picked(url))
        let entry = try XCTUnwrap(page.state.files.first)
        XCTAssertEqual(page.content?.image?.width, 2048)
        let full = try await shelf.picture(chat, file: entry, maxPixels: 3000)
        XCTAssertEqual([full.image.width, full.image.height], [3000, 1000])
        do { _ = try await shelf.picture(other, file: entry, maxPixels: 64); XCTFail("fremder Chat") }
        catch ChatFileShelf.Failure.stale {} catch ChatFileShelf.Failure.storage {}
        _ = try picture("Panorama.png", 3000, 1000, gray: 0.2)
        do { _ = try await shelf.picture(chat, file: entry, maxPixels: 64); XCTFail("andere Fassung") }
        catch ChatFileShelf.Failure.changed {}
    }

    func testSeveralFilesAreRemovedPinnedAndRestoredTogether() async throws {
        let shelf = ChatFileShelf(base: root)
        for name in ["A.md", "B.md", "C.md", "D.md"] { _ = try await shelf.page(chat, intent: .picked(text(name))) }
        var state = try await shelf.state(chat)
        let chosen = Set(state.files.filter { ["A.md", "C.md"].contains($0.name) }.map(\.id))
        state = try await shelf.arrange(chat, .pinAll(chosen, true), revision: state.revision)
        XCTAssertEqual(Set(state.files.filter { $0.pinned == true }.map(\.id)), chosen)
        do { _ = try await shelf.remove(chat, ids: [UUID()], revision: state.revision, reversible: true); XCTFail() }
        catch ChatFileShelf.Failure.stale {}
        do { _ = try await shelf.remove(chat, ids: [], revision: state.revision, reversible: true); XCTFail("leer ist nicht alles") }
        catch ChatFileShelf.Failure.stale {}
        _ = try await shelf.remove(chat, ids: chosen, revision: state.revision, reversible: true)
        state = try await shelf.state(chat)
        XCTAssertEqual(state.files.map(\.name), ["D.md", "B.md"])
        XCTAssertEqual(state.undo?.files.count, 2); XCTAssertEqual(state.undo?.all, false)
        let back = try await shelf.finishRemoval(chat, token: XCTUnwrap(state.undo?.id), restore: true)
        XCTAssertEqual(Set(back.state.files.map(\.name)), ["A.md", "B.md", "C.md", "D.md"])
        for name in ["A.md", "B.md", "C.md", "D.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path))
        }
    }

    func testRemovalOfSeveralFilesAsksAgainForWhatIsLeft() async throws {
        let shelf = ChatFileShelf(base: root)
        for name in ["A.md", "B.md", "C.md"] { _ = try await shelf.page(chat, intent: .picked(text(name))) }
        let state = try await shelf.state(chat)
        let chosen = state.files.filter { $0.name != "C.md" }
        let removal = RegieFilePreview.Removal(files: chosen, revision: state.revision)
        _ = try await shelf.remove(chat, id: chosen[0].id, revision: state.revision)
        guard case .changed(_, let next) = try await removal.confirm(shelf, chat: chat) else { return XCTFail() }
        let retry = try XCTUnwrap(next)
        XCTAssertEqual(retry.files?.map(\.id), [chosen[1].id])
        guard case .removed = try await retry.confirm(shelf, chat: chat) else { return XCTFail() }
        let rest = try await shelf.state(chat)
        XCTAssertEqual(rest.files.map(\.name), ["C.md"])
        guard case .changed(_, nil) = try await removal.confirm(shelf, chat: chat) else {
            return XCTFail("Verschwundene Dateien dürfen nie zum Leeren führen")
        }
    }
}
