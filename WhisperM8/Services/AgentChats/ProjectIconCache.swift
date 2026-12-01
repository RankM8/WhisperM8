import AppKit
import Observation

/// Projektlogos im Speicher. Seitenleiste, Tabs und Kacheln zeichnen sie oft
/// neu; gelesen, verkleinert und beobachtet wird abseits des Main Threads.
/// Bis das erste Bild da ist, zeigt `ProjectAvatar` den Buchstaben.
///
/// Beobachtet werden höchstens `watchLimit` Logos, die zuletzt gezeichneten.
/// Jede Beobachtung hält eine Datei offen, und die App darf ab Werk nur 256
/// öffnen; die braucht sie vor allem für Chats (`forkpty`). Die übrigen Logos
/// sieht sie nur nach, wenn sie nach vorn kommt.
@MainActor
final class ProjectIconCache {
    static let shared = ProjectIconCache()
    nonisolated static let defaultWatchLimit = 64

    /// Woher ein Logo kommt. Nur gespeicherte Werte, kein Dateizugriff: Der
    /// Schlüssel entsteht bei jeder Auswertung einer Ansicht.
    struct Source: Hashable, Sendable {
        let custom: String?
        let root: String
        let relative: String?

        /// `nil` = das Projekt hat kein Logo.
        init?(_ project: AgentProject) {
            custom = project.customIconAbsolutePath.flatMap { $0.isEmpty ? nil : $0 }
            relative = project.iconRelativePath.flatMap { $0.isEmpty ? nil : $0 }
            guard custom != nil || relative != nil else { return nil }
            root = relative == nil ? "" : project.path
        }

        /// In Vorrang-Reihenfolge: gewähltes Bild vor dem aus dem Projekt.
        /// Fehlt eine Datei, gilt die nächste. Ordner werden nur im Projekt
        /// beobachtet, nie etwa „Downloads“: Das könnte nach Rechten fragen.
        var candidates: [ProjectIconLoader.Candidate] {
            var result: [ProjectIconLoader.Candidate] = []
            if let custom { result.append(.init(path: custom, folder: nil)) }
            if let relative {
                // Ohne Schrägstrich am Ende, wie ihn auch `path` bekommt.
                let folder = (root as NSString).appendingPathComponent("")
                let leavesProject = relative.split(separator: "/").contains("..")
                result.append(.init(path: (folder as NSString).appendingPathComponent(relative),
                                    folder: leavesProject ? nil : folder))
            }
            return result
        }
    }

    /// Ein Objekt je Logo: Ein neues Bild zeichnet nur dessen Ansichten neu.
    @MainActor
    @Observable
    final class Entry {
        fileprivate(set) var image: NSImage?
        @ObservationIgnored fileprivate var loader: ProjectIconLoader?
    }

    private struct Slot {
        let source: Source
        let entry: Entry
        /// Wann zuletzt gezeichnet, als laufende Nummer.
        var lastUse: UInt64
        var isWatched: Bool
    }

    /// Je Projekt höchstens ein Logo. Ein neues gibt das alte samt offener Datei frei.
    private var slots: [UUID: Slot] = [:]
    /// Gelöschte Projekte. Zeichnet eine Ansicht noch das alte Projekt, bekommt
    /// sie den Buchstaben, und es öffnet sich keine Datei neu.
    private var removed: Set<UUID> = []
    private let watchLimit: Int
    private var useCount: UInt64 = 0
    private var isRebalancePlanned = false
    private var activation: NSObjectProtocol?

