import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Der Speicher lebt unabhängig vom Panel. Nur der laufende Leseauftrag und die
/// Darstellung gehören zum Fenster. Ein alter Auftrag darf keine neue Auswahl ersetzen.
struct ChatFileLoad {
    private(set) var id = UUID()
    private var chat: UUID?
    mutating func begin(_ chat: UUID) -> UUID {
        id = UUID(); self.chat = chat
        return id
    }
    mutating func stop() { chat = nil; id = UUID() }
    func accepts(_ id: UUID, chat: UUID) -> Bool { self.id == id && self.chat == chat }
}

struct RegieFilePreview: View {
    let project: AgentProject?
    @Binding var request: RegieFileRequest?
    let chatID: UUID
    var chatTitle = ""
    var shelf: ChatFileShelf = .shared
    var reading = ShelfReading()
    var stage = PictureStage()
    var mention: ChatFileMention?
    var undoInterval: Duration = .seconds(10)
    /// Verkleinert, ganz verdeckt oder ausgeblendet liest niemand „Rückgängig“.
    var isWindowVisible: (NSWindow?) -> Bool = { $0?.occlusionState.contains(.visible) == true }
    @State private var searchRequest = 0
    @State private var topRequest = 0
    @State private var browse = ShelfBrowse()
    @State private var thumbnails: ShelfThumbnails?
    @State private var note = ShelfNote()
    /// Einer für alle Chats: Der jüngste Auftrag zählt, egal in welchem Chat er begann.
    var copier = ShelfCopier.shared
    @State private var info: ChatFileShelf.Entry?
    /// Runden, die bei diesem Besuch noch „Neu“ heißen, obwohl sie schon zu sehen waren.
    @State private var fresh: Set<UUID> = []
    @State private var seen = ShelfSeen()
    @State private var window = ShelfWindow.Box()
    @State private var page: ChatFileShelf.Page?
    /// Das offene Dokument samt geladener Fassung. `nil` zeigt die Übersicht.
    @State private var document: Document?
    @State private var load = ChatFileLoad()
    @State private var task: Task<Void, Never>?
    @State private var issue: RegieLocalText.Failure?
    /// Wiederholt den letzten Leseauftrag. `nil`, wenn nicht das Lesen einer Datei scheiterte.
    @State private var again: (() -> Void)?
    @State private var removal: Removal?
    @State private var retryRemoval: Removal?
    @State private var retained = false
    @State private var finishing: UUID?
    @State private var undoRequested: UUID?
    @State private var conflict: ShelfConflict?
    @State private var active = false
    @State private var busy = false
    @FocusState private var documentFocused: Bool

    struct Document {
        /// Wechselt mit jeder geladenen Fassung, damit HTML immer wieder statisch beginnt.
        let id = UUID()
        var file: ChatFileShelf.Entry
        let content: ChatFileContent
    }

    struct Removal: Identifiable {
        let id = UUID()
        /// `nil` meint die ganze Ablage.
        let files: [ChatFileShelf.Entry]?
        let revision: UUID
        var file: ChatFileShelf.Entry? { files?.first }

        init(files: [ChatFileShelf.Entry]?, revision: UUID) { self.files = files; self.revision = revision }
        init(file: ChatFileShelf.Entry?, revision: UUID) { self.init(files: file.map { [$0] }, revision: revision) }

        enum Outcome {
            case removed(Bool)
            case changed(ChatFileShelf.State, Removal?)
        }

        func keepsReader(from page: ChatFileShelf.Page?, in state: ChatFileShelf.State) -> Bool {
            page?.content != nil && page?.state.current == state.current
        }

