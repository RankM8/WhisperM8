import SwiftUI
import WebKit
import XCTest
@testable import WhisperM8

/// Die Dateien-Ansicht in einem echten Fenster (WM8-184): öffnen, blättern, vergleichen,
/// schließen, dazu das Tempo mit hundert Bildern.
@MainActor final class ChatFilesPanelTests: XCTestCase {
    private let chat = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUp() async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func entry(_ name: String, _ size: [Int] = [1536, 1024]) -> ChatFileShelf.Entry {
        .init(id: UUID(), path: "/Beispiel/" + name, date: Date(), stamp: .init(stat()), digest: Data(name.utf8), copy: nil, pixels: size)
    }
    private func image(_ width: Int, _ height: Int) -> CGImage { UISnapshotGallery.ShelfDemo.scene(1, width, height) }

    private func source(_ asked: @escaping (ChatFileShelf.Entry, Int) -> Void = { _, _ in }) -> PictureStageSource {
        PictureStageSource(chat: chat, thumbnails: ShelfThumbnails { _, _ in throw RegieLocalText.Failure.missing }, note: ShelfNote(),
                           picture: { [self] file, size, _ in
                               asked(file, size)
                               let longest = file.pixels?.max() ?? 1, factor = min(1, Double(size) / Double(longest))
                               return image(Int(Double(file.pixels![0]) * factor), Int(Double(file.pixels![1]) * factor))
                           }, pin: { _ in }, mention: { _ in true }, copy: { _ in }, reveal: { _ in }, info: { _ in }, remove: { _ in })
    }
    private func wait(_ message: String = "", _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), message, line: line)
    }

    // MARK: Modell der Großansicht

    func testStageStepsAroundAndKeepsOnlyNeighboursInMemory() async throws {
        let files = (0..<10).map { entry("\($0).png") }, stage = PictureStage()
        stage.open(files, at: files[0].id, source: source())
        XCTAssertTrue(stage.coversWindow)
        try await wait { stage.images.count == 3 }
        XCTAssertEqual(Set(stage.images.keys), [files[0].id, files[1].id, files[9].id])
        stage.zoom.level = 3
        stage.step(-1)
        XCTAssertEqual(stage.active?.id, files[9].id)
        XCTAssertEqual(stage.zoom, PictureZoom(), "Ein neues Bild beginnt eingepasst")
        stage.step(1); stage.step(1)
        XCTAssertEqual(stage.active?.id, files[1].id)
        try await wait { Set(stage.images.keys) == [files[0].id, files[1].id, files[2].id] }
        stage.leave()
        XCTAssertFalse(stage.coversWindow); XCTAssertTrue(stage.images.isEmpty)
    }

    func testFullResolutionIsLoadedWhenZoomedAndDroppedAfterwards() async throws {
        let files = [entry("a.png", [6000, 4000]), entry("b.png")], stage = PictureStage()
        var asked: [Int] = []
        stage.open(files, at: files[0].id, source: source { file, size in if file.id == files[0].id { asked.append(size) } })
        try await wait { stage.images[files[0].id] != nil }
        let view = CGSize(width: 1000, height: 700)
        stage.loadFull(files[0], view: view, scale: 2)
        XCTAssertEqual(asked, [2048], "Eingepasst reicht die Vorschau")
        stage.zoom.zoom(to: 4, at: nil, view: view, pixels: CGSize(width: 6000, height: 4000))
        stage.loadFull(files[0], view: view, scale: 2)
        try await wait { stage.images[files[0].id]?.width == 6000 }
        stage.step(1)
        XCTAssertNil(stage.images[files[0].id].flatMap { $0.width > 2048 ? $0 : nil }, "Die volle Auflösung bleibt nicht liegen")
    }

    func testOnlyAnOpenedPictureMayAdoptAChangedOriginal() async throws {
        let files = (0..<4).map { entry("\($0).png") }, stage = PictureStage()
        var adopted: [String] = []
        let base = source()
        let strict = PictureStageSource(chat: chat, thumbnails: base.thumbnails, note: base.note, picture: { [self] file, _, opened in
            guard file.id == files[1].id else { return image(30, 20) }
            guard opened else { throw RegieLocalText.Failure.changed }
            adopted.append(file.name); return image(30, 20)
        }, pin: { _ in }, mention: { _ in true }, copy: { _ in }, reveal: { _ in }, info: { _ in }, remove: { _ in })
        stage.open(files, at: files[0].id, source: strict)
        try await wait { stage.images.count == 2 }
        XCTAssertTrue(adopted.isEmpty, "Vorladen übernimmt nichts"); XCTAssertTrue(stage.problems.isEmpty)
        stage.step(1)
        try await wait { stage.images[files[1].id] != nil }
        XCTAssertEqual(adopted, ["1.png"])
        // Kleiner als gemerkt: höchstens ein Nachladen, keine Schleife.
        stage.zoom.level = 8
        for _ in 0..<5 {
            stage.loadFull(files[1], view: CGSize(width: 900, height: 600), scale: 2)
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThanOrEqual(adopted.count, 2)
    }

    func testCompareSharesZoomAndEachSideChoosesItsPicture() {
        let files = (0..<4).map { entry("\($0).png") }, stage = PictureStage()
        stage.compare(files, files[0].id, files[2].id, source: source())
        XCTAssertEqual(stage.visible.map(\.id), [files[0].id, files[2].id])
        stage.zoom.level = 2
        stage.step(1)
        XCTAssertEqual(stage.visible.map(\.id), [files[0].id, files[3].id], "Pfeile gelten der gewählten Seite")
        XCTAssertEqual(stage.zoom.level, 2, "Der Ausschnitt bleibt beim Blättern im Vergleich")
        stage.choose(secondSide: false); stage.pick(1)
        XCTAssertEqual(stage.visible.map(\.id), [files[1].id, files[3].id])
        stage.toggleComparing()
        XCTAssertEqual(stage.visible.map(\.id), [files[1].id])
    }

    func testStageFollowsTheShelfWithoutJumping() {
        var files = (0..<4).map { entry("\($0).png") }
        let stage = PictureStage()
        stage.open(files, at: files[2].id, source: source())
        let new = entry("neu.png")
        files[2].pinned = true
        stage.update([files[2], new, files[0], files[1], files[3]])
        XCTAssertEqual(stage.active?.id, files[2].id); XCTAssertEqual(stage.active?.pinned, true)
        XCTAssertEqual(stage.files.map(\.name), ["neu.png", "0.png", "1.png", "2.png", "3.png"])
        stage.update([new, files[0], files[3]])
        XCTAssertEqual(stage.active?.id, files[3].id, "Das nächste Bild rückt nach")
        stage.update([])
        XCTAssertFalse(stage.isOpen)
    }

    // MARK: Fenster

    private func window(_ view: some View, _ size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        return (window, host)
    }
    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { find(type, in: $0) }
    }

    func testStageTakesTheKeyboardAndGivesItBack() async throws {
        let files = [entry("a.png"), entry("b.png"), entry("c.png")], stage = PictureStage()
        let (window, host) = window(ZStack { TextField("", text: .constant("Entwurf")); PictureStageHost(stage: stage) }, CGSize(width: 900, height: 600))
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(find(NSTextField.self, in: host).first)
        XCTAssertTrue(window.makeFirstResponder(field))
        stage.open(files, at: files[0].id, source: source())
        try await wait("Tasten gehören der Großansicht") { host.layoutSubtreeIfNeeded(); return window.firstResponder is StageKeys.KeyView }
        func press(_ code: UInt16, _ text: String) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            window.firstResponder?.keyDown(with: event)
        }
        try press(124, ""); XCTAssertEqual(stage.active?.name, "b.png")
        try press(123, ""); try press(123, ""); XCTAssertEqual(stage.active?.name, "c.png")
        try press(24, "+"); XCTAssertGreaterThan(stage.zoom.level, 1)
        try press(9, "v"); XCTAssertTrue(stage.comparing)
        try press(7, "x"); XCTAssertTrue(stage.isOpen, "Unbekannte Tasten bleiben hier und gehen nicht in den Chat")
        try press(49, " "); XCTAssertFalse(stage.isOpen)
        try await wait("Fokus zurück") { host.layoutSubtreeIfNeeded(); return !(window.firstResponder is StageKeys.KeyView) }
    }

    /// Hinter der Großansicht und dem großen Dokument liegt ein Terminal. Kein Klick darf hindurchfallen.
    func testClicksReachTheStageAndNeverTheChatBehind() async throws {
        final class Behind: NSView {
            var clicks = 0
            override var acceptsFirstResponder: Bool { true }
            override func mouseDown(with event: NSEvent) { clicks += 1 }
            override func scrollWheel(with event: NSEvent) { clicks += 1 }
        }
        struct Terminal: NSViewRepresentable {
            let view: Behind
            func makeNSView(context: Context) -> Behind { view }
            func updateNSView(_ view: Behind, context: Context) {}
        }
        let behind = Behind(), stage = PictureStage(), size = CGSize(width: 900, height: 600)
        let files = [entry("a.png"), entry("b.png")]
        let document = ChatFilesPanelTests.Reader(stage: stage, file: entry("Plan.md"))
        let (window, host) = window(HStack(spacing: 0) {
            Terminal(view: behind)
            document.modifier(WideColumn(stage: stage, windowWidth: size.width)).frame(width: 300, alignment: .trailing).zIndex(2)
        }.frame(width: size.width, height: size.height).overlay { PictureStageHost(stage: stage) }, size)
        defer { window.contentView = nil; window.close() }
        // Wie AppKit: die oberste Ansicht unter dem Zeiger bekommt den Klick.
        func click(_ x: CGFloat, _ top: CGFloat) throws {
            let point = CGPoint(x: x, y: size.height - top)
            let hit = try XCTUnwrap(host.hitTest(point))
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                if kind == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
            }
        }
        func settle() async throws { for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(15)) } }
        try await settle()
        try click(200, 300); XCTAssertEqual(behind.clicks, 1, "Ohne Großansicht trifft der Klick das Terminal")

        stage.open(files, at: files[0].id, source: source())
        try await settle()
        try click(450, 260); try await settle()
        XCTAssertGreaterThan(stage.zoom.level, 1.5, "Klick ins Bild vergrößert")
        for (x, top) in [(300.0, 24.0), (5, 100), (100, 590), (200, 300)] { try click(x, top) }
        try await settle()
        XCTAssertEqual(behind.clicks, 1)
        // SwiftUI-Knöpfe lösen ohne sichtbares Fenster nicht aus; geprüft wird, dass sie den Klick bekommen.
        XCTAssertTrue(host.hitTest(CGPoint(x: size.width - 25, y: size.height - 24)) === host, "Schließen-Knopf liegt vor dem Klickfänger")
        stage.close(); try await settle()

        stage.readsWide = true
        try await settle()
        for (x, top) in [(20.0, 300.0), (200, 300), (400, 590), (30, 20)] { try click(x, top) }
        XCTAssertEqual(behind.clicks, 1, "Das große Dokument deckt den Chat ganz ab")
        XCTAssertTrue(window.firstResponder is StageKeys.KeyView)
        // Ein Chat, der dahinter startet, darf die Tastatur nicht behalten: nur echte Terminals zählen.
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.firstResponder?.keyDown(with: escape); try await settle()
        XCTAssertFalse(stage.coversWindow, "Esc führt in die Spalte zurück")
        try click(200, 300); XCTAssertEqual(behind.clicks, 2)
    }

    struct Reader: View {
        let stage: PictureStage, file: ChatFileShelf.Entry
        var body: some View { ChatFileReader(file: file, text: "# Plan", reveal: {}, wide: stage.readsWide, expand: { stage.readsWide.toggle() }) }
    }

    func testReadingLargeKeepsTheSameWebView() async throws {
        let stage = PictureStage()
        let reader = ReaderHTML(stage: stage, file: entry("Seite.html"))
        let (window, host) = window(HStack(spacing: 0) {
            Color.clear
            reader.modifier(WideColumn(stage: stage, windowWidth: 900)).frame(width: 300, alignment: .trailing)
        }.frame(width: 900, height: 600), CGSize(width: 900, height: 600))
        defer { window.contentView = nil; window.close() }
        try await wait("Webansicht") { host.layoutSubtreeIfNeeded(); return find(WKWebView.self, in: host).count == 1 }
        let web = try XCTUnwrap(find(WKWebView.self, in: host).first)
        XCTAssertLessThanOrEqual(web.frame.width, 300)
        stage.readsWide = true
        try await wait("ganze Breite") { host.layoutSubtreeIfNeeded(); return web.frame.width == 900 }
        XCTAssertTrue(find(WKWebView.self, in: host).first === web, "laufendes HTML darf nicht neu beginnen")
        stage.leave()
        try await wait("zurück in der Spalte") { host.layoutSubtreeIfNeeded(); return web.frame.width == 300 }
        XCTAssertTrue(find(WKWebView.self, in: host).first === web)
    }
    struct ReaderHTML: View {
        let stage: PictureStage, file: ChatFileShelf.Entry
        var body: some View { ChatFileReader(file: file, text: "<p>Seite</p>", reveal: {}, wide: stage.readsWide) }
    }

    /// Der ganze Weg mit echter Ablage: Der Chat zeigt Bilder, sie stehen als „neu“ in der
    /// Übersicht, ein gezeigtes Dokument öffnet sich in der Spalte, ein Bild nie von selbst groß.
    func testPresentedPictureStaysInTheOverviewAndDocumentOpens() async throws {
        let shelf = ChatFileShelf(base: root), stage = PictureStage(), reading = ShelfReading()
        func write(_ name: String, _ data: Data) throws -> String {
            let url = root.appendingPathComponent(name); try data.write(to: url); return url.path
        }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image(300, 200)).representation(using: .png, properties: [:]))
        let picture = try await shelf.page(chat, intent: .present(write("Bild.png", png)))
        final class Inbox: ObservableObject { @Published var request: RegieFileRequest? }
        struct Panel: View {
            @ObservedObject var inbox: Inbox
            let chat: UUID, shelf: ChatFileShelf, reading: ShelfReading, stage: PictureStage
            var body: some View { RegieFilePreview(project: nil, request: $inbox.request, chatID: chat, shelf: shelf, reading: reading, stage: stage) }
        }
        let inbox = Inbox()
        inbox.request = RegieFileRequest(chat: chat, url: root.appendingPathComponent("Bild.png"), page: picture)
        let (window, host) = window(Panel(inbox: inbox, chat: chat, shelf: shelf, reading: reading, stage: stage), CGSize(width: 460, height: 700))
        defer { window.contentView = nil; window.close() }
        try await wait("Bild in der Übersicht") { host.layoutSubtreeIfNeeded(); return !find(NSScrollView.self, in: host).isEmpty }
        XCTAssertFalse(stage.isOpen); XCTAssertNil(reading.opened[chat])
        var state = try await shelf.state(chat)
        XCTAssertEqual(state.unseen?.count, 1, "Ein Fenster im Hintergrund zählt nicht als gesehen")

        let document = try await shelf.page(chat, intent: .present(write("Plan.md", Data("# Plan".utf8))))
        inbox.request = RegieFileRequest(chat: chat, url: root.appendingPathComponent("Plan.md"), page: document)
        try await wait("Dokument offen") { host.layoutSubtreeIfNeeded(); return reading.opened[chat] == document.state.selected }
        state = try await shelf.state(chat)
        _ = try await shelf.remove(chat, id: document.state.selected, revision: state.revision)
        NotificationCenter.default.post(name: ChatFileShelf.changed, object: chat)
        try await wait("zurück zur Übersicht") { host.layoutSubtreeIfNeeded(); return reading.opened[chat] == nil }

        // Ein Dokument, das bei geschlossenem Reiter entfernt wurde, öffnet keine Fehlerseite.
        reading.opened[chat] = UUID()
        let (again, second) = self.window(Panel(inbox: Inbox(), chat: chat, shelf: shelf, reading: reading, stage: stage), CGSize(width: 460, height: 700))
        defer { again.contentView = nil; again.close() }
        try await wait("Übersicht statt Fehler") { second.layoutSubtreeIfNeeded(); return reading.opened[chat] == nil }
        // Ein Problem macht ein großes Dokument klein: Sonst verdeckte die Meldung den ganzen Chat.
        stage.readsWide = true
        let broken = try await shelf.page(chat, intent: .present(write("Paket.zip", Data([1, 2, 3]))))
        XCTAssertNotNil(broken.problem)
        inbox.request = RegieFileRequest(chat: chat, url: root.appendingPathComponent("Paket.zip"), page: broken)
        try await wait("wieder in der Spalte") { host.layoutSubtreeIfNeeded(); return !stage.readsWide }
    }

    /// Hundert Bilder: Regler, Scrollen und Vorschaubilder. Grenzen großzügig, die Zahlen stehen im Protokoll.
    func testHundredPicturesStayFluid() async throws {
        let shelf = ChatFileShelf(base: root, transient: { _ in false })
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image(1536, 1024)).representation(using: .png, properties: [:]))
        for index in 0..<100 {
            let url = root.appendingPathComponent("Bild \(index).png"); try png.write(to: url)
        }
        _ = try await shelf.pick(chat, urls: (0..<100).map { root.appendingPathComponent("Bild \($0).png") })
        let state = try await shelf.state(chat)
        XCTAssertEqual(state.files.count, 100)

        final class Model: ObservableObject { @Published var height = 88.0; @Published var browse = ShelfBrowse() }
        struct Gallery: View {
            @ObservedObject var model: Model
            let state: ChatFileShelf.State, thumbnails: ShelfThumbnails
            var body: some View {
                ShelfOverview(state: state, browse: $model.browse, thumbnails: thumbnails, new: [], actions: .init(), fixedHeight: model.height)
            }
        }
        let model = Model()
        var loads = 0
        let thumbnails = ShelfThumbnails { [chat] file, size in loads += 1; return try await shelf.picture(chat, file: file, maxPixels: size).image }
        let clock = ContinuousClock()
        let opened = clock.now
        let (window, host) = window(Gallery(model: model, state: state, thumbnails: thumbnails), CGSize(width: 460, height: 900))
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let first = opened.duration(to: clock.now)
        // Warten, bis die sichtbaren Kacheln fertig sind.
        var last = -1
        while last != loads { last = loads; try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded() }
        XCTAssertLessThan(loads, 60, "nur Sichtbares laden")
        let visible = loads

        func frames(_ count: Int, _ change: (Int) -> Void) async throws -> (median: Double, p95: Double, worst: Double) {
            var times: [Double] = []
            for step in 0..<count {
                let begin = clock.now
                change(step)
                // SwiftUI übernimmt Änderungen am Ende des Durchlaufs.
                RunLoop.main.run(until: Date().addingTimeInterval(0.0005))
                host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                let time = begin.duration(to: clock.now)
                times.append(Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1000)
                await Task.yield()
            }
            times.sort()
            return (times[times.count / 2], times[times.count * 95 / 100], times[times.count - 1])
        }
        let slider = try await frames(120) { model.height = 58 + Double($0) * 152 / 119 }
        model.height = 88; host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(find(NSScrollView.self, in: host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let end = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        XCTAssertGreaterThan(end, 1000)
        let scrolling = try await frames(150) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: end * CGFloat($0) / 149)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        print(String(format: "MESSUNG 100 Bilder: Aufbau %.0f ms, %d Vorschaubilder für den ersten Blick, Regler Median %.1f, 95 %% unter %.1f, längster Schritt %.1f ms, Scrollen Median %.1f, 95 %% unter %.1f, längster Schritt %.1f ms",
                     Double(first.components.attoseconds) / 1e15, visible, slider.median, slider.p95, slider.worst, scrolling.median, scrolling.p95, scrolling.worst))
        // Debug-Build: hier nur grobe Ausreißer fangen.
        XCTAssertLessThan(slider.median, 50); XCTAssertLessThan(scrolling.median, 50)
    }
}
