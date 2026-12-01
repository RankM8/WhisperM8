import AppKit
import XCTest
@testable import WhisperM8

/// Projektlogos: Quelle, Laden, Zuschnitt und Neuladen bei geänderten Dateien.
@MainActor
final class ProjectIconCacheTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProjectIconCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helfer

    /// `bands`: senkrechte, gleich breite Streifen von links nach rechts.
    private func png(_ bands: [NSColor], width: Int = 30, height: Int = 30) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let band = CGFloat(width) / CGFloat(bands.count)
        for (index, color) in bands.enumerated() {
            color.setFill()
            NSRect(x: CGFloat(index) * band, y: 0, width: band, height: CGFloat(height)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private enum Tone: Equatable { case red, green, blue, none }

    private func tone(_ image: CGImage?, x: Double = 0.5) -> Tone {
        guard let image, let color = NSBitmapImageRep(cgImage: image)
            .colorAt(x: Int(Double(image.width) * x), y: image.height / 2) else { return .none }
        let parts = [(color.redComponent, Tone.red), (color.greenComponent, .green), (color.blueComponent, .blue)]
        return parts.max { $0.0 < $1.0 }?.1 ?? .none
    }

    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [CGImage?] = []
        private var main = false
        func append(_ image: CGImage?) {
            lock.lock(); defer { lock.unlock() }
            stored.append(image)
            main = main || Thread.isMainThread
        }
        var images: [CGImage?] { lock.lock(); defer { lock.unlock() }; return stored }
        var sawMainThread: Bool { lock.lock(); defer { lock.unlock() }; return main }
    }

    private func makeLoader(_ candidates: [URL]) -> (ProjectIconLoader, Received) {
        let received = Received()
        let loader = ProjectIconLoader(
            candidates: candidates.map { .init(path: $0.path, folder: folder.path) }, settle: .milliseconds(40)) {
            received.append($0)
        }
        return (loader, received)
    }

    /// Ersetzt das Lesen: zählt die Versuche und kann sie scheitern lassen.
    private final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var failures = 0
        func fail(_ times: Int) { lock.lock(); failures = times; lock.unlock() }
        var attempts: Int { lock.lock(); defer { lock.unlock() }; return count }
        func read(_ path: String) -> CGImage? {
            lock.lock()
            count += 1
            let fails = failures > 0
            if fails { failures -= 1 }
            lock.unlock()
            return fails ? nil : ProjectIconLoader.thumbnail(at: path)
        }
    }

    private func makeLoader(_ logo: URL, reader: Reader) -> (ProjectIconLoader, Received) {
        let received = Received()
        let loader = ProjectIconLoader(
            candidates: [.init(path: logo.path, folder: folder.path)], settle: .milliseconds(40),
            read: { reader.read($0) }, onChange: { received.append($0) })
        return (loader, received)
    }

    private func wait(_ message: String, until condition: () -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    /// Bis `value` über drei Wartefenster (je dreimal `settle` und eine leere
    /// Queue) gleich bleibt. Unter Last länger, statt fest zu schlafen.
    private func quiet(_ value: () -> Int) async throws -> Int {
        var last = value(), calm = 0
        for _ in 0..<60 where calm < 3 {
            try await Task.sleep(for: .milliseconds(120))
            await ProjectIconLoader.drained()
            let now = value()
            calm = now == last ? calm + 1 : 0
            last = now
        }
        return last
    }

    // MARK: Quelle

    func testOnlyProjectsWithAnIconHaveASource() throws {
        XCTAssertNil(ProjectIconCache.Source(AgentProject(name: "p", path: "/p")))
        XCTAssertNil(ProjectIconCache.Source(AgentProject(
            name: "p", path: "/p", iconRelativePath: "", customIconAbsolutePath: "")))
        let both = AgentProject(name: "p", path: "/p", iconRelativePath: "public/a.png", customIconAbsolutePath: "/x/b.png")
        XCTAssertEqual(try XCTUnwrap(ProjectIconCache.Source(both)).candidates,
                       [.init(path: "/x/b.png", folder: nil), .init(path: "/p/public/a.png", folder: "/p")],
                       "Das gewählte Bild geht vor, Ordner werden nur im Projekt beobachtet")
        let slash = AgentProject(name: "p", path: "/p/", iconRelativePath: "a.png")
        XCTAssertEqual(try XCTUnwrap(ProjectIconCache.Source(slash)).candidates, [.init(path: "/p/a.png", folder: "/p")])
        let outside = AgentProject(name: "p", path: "/p", iconRelativePath: "../a.png")
        XCTAssertNil(try XCTUnwrap(ProjectIconCache.Source(outside)).candidates[0].folder)
    }

    /// Umbenennen oder ein anderer Branch lädt das Logo nicht neu.
    func testTheSourceIgnoresEverythingButThePaths() {
        var project = AgentProject(name: "p", path: "/p", iconRelativePath: "a.png")
        let before = ProjectIconCache.Source(project)
        project.name = "neu"
        project.lastBranch = "main"
        project.updatedAt = Date().addingTimeInterval(60)
        XCTAssertEqual(ProjectIconCache.Source(project), before)
        project.iconRelativePath = "b.png"
        XCTAssertNotEqual(ProjectIconCache.Source(project), before)
    }

    // MARK: Zwischenspeicher

    func testTheCacheReturnsAtOnceAndFillsInLater() async throws {
        try png([.red]).write(to: folder.appendingPathComponent("logo.png"))
        let cache = ProjectIconCache(notificationCenter: NotificationCenter())
        let project = AgentProject(name: "p", path: folder.path, iconRelativePath: "logo.png")
        let entry = try XCTUnwrap(cache.entry(for: project))
        XCTAssertNil(entry.image, "Der erste Aufruf liest nichts")
        try await wait("Das Logo kommt nach") { entry.image != nil }
        XCTAssertTrue(cache.entry(for: project) === entry, "Danach kommt es aus dem Speicher")
        XCTAssertNil(cache.entry(for: AgentProject(name: "q", path: folder.path)))
    }

    /// Ohne Dateiereignis (Netzlaufwerk, umgehängter Symlink) hilft der Blick beim Aktivieren.
    func testActivatingTheAppFindsARetargetedSymlink() async throws {
        let first = folder.appendingPathComponent("a.png"), second = folder.appendingPathComponent("b.png")
        try png([.red]).write(to: first)
        try png([.blue]).write(to: second)
        let link = folder.appendingPathComponent("logo.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        let center = NotificationCenter()
        let cache = ProjectIconCache(notificationCenter: center)
        let entry = try XCTUnwrap(cache.entry(for: AgentProject(
            name: "p", path: folder.path, iconRelativePath: "logo.png")))
        try await wait("Das Logo wird geladen") { entry.image != nil }
        let before = entry.image
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await wait("Das neue Ziel wird geladen") { entry.image != nil && entry.image !== before }
    }

    // MARK: Laden

    func testLoadsOffTheMainThreadAndReadsOnlyOnce() async throws {
        let logo = folder.appendingPathComponent("logo.png")
        try png([.red]).write(to: logo)
        let reader = Reader()
        let (loader, received) = makeLoader(logo, reader: reader)
        loader.refresh()
        try await wait("Geladen") { received.images.count == 1 }
        XCTAssertEqual(tone(received.images[0]), .red)
        XCTAssertFalse(received.sawMainThread)
        for _ in 0..<5 { loader.refresh() }
        _ = try await quiet { reader.attempts }
        XCTAssertEqual(reader.attempts, 1, "Unverändert: kein neuer Leseversuch")
        XCTAssertEqual(received.images.count, 1, "und nichts neu zeichnen")
    }

    /// Wie in der App: Beim gewählten Bild wird kein Ordner beobachtet, sein
    /// Auftauchen findet erst der nächste Blick (beim Aktivieren).
    func testFallsBackToTheProjectIconAndBack() async throws {
        let custom = folder.appendingPathComponent("custom.png")
        try png([.blue]).write(to: folder.appendingPathComponent("logo.png"))
        let source = try XCTUnwrap(ProjectIconCache.Source(AgentProject(
            name: "p", path: folder.path, iconRelativePath: "logo.png", customIconAbsolutePath: custom.path)))
        let received = Received()
        let loader = ProjectIconLoader(candidates: source.candidates, settle: .milliseconds(40)) { received.append($0) }
        loader.refresh()
        try await wait("Ohne gewähltes Bild gilt das aus dem Projekt") { self.tone(received.images.last ?? nil) == .blue }
        try png([.red]).write(to: custom)
        loader.refresh()
        try await wait("Taucht das gewählte auf, gilt es") { self.tone(received.images.last ?? nil) == .red }
    }

    /// Quadratisch, füllend und mittig wie in `ProjectAvatar`, und klein im Speicher.
    func testWideIconsAreCroppedInTheMiddle() throws {
        let logo = folder.appendingPathComponent("wide.png")
        try png([.red, .green, .blue], width: 900, height: 300).write(to: logo)
        let image = try XCTUnwrap(ProjectIconLoader.thumbnail(at: logo.path))
        XCTAssertEqual([image.width, image.height], [ProjectIconLoader.pixelSide, ProjectIconLoader.pixelSide])
        for x in [0.05, 0.5, 0.95] { XCTAssertEqual(tone(image, x: x), .green) }
    }

    func testReadsSVG() throws {
        let logo = folder.appendingPathComponent("logo.svg")
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#0000ff"/></svg>"##.utf8)
            .write(to: logo)
        XCTAssertEqual(tone(ProjectIconLoader.thumbnail(at: logo.path)), .blue)
    }

    /// Nie ein Bild gehabt: Der Buchstabe steht schon da, zu melden ist nichts.
    /// Wird die Datei heil, kommt das Logo.
    func testABrokenFileIsTriedAgain() async throws {
        let logo = folder.appendingPathComponent("logo.png")
        try Data([0x89]).write(to: logo)
        let (loader, received) = makeLoader([logo])
        loader.refresh()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(received.images.isEmpty)
        try png([.red]).write(to: logo)
        try await wait("Das heile Logo kommt") { self.tone(received.images.last ?? nil) == .red }
    }

    /// Nicht lesbar ist nicht dasselbe wie geändert: Sobald es wieder geht,
    /// reicht ein neuer Blick, auch wenn die Datei gleich geblieben ist.
    func testAnUnreadableFileIsNotRemembered() async throws {
        let logo = folder.appendingPathComponent("logo.png")
        try png([.red]).write(to: logo)
        XCTAssertEqual(chmod(logo.path, 0), 0)
        let reader = Reader()
        let (loader, received) = makeLoader(logo, reader: reader)
        loader.refresh()
        try await wait("Erster Versuch") { reader.attempts >= 1 }
        // Auch das Beobachten scheitert hier; trotzdem hört es von selbst auf.
        let attempts = try await quiet { reader.attempts }
        XCTAssertTrue(received.images.isEmpty)
        XCTAssertTrue((1...5).contains(attempts), "\(attempts) Versuche")
        try await Task.sleep(for: .milliseconds(200))
        await ProjectIconLoader.drained()
        XCTAssertEqual(reader.attempts, attempts, "Danach wird nicht weiter versucht")
        XCTAssertEqual(chmod(logo.path, 0o600), 0)
        loader.refresh()
        try await wait("Beim nächsten Blick ist es da") { self.tone(received.images.last ?? nil) == .red }
    }

    /// Wechselt auf einem Laufwerk bei jedem Blick nur die Datei-Kennung,
    /// zählen die Leseversuche weiter und enden. Als geändert gilt sie trotzdem.
    func testANewFileIDAloneDoesNotRestartTheAttempts() throws {
        let logo = folder.appendingPathComponent("logo.png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func replace(_ bytes: [UInt8]) throws -> ProjectIconLoader.Stamp {
            let copy = logo.appendingPathExtension("neu")
            try Data(bytes).write(to: copy)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: copy.path)
            XCTAssertEqual(rename(copy.path, logo.path), 0)
            return try XCTUnwrap(ProjectIconLoader.Stamp(logo.path))
        }
        let first = try replace([0x89]), second = try replace([0x89]), longer = try replace([0x89, 0x50])
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSameContent(as: second))
        XCTAssertFalse(second.hasSameContent(as: longer))
    }

    /// Während ein neues Bild noch nicht lesbar ist, bleibt das alte stehen.
    /// Das gilt auch für eine ersetzte Datei, deren Beobachtung neu entsteht.
    func testTheOldIconStaysUntilTheNewOneIsReadable() async throws {
        for options in [Data.WritingOptions(), .atomic] {
            let logo = folder.appendingPathComponent("logo-\(options.rawValue).png")
            try png([.red]).write(to: logo)
            let reader = Reader()
            let (loader, received) = makeLoader(logo, reader: reader)
            loader.refresh()
            try await wait("Erstes Bild") { received.images.count == 1 }
            reader.fail(2)
            try png([.blue]).write(to: logo, options: options)
            try await wait("Das neue Bild") { self.tone(received.images.last ?? nil) == .blue }
            XCTAssertFalse(received.images.contains { $0 == nil }, "Dazwischen kommt kein Buchstabe")

            reader.fail(.max)
            let before = reader.attempts
            try png([.green]).write(to: logo, options: options)
            try await wait("Bleibt es unlesbar, steht dort der Buchstabe") { received.images.last! == nil }
            let stopped = try await quiet { reader.attempts }
            XCTAssertLessThanOrEqual(stopped - before, 6, "Danach wird nicht weiter versucht")
            try await Task.sleep(for: .milliseconds(200))
            await ProjectIconLoader.drained()
            XCTAssertEqual(reader.attempts, stopped)
            withExtendedLifetime(loader) {}
        }
    }

    /// Eine benannte Pipe würde beim Lesen hängen, und mit ihr alle Logos.
    func testANamedPipeDoesNotBlockOtherIcons() async throws {
        let pipe = folder.appendingPathComponent("pipe.png")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        let logo = folder.appendingPathComponent("logo.png")
        try png([.red]).write(to: logo)
        let (blocked, fromPipe) = makeLoader([pipe])
        let (loader, received) = makeLoader([logo])
        blocked.refresh()
        loader.refresh()
        try await wait("Das andere Logo kommt an") { received.images.count == 1 }
        XCTAssertTrue(fromPipe.images.isEmpty)
    }

    // MARK: Neuladen

    func testReloadsWhenTheFileIsRewrittenReplacedDeletedAndBack() async throws {
        let dist = folder.appendingPathComponent("web/dist", isDirectory: true)
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
        let logo = dist.appendingPathComponent("logo.png")
        try png([.red]).write(to: logo)
        let (loader, received) = makeLoader([logo])
        func last() -> Tone { tone(received.images.last ?? nil) }
        loader.refresh()
        try await wait("Erstes Bild") { last() == .red }

        let handle = try FileHandle(forWritingTo: logo)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: try png([.blue]))
        try handle.close()
        try await wait("An Ort und Stelle überschrieben") { last() == .blue }

        try png([.green]).write(to: logo, options: .atomic)
        try await wait("Durch eine neue Datei ersetzt") { last() == .green }

        try FileManager.default.removeItem(at: folder.appendingPathComponent("web"))
        try await wait("Mit dem Ordner gelöscht: wieder der Buchstabe") { received.images.count > 2 && received.images.last! == nil }

        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
        try png([.red]).write(to: logo)
        try await wait("Neu gebaut: Das Logo ist wieder da") { last() == .red }
    }

    /// Welche Dateien dieses Prozesses gerade `url` meinen.
    private func descriptors(_ url: URL) throws -> [Int32] {
        let path = try XCTUnwrap(realpath(url.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        // Nur die offenen: Die Obergrenze des Prozesses kann in die Millionen gehen.
        let open = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd")
        return open.compactMap { Int32($0) }.filter { descriptor in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &buffer) == 0 && String(cString: buffer) == path
        }
    }

    /// Je Logo eine offene Datei, und kein Chat-Prozess erbt sie. Ein neuer
    /// Blick öffnet sie nicht noch einmal.
    func testKeepsOneDescriptorThatChildrenDoNotInherit() async throws {
        let logo = folder.appendingPathComponent("logo.png")
        try png([.red]).write(to: logo)
        var (loader, received): (ProjectIconLoader?, Received) = makeLoader([logo])
        loader?.refresh()
        try await wait("Geladen") { received.images.count == 1 }
        await ProjectIconLoader.drained()
        let open = try descriptors(logo)
        XCTAssertEqual(open.count, 1)
        for descriptor in open {
            XCTAssertNotEqual(fcntl(descriptor, F_GETFD) & FD_CLOEXEC, 0, "Chat-Prozesse dürfen sie nicht erben")
        }
        for _ in 0..<20 {
            loader?.refresh()
            XCTAssertEqual(try descriptors(logo), open, "Dieselbe Datei bleibt offen")
        }
        loader = nil
        try await wait("Nach dem Ende ist sie geschlossen") { (try? descriptors(logo).isEmpty) == true }
    }

    /// Ein anderes Logo oder ein gelöschtes Projekt gibt das alte frei.
    func testTheCacheLetsGoOfOldIcons() async throws {
        let first = folder.appendingPathComponent("a.png"), second = folder.appendingPathComponent("b.png")
        try png([.red]).write(to: first)
        try png([.blue]).write(to: second)
        let cache = ProjectIconCache(notificationCenter: NotificationCenter())
        var project = AgentProject(name: "p", path: folder.path, iconRelativePath: "a.png")
        func isOpen(_ url: URL) -> Bool { ((try? descriptors(url)) ?? []).isEmpty == false }

        _ = cache.entry(for: project)
        try await wait("Erstes Logo") { isOpen(first) }
        project.iconRelativePath = "b.png"
        _ = cache.entry(for: project)
        try await wait("Gewechselt") { isOpen(second) && !isOpen(first) }
        project.iconRelativePath = nil
        XCTAssertNil(cache.entry(for: project))
        try await wait("Entfernt") { !isOpen(second) }

        project.iconRelativePath = "a.png"
        _ = cache.entry(for: project)
        try await wait("Wieder da") { isOpen(first) }
        cache.forget(project.id)
        try await wait("Projekt gelöscht") { !isOpen(first) }
    }

    /// Höchstens `watchLimit` Logos halten eine Datei offen: die zuletzt
    /// gezeichneten. Die übrigen laden trotzdem, nur ohne Beobachtung. Wer in
    /// derselben Reihenfolge neu zeichnet, öffnet und schließt nichts.
    func testOnlyTheMostRecentlyDrawnIconsAreWatched() async throws {
        let names = ["a", "b", "c", "d"]
        for (name, color) in zip(names, [NSColor.red, .green, .blue, .red]) {
            try png([color]).write(to: folder.appendingPathComponent("\(name).png"))
        }
        let cache = ProjectIconCache(notificationCenter: NotificationCenter(), watchLimit: 2)
        let projects = names.map { AgentProject(name: $0, path: folder.path, iconRelativePath: "\($0).png") }
        func isOpen(_ index: Int) -> Bool {
            ((try? descriptors(folder.appendingPathComponent("\(names[index]).png"))) ?? []).isEmpty == false
        }
        func draw(_ indices: [Int]) -> [ProjectIconCache.Entry] {
            let entries = indices.compactMap { cache.entry(for: projects[$0]) }
            cache.rebalance()
            return entries
        }

        let entries = draw([0, 1, 2])
        try await wait("Alle drei laden") { entries.allSatisfy { $0.image != nil } }
        try await wait("Nur die letzten zwei sind offen") { !isOpen(0) && isOpen(1) && isOpen(2) }
        XCTAssertEqual(cache.watchedCount, 2)

        for _ in 0..<5 { _ = draw([0, 1, 2]) }
        await ProjectIconLoader.drained()
        XCTAssertFalse(isOpen(0), "Gleiche Reihenfolge: nichts wechselt")
        XCTAssertTrue(isOpen(1) && isOpen(2))

        _ = draw([0])
        try await wait("Neu gezeichnet: a ist offen, b nicht mehr") { isOpen(0) && !isOpen(1) && isOpen(2) }
        let late = try XCTUnwrap(draw([3]).first)
        try await wait("Auch ein neues Logo über der Grenze lädt") { late.image != nil }
        try await wait("und verdrängt das älteste") { isOpen(3) && isOpen(0) && !isOpen(2) }
        XCTAssertEqual(cache.watchedCount, 2)
    }

    /// Ein gelöschtes Projekt gibt seine Datei frei, auch ohne `forget`, und
    /// eine Ansicht mit dem alten Projekt öffnet sie nicht wieder.
    func testADeletedProjectStaysClosed() async throws {
        let logo = folder.appendingPathComponent("a.png")
        try png([.red]).write(to: logo)
        let cache = ProjectIconCache(notificationCenter: NotificationCenter())
        let project = AgentProject(name: "p", path: folder.path, iconRelativePath: "a.png")
        func isOpen() -> Bool { ((try? descriptors(logo)) ?? []).isEmpty == false }

        _ = cache.entry(for: project)
        try await wait("Geöffnet") { isOpen() }
        cache.keep(only: [project.id])
        await ProjectIconLoader.drained()
        XCTAssertTrue(isOpen(), "Noch da: bleibt offen")
        cache.keep(only: [])
        try await wait("Nicht mehr im Workspace: geschlossen") { !isOpen() }
        XCTAssertNil(cache.entry(for: project), "Das alte Projekt bekommt den Buchstaben")
        await ProjectIconLoader.drained()
        XCTAssertFalse(isOpen())
        cache.keep(only: [project.id])
        XCTAssertNotNil(cache.entry(for: project), "Wieder da: wieder ein Logo")
        try await wait("und wieder beobachtet") { isOpen() }
    }
}