        func confirm(_ shelf: ChatFileShelf, chat: UUID) async throws -> Outcome {
            do {
                return .removed(try await shelf.remove(chat, ids: files.map { Set($0.map(\.id)) }, revision: revision, reversible: true))
            } catch ChatFileShelf.Failure.stale {
                let state = try await shelf.state(chat)
                // Nie selbst wiederholen. Ein fehlender Eintrag ist kein „Alle entfernen“.
                let current = files.map { old in old.compactMap { file in state.files.first { $0.id == file.id } } }
                guard !state.files.isEmpty, current?.isEmpty != true else { return .changed(state, nil) }
                return .changed(state, Removal(files: current, revision: state.revision))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            notices
            ZStack {
                if let page {
                    if page.state.files.isEmpty { ShelfEmpty(add: choose) } else if let thumbnails {
                        ShelfOverview(state: page.state, browse: $browse, thumbnails: thumbnails, new: fresh.union(page.state.unseen ?? []),
                                      actions: actions, searchRequest: searchRequest, topRequest: topRequest)
                            // Bleibt stehen, damit man an dieselbe Stelle zurückkommt.
                            .opacity(showsOverview ? 1 : 0).allowsHitTesting(showsOverview).disabled(!showsOverview)
                            .accessibilityHidden(!showsOverview)
                    }
                } else if busy { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                if let problem { problemView(problem) } else if let document { reader(document) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppTheme.background).background(ShelfWindow(box: window)).font(.system(size: 12))
        .overlay(alignment: .bottom) { messages }
        .onKeyPress(keys: ["f", .escape]) { key in
            if key.key == .escape { return leaveDocument() ? .handled : .ignored }
            guard key.modifiers == .command, page?.state.files.isEmpty == false else { return .ignored }
            closeDocument(); searchRequest += 1
            return .handled
        }
        .onAppear {
            active = true
            if thumbnails == nil {
                thumbnails = ShelfThumbnails { [shelf, chatID] in try await shelf.picture(chatID, file: $0, maxPixels: $1).image }
            }
            consume()
            // Einträge aus älteren Versionen kennen ihre Maße noch nicht.
            Task { if let next = try? await shelf.measure(chatID), active, next.chat == chatID { refresh() } }
        }
        .onChange(of: problem != nil) { _, failed in if failed { stage.readsWide = false } }
        .onChange(of: stage.isOpen) { _, open in if !open { flushSeen() } }
        .onChange(of: request?.id) { if request != nil { consume() } }
        .onChange(of: project?.path) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: ChatFileShelf.changed)) { note in
            if note.object as? UUID == chatID { refresh() }
        }
        // Zeigt der Chat etwas, während ein anderes Programm vorn ist, kommt hier keine Anfrage an.
        .onReceive(NotificationCenter.default.publisher(for: ChatFileShelf.countChanged)) { note in
            if note.object as? UUID == chatID { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in flushSeen() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if window.value != nil, note.object as? NSWindow === window.value { flushSeen(); refresh() }
        }
        .onDisappear { active = false; load.stop(); task?.cancel(); stage.close(); stage.readsWide = false; stage.find = nil }
        .sheet(item: $info) { file in
            ShelfFileInfo(file: file, reveal: { info = nil; DispatchQueue.main.async { inspect(file) } }, done: { info = nil })
        }
        .alert(removalTitle, isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove(item) }
        } message: { item in
            if let files = item.files {
                Text(verbatim: names(files) + "\n" + (files.count == 1
                    ? String(localized: "Only the entry and its local copy will be removed. The original stays where it is.")
                    : String(localized: "Only the entries and their local copies will be removed. The originals stay where they are.")))
            } else {
                Text("All entries and saved copies in this chat will be removed, including hidden search results. Original files stay where they are.")
            }
        }
    }

    // MARK: Teile

    private var problem: RegieLocalText.Failure? { issue ?? page?.problem }
    private var showsOverview: Bool { document == nil && problem == nil }

    private var removalTitle: Text {
        guard let count = removal?.files?.count, count > 1 else { return Text("Remove from this chat?") }
        return Text("Remove \(count) files from this chat?")
    }
    private func names(_ files: [ChatFileShelf.Entry]) -> String {
        let shown = files.prefix(6).map(\.name).joined(separator: "\n")
        return files.count > 6 ? shown + "\n" + String(localized: "and \(files.count - 6) more") : shown
    }

    @ViewBuilder private var notices: some View {
        if let page, page.skipped > 0 {
            HStack(alignment: .top) {
                Text("Some files could not be added. Select them individually for details.").foregroundStyle(AppTheme.textSecondary)
                Spacer(minLength: 4)
                Button { self.page?.skipped = 0 } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .buttonStyle(.plain).accessibilityLabel(Text("Close")).help(Text("Close"))
            }.padding(10)
        }
        if let conflict { ShelfConflictNotice(conflict: conflict) { self.conflict = nil } }
        if retained { Text("A changed local copy was kept.").padding(10) }
        if let retry = retryRemoval {
            ShelfRemovalNotice(review: { retryRemoval = nil; removal = retry }, cancel: { retryRemoval = nil })
        }
    }

    private var messages: some View {
        VStack(spacing: 8) {
            if let text = note.text, !stage.isOpen { ShelfNoteLabel(text: text) }
            if let undo = page?.state.undo {
                HStack(spacing: 10) {
                    if undo.all { Text("Collection cleared") }
                    else if undo.files.count > 1 { Text("\(undo.files.count) files removed") }
                    else { Text("File removed") }
                    Button("Undo") { finish(undo.id, restore: true) }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(AppTheme.accent)
                        .accessibilityIdentifier("fileShelf.undo")
                        .disabled(finishing == undo.id)
                }.font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.borderStrong) }
                    .task(id: undo.id) {
                        // Danach ist womöglich die letzte Kopie weg. Deshalb zählt nur Zeit, in der der
                        // Knopf zu sehen ist; war er verdeckt, beginnt die Frist von vorn.
                        let step = min(undoInterval, .milliseconds(250))
                        var left = undoInterval
                        var shown = true
                        while left > .zero {
                            // Verdeckt reicht es, einmal je Sekunde nachzusehen.
                            try? await Task.sleep(for: shown ? step : .seconds(1))
                            guard !Task.isCancelled else { return }
                            let before = shown
                            shown = !stage.isOpen && isWindowVisible(window.value)
                            left = shown && before ? left - step : undoInterval
                        }
                        finish(undo.id, restore: false)
                    }
            }
        }.padding(.bottom, browse.picking && showsOverview ? 58 : 40)
    }

