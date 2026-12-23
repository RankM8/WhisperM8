import Foundation

/// Eine Schreibspur für alle Fenster und den Socket. Kein Verzeichnis- oder Transcript-Scan.
actor ChatFileShelf {
    static let shared = ChatFileShelf()
    static let changed = Notification.Name("regie.files.changed")
    typealias Failure = RegieLocalText.Failure
    typealias Target = RegieLocalText.Target
    typealias Check = @Sendable () -> Bool

    struct Entry: Identifiable, Codable, Equatable {
        let id: UUID
        let path: String
        let date: Date
        let stamp: RegieLocalText.Stamp
        let digest: Data
        let copy: ChatFileDirectory.Copy?
        var pinned: Bool?
        // Eine gerettete Fassung bleibt über ihre eigene ID erreichbar. Der
        // ursprüngliche Pfad dient nur noch der Herkunft und den Schutzprüfungen.
        var earlierCopy: Bool?
        /// Breite und Höhe eines Bilds, damit die Galerie vor dem ersten
        /// Vorschaubild richtig steht. Ältere Einträge misst `measure` nach.
        var pixels: [Int]?
        var name: String {
            let filename = (path as NSString).lastPathComponent
            guard earlierCopy == true else { return filename }
            return String(localized: "Earlier copy") + " · " + filename
        }
        var ext: String { (path as NSString).pathExtension.lowercased() }
        /// Dieselbe geprüfte Fassung, auch wenn inzwischen Pin oder Maße dazukamen.
        func sameVersion(_ other: Entry) -> Bool {
            id == other.id && path == other.path && stamp == other.stamp && digest == other.digest && copy == other.copy
        }
    }
    enum Order: String, Codable, CaseIterable { case recent, name, type }
    struct Removed: Codable, Equatable, Identifiable {
        var id = UUID()
        let files: [Entry]
        // Nur eine durch die Entnahme verlorene Auswahl darf zurückkehren.
        // Eine spätere bewusste Auswahl löscht diesen Anspruch.
        var selected: UUID?
        let all: Bool
    }
    struct RemovalResult {
        let state: State
        var complete = true
        var conflicts: [String] = []
        var savedEarlier = false
    }
    struct State: Codable, Equatable {
        var schema = 1
        let chat: UUID
        var files: [Entry] = []
        var selected: UUID?
        var revision = UUID()
        var output: ChatPresentationFolder?
        // Optional: Der bisherige Index bleibt ohne Migration lesbar.
        var order: Order?
        var undo: Removed?
        /// Bilder, die der Chat gezeigt und der Nutzer hier noch nicht gesehen hat.
        var unseen: [UUID]?
        var current: Entry? { files.first { $0.id == selected } }
    }
    struct Page {
        var state: State
        var content: ChatFileContent?
        var problem: Failure?
        var finderTarget: Target?
        var skipped = 0

        /// Nur der gespeicherte Stand darf das Fenster erreichen, nicht die
        /// Antwort eines früheren Aufrufs nach einem Wechsel oder Aufräumen.
        func matches(_ live: State) -> Bool {
            live.chat == state.chat && live.revision == state.revision && live.selected == state.selected
        }
    }
    enum Intent {
        case present(String)
        case link(URL)
        case picked(URL)
        case select(UUID)
        case restore
    }
    private let base: URL?
    private let temp: URL?
    private let transient: @Sendable (String) -> Bool
    init(base: URL? = nil, temp: URL? = nil, transient: @escaping @Sendable (String) -> Bool = { RegiePreviewPlan.temporary($0) }) {
        self.base = base; self.temp = temp; self.transient = transient
    }
    private var temporary: URL {
        URL(fileURLWithPath: RegiePreviewPlan.localPath(temp?.path ?? NSTemporaryDirectory()), isDirectory: true)
    }
    private func directory(_ chat: UUID, create: Bool = true) throws -> ChatFileDirectory {
        let parent = base ?? AppInstance.applicationSupport.appendingPathComponent("WhisperM8", isDirectory: true)
        return try ChatFileDirectory(base: parent, chat: chat, create: create)
    }
    func state(_ chat: UUID) throws -> State { try directory(chat).read(chat: chat) }

    /// Merker ohne neue Revision (Maße, gesehen). Schreibt nur bei einer Änderung.
    func update(_ chat: UUID, _ change: (inout State) -> Void) throws -> State? {
        let dir = try directory(chat, create: false)
        let old = try dir.read(chat: chat)
        var state = old
        change(&state)
        guard state != old else { return nil }
        try dir.save(state)
        return state
    }

    func folder(_ chat: UUID, valid: Check = { true }) throws -> String {
        let dir = try directory(chat)
        var state = try dir.read(chat: chat)
        guard valid(), !Task.isCancelled else { throw Failure.stale }
        if let existing = state.output?.verified(in: temporary) { return existing }
        let folder = try ChatPresentationFolder.create(in: temporary)
        state.output = folder
        try dir.save(state)
        return ChatPresentationFolder.url(folder.id, parent: temporary).path
    }

    // Der Zähler im Reiter erzeugt beim Chatwechsel keine leeren Ablagen.
    static let countChanged = Notification.Name("regie.files.count")
    func count(_ chat: UUID) -> Int? {
        try? directory(chat, create: false).read(chat: chat).files.count
    }
    private func publishCount(_ state: State) {
        guard self === Self.shared else { return }
        let chat = state.chat
        Task { @MainActor in NotificationCenter.default.post(name: Self.countChanged, object: chat) }
    }

    enum Arrangement { case pin(UUID, Bool), pinAll(Set<UUID>, Bool), order(Order) }
    func arrange(_ chat: UUID, _ change: Arrangement, revision: UUID) throws -> State {
        let dir = try directory(chat)
        var state = try dir.read(chat: chat)
        guard state.revision == revision else { throw Failure.stale }
        switch change {
        case let .pin(id, value):
            guard let i = state.files.firstIndex(where: { $0.id == id }) else { throw Failure.stale }
            state.files[i].pinned = value
        case let .pinAll(ids, value):
            guard !ids.isEmpty, ids.isSubset(of: state.files.map(\.id)) else { throw Failure.stale }
            for i in state.files.indices where ids.contains(state.files[i].id) { state.files[i].pinned = value }
        case .order(let order): state.order = order
        }
        state.revision = UUID()
        try dir.save(state)
        return state
    }

    // Das Panel hält genau eine bestätigte Entnahme im privaten Index zurück.
    // Auch nach einem Fensterwechsel bleibt ihre einzige Kopie wiederherstellbar.
    func remove(_ chat: UUID, id: UUID?, revision: UUID, reversible: Bool = false, confirmedUndo: UUID? = nil,
                valid: Check = { true }) throws -> Bool {
        try remove(chat, ids: id.map { [$0] }, revision: revision, reversible: reversible, confirmedUndo: confirmedUndo, valid: valid)
    }

    /// `nil` heißt die ganze Ablage. Eine leere oder teils unbekannte Auswahl ist nie „alles“.
    func remove(_ chat: UUID, ids: Set<UUID>?, revision: UUID, reversible: Bool = false, confirmedUndo: UUID? = nil,
                valid: Check = { true }) throws -> Bool {
        let dir = try directory(chat)
        var state = try dir.read(chat: chat)
        guard state.revision == revision else { throw Failure.stale }
        let removed = state.files.filter { ids?.contains($0.id) != false }
        guard ids == nil || removed.count == ids?.count else { throw Failure.stale }
        let clear = !reversible && ids == nil
        guard !clear || confirmedUndo == state.undo?.id,
              !removed.isEmpty || (clear && state.undo != nil), valid(), !Task.isCancelled else { throw Failure.stale }
        var expired: [Entry] = []
        if reversible || ids == nil {
            expired = state.undo?.files ?? []
            let lostSelection = removed.first { $0.id == state.selected }?.id
            state.undo = reversible ? Removed(files: removed, selected: lostSelection, all: ids == nil) : nil
        }
        if !reversible { expired += removed }
        state.files.removeAll { ids?.contains($0.id) != false }
        state.unseen?.removeAll { ids?.contains($0) != false }
        if state.current == nil { state.selected = state.files.first?.id }
        state.revision = UUID()
        try dir.save(state)
        publishCount(state)
        return discard(expired, in: dir, keeping: state)
    }

    func finishRemoval(_ chat: UUID, token: UUID, restore: Bool) throws -> RemovalResult {
        let dir = try directory(chat)
        var state = try dir.read(chat: chat)
        guard let undo = state.undo, undo.id == token else { throw Failure.stale }
        state.undo = nil
        guard restore else {
            state.revision = UUID()
            try dir.save(state)
            return RemovalResult(state: state, complete: discard(undo.files, in: dir, keeping: state))
        }

        var paths = Set(state.files.filter { $0.earlierCopy != true }.map(\.path))
        var ids = Set(state.files.map(\.id))
        var conflicts: [String] = []
        var savedEarlier = false
        for old in undo.files {
            let idTaken = ids.contains(old.id)
            if idTaken || (old.earlierCopy != true && paths.contains(old.path)) {
                conflicts.append(old.name)
                // Eine Referenz hätte denselben Inhalt wie die aktuelle Datei.
                // Eine private Kopie dagegen kann die letzte alte Fassung sein.
                guard let copy = old.copy else { continue }
                let entry = Entry(id: idTaken ? UUID() : old.id, path: old.path, date: old.date,
                                  stamp: old.stamp, digest: old.digest, copy: copy, pinned: old.pinned, earlierCopy: true,
                                  pixels: old.pixels)
                state.files.append(entry)
                ids.insert(entry.id)
                savedEarlier = true
            } else {
                state.files.append(old)
                ids.insert(old.id)
                if old.earlierCopy != true { paths.insert(old.path) }
                if undo.selected == old.id { state.selected = old.id }
            }
        }
        state.files.sort { $0.date > $1.date }
        if state.current == nil { state.selected = state.files.first?.id }
        state.revision = UUID()
        // Ein atomarer Austausch stellt die Einträge wieder her und entwertet
        // gleichzeitig den Timer. Auf diesem Pfad wird keine Kopie verworfen.
        try dir.save(state)
        publishCount(state)
        return RemovalResult(state: state, conflicts: conflicts, savedEarlier: savedEarlier)
    }

    private func discard(_ files: [Entry], in dir: ChatFileDirectory, keeping state: State) -> Bool {
        let protected = Set((state.files + (state.undo?.files ?? [])).compactMap { $0.copy?.id })
        var complete = true
        for entry in files {
            if let copy = entry.copy, !protected.contains(copy.id), !dir.discard(copy, path: entry.path, digest: entry.digest) { complete = false }
        }
        return complete
    }

    /// Für Miniaturen und Finder keine Auswahl ändern und nie eine Quelle
    /// außerhalb der gespeicherten, aktuell geprüften Einträge nachladen.
    func inspect(_ chat: UUID, file: Entry) throws -> ChatFileContent {
        let (target, bytes) = try verified(chat, file: file)
        return try ChatFileContent(target: target, bytes: bytes, thumbnail: true)
    }

    /// Bytes genau der Fassung, die im Index steht. Jede Abweichung ist ein Fehler.
    func verified(_ chat: UUID, file: Entry) throws -> (target: Target, bytes: Data) {
        let dir = try directory(chat, create: false)
        let state = try dir.read(chat: chat)
        guard !Task.isCancelled, state.files.contains(where: { $0.sameVersion(file) }), RegiePreviewPlan.ordinary(file.path)
        else { throw Failure.stale }
        if let copy = file.copy { return try savedBytes(file, copy, dir) }
        let output = state.output?.verified(in: temporary)
        let plan = try RegiePreviewPlan.prepare(path: file.path, output: output)
        guard plan.supported, plan.target.stamp == file.stamp else { throw Failure.changed }
        let bytes = try RegieLocalText.data(plan.target.url, limit: plan.target.limit, expected: plan.target)
        guard ChatFileContent.digest(bytes) == file.digest, output == state.output?.verified(in: temporary) else { throw Failure.changed }
        return (plan.target, bytes)
    }

    private func savedBytes(_ file: Entry, _ copy: ChatFileDirectory.Copy, _ dir: ChatFileDirectory) throws -> (target: Target, bytes: Data) {
        let target = try Target(dir.location(copy, path: file.path))
        // Ein Finder-Etikett ändert die ctime, nicht die gespeicherten Bytes.
        // Das aktuelle Objekt während des Lesens weiterhin strikt festhalten.
        guard target.directOwner, target.stamp.bytes == copy.stamp.bytes else { throw Failure.changed }
        let bytes = try RegieLocalText.data(target.url, limit: target.limit, expected: target)
        guard ChatFileContent.digest(bytes) == file.digest else { throw Failure.changed }
        return (target, bytes)
    }
    private func saved(_ file: Entry, _ copy: ChatFileDirectory.Copy, _ dir: ChatFileDirectory) throws -> ChatFileContent {
        let (target, bytes) = try savedBytes(file, copy, dir)
        return try ChatFileContent(target: target, bytes: bytes)
    }

    /// Zwischen Socket und sichtbarem Panel kann eine neuere Fassung vorliegen.
    /// Nur identische, bereits geprüfte Bytes weiterreichen. Keine zweite Bilddekodierung.
    func forDisplay(_ chat: UUID, pending: Page) throws -> Page {
        let live = try state(chat)
        guard pending.matches(live) else { return try page(chat, intent: .restore) }
        var pending = pending
        pending.state = live
        guard let target = pending.content?.target ?? pending.finderTarget else { return pending }
        let output = live.output?.verified(in: temporary)
        if (try? RegiePreviewPlan.prepare(path: target.url.path, output: output).target) == target { return pending }
        if pending.problem == nil { return try page(chat, intent: .restore) }
        return Page(state: live, problem: .changed)
    }

    /// Mehrfachauswahl: Jede Datei durchläuft genau denselben Prüfweg wie ein Einzelklick.
    /// Ein ungültiger Nachzügler verdeckt die letzte erfolgreich geladene Datei nicht.
    nonisolated func pick(_ chat: UUID, urls: [URL]) async throws -> Page {
        var last: Page?, skipped = 0
        for url in urls {
            try Task.checkCancellation()
            let result = try await page(chat, intent: .picked(url))
            if result.problem != nil { skipped += 1 }
            if last?.content == nil || result.content != nil { last = result }
        }
        guard var last else { throw Failure.unsupported }
        if last.content != nil && skipped > 0 { last = try await forDisplay(chat, pending: last) }
        last.skipped = skipped
        return last
    }

    /// Eine Auswahl darf eine alte temporäre Quelle nicht neu einlesen. Erst ein
    /// erneutes Präsentieren kann die gesicherte Fassung ersetzen.
    func page(_ chat: UUID, intent: Intent, valid: Check = { true }) throws -> Page {
        let dir = try directory(chat)
        var state = try dir.read(chat: chat)
        var page = Page(state: state)
        do {
            let path: String
            var reopening = false
            switch intent {
            case .present(let file): path = file
            case .link(let url), .picked(let url):
                guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil,
                      url.port == nil, url.query == nil, url.fragment == nil else { throw Failure.unsupported }
                path = url.path
            case .select, .restore:
                if case .select(let id) = intent {
                    guard state.files.contains(where: { $0.id == id }), valid(), !Task.isCancelled else { throw Failure.stale }
                    if state.selected != id || state.undo?.selected != nil {
                        state.undo?.selected = nil
                        state.selected = id
                        try dir.save(state)
                        page.state = state
                    }
                }
                guard let entry = state.current else { return page }
                guard RegiePreviewPlan.ordinary(entry.path) else { throw Failure.sensitive }
                if let copy = entry.copy {
                    page.content = try saved(entry, copy, dir)
                    return page
                }
                path = entry.path; reopening = true
            }
            guard valid(), !Task.isCancelled else { throw Failure.stale }
            let output = state.output?.verified(in: temporary)
            let plan = try RegiePreviewPlan.prepare(path: path, output: output)
            let target = plan.target, actual = target.url.path
            page.finderTarget = target
            guard plan.supported else { throw Failure.format }
            guard target.stamp.bytes <= target.limit else { throw Failure.tooLarge }
            let bytes = try RegieLocalText.data(target.url, limit: target.limit, expected: target)
            let content = try ChatFileContent(target: target, bytes: bytes)
            guard output == state.output?.verified(in: temporary), valid(), !Task.isCancelled else { throw Failure.stale }
            guard try Target(target.url) == target else { throw Failure.changed }
            page.content = content
            if reopening {
                if let i = state.files.firstIndex(where: { $0.id == state.selected }), state.files[i].stamp != target.stamp {
                    let old = state.files[i]
                    state.files[i] = Entry(id: old.id, path: old.path, date: old.date, stamp: target.stamp,
                                           digest: content.digest, copy: nil, pinned: old.pinned, pixels: content.pixels)
                    state.revision = UUID()
                    try dir.save(state)
                    page.state = state
                }
                return page
            }
            let previous = state.files.first { $0.path == actual && $0.earlierCopy != true }
            var copy: ChatFileDirectory.Copy?
            if transient(actual) {
                if let saved = previous?.copy, previous?.digest == content.digest,
                   (try? Target(dir.location(saved, path: actual)))?.stamp == saved.stamp {
                    copy = saved
                } else {
                    copy = try dir.store(bytes, path: actual)
                }
            }
            let entry = Entry(id: previous?.id ?? UUID(), path: actual, date: Date(), stamp: target.stamp,
                              digest: content.digest, copy: copy, pinned: previous?.pinned, pixels: content.pixels)
            state.files.removeAll { $0.id == entry.id }
            state.files.insert(entry, at: 0)
            // „Neu“ ist nur, was der Chat zeigt, nicht was der Nutzer selbst holt.
            var unseen = (state.unseen ?? []).filter { $0 != entry.id }
            if case .present = intent, target.isImage { unseen.append(entry.id) }
            state.unseen = unseen.isEmpty ? nil : unseen
            state.undo?.selected = nil
            state.selected = entry.id; state.revision = UUID()
            do {
                guard valid(), !Task.isCancelled else { throw Failure.stale }
                try dir.save(state)
            } catch {
                if let copy, copy != previous?.copy { _ = dir.discard(copy, path: actual, digest: content.digest) }
                throw error
            }
            if previous == nil { publishCount(state) }
            if let previous, let old = previous.copy, old != copy {
                _ = dir.discard(old, path: actual, digest: previous.digest)
            }
            page.state = state
        } catch {
            page.content = nil
            page.problem = error as? Failure ?? .storage
            if page.problem?.offersFinder != true { page.finderTarget = nil }
        }
        return page
    }
}