    init(notificationCenter: NotificationCenter = .default, watchLimit: Int = ProjectIconCache.defaultWatchLimit) {
        self.watchLimit = watchLimit
        // Dateiereignisse fehlen auf manchen Netzlaufwerken und beim Umhängen
        // eines Symlinks. Darum zusätzlich ein Blick, wenn die App nach vorn kommt.
        activation = notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.slots.values.forEach { $0.entry.loader?.refresh() } }
        }
    }

    /// Sofort da, ohne Dateizugriff. Der erste Aufruf je Logo stößt das Laden an.
    func entry(for project: AgentProject) -> Entry? {
        guard !removed.contains(project.id) else { return nil }
        let source = Source(project)
        useCount &+= 1
        if var slot = slots[project.id] {
            if slot.source == source {
                slot.lastUse = useCount
                slots[project.id] = slot
                if !slot.isWatched { planRebalance() }
                return slot.entry
            }
            slots[project.id] = nil
        }
        guard let source else { return nil }
        let entry = Entry()
        let watched = slots.values.filter(\.isWatched).count < watchLimit
        slots[project.id] = Slot(source: source, entry: entry, lastUse: useCount, isWatched: watched)
        if !watched { planRebalance() }
        let loader = ProjectIconLoader(candidates: source.candidates, watching: watched) { [weak entry] icon in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    entry?.image = icon.map { NSImage(cgImage: $0, size: .zero) }
                }
            }
        }
        entry.loader = loader
        loader.refresh()
        return entry
    }

    /// Nach dem Löschen eines Projekts.
    func forget(_ projectID: UUID) {
        slots[projectID] = nil
        removed.insert(projectID)
    }

    /// Abgleich mit den Projekten im Workspace, nach jeder Änderung: Was dort
    /// fehlt, wird freigegeben, auch wenn es nicht über `forget` ging.
    func keep(only projectIDs: Set<UUID>) {
        removed.subtract(projectIDs)
        for id in slots.keys where !projectIDs.contains(id) { forget(id) }
    }

    /// Wie viele Logos gerade beobachtet werden (für Tests).
    var watchedCount: Int { slots.values.filter(\.isWatched).count }

    /// Gebündelt, einmal je Durchlauf: Ein Fenster zeichnet viele Logos auf einmal.
    private func planRebalance() {
        guard !isRebalancePlanned else { return }
        isRebalancePlanned = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.rebalance() }
        }
    }

    /// Die zuletzt gezeichneten Logos werden beobachtet, die übrigen nicht. Wer
    /// in derselben Reihenfolge neu zeichnet, ändert daran nichts.
    func rebalance() {
        isRebalancePlanned = false
        let ranked = slots.sorted { $0.value.lastUse > $1.value.lastUse }
        var off: [ProjectIconLoader] = [], on: [ProjectIconLoader] = []
        for (index, (id, slot)) in ranked.enumerated() {
            let watch = index < watchLimit
            guard slot.isWatched != watch else { continue }
            slots[id]?.isWatched = watch
            if let loader = slot.entry.loader { watch ? on.append(loader) : off.append(loader) }
        }
        // Erst schließen, dann öffnen: Eingeschaltet wird erst, wenn die
        // abgebrochenen Beobachtungen ihre Dateien geschlossen haben
        // (`ProjectIconLoader.closing`). So sind auch kurz kaum mehr als
        // `watchLimit` offen.
        off.forEach { $0.setWatching(false) }
        on.forEach { $0.setWatching(true) }
    }
}

/// Lädt ein Logo und hält es aktuell. Der ganze Zustand gehört `queue`.
final class ProjectIconLoader: @unchecked Sendable {
    struct Candidate: Equatable, Sendable {
        let path: String
        /// Fehlt die Datei, wird der nächste vorhandene Ordner darüber
        /// beobachtet, höchstens bis hierher. `nil` = kein Ordner.
        let folder: String?
    }

    /// Kantenlänge im Speicher: das größte Logo (18 pt) bei vierfacher Dichte.
    static let pixelSide = 72
    /// So oft wird ein unlesbares Bild insgesamt versucht, bevor der
    /// Buchstabe kommt.
    private static let maxAttempts = 3
    /// So viele zusätzliche Blicke darf eine neue oder gescheiterte
    /// Beobachtung hintereinander auslösen, auch wenn ein Laufwerk nie
    /// dieselbe Datei meldet. Ein Dateiereignis oder `refresh()` zählt neu.
    private static let maxExtraLooks = 2

    private static let queue = DispatchQueue(label: "com.whisperm8.project-icons", qos: .userInitiated)