    private func reader(_ document: Document) -> some View {
        ChatFileReader(file: document.file, text: document.content.text, reveal: { reveal(document.content.target) },
                       reading: reading, wide: stage.readsWide, back: { closeDocument() },
                       expand: {
                           // Erst hier: Beim Chatwechsel räumt die alte Ansicht nach dem Aufbau der neuen auf.
                           stage.find = { closeDocument(); searchRequest += 1 }
                           stage.readsWide.toggle(); if !stage.readsWide { documentFocused = true }
                       },
                       actions: actions, scrolls: { stage.wideScroll = $0 }).id(document.id)
            .background(AppTheme.background)
            .focusable().focusEffectDisabled().focused($documentFocused)
    }

    private func problemView(_ problem: RegieLocalText.Failure) -> some View {
        let target = issue == nil ? page?.finderTarget : nil
        return VStack(spacing: 0) {
            ShelfDocumentHeader(name: target?.url.lastPathComponent ?? "", wide: stage.readsWide, back: { closeDocument() }) {}
            // Gescrollt wird nur, wenn die Spalte zu niedrig ist.
            ViewThatFits(in: .vertical) {
                notice(problem, target)
                ScrollView { notice(problem, target) }
            }
            Spacer(minLength: 0)
        }.background(AppTheme.background)
    }

    private func notice(_ problem: RegieLocalText.Failure, _ target: RegieLocalText.Target?) -> some View {
        ChatFileNotice(problem: problem, name: target?.url.lastPathComponent,
                       reveal: { if let target { reveal(target) } },
                       reload: { if let again { again() } else { closeDocument(); reload() } },
                       back: { closeDocument(); reload() })
    }

    // MARK: Aktionen

    private var actions: ShelfActions {
        ShelfActions(
            open: { file in if file.photo { openPicture(file) } else { run(.select(file.id), focus: true) } },
            compare: { a, b in
                guard let source = stageSource else { return }
                stage.compare(shown([a, b]), a, b, source: source)
            },
            add: choose,
            sort: { arrange(.order($0)) },
            pin: { files, on in
                arrange(.pinAll(Set(files.map(\.id)), on), done: on ? String(localized: "Pinned to top") : String(localized: "No longer pinned"))
            },
            info: { info = $0 },
            reveal: inspect,
            copy: copy,
            remove: { files in
                guard let state = page?.state, files?.isEmpty != true else { return }
                retryRemoval = nil
                removal = Removal(files: files, revision: state.revision)
            },
            mention: say,
            seen: { row, files in seen.show(row, files.map(\.id)); flushSeen() },
            gone: { seen.hide($0) })
    }

