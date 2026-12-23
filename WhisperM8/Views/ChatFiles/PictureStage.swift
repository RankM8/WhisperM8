import AppKit
import Observation
import SwiftUI

/// Kurze Rückmeldung in Spalte und Großansicht.
@MainActor @Observable final class ShelfNote {
    private(set) var text: String?
    @ObservationIgnored private var turn = 0

    func show(_ text: String, seconds: Double = 3) {
        turn += 1; self.text = text
        let current = turn
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.turn == current { self?.text = nil }
        }
    }
}

/// Warum ein Bild nicht zu sehen ist. Das geprüfte Ziel erlaubt den Weg über den Finder.
struct PictureFailure: Error, Equatable {
    let reason: RegieLocalText.Failure
    var target: RegieLocalText.Target?
}

/// Lädt ein Bild der Ablage. Ein geändertes Original wird nur übernommen, wenn der Nutzer es ansieht.
struct PictureLoader {
    let shelf: ChatFileShelf
    let chat: UUID

    func load(_ file: ChatFileShelf.Entry, _ size: Int, opened: Bool,
              adopted: @MainActor (ChatFileShelf.State) -> Void) async throws -> CGImage {
        do { return try await shelf.picture(chat, file: file, maxPixels: size).image }
        catch ChatFileShelf.Failure.changed where opened {
            // Wie beim Klick auf ein Dokument: Das geänderte Original wird neu geprüft und übernommen.
            // Nie für die vorgeladenen Nachbarn, die hat niemand geöffnet.
            let next = try await shelf.page(chat, intent: .select(file.id))
            guard next.content?.image != nil, let entry = next.state.current else { throw PictureFailure(reason: next.problem ?? .changed, target: next.finderTarget) }
            await adopted(next.state)
            return try await shelf.picture(chat, file: entry, maxPixels: size).image
        }
    }
}

/// Was die Großansicht von der Ablage braucht. Lebt nur, solange sie offen ist.
@MainActor struct PictureStageSource {
    let chat: UUID
    let thumbnails: ShelfThumbnails
    let note: ShelfNote
    /// `true`, wenn der Nutzer das Bild wirklich ansieht. Nur dann darf ein geändertes Original übernommen werden.
    let picture: (ChatFileShelf.Entry, Int, Bool) async throws -> CGImage
    /// Steht auf der Platte noch genau die Fassung aus dem Index?
    var unchanged: (ChatFileShelf.Entry) async -> Bool = { _ in true }
    let pin: (ChatFileShelf.Entry) -> Void
    /// `true`, wenn die Namen im Eingabefeld stehen.
    let mention: ([ChatFileShelf.Entry]) -> Bool
    let copy: ([ChatFileShelf.Entry]) -> Void
    let reveal: (ChatFileShelf.Entry) -> Void
    /// Weg zum Finder für ein beschädigtes Bild. Prüft das gemerkte Ziel noch einmal.
    var revealTarget: (RegieLocalText.Target) -> Void = { _ in }
    let info: (ChatFileShelf.Entry) -> Void
    let remove: (ChatFileShelf.Entry) -> Void
}

/// Großansicht eines Chatfensters: Bilder über dem ganzen Fenster, dazu die Marke, ob ein
/// Dokument groß gelesen wird. Beobachtet wird sie nur von den kleinen Hüllen am Fensterrand,
/// nicht vom Fenster selbst.
@MainActor @Observable final class PictureStage {
    private(set) var source: PictureStageSource?
    private(set) var files: [ChatFileShelf.Entry] = []
    private(set) var first = 0
    private(set) var second = 0
    private(set) var comparing = false
    /// Im Vergleich die Seite, für die Filmstreifen und Knöpfe gelten.
    private(set) var secondSide = false
    var zoom = PictureZoom()
    /// Ein Dokument füllt das ganze Fenster.
    var readsWide = false
    /// ⌘F und Blättern im großen Dokument.
    @ObservationIgnored var find: (() -> Void)?
    @ObservationIgnored weak var wideScroll: NSScrollView?

