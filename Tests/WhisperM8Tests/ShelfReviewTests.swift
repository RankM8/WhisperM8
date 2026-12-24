import AppKit
import os
import SwiftUI
import XCTest
@testable import WhisperM8

/// Befunde der Gegenprüfung zur Dateien-Ansicht (WM8-184), je Befund ein Test.
@MainActor final class ShelfReviewTests: XCTestCase {
    private let chat = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUp() async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func entry(_ name: String, _ size: [Int] = [1536, 1024], digest: String? = nil, id: UUID = UUID()) -> ChatFileShelf.Entry {
        .init(id: id, path: "/Beispiel/" + name, date: Date(), stamp: .init(stat()), digest: Data((digest ?? name).utf8), copy: nil, pixels: size)
    }
    private func image(_ width: Int, _ height: Int, _ color: NSColor = .systemTeal) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
    private func data(_ image: CGImage, _ type: NSBitmapImageRep.FileType = .png) -> Data {
        NSBitmapImageRep(cgImage: image).representation(using: type, properties: [:])!
    }
    @discardableResult private func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name); try data.write(to: url); return url
    }
    private func wait(_ message: String = "", _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), message, line: line)
    }
    private func window(_ view: some View, _ size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.accessibilityEnabled, true)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        return (window, host)
    }
    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { find(type, in: $0) }
    }
    private func press(_ identifier: String, in host: NSObject, only look: Bool = false) -> Bool {
        func search(_ node: NSObject, _ depth: Int) -> NSObject? {
            guard depth < 25 else { return nil }
            func read(_ name: String) -> AnyObject? {
                let selector = NSSelectorFromString(name)
                return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
            }
            if read("accessibilityIdentifier") as? String == identifier { return node }
            for child in read("accessibilityChildren") as? [NSObject] ?? [] { if let hit = search(child, depth + 1) { return hit } }
            return nil
        }
        guard let button: AnyObject = search(host, 0) else { return false }
        return look || button.accessibilityPerformPress()
    }
    private func source(unchanged: @escaping (ChatFileShelf.Entry) async -> Bool = { _ in true },
                        _ picture: @escaping (ChatFileShelf.Entry, Int, Bool) async throws -> CGImage) -> PictureStageSource {
        PictureStageSource(chat: chat, thumbnails: ShelfThumbnails { _, _ in throw RegieLocalText.Failure.missing }, note: ShelfNote(),
                           picture: picture, unchanged: unchanged, pin: { _ in }, mention: { _ in true }, copy: { _ in }, reveal: { _ in },
                           info: { _ in }, remove: { _ in })
    }

    // MARK: 3 Rückgängig

    func testUndoWaitsWhileTheStageHidesIt() async throws {
        let shelf = ChatFileShelf(base: root)
        _ = try await shelf.page(chat, intent: .picked(write("Plan.md", Data("# Plan".utf8))))
        let both = try await shelf.page(chat, intent: .picked(write("Bild.png", data(image(60, 40)))))
        let document = try XCTUnwrap(both.state.files.first { !$0.photo }), picture = try XCTUnwrap(both.state.files.first { $0.photo })
        _ = try await shelf.remove(chat, id: document.id, revision: both.state.revision, reversible: true)
        let stage = PictureStage()
        stage.open([picture], at: picture.id, source: source { [self] _, _, _ in image(60, 40) })
        let (window, host) = window(RegieFilePreview(project: nil, request: .constant(nil), chatID: chat, shelf: shelf, stage: stage,
                                                     undoInterval: .milliseconds(400), isWindowVisible: { _ in true }), CGSize(width: 460, height: 700))
        defer { window.contentView = nil; window.close() }
        for _ in 0..<120 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        let hidden = try await shelf.state(chat)
        XCTAssertNotNil(hidden.undo, "Verdeckt läuft die Frist nicht ab, sonst ist die letzte Kopie weg")
        stage.close()
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10))
            if try await shelf.state(chat).undo == nil { break }
        }
        let shown = try await shelf.state(chat)
        XCTAssertNil(shown.undo, "Sichtbar läuft sie weiter")
    }

    func testUndoWaitsWhileTheWindowIsHidden() async throws {
        let shelf = ChatFileShelf(base: root)
        let page = try await shelf.page(chat, intent: .picked(write("Plan.md", Data("# Plan".utf8))))
        _ = try await shelf.remove(chat, id: page.state.selected, revision: page.state.revision, reversible: true)
        var visible = false
        let (window, host) = window(RegieFilePreview(project: nil, request: .constant(nil), chatID: chat, shelf: shelf,
                                                     undoInterval: .milliseconds(300), isWindowVisible: { _ in visible }), CGSize(width: 460, height: 700))
        defer { window.contentView = nil; window.close() }
        for _ in 0..<90 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        let hidden = try await shelf.state(chat)
        XCTAssertNotNil(hidden.undo)
        visible = true
        for _ in 0..<250 {
            host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10))
            if try await shelf.state(chat).undo == nil { break }
        }
        let shown = try await shelf.state(chat)
        XCTAssertNil(shown.undo)
    }

    // MARK: 4 und 5 Kopieren

    private func board() -> NSPasteboard { NSPasteboard(name: .init("ShelfReview-" + UUID().uuidString)) }

    func testCompatiblePictureIsBounded() throws {
        let large = data(image(7000, 5000), .jpeg)
        let tiff = try XCTUnwrap(ShelfCopier.tiff(large)), rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        XCTAssertLessThanOrEqual(rep.pixelsWide * rep.pixelsHigh, 24_100_000)
        XCTAssertEqual(Double(rep.pixelsWide) / Double(rep.pixelsHigh), 1.4, accuracy: 0.01)
        let small = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(ShelfCopier.tiff(data(image(300, 200), .jpeg)))))
        XCTAssertEqual([small.pixelsWide, small.pixelsHigh], [300, 200], "Kleine Bilder bleiben, wie sie sind")
    }

    func testConversionLeavesTheMainThreadFree() async throws {
        let bytes = data(image(300, 200), .jpeg), url = try write("Foto.jpg", bytes)
        let target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
        let onMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let board = board(), copier = ShelfCopier(board: board) { data in
            onMain.withLock { $0 = pthread_main_np() != 0 }
            return ShelfCopier.tiff(data)
        }
        let outcome = try await copier.copy([entry("Foto.jpg")]) { _ in (target, bytes) }
        XCTAssertEqual(outcome, .copied)
        XCTAssertNotNil(board.data(forType: .tiff)); XCTAssertEqual(board.data(forType: .init("public.jpeg")), bytes)
        XCTAssertEqual(onMain.withLock { $0 }, false, "Umwandeln gehört nicht auf den Main Thread")
    }

    /// Eine TIFF-Datei ist schon, was andere Programme brauchen. Ihre Bytes gehen unverändert weiter.
    func testTIFFFileIsCopiedUntouched() async throws {
        let bytes = data(image(40, 30), .tiff)
        let asked = OSAllocatedUnfairLock(initialState: 0), board = board()
        let copier = ShelfCopier(board: board) { _ in asked.withLock { $0 += 1 }; return Data([1, 2, 3]) }
        for name in ["Scan.tiff", "Scan.tif"] {
            let url = try write(name, bytes), target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
            let outcome = try await copier.copy([entry(name)]) { _ in (target, bytes) }
            XCTAssertEqual(outcome, .copied)
            XCTAssertEqual(board.data(forType: .tiff), bytes, name)
        }
        XCTAssertEqual(asked.withLock { $0 }, 0)
    }

    /// Gehaltenes ⌘C: höchstens eine Umwandlung zugleich, Überholtes wandelt gar nicht erst um.
    func testRepeatedCopiesConvertOneAtATime() async throws {
        let bytes = data(image(30, 20), .jpeg), url = try write("Foto.jpg", bytes)
        let target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
        let counts = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, total: 0))
        let copier = ShelfCopier(board: board()) { _ in
            counts.withLock { $0.now += 1; $0.total += 1; $0.most = max($0.most, $0.now) }
            usleep(60_000)
            counts.withLock { $0.now -= 1 }
            return Data([1])
        }
        let file = entry("Foto.jpg")
        var jobs: [Task<ShelfCopier.Outcome, Error>] = []
        for _ in 0..<8 {
            jobs.append(Task { try await copier.copy([file]) { _ in (target, bytes) } })
            try await Task.sleep(for: .milliseconds(5))
        }
        var outcomes: [ShelfCopier.Outcome] = []
        for job in jobs { outcomes.append(try await job.value) }
        XCTAssertEqual(outcomes.last, .copied); XCTAssertEqual(outcomes.dropLast().filter { $0 != .dropped }, [])
        let (_, most, total) = counts.withLock { $0 }
        XCTAssertEqual(most, 1); XCTAssertLessThanOrEqual(total, 3)
    }

    func testSlowCopyNeverOverwritesNewerClipboard() async throws {
        let url = try write("Notiz.txt", Data("Alt".utf8))
        let target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
        let board = board(), copier = ShelfCopier(board: board)
        board.clearContents(); board.setString("vorher", forType: .string)
        let files = [entry("Notiz.txt"), entry("Zwei.txt")]
        let slow = Task { try await copier.copy(files) { _ in try await Task.sleep(for: .milliseconds(60)); return (target, Data("Alt".utf8)) } }
        try await Task.sleep(for: .milliseconds(30))
        board.clearContents(); board.setString("inzwischen kopiert", forType: .string)
        let outcome = try await slow.value
        XCTAssertEqual(outcome, .replaced); XCTAssertEqual(board.string(forType: .string), "inzwischen kopiert")

        // Ein neuerer eigener Auftrag gewinnt, auch wenn der ältere später fertig wird.
        let older = Task { try await copier.copy([files[0]]) { _ in try await Task.sleep(for: .milliseconds(120)); return (target, Data("Alt".utf8)) } }
        try await Task.sleep(for: .milliseconds(20))
        let newer = try await copier.copy([files[1]]) { _ in (target, Data("Neu".utf8)) }
        let late = try await older.value
        XCTAssertEqual([newer, late], [.copied, .dropped]); XCTAssertEqual(board.string(forType: .string), "Neu")
    }

    /// Kopieren und sofort den Chat wechseln, um dort einzufügen: Die Ansicht ist weg, das Bild kommt trotzdem an.
    func testCopySurvivesLeavingTheChatButNotANewerClipboard() async throws {
        let bytes = data(image(30, 20)), url = try write("Bild.png", bytes), file = entry("Bild.png")
        let target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
        let board = board()
        func leaveWhileCopying() -> Task<ShelfCopier.Outcome, Error> {
            // Der Kopierer gehört der Ansicht. Nach dem Wechsel hält ihn nur noch der laufende Auftrag.
            let copier = ShelfCopier(board: board)
            return Task { try await copier.copy([file]) { _ in try await Task.sleep(for: .milliseconds(60)); return (target, bytes) } }
        }
        let outcome = try await leaveWhileCopying().value
        XCTAssertEqual(outcome, .copied); XCTAssertEqual(board.data(forType: .png), bytes)

        let late = leaveWhileCopying()
        try await Task.sleep(for: .milliseconds(25))
        board.clearContents(); board.setString("von woanders", forType: .string)
        let second = try await late.value
        XCTAssertEqual(second, .replaced)
        XCTAssertEqual(board.string(forType: .string), "von woanders"); XCTAssertNil(board.data(forType: .png))
    }

    /// In Chat A kopieren, sofort in Chat B kopieren: B gilt, auch wenn A zuerst fertig würde.
    func testNewerCopyFromAnotherChatWinsOverAFasterOlderOne() async throws {
        let url = try write("Notiz.txt", Data("A".utf8))
        let target = try RegieLocalText.Target(URL(fileURLWithPath: RegiePreviewPlan.localPath(url.path)))
        func view() -> RegieFilePreview { RegieFilePreview(project: nil, request: .constant(nil), chatID: UUID()) }
        XCTAssertTrue(view().copier === ShelfCopier.shared && view().copier === view().copier)

        let board = board(), copier = ShelfCopier(board: board), file = entry("Notiz.txt")
        let older = Task { try await copier.copy([file]) { _ in try await Task.sleep(for: .milliseconds(60)); return (target, Data("A".utf8)) } }
        try await Task.sleep(for: .milliseconds(20))
        let newer = Task { try await copier.copy([file]) { _ in try await Task.sleep(for: .milliseconds(160)); return (target, Data("B".utf8)) } }
        let outcomes = [try await older.value, try await newer.value]
        XCTAssertEqual(outcomes, [.dropped, .copied]); XCTAssertEqual(board.string(forType: .string), "B")
    }

    // MARK: 6 Vorschaubild

    func testNewVersionNeverShowsTheOldThumbnail() async throws {
        final class Model: ObservableObject { @Published var file: ChatFileShelf.Entry; init(_ file: ChatFileShelf.Entry) { self.file = file } }
        struct Tile: View {
            @ObservedObject var model: Model
            let thumbnails: ShelfThumbnails
            var body: some View { ShelfPicture(file: model.file, points: 60, thumbnails: thumbnails).frame(width: 60, height: 60) }
        }
        let id = UUID(), old = entry("Bild.png", [100, 100], digest: UUID().uuidString, id: id), new = entry("Bild.png", [100, 100], digest: UUID().uuidString, id: id)
        let thumbnails = ShelfThumbnails { [self] file, _ in
            if file.digest == new.digest { try await Task.sleep(for: .seconds(30)) }
            return image(100, 100, NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1))
        }
        let model = Model(old), (window, host) = window(Tile(model: model, thumbnails: thumbnails), CGSize(width: 60, height: 60))
        defer { window.contentView = nil; window.close() }
        func isRed() -> Bool {
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let color = rep.colorAt(x: rep.pixelsWide / 4, y: rep.pixelsHigh / 4)?.usingColorSpace(.deviceRGB) else { return false }
            return color.redComponent > 0.8 && color.greenComponent < 0.3
        }
        try await wait("altes Bild steht") { isRed() }
        model.file = new
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)); host.layoutSubtreeIfNeeded() }
        XCTAssertFalse(isRed(), "Bis die neue Fassung geladen ist, darf nicht das alte Bild unter ihrem Namen stehen")
    }

    // MARK: 7 bis 10 Großansicht

    func testLeavingWhileFullSizeLoadsAsksAgainLater() async throws {
        let files = [entry("a.png", [6000, 4000]), entry("b.png")], stage = PictureStage(), view = CGSize(width: 1000, height: 700)
        var asked: [Int] = []
        stage.open(files, at: files[0].id, source: source { [self] file, size, _ in
            if file.id == files[0].id { asked.append(size) }
            if size > 2048 { try? await Task.sleep(for: .milliseconds(80)) }
            return image(size > 2048 ? 6000 : 2048, 40)
        })
        try await wait { stage.images.count == 2 }
        stage.zoom.level = 6; stage.loadFull(files[0], view: view, scale: 2)
        try await wait { asked.last == 6000 }
        stage.step(1)
        try await Task.sleep(for: .milliseconds(200))
        stage.step(1); stage.zoom.level = 6
        try await wait("wieder scharf") { stage.loadFull(files[0], view: view, scale: 2); return stage.images[files[0].id]?.width == 6000 }
    }

    func testPreloadedNeighbourIsCheckedWhenItBecomesVisible() async throws {
        let files = (0..<4).map { entry("\($0).png") }, stage = PictureStage()
        var replaced: Set<UUID> = [], opened: [UUID] = []
        stage.open(files, at: files[0].id, source: source(unchanged: { !replaced.contains($0.id) }) { [self] file, _, seen in
            if seen { opened.append(file.id) }
            if replaced.contains(file.id), seen { throw PictureFailure(reason: .missing) }
            return image(30, 20)
        })
        try await wait { stage.images.count == 3 }
        replaced = [files[1].id]
        stage.step(1)
        try await wait("neu geprüft") { stage.problems[files[1].id]?.reason == .missing }
        XCTAssertNil(stage.images[files[1].id], "Das vorgeladene Bild einer ersetzten Datei bleibt nicht stehen")
        stage.step(1)
        try await wait { stage.images[files[2].id] != nil }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(opened.contains(files[2].id), "Unverändert heißt: nicht noch einmal entpacken")
    }

    /// Gelesen ist B schon, entpackt noch nicht. Dann wird die Datei ersetzt, und der Nutzer blättert zu B.
    func testPreloadStillRunningWhenShownIsCheckedAtTheEnd() async throws {
        let files = (0..<4).map { entry("\($0).png") }, stage = PictureStage(), b = files[1].id
        var replaced = false, checked = 0
        stage.open(files, at: files[0].id, source: source(unchanged: { file in
            if file.id == b { checked += 1 }
            return !(replaced && file.id == b)
        }) { [self] file, _, opened in
            guard file.id == b, !opened else { return image(file.id == b ? 40 : 30, 20) }
            try await Task.sleep(for: .milliseconds(120))
            return image(30, 20)
        })
        try await wait { stage.images[files[0].id] != nil }
        XCTAssertNil(stage.images[b])
        replaced = true
        stage.step(1)
        try await wait("neue Fassung") { stage.images[b]?.width == 40 }
        XCTAssertEqual(checked, 1)
    }

    func testFailedPictureIsTriedAgainOnReturn() async throws {
        let files = (0..<3).map { entry("\($0).png") }, stage = PictureStage()
        var missing = true
        stage.open(files, at: files[1].id, source: source { [self] file, _, _ in
            if file.id == files[1].id, missing { throw PictureFailure(reason: .missing) }
            return image(30, 20)
        })
        try await wait { stage.problems[files[1].id] != nil }
        stage.step(1); missing = false; stage.step(-1)
        try await wait("Datei ist wieder da") { stage.images[files[1].id] != nil }
        XCTAssertNil(stage.problems[files[1].id])
    }

    func testFastSteppingCancelsAndBoundsTheWork() async throws {
        let files = (0..<40).map { entry("\($0).png") }, stage = PictureStage()
        var running = 0, most = 0, started = 0, cancelled = 0
        stage.open(files, at: files[0].id, source: source { [self] _, _, _ in
            running += 1; started += 1; most = max(most, running)
            defer { running -= 1 }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { cancelled += 1; throw error }
            return image(30, 20)
        })
        for _ in 0..<25 { stage.step(1); try await Task.sleep(for: .milliseconds(4)) }
        XCTAssertLessThanOrEqual(most, PictureStage.parallel)
        XCTAssertGreaterThan(cancelled, 0)
        let active = try XCTUnwrap(stage.active?.id)
        try await wait("das zuletzt gewählte Bild kommt trotzdem") { stage.images[active] != nil }
        stage.step(5); try await Task.sleep(for: .milliseconds(10))
        stage.close()
        let before = started
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(running, 0, "Nach dem Schließen läuft nichts weiter"); XCTAssertEqual(started, before)
    }

    func testDamagedPictureKeepsItsCheckedFinderTarget() async throws {
        let shelf = ChatFileShelf(base: root, transient: { _ in false })
        let url = try write("Bild.png", data(image(60, 40)))
        let page = try await shelf.page(chat, intent: .picked(url)), file = try XCTUnwrap(page.state.current)
        try write("Bild.png", Data("kein Bild".utf8))
        do {
            _ = try await PictureLoader(shelf: shelf, chat: chat).load(file, 64, opened: true) { _ in }
            XCTFail("beschädigt")
        } catch let failure as PictureFailure {
            XCTAssertEqual(failure.reason, .image)
            XCTAssertEqual(failure.target?.url.lastPathComponent, "Bild.png")
            XCTAssertEqual(failure.target, try RegieLocalText.Target(try XCTUnwrap(failure.target?.url)))
        }
        // Gelöscht gibt es nichts zu zeigen.
        try FileManager.default.removeItem(at: url)
        do { _ = try await PictureLoader(shelf: shelf, chat: chat).load(file, 64, opened: true) { _ in }; XCTFail("fehlt") }
        catch let failure as PictureFailure { XCTAssertNil(failure.target) } catch let failure as RegieLocalText.Failure { XCTAssertEqual(failure, .missing) }
    }

    // MARK: 11 und 12 Übersicht

    func testReturnOpensOnlyWhatIsOnScreen() {
        let document = UUID(), picture = UUID()
        var browse = ShelfBrowse(); browse.cursor = document
        XCTAssertEqual(browse.target(in: [[document], [picture]]), document)
        XCTAssertNil(browse.target(in: [[picture]]), "Vom Filter ausgeblendet")
        browse.cursor = nil
        XCTAssertNil(browse.target(in: [[picture]]))
    }

    func testOnlyRowsStillOnScreenCountAsSeen() {
        let a = UUID(), b = UUID(), c = UUID()
        var seen = ShelfSeen()
        // Hinter einem offenen Dokument aufgebaut, dann aus dem Bild gerutscht.
        seen.show("eins", [a]); seen.show("zwei", [b]); seen.hide("eins")
        XCTAssertEqual(seen.due([a, b, c]), [b])
        // Steht die Reihe noch da und wird ein Bild erneut gezeigt, zählt es wieder.
        XCTAssertEqual(seen.due([b]), [b])
        seen.show("zwei", [c])
        XCTAssertEqual(seen.due([b, c]), [c])
    }

    // MARK: 13 Neu laden

    func testReloadRepeatsTheFailedDocument() async throws {
        let shelf = ChatFileShelf(base: root, transient: { _ in false }), reading = ShelfReading()
        let url = try write("Plan.md", Data("# Plan".utf8))
        let page = try await shelf.page(chat, intent: .picked(url)), id = try XCTUnwrap(page.state.selected)
        try FileManager.default.removeItem(at: url)
        reading.opened[chat] = id
        let (window, host) = window(RegieFilePreview(project: nil, request: .constant(nil), chatID: chat, shelf: shelf, reading: reading),
                                    CGSize(width: 460, height: 700))
        defer { window.contentView = nil; window.close() }
        var pressed = false
        for _ in 0..<150 where !pressed {
            host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20))
            // Erst wenn der Fehler zu sehen ist, kommt die Datei zurück.
            guard press("fileShelf.reload", in: host, only: true) else { continue }
            try write("Plan.md", Data("# Plan, wieder da".utf8))
            pressed = press("fileShelf.reload", in: host)
        }
        XCTAssertTrue(pressed, "„Neu laden“ steht da")
        for _ in 0..<60 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reading.opened[chat], id, "Dasselbe Dokument öffnet sich, nicht nur die Übersicht")
        XCTAssertFalse(press("fileShelf.reload", in: host, only: true), "Der Fehler ist weg")
    }

    // MARK: Gehaltenes ⌘W

    /// Gibt zurück, wie oft ⌘W bis zum Chat-Tab durchkäme.
    private func hold(_ stage: PictureStage, repeats: Int) throws -> Int {
        var reached = 0
        for index in 0...repeats {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: "w", charactersIgnoringModifiers: "w", isARepeat: index > 0, keyCode: 13))
            if !stage.takesCloseShortcut(isRepeat: event.isARepeat) { reached += 1 }
        }
        return reached
    }

    func testHeldCloseShortcutStopsAtTheStage() throws {
        let stage = PictureStage(), file = entry("a.png")
        func open() { stage.open([file], at: file.id, source: source { [self] _, _, _ in image(30, 20) }) }
        open()
        XCTAssertEqual(try hold(stage, repeats: 5), 0, "Der Chat-Tab dahinter bleibt offen"); XCTAssertFalse(stage.coversWindow)
        XCTAssertEqual(try hold(stage, repeats: 0), 1, "Neu gedrückt schließt ⌘W den Tab wie immer")
        XCTAssertEqual(try hold(stage, repeats: 2), 3, "Ohne Großansicht bleibt auch gehaltenes ⌘W, wie es war")

        stage.readsWide = true
        XCTAssertEqual(try hold(stage, repeats: 5), 0, "Dasselbe beim großen Dokument"); XCTAssertFalse(stage.coversWindow)

        // Ein Bild über einem großen Dokument: Einmal gedrückt schließt eins, nicht beide.
        stage.readsWide = true; open()
        XCTAssertEqual(try hold(stage, repeats: 5), 0); XCTAssertFalse(stage.isOpen); XCTAssertTrue(stage.readsWide)
    }

    // MARK: Tastatur zurück ins Terminal

    /// Der Name zählt: Die App erkennt Terminals an ihrer Klasse.
    private final class FakeTerminalView: NSView {
        var keys: [UInt16] = []
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
    }
    private struct TerminalHost: NSViewRepresentable {
        let view: FakeTerminalView
        func makeNSView(context: Context) -> FakeTerminalView { view }
        func updateNSView(_ view: FakeTerminalView, context: Context) {}
    }

    func testTerminalGetsTheKeyboardBackAndEscapeStopsNothingThere() async throws {
        let terminal = FakeTerminalView(), stage = PictureStage(), files = [entry("a.png"), entry("b.png")]
        let (window, host) = window(ZStack { TerminalHost(view: terminal); PictureStageHost(stage: stage) }, CGSize(width: 900, height: 600))
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        func key(_ code: UInt16, _ text: String, _ type: NSEvent.EventType = .keyDown, again: Bool = false, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                                      isARepeat: again, keyCode: code))
            if type == .keyDown { window.firstResponder?.keyDown(with: event) } else { window.firstResponder?.keyUp(with: event) }
        }
        func settle() async throws { for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(15)) } }

        for closing: (UInt16, String) in [(53, "\u{1b}"), (49, " ")] {
            terminal.keys = []
            XCTAssertTrue(window.makeFirstResponder(terminal))
            stage.open(files, at: files[0].id, source: source { [self] _, _, _ in image(30, 20) })
            try await settle()
            try key(closing.0, closing.1)
            XCTAssertFalse(stage.isOpen)
            try await settle()
            // Die Taste bleibt noch gedrückt: Ihre Wiederholungen gehören der geschlossenen Ansicht.
            for _ in 0..<3 { try key(closing.0, closing.1, again: true) }
            XCTAssertEqual(terminal.keys, [], "Ein gehaltenes Esc bräche sonst den laufenden Auftrag ab")
            try key(closing.0, closing.1, .keyUp)
            try await settle()
            XCTAssertTrue(window.firstResponder === terminal)
            try key(0, "a")
            XCTAssertEqual(terminal.keys, [0], "Das Terminal nimmt wieder Eingaben an")
        }

        // Kommt das Loslassen nie an, geht die nächste andere Taste trotzdem ins Terminal.
        terminal.keys = []
        stage.open(files, at: files[0].id, source: source { [self] _, _, _ in image(30, 20) })
        try await settle(); try key(53, "\u{1b}"); try await settle()
        while NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true) != nil {}
        try key(0, "a")
        XCTAssertTrue(window.firstResponder === terminal)
        // Sie läuft noch einmal durch die Beobachter der App. Direkt an die Ansicht gereicht, käme etwa
        // ⇧Eingabe dort unübersetzt an und schickte ab.
        let again = NSApp.nextEvent(matching: .keyDown, until: Date(timeIntervalSinceNow: 1), inMode: .default, dequeue: true)
        XCTAssertEqual(again?.keyCode, 0); XCTAssertEqual(terminal.keys, [])
        try key(1, "s")
        XCTAssertEqual(terminal.keys, [1])

        // Schließen per Maus gibt die Tastatur sofort zurück, auch nach ⌘C, dessen Loslassen nie ankommt.
        terminal.keys = []
        stage.open(files, at: files[0].id, source: source { [self] _, _, _ in image(30, 20) })
        try await settle(); try key(8, "c", again: false, .command); stage.close(); try await settle()
        XCTAssertTrue(window.firstResponder === terminal)
    }
}