    private var pictures: [ChatFileShelf.Entry] {
        guard let state = page?.state else { return [] }
        return ShelfContents(state, filter: browse.filter, query: browse.query).pictureFiles
    }

    private func openPicture(_ file: ChatFileShelf.Entry) {
        guard let source = stageSource else { return }
        stage.open(shown([file.id]), at: file.id, source: source)
    }
    /// Zum Blättern: was die Übersicht zeigt. Blendet der Filter eins der gemeinten Bilder aus,
    /// etwa nach zwei Suchen oder einem Link aus dem Chat, dann alle.
    private func shown(_ ids: Set<UUID>) -> [ChatFileShelf.Entry] {
        let visible = pictures
        return ids.isSubset(of: visible.map(\.id)) ? visible : (page?.state.files ?? []).filter(\.photo)
    }

    private var stageSource: PictureStageSource? {
        guard let thumbnails else { return nil }
        let actions = actions
        return PictureStageSource(
            chat: chatID, thumbnails: thumbnails, note: note,
            picture: { file, size, opened in
                try await PictureLoader(shelf: shelf, chat: chatID).load(file, size, opened: opened) { if active { show($0) } }
            },
            unchanged: { file in (try? await shelf.verified(chatID, file: file)) != nil },
            pin: { file in actions.pin([file], file.pinned != true) },
            mention: actions.mention, copy: actions.copy, reveal: actions.reveal, revealTarget: { reveal($0) }, info: actions.info,
            remove: { actions.remove([$0]) })
    }

    private func say(_ files: [ChatFileShelf.Entry]) -> Bool {
        switch (mention ?? .live)(files, chat: chatID, title: chatTitle) {
        case .inserted:
            note.show(String(localized: "In the input field, not sent yet"))
            // Dort schreibt man weiter. Erst wenn die Großansicht die Tastatur abgegeben hat.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if active, !stage.coversWindow { (mention ?? .live).focus(chatID) } }
            return true
        case .refused(let reason): note.show(reason, seconds: 5); return false
        }
    }

    private func copy(_ files: [ChatFileShelf.Entry]) {
        Task { @MainActor in
            do {
                switch try await copier.copy(files, load: { try await shelf.verified(chatID, file: $0) }) {
                case .copied: note.show(String(localized: "Copied"))
                case .failed: note.show(String(localized: "Could not copy."))
                case .replaced: note.show(String(localized: "Not copied: something else reached the clipboard first."), seconds: 5)
                case .dropped: break
                }
            } catch { note.show(ChatFileNotice.message(error as? RegieLocalText.Failure ?? .storage), seconds: 5) }
        }
    }

    // MARK: Gesehen

    /// Gesehen ist ein Bild erst, wenn es in der offenen Übersicht des vorderen Fensters steht.
    private func flushSeen() {
        guard active, showsOverview, !stage.isOpen, NSApp.isActive, window.value?.isKeyWindow == true, let state = page?.state else { return }
        let ids = seen.due(state.unseen ?? [])
        guard !ids.isEmpty else { return }
        Task { @MainActor in
            guard let next = try? await shelf.markSeen(chatID, ids), active else { return }
            show(next)
        }
    }

    /// Neuer Stand der Ablage, ohne das offene Dokument anzufassen.
    private func show(_ state: ChatFileShelf.State) {
        let unseen = Set(state.unseen ?? [])
        // Kommt Neues dazu, verlieren die schon gesehenen Runden ihre Marke.
        if !unseen.isSubset(of: fresh) {
            fresh = unseen
            if page != nil, !browse.picking { topRequest += 1 }
        }
        if page == nil { page = .init(state: state) } else { page?.state = state }
        browse.keep(state.files)
        guard stage.isOpen else { return }
        let keep = Set(stage.files.map(\.id)).union(pictures.map(\.id))
        stage.update(state.files.filter { $0.photo && keep.contains($0.id) })
    }

    // MARK: Ablage