    private(set) var images: [UUID: CGImage] = [:]
    private(set) var problems: [UUID: PictureFailure] = [:]
    private struct Job { let token: UUID, size: Int, opened: Bool, task: Task<Void, Never> }
    /// Je Bild der jüngste Auftrag. Ergebnisse älterer Aufträge verfallen.
    @ObservationIgnored private var jobs: [UUID: Job] = [:]
    /// Auch abgebrochene zählen, bis sie wirklich zu Ende sind: Ein begonnenes Entpacken hält nichts auf.
    @ObservationIgnored private var running = 0
    /// Verlangte volle Größe der gezeigten Bilder, und was dafür schon geladen wurde. Fällt ein Bild
    /// kleiner aus als gemerkt, wird es so nicht endlos nachgeladen.
    @ObservationIgnored private var wanted: [UUID: Int] = [:]
    @ObservationIgnored private var loaded: [UUID: Int] = [:]
    /// Nachbarn, die sich nicht vorladen ließen. Erst beim Ansehen gibt es einen neuen Versuch.
    @ObservationIgnored private var passed: Set<UUID> = []
    @ObservationIgnored private var lastVisible: Set<UUID> = []
    /// Der laufende Druck auf ⌘W hat hier schon etwas geschlossen.
    @ObservationIgnored private var closeHeld = false
    /// Laufende Prüfungen vorgeladener Bilder, je gezeigtem Bild höchstens eine.
    @ObservationIgnored private var checks: [UUID: Task<Void, Never>] = [:]

    var isOpen: Bool { source != nil }
    /// Verdeckt sie den Chat? Dann gehören Klicks, Scrollen und ⌘W ihr.
    var coversWindow: Bool { isOpen || readsWide }
    var active: ChatFileShelf.Entry? { entry(comparing && secondSide ? second : first) }
    var visible: [ChatFileShelf.Entry] { (comparing ? [first, second] : [first]).compactMap(entry) }

    private func entry(_ index: Int) -> ChatFileShelf.Entry? { files.indices.contains(index) ? files[index] : nil }

    // MARK: Öffnen und schließen