    private struct Watch {
        let path: String
        let file: FileID
        let source: DispatchSourceFileSystemObject
    }

    private let candidates: [Candidate]
    private let settle: DispatchTimeInterval
    private let read: @Sendable (String) -> CGImage?
    private let onChange: @Sendable (CGImage?) -> Void
    /// Stand des gezeigten Bilds; `nil` = es steht der Buchstabe da.
    private var shown: Stamp?
    private var failed: (stamp: Stamp, attempts: Int)?
    private var watches: [Watch] = []
    /// `false`: nur nachsehen, wenn jemand `refresh()` ruft, keine Datei offen halten.
    private var isWatching: Bool
    private var extraLooks = 0
    private var isRefreshPlanned = false

    /// `settle`: Nach einem Dateiereignis kurz warten, damit Schreiben,
    /// Ersetzen oder ein Branchwechsel fertig ist. `onChange` kommt auf der
    /// eigenen Queue und nur, wenn sich das Gezeigte ändert (`nil` = Buchstabe).
    init(candidates: [Candidate], settle: DispatchTimeInterval = .milliseconds(300), watching: Bool = true,
         read: @escaping @Sendable (String) -> CGImage? = { ProjectIconLoader.thumbnail(at: $0) },
         onChange: @escaping @Sendable (CGImage?) -> Void) {
        self.candidates = candidates
        isWatching = watching
        self.settle = settle
        self.read = read
        self.onChange = onChange
    }

    /// Abgebrochene Beobachtungen, deren Datei noch nicht geschlossen ist: Das
    /// `close` steht im Cancel-Handler und kommt erst nach dem Abbrechen dran.
    static let closing = DispatchGroup()

    deinit {
        watches.forEach { Self.cancel($0.source) }
    }

    private static func cancel(_ source: DispatchSourceFileSystemObject) {
        closing.enter()
        source.cancel()
    }

    func refresh() {
        Self.queue.async { [weak self] in
            self?.extraLooks = 0
            self?.reload()
        }
    }

    /// Beobachten an oder aus. Beim Einschalten ein neuer Blick, denn bis dahin
    /// kann sich die Datei geändert haben.
    func setWatching(_ on: Bool) {
        Self.queue.async { [weak self] in
            guard let self, self.isWatching != on else { return }
            self.isWatching = on
            if on {
                // Erst wenn geschlossen ist, was gerade abgebrochen wurde.
                Self.closing.notify(queue: Self.queue) { [weak self] in
                    guard let self, self.isWatching else { return }
                    self.extraLooks = 0
                    self.reload()
                }
            } else {
                self.watch([])
            }
        }
    }

    /// Für Tests: kommt zurück, wenn die Queue alles bis hierher erledigt hat.
    static func drained() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    private func reload() {
        var targets: [String] = []
        var current: Stamp?
        for candidate in candidates {
            if let target = Self.watchTarget(of: candidate), !targets.contains(target) { targets.append(target) }
            current = Stamp(candidate.path)
            if current != nil { break }
        }
        watch(isWatching ? targets : [])
        guard let current else { return show(nil, nil) }
        guard current != shown else { return }
        if current.isRegularFile, let image = read(current.path) { return show(image, current) }
        // Unlesbar kann vorübergehend sein: noch nicht fertig geschrieben oder
        // zu viele offene Dateien. Das alte Bild bleibt, bis es feststeht.
        // Gemerkt wird der Stand nie, ein späterer Blick versucht es wieder.
        let attempts = failed?.stamp.hasSameContent(as: current) == true ? (failed?.attempts ?? 0) + 1 : 1
        guard current.isRegularFile, attempts < Self.maxAttempts else {
            show(nil, nil)
            failed = (current, attempts)
            return
        }
        failed = (current, attempts)
        planRefresh()
    }

    private func show(_ image: CGImage?, _ stamp: Stamp?) {
        failed = nil
        guard stamp != shown else { return }
        shown = stamp
        onChange(image)
    }