    private func arrange(_ change: ChatFileShelf.Arrangement, done: String? = nil) {
        Task { @MainActor in
            do {
                // Anheften und Sortieren zerstören nichts: auf dem neuesten Stand anwenden.
                let state = try await shelf.state(chatID)
                let next = try await shelf.arrange(chatID, change, revision: state.revision)
                guard active else { return }
                apply(next)
                if let done { note.show(done) }
            } catch { if active { note.show(ChatFileNotice.message(error as? RegieLocalText.Failure ?? .storage), seconds: 5); refresh() } }
        }
    }

    private func inspect(_ file: ChatFileShelf.Entry) {
        Task { @MainActor in
            do {
                let target = try await shelf.inspect(chatID, file: file).target
                if active { reveal(target) }
            } catch { note.show(ChatFileNotice.message(error as? RegieLocalText.Failure ?? .changed), seconds: 5) }
        }
    }

    private func finish(_ token: UUID, restore: Bool) {
        guard active, page?.state.undo?.id == token, finishing != token else { return }
        // Schon der Klick sperrt den Timer, auch während der Actor noch arbeitet
        // oder wenn das Sichern scheitert und der Nutzer es erneut versuchen muss.
        if restore { undoRequested = token }
        else if undoRequested == token { return }
        finishing = token
        Task { @MainActor in
            defer { if finishing == token { finishing = nil } }
            do {
                let result = try await shelf.finishRemoval(chatID, token: token, restore: restore)
                guard active, page?.state.undo?.id == token else { return }
                page?.state.undo = nil
                if !result.complete { retained = true }
                if restore { conflict = ShelfConflict(result); browse.query = "" }
                // Nur die Liste hat sich geändert: laufendes HTML, Lesestelle
                // und Quellansicht des offenen Dokuments bleiben erhalten.
                apply(result.state)
            } catch {
                if active && page?.state.undo?.id == token { again = nil; issue = error as? RegieLocalText.Failure ?? .storage }
            }
        }
    }

    private func consume() {
        guard let incoming = request, incoming.chat == chatID else {
            if let open = reading.opened[chatID] { run(.select(open)) } else { reload() }
            return
        }
        request = nil; browse.endSearch()
        if let page = incoming.page {
            run(.restore, pending: page)
            // Eine abgelehnte Datei steht nicht im Index. „Neu laden“ prüft denselben Pfad noch einmal.
            again = { run(.link(incoming.url), focus: true) }
        } else { run(.link(incoming.url), focus: true) }
    }

    /// Nur die Liste, ohne eine Datei zu öffnen.
    private func reload() {
        guard active else { return }
        issue = nil; again = nil
        busy = page == nil
        Task { @MainActor in
            do {
                let state = try await shelf.state(chatID)
                guard active else { return }
                page?.problem = nil
                apply(state); busy = false
            } catch { if active { issue = error as? RegieLocalText.Failure ?? .storage; busy = false } }
        }
    }

    private func run(_ intent: ChatFileShelf.Intent, pending: ChatFileShelf.Page? = nil, selection: [URL] = [], focus: Bool = false) {
        guard active else { return }
        task?.cancel()
        let token = load.begin(chatID)
        retryRemoval = nil; issue = nil; busy = true
        again = { run(intent, selection: selection, focus: focus) }
        // Eine bewusst gewählte Aufnahme wird auch bei einem sofortigen Tabwechsel zu Ende
        // geschrieben. Nur das Anzeigeergebnis verfällt mit dem Fensterauftrag.
        let job = Task { @MainActor in
            do {
                var next: ChatFileShelf.Page
                if let pending { next = try await shelf.forDisplay(chatID, pending: pending) }
                else if selection.count > 1 { next = try await shelf.pick(chatID, urls: selection) }
                else { next = try await shelf.page(chatID, intent: intent) }
                guard load.accepts(token, chat: chatID), !Task.isCancelled else { return }
                busy = false
                present(next, intent, many: selection.count > 1, focus: focus)
            } catch {
                guard load.accepts(token, chat: chatID), !Task.isCancelled else { return }
                issue = error as? RegieLocalText.Failure ?? .storage; busy = false
            }
        }
        switch intent {
        case .link, .picked, .present: task = nil
        default: task = job
        }
    }