    func open(_ files: [ChatFileShelf.Entry], at id: UUID, source: PictureStageSource) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        reset()
        self.files = files; self.source = source; first = index
        loadVisible()
    }

    func compare(_ files: [ChatFileShelf.Entry], _ a: UUID, _ b: UUID, source: PictureStageSource) {
        open(files, at: a, source: source)
        guard isOpen, a != b, let index = files.firstIndex(where: { $0.id == b }) else { return }
        second = index; comparing = true; secondSide = true
        loadVisible()
    }

    func close() {
        guard isOpen else { return }
        source = nil; reset()
    }

    /// ⌘W und Esc: erst die Bilder, dann das große Dokument.
    func leave() { if isOpen { close() } else { readsWide = false } }

    /// ⌘W aus dem Fenster-Monitor. Schließt beim Drücken eins, Bild oder großes Dokument. Wird die
    /// Taste gehalten, enden ihre Wiederholungen hier und schließen nicht den Chat-Tab dahinter.
    /// `KeyRest` hilft dabei nicht: Der Monitor sieht ⌘W vor jeder Ansicht, und das Loslassen einer
    /// Taste mit ⌘ meldet macOS nicht. Deshalb beendet erst der nächste neue Druck die Sperre.
    func takesCloseShortcut(isRepeat: Bool) -> Bool {
        if isRepeat, closeHeld { return true }
        closeHeld = coversWindow
        if closeHeld { leave() }
        return closeHeld
    }

    private func reset() {
        files = []; first = 0; second = 0; comparing = false; secondSide = false
        zoom = PictureZoom(); images = [:]; problems = [:]
        for job in jobs.values { job.task.cancel() }
        for check in checks.values { check.cancel() }
        checks = [:]
        jobs = [:]; wanted = [:]; loaded = [:]; passed = []; lastVisible = []
    }

    // MARK: Blättern und vergleichen

    func step(_ by: Int) {
        guard files.count > 1 else { return }
        pick(((comparing && secondSide ? second : first) + by + files.count) % files.count)
    }

    func pick(_ index: Int) {
        guard files.indices.contains(index) else { return }
        if comparing && secondSide { second = index } else { first = index }
        // Im Vergleich bleibt der Ausschnitt stehen: Genau dafür blättert man dort.
        if !comparing { zoom = PictureZoom() }
        loadVisible()
    }

    func toggleComparing() {
        guard comparing || files.count > 1 else { return }
        comparing.toggle(); secondSide = comparing
        if second == first || !files.indices.contains(second) { second = (first + 1) % files.count }
        zoom = PictureZoom()
        loadVisible()
    }

    func choose(secondSide: Bool) { if comparing { self.secondSide = secondSide } }

    /// Neuer Stand der Ablage. Reihenfolge und Blick bleiben, Neues steht vorn.
    func update(_ next: [ChatFileShelf.Entry]) {
        guard isOpen else { return }
        let a = entry(first)?.id, b = entry(second)?.id
        let old = files
        let known = Set(old.map(\.id))
        let byID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        files = next.filter { !known.contains($0.id) } + old.compactMap { byID[$0.id] }
        guard !files.isEmpty else { close(); return }
        for file in old {
            // Neue Fassung oder weg: das alte Bild nicht weiter zeigen.
            guard byID[file.id].map({ !$0.sameVersion(file) }) ?? true else { continue }
            forget(file.id)
        }
        func place(_ id: UUID?, _ fallback: Int) -> Int {
            files.firstIndex { $0.id == id } ?? min(fallback, files.count - 1)
        }
        first = place(a, first); second = place(b, second)
        if comparing, first == second || files.count < 2 { comparing = false; secondSide = false; zoom = PictureZoom() }
        loadVisible()
    }

    // MARK: Laden

    static let preview = 2048
    /// So viele Bilder werden höchstens zugleich entpackt.
    static let parallel = 2

    static func pixels(_ file: ChatFileShelf.Entry, _ image: CGImage?) -> CGSize {
        if let size = file.pixels, size.count == 2 { return CGSize(width: size[0], height: size[1]) }
        return image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 3, height: 2)
    }

    /// Gezeigtes zuerst, dann die Nachbarn. Alles andere darf nicht in den Speicher.
    private var near: [ChatFileShelf.Entry] {
        comparing || files.count < 2 ? [] : [first + 1, first - 1].compactMap { entry(($0 + files.count) % files.count) }
    }

    private func forget(_ id: UUID) {
        jobs.removeValue(forKey: id)?.task.cancel()
        images[id] = nil; problems[id] = nil; wanted[id] = nil; loaded[id] = nil; passed.remove(id)
    }

    private func loadVisible() {
        guard isOpen else { return }
        let shown = visible, visibleIDs = Set(shown.map(\.id)), keep = visibleIDs.union(near.map(\.id))
        for id in Set(images.keys).union(jobs.keys).union(problems.keys) where !keep.contains(id) { forget(id) }
        // Volle Auflösung nur für Gezeigtes. Wer zurückkommt, darf sie neu verlangen.
        for id in keep where !visibleIDs.contains(id) {
            wanted[id] = nil
            if let job = jobs[id], job.size > Self.preview { job.task.cancel(); jobs[id] = nil }
            if let image = images[id], max(image.width, image.height) > Self.preview { images[id] = nil; loaded[id] = nil }
            else { loaded[id] = loaded[id].map { min($0, Self.preview) } }
        }
        passed.subtract(visibleIDs)
        for (id, check) in checks where !visibleIDs.contains(id) { check.cancel(); checks[id] = nil }
        for file in shown where !lastVisible.contains(file.id) {
            // Ein früherer Fehler kann behoben sein.
            problems[file.id] = nil
            if images[file.id] != nil { check(file) }
        }
        lastVisible = visibleIDs
        pump()
    }

    /// Ein vorgeladenes Bild kann inzwischen ersetzt sein. Wer es ansieht, bekommt die aktuelle Fassung.
    private func check(_ file: ChatFileShelf.Entry) {
        guard let source else { return }
        checks[file.id]?.cancel()
        checks[file.id] = Task { [weak self] in
            let same = await source.unchanged(file)
            guard let self, !Task.isCancelled else { return }
            self.checks[file.id] = nil
            guard !same, self.source?.chat == source.chat, let now = self.visible.first(where: { $0.id == file.id }),
                  now.sameVersion(file) else { return }
            self.forget(file.id)
            self.pump()
        }
    }

    /// Nur für Bilder der Oberfläche: ohne Warten auf das Laden.
    func showForSnapshot(_ image: CGImage, for file: ChatFileShelf.Entry) { images[file.id] = image }

    /// Vergrößert der Nutzer über die Vorschau hinaus, kommt das Original nach.
    func loadFull(_ file: ChatFileShelf.Entry, view: CGSize, scale: CGFloat) {
        guard let image = images[file.id] else { return }
        let pixels = Self.pixels(file, image)
        guard zoom.needsFullImage(view: view, pixels: pixels, loaded: max(image.width, image.height), scale: scale) else { return }
        guard visible.contains(where: { $0.id == file.id }) else { return }
        wanted[file.id] = PictureZoom.fullPixelSize(pixels)
        pump()
    }

    /// Startet, was noch fehlt, höchstens `parallel` zugleich.
    private func pump() {
        guard isOpen else { return }
        let shown = visible
        for file in shown + near where running < Self.parallel && jobs[file.id] == nil && problems[file.id] == nil && !passed.contains(file.id) {
            let opened = shown.contains { $0.id == file.id }
            if images[file.id] == nil { start(file, Self.preview, opened) }
            else if opened, let size = wanted[file.id], loaded[file.id] ?? 0 < size { start(file, size, opened) }
        }
    }

    private func start(_ file: ChatFileShelf.Entry, _ size: Int, _ opened: Bool) {
        guard let source else { return }
        let token = UUID()
        running += 1
        let task = Task { [weak self] in
            let result: Result<CGImage, Error>
            do { result = .success(try await source.picture(file, size, opened)) } catch { result = .failure(error) }
            guard let self else { return }
            self.running -= 1
            self.finish(file, token, result)
            self.pump()
        }
        jobs[file.id] = Job(token: token, size: size, opened: opened, task: task)
    }

    private func finish(_ file: ChatFileShelf.Entry, _ token: UUID, _ result: Result<CGImage, Error>) {
        guard let job = jobs[file.id], job.token == token else { return }
        jobs[file.id] = nil
        switch result {
        case .success(let image):
            loaded[file.id] = job.size
            if max(image.width, image.height) >= images[file.id].map({ max($0.width, $0.height) }) ?? 0 { images[file.id] = image }
            // Als Nachbar gelesen, inzwischen angesehen: Seitdem kann die Datei ersetzt sein.
            if !job.opened, visible.contains(where: { $0.id == file.id }) { check(file) }
        case .failure(let error):
            // Die Vorschau bleibt stehen. Der nächste Zoom versucht es noch einmal.
            guard images[file.id] == nil else { wanted[file.id] = nil; return }
            if job.opened { problems[file.id] = error as? PictureFailure ?? PictureFailure(reason: error as? RegieLocalText.Failure ?? .storage) }
            // Erst Nachbar, inzwischen angesehen: Jetzt gilt es als geöffnet, `pump` versucht es neu.
            else if !visible.contains(where: { $0.id == file.id }) { passed.insert(file.id) }
        }
    }
}
