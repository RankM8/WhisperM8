import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import WhisperM8

final class ChatFileShelfTests: XCTestCase {
    private var root: URL!
    private var project: URL { root.appendingPathComponent("Garden", isDirectory: true) }
    private let a = UUID(), b = UUID()
    private var disk: ChatFileShelf { ChatFileShelf(base: root, temp: root, transient: { _ in false }) }
    private var temporary: ChatFileShelf { ChatFileShelf(base: root, temp: root) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let root { try FileManager.default.removeItem(at: root) } }

    private func make(_ name: String, _ text: String = "# Garten", folder: URL? = nil) throws -> URL {
        let url = (folder ?? project).appendingPathComponent(name, isDirectory: false)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    func testSelectionAndReferencesSurviveRestartAndChatChange() async throws {
        let one = try make("Eins.md"), two = try make("Zwei.md"), shelf = disk
        let first = try await shelf.page(a, intent: .present(one.path))
        let id = try XCTUnwrap(first.state.selected)
        XCTAssertNil(first.state.current?.copy)
        _ = try await shelf.page(a, intent: .picked(two))
        _ = try await shelf.page(a, intent: .select(id))
        let other = try await shelf.state(b)
        XCTAssertTrue(other.files.isEmpty)
        _ = try make("Eins.md", "Neu")
        let reopened = try await disk.page(a, intent: .restore)
        XCTAssertEqual(reopened.state.selected, id)
        XCTAssertEqual(reopened.content?.text, "Neu")
        XCTAssertEqual(reopened.state.files.count, 2)
        try FileManager.default.removeItem(at: one)
        let missing = try await disk.page(a, intent: .restore)
        XCTAssertEqual(missing.problem, .missing)
        XCTAssertEqual(missing.state.files.count, 2)
    }

    func testOwnOutputOnlyAndNoDuplicateCopies() async throws {
        let shelf = temporary, folder = try await shelf.folder(a)
        let file = try make("Brief.md", folder: URL(fileURLWithPath: folder))
        let other = try await shelf.page(b, intent: .present(file.path))
        XCTAssertEqual(other.problem, .sensitive); XCTAssertTrue(other.state.files.isEmpty)
        let first = try await shelf.page(a, intent: .present(file.path))
        let old = try XCTUnwrap(first.state.current?.copy)
        let twice = try await shelf.page(a, intent: .present(file.path))
        XCTAssertEqual(twice.state.current?.copy, old)
        _ = try make("Brief.md", "# Neu", folder: URL(fileURLWithPath: folder))
        let newer = try await shelf.page(a, intent: .present(file.path))
        XCTAssertNotEqual(newer.state.current?.copy, old)
        XCTAssertEqual(newer.state.selected, first.state.selected)
        XCTAssertEqual(newer.state.files.count, 1)
        XCTAssertFalse(first.matches(newer.state))
        XCTAssertTrue(newer.matches(newer.state))
        try FileManager.default.removeItem(at: file)
        let saved = try await temporary.page(a, intent: .restore)
        XCTAssertEqual(saved.content?.text, "# Neu")
        let copy = try XCTUnwrap(saved.content?.target.url)
        let directory = copy.deletingLastPathComponent()
        for (url, expected) in [(directory, 0o700), (directory.appendingPathComponent("files.json"), 0o600), (copy, 0o600)] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, expected)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.count, 2)
        let clean = try await shelf.remove(a, id: saved.state.selected, revision: saved.state.revision)
        XCTAssertTrue(clean); XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testReplacedOutputDirectoryIsNotTrusted() async throws {
        let shelf = temporary, path = try await shelf.folder(a)
        try FileManager.default.moveItem(atPath: path, toPath: path + "-old")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = try make("Plan.md", folder: URL(fileURLWithPath: path))
        let page = try await shelf.page(a, intent: .present(url.path))
        XCTAssertEqual(page.problem, .sensitive); XCTAssertNil(page.content)
    }