    /// Ein Dokument öffnet sich, Bilder stehen oben in der Galerie. Über das ganze Fenster
    /// geht ein Bild nur auf Klick, auch wenn der Chat gerade mehrere nacheinander zeigt.
    private func present(_ next: ChatFileShelf.Page, _ intent: ChatFileShelf.Intent, many: Bool, focus: Bool) {
        let state = next.state
        page = next
        page?.content = nil
        show(state)
        if case .select = intent, next.problem == .stale {
            // Inzwischen entfernt, etwa während ein anderer Reiter offen war.
            page?.problem = nil; closeDocument(); return
        }
        guard next.problem == nil else { document = nil; return }
        guard let file = state.current, let content = next.content else { document = nil; reading.opened[chatID] = nil; return }
        if file.photo || many {
            // Wer gerade auswählt, wird nicht unterbrochen.
            document = nil; reading.opened[chatID] = nil; stage.readsWide = false
            if !browse.picking { topRequest += 1 }
            if case .link = intent, file.photo { openPicture(file) }
        } else {
            // Wer gerade Bilder ansieht, findet das Dokument danach in der Spalte.
            document = Document(file: file, content: content)
            reading.opened[chatID] = file.id
            if focus { DispatchQueue.main.async { documentFocused = true } }
        }
    }

    /// Stand nach Entfernen, Rückgängig oder einer Änderung von außen. Das offene Dokument
    /// samt Webansicht wird nur ersetzt, wenn es wirklich eine andere Fassung hat.
    private func apply(_ state: ChatFileShelf.State) {
        show(state)
        guard let open = document?.file else { return }
        guard let now = state.files.first(where: { $0.id == open.id }) else { closeDocument(); return }
        if now.sameVersion(open) { document?.file = now } else if !busy { run(.select(now.id)) }
    }

    private func refresh() {
        Task { @MainActor in
            if let state = try? await shelf.state(chatID) { if active { apply(state) } }
            else if active, page == nil { reload() }
        }
    }

    private func remove(_ item: Removal) {
        Task { @MainActor in
            do {
                let outcome = try await item.confirm(shelf, chat: chatID)
                guard active else { return }
                switch outcome {
                case .removed(let complete):
                    retained = !complete
                    browse.endPicking()
                    // „Rückgängig“ steht in der Spalte, also muss sie zu sehen sein.
                    stage.close()
                    refresh()
                case .changed(let state, let retry):
                    apply(state)
                    stage.close()
                    retryRemoval = retry
                }
            } catch {
                guard active else { return }
                again = nil; issue = error as? RegieLocalText.Failure ?? .storage
            }
        }
    }

    private func closeDocument() {
        document = nil; issue = nil; page?.problem = nil; page?.finderTarget = nil
        reading.opened[chatID] = nil; stage.readsWide = false
        DispatchQueue.main.async { flushSeen() }
    }
    /// Esc: erst vom ganzen Fenster zurück in die Spalte, dann zur Übersicht.
    private func leaveDocument() -> Bool {
        if stage.readsWide { stage.readsWide = false; return true }
        guard !showsOverview else { return false }
        closeDocument(); return true
    }

    private func reveal(_ target: RegieLocalText.Target) {
        let window = NSApp.keyWindow
        Task { @MainActor in
            let same = await Task.detached { (try? RegieLocalText.Target(target.url)) == target }.value
            guard active, window?.isKeyWindow == true else { return }
            guard same else { note.show(ChatFileNotice.message(.changed), seconds: 5); return }
            NSWorkspace.shared.activateFileViewerSelecting([target.url])
        }
    }
    private func choose() {
        guard let window = NSApp.keyWindow else { return }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true; picker.canChooseDirectories = false; picker.resolvesAliases = false
        picker.allowedContentTypes = [.item]
        picker.directoryURL = project.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        picker.prompt = String(localized: "Add to collection")
        picker.message = String(localized: "Temporary files are saved locally. Other files stay in place. Nothing is attached to the chat.")
        picker.beginSheetModal(for: window) { response in
            guard active, response == .OK, let url = picker.urls.first else { return }
            browse.endSearch(); run(.picked(url), selection: picker.urls, focus: true)
        }
    }
}