    /// Höchstens ein Neuladen je `settle`, auch wenn ständig geschrieben wird.
    private func planRefresh() {
        guard !isRefreshPlanned else { return }
        isRefreshPlanned = true
        Self.queue.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self else { return }
            self.isRefreshPlanned = false
            self.reload()
        }
    }

    // MARK: Beobachten

    /// Die Datei selbst. Fehlt sie, der nächste Ordner darüber, den es gibt:
    /// Dort fällt auf, wenn sie entsteht, auch nach einem gelöschten `dist/`.
    private static func watchTarget(of candidate: Candidate) -> String? {
        if Stamp(candidate.path) != nil { return candidate.path }
        guard let folder = candidate.folder else { return nil }
        var path = candidate.path
        while path != folder, path.hasPrefix(folder + "/") {
            path = (path as NSString).deletingLastPathComponent
            if Stamp(path) != nil { return path }
        }
        return nil
    }

    /// Was schon offen ist und noch dieselbe Datei meint, bleibt offen. Im
    /// Normalfall ist das eine je Logo; die App darf ab Werk nur 256 öffnen.
    private func watch(_ targets: [String]) {
        let kept = watches.filter { watch in
            targets.contains(watch.path) && Stamp(watch.path)?.file == watch.file
        }
        for watch in watches where !kept.contains(where: { $0.source === watch.source }) { Self.cancel(watch.source) }
        watches = kept
        let missing = targets.filter { path in !kept.contains { $0.path == path } }
        for path in missing {
            if let watch = makeWatch(path) {
                watches.append(watch)
            } else {
                // Gerade verschwunden oder zu viele offene Dateien.
                lookAgain()
            }
        }
    }

    private func lookAgain() {
        guard !isRefreshPlanned, extraLooks < Self.maxExtraLooks else { return }
        extraLooks += 1
        planRefresh()
    }

    private func makeWatch(_ path: String) -> Watch? {
        // O_CLOEXEC: sonst erbt jeder Chat-Prozess die offene Datei.
        // O_NONBLOCK: eine benannte Pipe hielte sonst die Queue an.
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            return nil
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: Self.queue)
        source.setEventHandler { [weak self] in
            self?.extraLooks = 0
            self?.planRefresh()
        }
        // Erst jetzt kommen Ereignisse an. Was seit `open` geschah, auch eine
        // ersetzte Datei, findet dieser zweite Blick.
        source.setRegistrationHandler { [weak self] in self?.lookAgain() }
        source.setCancelHandler {
            close(descriptor)
            ProjectIconLoader.closing.leave()
        }
        source.resume()
        return Watch(path: path, file: FileID(info), source: source)
    }

    // MARK: Bild

    /// Quadratisch zugeschnitten wie in `ProjectAvatar` (füllend, mittig).
    /// Über `NSImage`, weil ImageIO keine SVG-Dateien liest.
    static func thumbnail(at path: String) -> CGImage? {
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let micros = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000)
            PerformanceCounters.shared.count(.projectIconLoaded, bytes: micros)
        }
        return autoreleasepool {
            guard let image = NSImage(contentsOf: URL(fileURLWithPath: path, isDirectory: false)),
                  image.size.width > 0, image.size.height > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let side = CGFloat(pixelSide)
            let scale = side / min(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            graphics.imageInterpolation = .high
            NSGraphicsContext.current = graphics
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                  width: size.width, height: size.height))
            return context.makeImage()
        }
    }

    struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// Woran eine geänderte Datei zu erkennen ist. Folgt Symlinks; `nil` = fehlt.
    struct Stamp: Equatable {
        let path: String
        let isRegularFile: Bool
        let file: FileID
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.path = path
            isRegularFile = info.st_mode & S_IFMT == S_IFREG
            file = FileID(info)
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        /// Ohne die Datei-Kennung: Wechselt die bei jedem Blick, müssen die
        /// Versuche trotzdem enden.
        func hasSameContent(as other: Stamp) -> Bool {
            path == other.path && isRegularFile == other.isRegularFile && size == other.size
                && seconds == other.seconds && nanoseconds == other.nanoseconds
        }
    }
}
