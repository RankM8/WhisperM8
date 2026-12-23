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

/// Was die Großansicht von der Ablage braucht. Lebt nur, solange sie offen ist.
@MainActor struct PictureStageSource {
    let chat: UUID
    let thumbnails: ShelfThumbnails
    let note: ShelfNote
    /// `true`, wenn der Nutzer das Bild wirklich ansieht. Nur dann darf ein geändertes Original übernommen werden.
    let picture: (ChatFileShelf.Entry, Int, Bool) async throws -> CGImage
    let pin: (ChatFileShelf.Entry) -> Void
    /// `true`, wenn die Namen im Eingabefeld stehen.
    let mention: ([ChatFileShelf.Entry]) -> Bool
    let copy: ([ChatFileShelf.Entry]) -> Void
    let reveal: (ChatFileShelf.Entry) -> Void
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
    private(set) var problems: [UUID: RegieLocalText.Failure] = [:]
    /// Je Bild der jüngste Auftrag. Ergebnisse älterer Aufträge verfallen.
    @ObservationIgnored private var loading: [UUID: UUID] = [:]
    /// Gezeigtes und seine Nachbarn. Alles andere darf nicht nachträglich in den Speicher.
    @ObservationIgnored private var kept: Set<UUID> = []
    /// Größte schon verlangte Kante. Fällt ein Bild kleiner aus als gemerkt, wird es nicht endlos nachgeladen.
    @ObservationIgnored private var asked: [UUID: Int] = [:]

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

    private func reset() {
        files = []; first = 0; second = 0; comparing = false; secondSide = false
        zoom = PictureZoom(); images = [:]; problems = [:]; loading = [:]; kept = []; asked = [:]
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
            images[file.id] = nil; problems[file.id] = nil; loading[file.id] = nil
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

    static func pixels(_ file: ChatFileShelf.Entry, _ image: CGImage?) -> CGSize {
        if let size = file.pixels, size.count == 2 { return CGSize(width: size[0], height: size[1]) }
        return image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 3, height: 2)
    }

    private func loadVisible() {
        guard isOpen else { return }
        let shown = visible
        // Nur Gezeigtes und die Nachbarn im Speicher halten, volle Auflösung nur für Gezeigtes.
        let near = comparing ? [] : [first - 1, first + 1].compactMap { entry(($0 + files.count) % files.count) }
        let keep = Set((shown + near).map(\.id))
        kept = keep
        let visibleIDs = Set(shown.map(\.id))
        images = images.filter { id, image in
            keep.contains(id) && (visibleIDs.contains(id) || max(image.width, image.height) <= Self.preview)
        }
        problems = problems.filter { keep.contains($0.key) }
        asked = asked.filter { images[$0.key] != nil }
        for file in shown + near where images[file.id] == nil { load(file, Self.preview) }
    }

    /// Nur für Bilder der Oberfläche: ohne Warten auf das Laden.
    func showForSnapshot(_ image: CGImage, for file: ChatFileShelf.Entry) { images[file.id] = image }

    /// Vergrößert der Nutzer über die Vorschau hinaus, kommt das Original nach.
    func loadFull(_ file: ChatFileShelf.Entry, view: CGSize, scale: CGFloat) {
        guard let image = images[file.id] else { return }
        let pixels = Self.pixels(file, image)
        guard zoom.needsFullImage(view: view, pixels: pixels, loaded: max(image.width, image.height), scale: scale) else { return }
        let size = PictureZoom.fullPixelSize(pixels)
        if asked[file.id] ?? 0 < size { load(file, size) }
    }

    private func load(_ file: ChatFileShelf.Entry, _ size: Int) {
        guard let source, loading[file.id] == nil else { return }
        let token = UUID()
        loading[file.id] = token; problems[file.id] = nil; asked[file.id] = size
        let opened = visible.contains { $0.id == file.id }
        Task { [weak self] in
            let result: Result<CGImage, Error>
            do { result = .success(try await source.picture(file, size, opened)) } catch { result = .failure(error) }
            guard let self, self.loading[file.id] == token else { return }
            self.loading[file.id] = nil
            guard self.kept.contains(file.id) else { return }
            switch result {
            case .success(let image):
                let near = self.visible.contains { $0.id == file.id } || size <= Self.preview
                if near, max(image.width, image.height) >= self.images[file.id].map({ max($0.width, $0.height) }) ?? 0 {
                    self.images[file.id] = image
                }
            case .failure(let error):
                guard self.images[file.id] == nil, self.visible.contains(where: { $0.id == file.id }) else { return }
                // Erst Nachbar, inzwischen angesehen: jetzt gilt es als geöffnet.
                if opened { self.problems[file.id] = error as? RegieLocalText.Failure ?? .storage } else { self.load(file, size) }
            }
        }
    }
}