struct ShelfEmpty: View {
    let add: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder").font(.system(size: 30)).foregroundStyle(AppTheme.textSecondary).accessibilityHidden(true)
            Text("Room for your files").font(.system(size: 17, weight: .semibold))
            Text("Files you ask to see in this chat stay here. You can also add your own.").foregroundStyle(AppTheme.textSecondary)
            Button(action: add) { Text("Add file") }.buttonStyle(ShelfPrimaryButton())
            Text("Use ⇧⌘-click on a local file link in the terminal to preview it here.").foregroundStyle(AppTheme.textSecondary)
        }.font(.system(size: 13)).foregroundStyle(AppTheme.textPrimary).multilineTextAlignment(.center)
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Merkt sich das eigene Fenster, ohne die Ansicht neu zu zeichnen.
struct ShelfWindow: NSViewRepresentable {
    final class Box { weak var value: NSWindow? }
    let box: Box
    final class Probe: NSView {
        var box: Box?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); box?.value = window }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { let view = Probe(); view.box = box; return view }
    func updateNSView(_ view: Probe, context: Context) {}
}

struct ShelfRemovalNotice: View {
    let review: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The collection changed. Nothing was removed.").fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Review removal…", action: review)
                Button("Cancel", action: cancel)
            }.controlSize(.small)
        }.padding(8)
    }
}

struct ShelfConflict {
    let names: [String]
    let savedEarlier: Bool

    init?(_ result: ChatFileShelf.RemovalResult) {
        guard !result.conflicts.isEmpty else { return nil }
        names = result.conflicts
        savedEarlier = result.savedEarlier
    }
}

struct ShelfConflictNotice: View {
    let conflict: ShelfConflict
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(AppTheme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Newer versions kept").fontWeight(.semibold)
                let names = conflict.names.joined(separator: ", ")
                Text(verbatim: names).lineLimit(2).truncationMode(.middle).help(names)
                if conflict.savedEarlier {
                    Text("Previous saved versions are listed as “Earlier copy”. Other files were restored.")
                } else {
                    Text("These files were added again. Other files were restored.")
                }
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").frame(width: 22, height: 22) }
                .buttonStyle(.plain).accessibilityLabel(Text("Close")).help(Text("Close"))
        }.font(.system(size: 12)).padding(10).background(AppTheme.accentTint)
    }
}

/// Nur ein geprüftes Ziel bekommt den manuellen Weg über den Finder.
struct ChatFileNotice: View {
    let problem: RegieLocalText.Failure
    let name: String?
    let reveal: () -> Void
    let reload: () -> Void
    var back: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let name, problem.offersFinder {
                Text(verbatim: name).font(.headline).lineLimit(2).truncationMode(.middle)
            }
            Text(verbatim: Self.message(problem)).foregroundStyle(.secondary)
            if name != nil && problem.offersFinder {
                Text("Show the file in Finder to open it yourself.").foregroundStyle(.secondary)
                Button(action: reveal) { Label("Show in Finder", systemImage: "folder") }
            }
            if problem.offersFinder { Button("Back to collection", action: back ?? reload) }
            else { Button("Reload", action: reload).accessibilityIdentifier("fileShelf.reload") }
        }.font(.system(size: 12)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    static func message(_ problem: RegieLocalText.Failure) -> String {
        switch problem {
        case .missing: return String(localized: "File not found. It may have been moved or deleted. Choose it again or remove the entry.")
        case .changed: return String(localized: "File changed. Choose the file again.")
        case .sensitive: return String(localized: "Private paths, links and possible credentials cannot be added.")
        case .storage: return String(localized: "The private collection could not be read or saved.")
        case .stale: return String(localized: "The collection has changed. Reload before continuing.")
        case .tooLarge: return String(localized: "This file is too large. Text is limited to 512 KiB and images to 24 MiB.")
        case .denied: return String(localized: "macOS denied access to this file.")
        case .format: return String(localized: "This file type has no built-in preview.")
        case .encoding: return String(localized: "The document is binary or is not valid UTF-8 text.")
        case .image: return String(localized: "The image is damaged or uses an unsupported format.")
        case .unsupported: return String(localized: "No local preview available. Choose a UTF-8 document or a supported image, not a link or network file.")
        }
    }
}