    func testExternalReferenceRechecksReplacementsIncludingBeforeDisplay() async throws {
        let shelf = disk, path = try make("Plan.md", folder: root).path
        let page = try await shelf.page(a, intent: .present(path))
        XCTAssertEqual(page.content?.text, "# Garten")
        let other = try await shelf.state(b)
        XCTAssertTrue(other.files.isEmpty)
        _ = try make("Plan.md", "ersetzt", folder: root)
        let latest = try await shelf.forDisplay(a, pending: page)
        XCTAssertEqual(latest.content?.text, "ersetzt")
        let changed = try await disk.page(a, intent: .restore)
        XCTAssertEqual(changed.content?.text, "ersetzt")
        XCTAssertEqual(changed.state.selected, page.state.selected)
        _ = try make("Plan.md", "password: nicht-anzeigen", folder: root)
        let sensitive = try await shelf.forDisplay(a, pending: page)
        XCTAssertNil(sensitive.content); XCTAssertNil(sensitive.finderTarget); XCTAssertEqual(sensitive.problem, .sensitive)
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: make("Anderes.md").path)
        let unsafe = try await shelf.page(a, intent: .restore)
        XCTAssertNil(unsafe.content); XCTAssertNil(unsafe.finderTarget); XCTAssertNotNil(unsafe.problem)
    }

    func testIllegalPathsSensitiveContentAndOversizeNeverPersist() async throws {
        let shelf = temporary, file = try make("notizen.md", "password: Beispiel12345")
        let symlink = project.appendingPathComponent("Verweis.md")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
        let folder = project.appendingPathComponent("verknuepft")
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root)
        let large = try make("gross.txt", String(repeating: "x", count: RegieLocalText.byteLimit + 1))
        for path in [file.path, symlink.path, folder.appendingPathComponent("Garden/notizen.md").path, large.path,
                     try make(".hidden.md").path, try make("secrets.txt").path, "//server/a.md", "/dev/null", project.path + "/../a.md"] {
            let result = try await shelf.page(a, intent: .present(path))
            XCTAssertNotNil(result.problem, path); XCTAssertTrue(result.state.files.isEmpty); XCTAssertNil(result.content)
        }
        for path in ["file://remote/Users/file.md", "https://example.invalid", "file:///a/%2E%2E/b", "mailto:test", "../a", "//example.invalid"] {
            XCTAssertNil(TerminalLinkResolver.previewURL(path, cwd: project.path), path)
        }
        XCTAssertEqual(TerminalLinkResolver.previewURL("Plan.md:12", cwd: project.path)?.lastPathComponent, "Plan.md")
    }

    func testModifiedSavedCopyAndOriginalAreNeverRemoved() async throws {
        let file = try make("Fassung.md"), shelf = temporary
        let page = try await shelf.page(a, intent: .present(file.path))
        let restored = try await shelf.page(a, intent: .restore)
        let copy = try XCTUnwrap(restored.content?.target.url)
        try Data("andere Fassung".utf8).write(to: copy, options: .atomic)
        let changed = try await shelf.page(a, intent: .restore)
        XCTAssertEqual(changed.problem, .changed); XCTAssertNil(changed.content)
        let cleaned = try await shelf.remove(a, id: page.state.selected, revision: page.state.revision)
        XCTAssertFalse(cleaned)
        XCTAssertEqual(try String(contentsOf: copy), "andere Fassung")
        XCTAssertEqual(try String(contentsOf: file), "# Garten")
    }

    func testChangedInPlaceCanUpdateButRevokedRequestsCannotWrite() async throws {
        let file = try make("Extern.md", folder: root), shelf = disk
        let first = try await shelf.page(a, intent: .picked(file))
        try Data("andere Fassung".utf8).write(to: file)
        let second = try await shelf.page(a, intent: .present(file.path))
        XCTAssertEqual(second.content?.text, "andere Fassung")
        XCTAssertEqual(second.state.selected, first.state.selected)
        XCTAssertEqual(second.state.files.count, 1)
        let direct = try make("Plan.md")
        let denied = try await shelf.page(a, intent: .present(direct.path), valid: { false })
        XCTAssertEqual(denied.problem, .stale)
        let final = try await shelf.state(a)
        XCTAssertEqual(final, second.state)
    }

    func testEveryExplicitOriginIsCheckedWithoutAdditionalConfirmation() async throws {
        let shelf = disk
        let names = ["Downloads", "Desktop", "Documents", "Archiv", "Anderes Projekt", "Zwischenstand", "Volumes/Foto SSD"]
        for name in names {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = try make("Plan.md", folder: folder)
            let first = try await shelf.page(a, intent: .present(file.path))
            XCTAssertEqual(first.content?.text, "# Garten", name)
            let selected = try await shelf.page(a, intent: .picked(file))
            XCTAssertEqual(selected.content?.text, "# Garten", name)
            _ = try make("Plan.md", "# Neu", folder: folder)
            let reread = try await shelf.page(a, intent: .restore)
            XCTAssertEqual(reread.content?.text, "# Neu", name)
            let again = try await shelf.page(a, intent: .present(file.path))
            XCTAssertEqual(again.state.selected, first.state.selected)
            XCTAssertEqual(again.content?.text, "# Neu", name)
            let sibling = try make("Zweiter.md", folder: folder)
            let link = try XCTUnwrap(TerminalLinkResolver.previewURL(sibling.absoluteString, cwd: nil))
            let clicked = try await shelf.page(a, intent: .link(link))
            XCTAssertEqual(clicked.content?.text, "# Garten", name)
        }
        let state = try await shelf.state(a)
        XCTAssertEqual(state.files.count, 2 * names.count)
        for remote in ["file://server/Ordner/Datei.md", "https://example.invalid/Datei.md", "file:///Users/test.md?redirect=1"] {
            let request = try await shelf.page(a, intent: .link(try XCTUnwrap(URL(string: remote))))
            XCTAssertNil(request.content); XCTAssertNil(request.finderTarget); XCTAssertEqual(request.state, state)
        }
    }

    func testVolumePolicyChecksMostSpecificMountAndRejectsNetworkOrAutomount() {
        let mounts: [(String, UInt32)] = [("/", UInt32(MNT_LOCAL)), ("/Volumes/Foto SSD", UInt32(MNT_LOCAL)),
            ("/Volumes/Foto SSD/Netz", 0), ("/Volumes/NAS", 0), ("/Volumes/Auto", UInt32(MNT_LOCAL | MNT_AUTOMOUNTED))]
        XCTAssertTrue(RegiePreviewPlan.onLocalVolume("/Volumes/Foto SSD/Plan.md", mounts: mounts))
        for path in ["/Volumes/Foto SSD/Netz/Bild.png", "/Volumes/Foto SSD-alt/Bild.png", "/Volumes/NAS/Plan.md", "/Volumes/Auto/Plan.md"] {
            XCTAssertFalse(RegiePreviewPlan.onLocalVolume(path, mounts: mounts), path)
        }
        XCTAssertFalse(RegiePreviewPlan.onLocalVolume("/Volumes/" + UUID().uuidString + "/Plan.md"))
    }

    func testUnsupportedFormatExplainsWhyAndKeepsOnlyManualFinderRoute() async throws {
        let shelf = disk
        let cases: [(String, String, RegieLocalText.Failure)] = [
            ("Dokument.pdf", "%PDF", .format), ("Unlesbar.txt", "\0nicht lesbar", .encoding),
            ("Defekt.png", "kein Bild", .image), ("Gross.md", String(repeating: "x", count: RegieLocalText.byteLimit + 1), .tooLarge)
        ]
        for (name, text, problem) in cases {
            let file = try make(name, text)
            let result = try await shelf.page(a, intent: .picked(file))
            XCTAssertEqual(result.problem, problem, name)
            XCTAssertEqual(result.finderTarget?.url.lastPathComponent, name)
            XCTAssertNil(result.content); XCTAssertTrue(result.state.files.isEmpty)
        }
    }

    func testIndexSymlinkCannotRedirectStorage() async throws {
        let dir = try ChatFileDirectory(base: root, chat: a), original = try make("Plan.md")
        try FileManager.default.createSymbolicLink(at: dir.url.appendingPathComponent("files.json"), withDestinationURL: original)
        do { _ = try await disk.page(a, intent: .picked(original)); XCTFail("Index verweist nach außen") }
        catch { XCTAssertEqual(error as? RegieLocalText.Failure, .storage) }
        XCTAssertEqual(try String(contentsOf: original), "# Garten")
    }

    @MainActor func testPrivateCLIAndStaleClearCannotAffectNewEntriesOrOriginals() async throws {
        let shelf = temporary, first = try make("Plan.md"), second = try make("Baum.md")
        let initial = try await shelf.page(a, intent: .picked(first))
        let latest = try await shelf.page(a, intent: .picked(second))
        let other = try await shelf.page(b, intent: .picked(first))
        let owner = a
        func command(_ fields: [String: ChatsControlJSON], chat: UUID, token: String = "test") async -> ChatsControlResponse {
            let request = ChatsControlRequest(actor: .init(sessionID: chat.uuidString, token: token), method: "session.files", params: .object(fields))
            return await AgentControlRequestHandler.files(request, shelf: shelf, verify: { $0 == owner && $1 == "test" }, active: { _ in true })
        }
        let list = await command(["action": .string("list")], chat: a)
        let encoded = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
        XCTAssertTrue(list.ok); XCTAssertFalse(encoded.contains("# Garten")); XCTAssertFalse(encoded.contains(project.path))
        let old = await command(["action": .string("clear"), "revision": .string(initial.state.revision.uuidString)], chat: a)
        XCTAssertFalse(old.ok)
        let clear: [String: ChatsControlJSON] = ["action": .string("clear"), "revision": .string(latest.state.revision.uuidString)]
        let denied = await command(clear, chat: b), invalid = await command(clear, chat: a, token: "")
        let injected = await command(clear.merging(["chat": .string(b.uuidString)]) { _, new in new }, chat: a)
        XCTAssertFalse(denied.ok); XCTAssertFalse(invalid.ok); XCTAssertFalse(injected.ok)
        let done = await command(clear, chat: a)
        XCTAssertTrue(done.ok)
        let remaining = try await shelf.state(a), unchanged = try await shelf.state(b)
        XCTAssertTrue(remaining.files.isEmpty); XCTAssertEqual(unchanged, other.state)
        for file in [first, second] { XCTAssertEqual(try String(contentsOf: file), "# Garten") }
        XCTAssertNil(ChatsFilesCommand.parse(["clear"]))
        XCTAssertNil(ChatsFilesCommand.parse(["remove", first.path, "--confirm", latest.state.revision.uuidString]))
        XCTAssertNotNil(ChatsFilesCommand.parse(["remove", try XCTUnwrap(initial.state.selected).uuidString, "--confirm", latest.state.revision.uuidString]))
    }

    @MainActor func testInactiveChatStoresDirectFileAndLateResultsAreIgnored() async throws {
        let shelf = disk, file = try make("Plan.md")
        let req = ChatsControlRequest(actor: .init(sessionID: a.uuidString, token: "test"), method: "session.preview", params: .object(["path": .string(file.path)]))
        let response = await AgentControlRequestHandler.preview(req, shelf: shelf, verify: { _, _ in true }, projectPath: { _ in self.project.path }, present: { offer in
            XCTAssertNil(offer.accept(activeChat: self.b, projectPath: self.project.path, isKeyWindow: true))
            XCTAssertNil(offer.accept(activeChat: self.a, projectPath: self.project.path, isKeyWindow: false))
        })
        XCTAssertEqual(response.result?["stored"]?.boolValue, true)
        XCTAssertEqual(response.result?["presented"]?.boolValue, false)
        let state = try await shelf.state(a)
        XCTAssertEqual(state.current?.name, file.lastPathComponent)
        var load = ChatFileLoad()
        let old = load.begin(a), fresh = load.begin(a)
        XCTAssertFalse(load.accepts(old, chat: a)); XCTAssertFalse(load.accepts(fresh, chat: b))
        XCTAssertTrue(load.accepts(fresh, chat: a)); load.stop(); XCTAssertFalse(load.accepts(fresh, chat: a))
    }

    func testMultipleSelectionRetainsOnlySafeFilesAndReportsRejections() async throws {
        let files = [try make("Erste.md"), try make("Zweite.txt"), try make("Dritte.txt", "password: nicht-anzeigen"),
                     try make("Vierte.pdf", "Nicht unterstützt")]
        let page = try await temporary.pick(a, urls: files)
        XCTAssertEqual(page.state.files.map(\.name), ["Zweite.txt", "Erste.md"])
        XCTAssertEqual(page.state.current?.name, "Zweite.txt")
        XCTAssertEqual(page.skipped, 2); XCTAssertNotNil(page.content); XCTAssertNil(page.problem)
        let invalid = try await temporary.pick(b, urls: Array(files.suffix(2)))
        XCTAssertEqual(invalid.problem, .format); XCTAssertNotNil(invalid.finderTarget)
        XCTAssertTrue(invalid.state.files.isEmpty)
    }

    func testThumbnailFromSavedImageWithoutChangingSelection() async throws {
        let shelf = temporary, url = project.appendingPathComponent("Photo.png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 96,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let photo = try await shelf.page(a, intent: .picked(url))
        let entry = try XCTUnwrap(photo.state.current)
        try FileManager.default.removeItem(at: url)
        let selected = try await shelf.page(a, intent: .picked(make("Notiz.md")))
        let thumb = try await shelf.inspect(a, file: entry)
        XCTAssertEqual(thumb.image?.width, 64)
        let state = try await shelf.state(a)
        XCTAssertEqual(state.selected, selected.state.selected)
        let full = try await shelf.page(a, intent: .select(entry.id))
        XCTAssertEqual(full.content?.image?.width, 128)
    }

    func testReadingRoomKeepsOldIndexesAndPinsAcrossReplacements() async throws {
        let shelf = disk
        let count = await shelf.count(a)
        XCTAssertNil(count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("chat-files").path))
        let one = try make("Weg 2.md"), two = try make("Weg 10.md"), three = try make("Ufer.txt")
        let first = try await shelf.page(a, intent: .picked(one))
        let old = try JSONEncoder().encode(first.state)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("pinned"))
        let original = try JSONDecoder().decode(ChatFileShelf.State.self, from: old)
        XCTAssertEqual(original.listing("  weg ").first?.name, "Weg 2.md")
        _ = try await shelf.page(a, intent: .picked(two))
        let third = try await shelf.page(a, intent: .picked(three))
        let name = try await shelf.arrange(a, .order(.name), revision: third.state.revision)
        XCTAssertEqual(name.listing("weg").map(\.name), ["Weg 2.md", "Weg 10.md"])
        let kind = try await shelf.arrange(a, .order(.type), revision: name.revision)
        XCTAssertEqual(kind.listing("").last?.name, "Ufer.txt")
        let pinned = try await shelf.arrange(a, .pin(try XCTUnwrap(kind.selected), true), revision: kind.revision)
        XCTAssertEqual(pinned.listing("").first?.name, "Ufer.txt")
        _ = try make("Ufer.txt", "Andere Länge")
        let reopened = try await disk.page(a, intent: .restore)
        XCTAssertEqual(reopened.state.current?.stamp.bytes, Int64("Andere Länge".utf8.count))
        XCTAssertEqual(reopened.state.current?.pinned, true)
        let updated = try await shelf.page(a, intent: .present(three.path))
        XCTAssertEqual(updated.state.current?.pinned, true); XCTAssertEqual(updated.state.order, .type)
        let other = try await shelf.state(b)
        XCTAssertNil(other.order); XCTAssertTrue(other.files.isEmpty)
    }

    func testUndoClearRestoresMissingSourceAndKeepsNewFiles() async throws {
        let shelf = temporary, one = try make("Eins.md"), two = try make("Zwei.md")
        _ = try await shelf.page(a, intent: .picked(one))
        let page = try await shelf.page(a, intent: .picked(two))
        try FileManager.default.removeItem(at: two)
        _ = try await shelf.remove(a, id: nil, revision: page.state.revision, reversible: true)
        let cleared = try await temporary.state(a)
        XCTAssertTrue(cleared.files.isEmpty)
        let token = try XCTUnwrap(cleared.undo?.id)
        do { _ = try await shelf.finishRemoval(b, token: token, restore: true); XCTFail() } catch ChatFileShelf.Failure.stale {}
        let newer = try await shelf.page(a, intent: .picked(make("Drei.md", "Neue Auswahl")))
        _ = try await shelf.finishRemoval(a, token: token, restore: true)
        let restored = try await temporary.page(a, intent: .restore)
        XCTAssertEqual(restored.state.files.count, 3); XCTAssertEqual(restored.state.selected, newer.state.selected)
        XCTAssertNil(restored.state.undo); XCTAssertEqual(restored.content?.text, "Neue Auswahl")
        let old = try await temporary.page(a, intent: .select(XCTUnwrap(page.state.selected)))
        XCTAssertEqual(old.content?.text, "# Garten")
        do { _ = try await shelf.finishRemoval(a, token: token, restore: false); XCTFail() } catch ChatFileShelf.Failure.stale {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: one.path))
    }

    func testExpiredRemovalOnlyDiscardsOwnCopyAndNeverOverwritesNewVersion() async throws {
        let shelf = temporary, url = try make("Ufer.md")
        let first = try await shelf.page(a, intent: .picked(url))
        let saved = try await shelf.page(a, intent: .restore)
        let copy = try XCTUnwrap(saved.content?.target.url)
        _ = try await shelf.remove(a, id: first.state.selected, revision: first.state.revision, reversible: true)
        let next = try await shelf.page(a, intent: .picked(make("Ufer.md", "Neue Fassung")))
        let token = try XCTUnwrap(next.state.undo?.id)
        // Ohne Klick auf Rückgängig darf die bestätigte Entnahme ablaufen.
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        _ = try await shelf.finishRemoval(a, token: token, restore: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Neue Fassung")
        let current = try await shelf.page(a, intent: .restore)
        XCTAssertEqual(current.content?.text, "Neue Fassung")
    }

    /// Derselbe Actor-Aufruf wie nach Ablauf der zehn Sekunden, ohne Wartezeit.
    private func fireOldTimer(_ shelf: ChatFileShelf, token: UUID) async throws {
        let before = try await shelf.state(a)
        do {
            _ = try await shelf.finishRemoval(a, token: token, restore: false)
            XCTFail("Ein abgelaufener Timer darf nichts mehr löschen")
        } catch ChatFileShelf.Failure.stale {}
        let after = try await shelf.state(a)
        XCTAssertEqual(after, before)
    }

    func testClearAndPresentAgainRestoresOtherFilesAndRescuesLastCopy() async throws {
        let shelf = temporary
        let url = try make("A.md", "Alte Fassung"), other = try make("B.md", "B bleibt")
        let old = try await shelf.page(a, intent: .picked(url))
        let saved = try await shelf.page(a, intent: .restore)
        let oldCopy = try XCTUnwrap(saved.content?.target.url)
        let foreign = try await shelf.page(b, intent: .picked(url))
        let both = try await shelf.page(a, intent: .picked(other))
        _ = try await shelf.remove(a, id: nil, revision: both.state.revision, reversible: true)
        try FileManager.default.removeItem(at: other)
        _ = try make("A.md", "Neue Fassung")
        let newer = try await shelf.page(a, intent: .present(url.path))
        let token = try XCTUnwrap(newer.state.undo?.id)
        let result = try await shelf.finishRemoval(a, token: token, restore: true)
        XCTAssertEqual(result.conflicts, ["A.md"]); XCTAssertTrue(result.savedEarlier)
        XCTAssertEqual(result.state.current, newer.state.current)
        XCTAssertEqual(result.state.files.filter { $0.name == "A.md" }.count, 1)
        XCTAssertNil(result.state.undo)
        try await fireOldTimer(temporary, token: token)
        let active = try await temporary.page(a, intent: .restore)
        XCTAssertEqual(active.content?.text, "Neue Fassung")
        let restoredB = try await shelf.page(a, intent: .select(XCTUnwrap(both.state.selected)))
        XCTAssertEqual(restoredB.content?.text, "B bleibt")
        let rescued = try await shelf.page(a, intent: .select(XCTUnwrap(old.state.selected)))
        XCTAssertEqual(rescued.state.current?.earlierCopy, true)
        XCTAssertEqual(rescued.content?.target.url, oldCopy)
        XCTAssertEqual(rescued.content?.text, "Alte Fassung")
        // Auch die nächste Aktualisierung darf nur die aktuelle Zeile ersetzen.
        _ = try make("A.md", "Dritte Fassung")
        let third = try await shelf.page(a, intent: .present(url.path))
        XCTAssertEqual(third.state.selected, newer.state.selected)
        let earlier = try await shelf.page(a, intent: .select(XCTUnwrap(old.state.selected)))
        XCTAssertEqual(earlier.content?.text, "Alte Fassung")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Dritte Fassung")
        let untouched = try await shelf.page(b, intent: .restore)
        XCTAssertEqual(untouched.state, foreign.state); XCTAssertEqual(untouched.content?.text, "Alte Fassung")
    }

    func testUndoConflictingReferenceDoesNotDuplicatePathOrSkipB() async throws {
        let shelf = disk, url = try make("A.md", "Alt")
        _ = try await shelf.page(a, intent: .picked(url))
        let both = try await shelf.page(a, intent: .picked(make("B.md", "B")))
        _ = try await shelf.remove(a, id: nil, revision: both.state.revision, reversible: true)
        _ = try make("A.md", "Neu")
        let current = try await shelf.page(a, intent: .present(url.path))
        let token = try XCTUnwrap(current.state.undo?.id)
        let result = try await shelf.finishRemoval(a, token: token, restore: true)
        XCTAssertEqual(result.conflicts, ["A.md"]); XCTAssertFalse(result.savedEarlier)
        XCTAssertEqual(result.state.files.map(\.name).sorted(), ["A.md", "B.md"])
        try await fireOldTimer(shelf, token: token)
        let active = try await disk.page(a, intent: .restore)
        XCTAssertEqual(active.state.selected, current.state.selected); XCTAssertEqual(active.content?.text, "Neu")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Neu")
    }

    func testUndoRemovalKeepsLaterHTMLSelectionEvenAfterExpiry() async throws {
        let shelf = temporary
        let removed = try await shelf.page(a, intent: .picked(make("A.md", "A")))
        let third = try await shelf.page(a, intent: .picked(make("C.html", "<p>C</p>")))
        let second = try await shelf.page(a, intent: .picked(make("B.md", "B")))
        _ = try await shelf.remove(a, id: removed.state.selected, revision: second.state.revision, reversible: true)
        let opened = try await shelf.page(a, intent: .select(XCTUnwrap(third.state.selected)))
        let token = try XCTUnwrap(opened.state.undo?.id)
        let result = try await shelf.finishRemoval(a, token: token, restore: true)
        XCTAssertTrue(result.conflicts.isEmpty); XCTAssertEqual(result.state.current, third.state.current)
        XCTAssertEqual(result.state.files.count, 3)
        try await fireOldTimer(temporary, token: token)
        let active = try await temporary.page(a, intent: .restore)
        XCTAssertEqual(active.content?.text, "<p>C</p>")
        let first = try await shelf.page(a, intent: .select(XCTUnwrap(removed.state.selected)))
        XCTAssertEqual(first.content?.text, "A")
    }

    func testOnlyAnAutomaticFallbackIsReplacedByUndo() async throws {
        let shelf = disk
        let first = try await shelf.page(a, intent: .picked(make("A.md")))
        let second = try await shelf.page(a, intent: .picked(make("B.md")))
        for explicit in [false, true] {
            let selected = try await shelf.page(a, intent: .select(XCTUnwrap(second.state.selected)))
            _ = try await shelf.remove(a, id: second.state.selected, revision: selected.state.revision, reversible: true)
            let fallback = try await shelf.page(a, intent: .restore)
            XCTAssertEqual(fallback.state.selected, first.state.selected)
            if explicit { _ = try await shelf.page(a, intent: .select(XCTUnwrap(first.state.selected))) }
            let result = try await shelf.finishRemoval(a, token: XCTUnwrap(fallback.state.undo?.id), restore: true)
            XCTAssertEqual(result.state.selected, explicit ? first.state.selected : second.state.selected)
        }
    }

    @MainActor func testUndoButtonPreservesRunningHTMLAndCopiesBeyondDeadline() async throws {
        _ = NSApplication.shared
        let shelf = temporary
        let old = try await shelf.page(a, intent: .picked(make("A.html", "<p>Alt</p>")))
        let second = try await shelf.page(a, intent: .picked(make("B.md", "B")))
        _ = try await shelf.remove(a, id: nil, revision: second.state.revision, reversible: true)
        let current = try await shelf.page(a, intent: .present(make("A.html", "<button>Neu</button>").path))
        // Das Dokument war in diesem Chat schon offen, etwa vor einem Wechsel des Reiters.
        let reading = ShelfReading()
        reading.opened[a] = current.state.selected
        let view = RegieFilePreview(project: nil, request: .constant(nil), chatID: a, shelf: shelf,
                                    reading: reading, undoInterval: .seconds(2), isWindowVisible: { _ in true })
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let hit = view as? T { return hit }
            for child in view.subviews { if let hit = first(type, in: child) { return hit } }
            return nil
        }
        func undoButton(_ node: NSObject, depth: Int = 0) -> NSObject? {
            guard depth < 20 else { return nil }
            func attribute(_ name: String) -> AnyObject? {
                let selector = NSSelectorFromString(name)
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if attribute("accessibilityIdentifier") as? String == "fileShelf.undo" { return node }
            for child in attribute("accessibilityChildren") as? [NSObject] ?? [] {
                if let hit = undoButton(child, depth: depth + 1) { return hit }
            }
            return nil
        }
        func web(_ interactive: Bool) async throws -> WKWebView {
            for _ in 0..<60 {
                host.layoutSubtreeIfNeeded()
                if let view = first(WKWebView.self, in: host),
                   view.configuration.defaultWebpagePreferences.allowsContentJavaScript == interactive { return view }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NSError(domain: "TestWebView", code: 1)
        }
        _ = try await web(false)
        let picker = try XCTUnwrap(first(NSSegmentedControl.self, in: host))
        picker.selectedSegment = 1
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        let running = try await web(true)
        let button: AnyObject = try XCTUnwrap(undoButton(host))
        XCTAssertTrue(button.accessibilityPerformPress())
        try await Task.sleep(for: .milliseconds(2150))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(first(WKWebView.self, in: host) === running)
        let result = try await temporary.state(a)
        XCTAssertNil(result.undo)
        XCTAssertEqual(result.current, current.state.current)
        XCTAssertTrue(result.files.contains { $0.id == second.state.selected })
        let previous = try XCTUnwrap(result.files.first { $0.id == old.state.selected })
        let bytes = try await shelf.inspect(a, file: previous)
        XCTAssertEqual(bytes.text, "<p>Alt</p>")
        // Auch eine anschließende CLI-Entnahme darf das laufende Formular nicht ersetzen.
        _ = try await shelf.remove(a, id: previous.id, revision: result.revision)
        NotificationCenter.default.post(name: ChatFileShelf.changed, object: a)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(first(WKWebView.self, in: host) === running, "Formular beim Entfernen einer anderen Datei ersetzt")
        let updated = try await shelf.state(a)
        _ = try await shelf.remove(a, id: updated.selected, revision: updated.revision)
        NotificationCenter.default.post(name: ChatFileShelf.changed, object: a)
        for _ in 0..<60 {
            host.layoutSubtreeIfNeeded()
            if first(WKWebView.self, in: host) == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(first(WKWebView.self, in: host), "Entfernte Auswahl darf nicht interaktiv bleiben")
    }

    func testInspectionNeverSelectsOrExposesReplacedFiles() async throws {
        let shelf = disk, url = try make("Ufer.md")
        let first = try await shelf.page(a, intent: .picked(url))
        let file = try XCTUnwrap(first.state.current)
        let selected = try await shelf.page(a, intent: .picked(make("Weg.md")))
        _ = try await shelf.inspect(a, file: file)
        let state = try await shelf.state(a)
        XCTAssertEqual(selected.state, state)
        _ = try await shelf.page(b, intent: .picked(make("Andere.md")))
        do { _ = try await shelf.inspect(b, file: file); XCTFail() } catch ChatFileShelf.Failure.stale {}
        _ = try make("Ufer.md", "password: nicht-anzeigen")
        do { _ = try await shelf.inspect(a, file: file); XCTFail() } catch ChatFileShelf.Failure.changed {}
    }

    @MainActor func testClearRequiresListIncludingPendingUndo() async throws {
        let shelf = temporary, owner = a
        func command(_ action: String, _ revision: String? = nil) async -> ChatsControlResponse {
            var fields: [String: ChatsControlJSON] = ["action": .string(action)]
            if let revision { fields["revision"] = .string(revision) }
            let request = ChatsControlRequest(actor: .init(sessionID: owner.uuidString, token: "demo"),
                                              method: "session.files", params: .object(fields))
            return await AgentControlRequestHandler.files(request, shelf: shelf, verify: { $0 == owner && $1 == "demo" }, active: { _ in true })
        }
        let old = try await shelf.page(a, intent: .picked(make("Atlas.md")))
        let copy = try await shelf.page(a, intent: .restore)
        let path = try XCTUnwrap(copy.content?.target.url.path)
        let both = try await shelf.page(a, intent: .picked(make("Buch.md")))
        _ = try await shelf.remove(a, id: old.state.selected, revision: both.state.revision, reversible: true)
        let pending = try await shelf.state(a)
        let legacy = await command("clear", pending.revision.uuidString)
        XCTAssertFalse(legacy.ok)
        let stale = await command("clear", both.state.revision.uuidString)
        XCTAssertFalse(stale.ok); XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        let list = await command("list")
        guard case .array(let entries) = list.result?["files"] else { return XCTFail() }
        XCTAssertEqual(entries.count, 2)
        let hidden = try XCTUnwrap(entries.first { $0["name"]?.stringValue == "Atlas.md" })
        guard case .bool(true) = hidden["pendingUndo"] else { return XCTFail() }
        let revision = try XCTUnwrap(list.result?["revision"]?.stringValue)
        XCTAssertNotNil(ChatsFilesCommand.parse(["clear", "--confirm", revision]))
        XCTAssertNil(ChatsFilesCommand.parse(["clear", "--confirm", revision + ":"]))
        let cleared = await command("clear", revision)
        XCTAssertTrue(cleared.ok); XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let final = try await shelf.state(a)
        XCTAssertNil(final.undo); XCTAssertTrue(final.files.isEmpty)
    }

    func testUndoExpiryInvalidatesListedRevision() async throws {
        let shelf = temporary
        let first = try await shelf.page(a, intent: .picked(make("Atlas.md")))
        let both = try await shelf.page(a, intent: .picked(make("Buch.md")))
        _ = try await shelf.remove(a, id: first.state.selected, revision: both.state.revision, reversible: true)
        let pending = try await shelf.state(a)
        let expired = try await shelf.finishRemoval(a, token: XCTUnwrap(pending.undo?.id), restore: false)
        XCTAssertNotEqual(expired.state.revision, pending.revision)
        do { _ = try await shelf.remove(a, id: nil, revision: pending.revision); XCTFail() }
        catch ChatFileShelf.Failure.stale { }
    }

    func testSavedCopySurvivesMetadataButNotChangedContentOrLinks() async throws {
        let shelf = temporary, source = try make("Blatt.md", "Seite A")
        _ = try await shelf.page(a, intent: .picked(source))
        let original = try await shelf.page(a, intent: .restore)
        let url = try XCTUnwrap(original.content?.target.url), entry = try XCTUnwrap(original.state.current)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 42)], ofItemAtPath: url.path)
        XCTAssertNotEqual(try RegieLocalText.Target(url).stamp, entry.copy?.stamp)
        let fresh = try await temporary.page(a, intent: .restore)
        XCTAssertEqual(fresh.content?.text, "Seite A")
        let inspected = try await shelf.inspect(a, file: entry)
        XCTAssertEqual(inspected.text, "Seite A")
        let link = project.appendingPathComponent("Link.md")
        try FileManager.default.linkItem(at: url, to: link)
        let linked = try await shelf.page(a, intent: .restore)
        XCTAssertNil(linked.content)
        try FileManager.default.removeItem(at: link)
        try Data("Seite B".utf8).write(to: url)
        let modified = try await shelf.page(a, intent: .restore)
        XCTAssertEqual(modified.problem, .changed); XCTAssertNil(modified.content)
    }

    func testExpiryDuringRemovalConfirmationKeepsHTMLAndNeedsNewConsent() async throws {
        let shelf = temporary
        let first = try await shelf.page(a, intent: .picked(make("Alt.md")))
        let other = try await shelf.page(a, intent: .picked(make("Plan.md")))
        let active = try await shelf.page(a, intent: .picked(make("Seite.html", "<input>")))
        _ = try await shelf.remove(a, id: first.state.selected, revision: active.state.revision, reversible: true)
        let prompt = try await shelf.state(a)
        let pending = RegieFilePreview.Removal(file: try XCTUnwrap(other.state.current), revision: prompt.revision)
        _ = try await shelf.finishRemoval(a, token: XCTUnwrap(prompt.undo?.id), restore: false)
        guard case .changed(let fresh, let next) = try await pending.confirm(shelf, chat: a) else { return XCTFail() }
        XCTAssertEqual(fresh.current, active.state.current)
        XCTAssertEqual(fresh.files.count, 2)
        XCTAssertTrue(pending.keepsReader(from: active, in: fresh))
        let retry = try XCTUnwrap(next)
        XCTAssertEqual(retry.file?.id, other.state.selected)
        XCTAssertNotEqual(retry.revision, pending.revision)
        guard case .removed = try await retry.confirm(shelf, chat: a) else { return XCTFail() }
        let remaining = try await shelf.state(a)
        XCTAssertEqual(remaining.files, [try XCTUnwrap(active.state.current)])
        guard case .changed(_, nil) = try await pending.confirm(shelf, chat: a) else {
            return XCTFail("Eine verschwundene Datei darf nicht zum Leeren der Sammlung führen")
        }
    }

    func testDiscardChecksBytesAfterMetadataChange() async throws {
        let shelf = temporary
        for changed in [false, true] {
            let source = try make(changed ? "West.md" : "Ost.md", "Text A")
            _ = try await shelf.page(a, intent: .picked(source))
            let page = try await shelf.page(a, intent: .restore)
            let copy = try XCTUnwrap(page.content?.target.url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: copy.path)
            if changed { try Data("Text B".utf8).write(to: copy) }
            let removed = try await shelf.remove(a, id: page.state.selected, revision: page.state.revision)
            XCTAssertEqual(removed, !changed)
            XCTAssertEqual(FileManager.default.fileExists(atPath: copy.path), changed)
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Text A")
        }
    }

}
