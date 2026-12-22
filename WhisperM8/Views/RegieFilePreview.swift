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
    var shelf: ChatFileShelf = .shared
    var reading = ShelfReading()
    @Binding var focusMode: Bool
    var undoInterval: Duration = .seconds(10)
    @Environment(\.colorScheme) private var scheme
    @State private var searchRequest = 0
    @State private var page: ChatFileShelf.Page?
    @State private var load = ChatFileLoad()
    @State private var task: Task<Void, Never>?
    @State private var issue: RegieLocalText.Failure?
    @State private var removal: Removal?
    @State private var retryRemoval: Removal?
    @State private var retained = false
    @State private var finishing: UUID?
    @State private var undoRequested: UUID?
    @State private var conflict: ShelfConflict?
    @State private var active = false
    @State private var busy = false
    @State private var search = ""
    @State private var expanded = true

    struct Removal: Identifiable {
        let id = UUID()
        let file: ChatFileShelf.Entry?
        let revision: UUID

        enum Outcome {
            case removed(Bool)
            case changed(ChatFileShelf.State, Removal?)
        }

        func keepsReader(from page: ChatFileShelf.Page?, in state: ChatFileShelf.State) -> Bool {
            page?.content != nil && page?.state.current == state.current
        }

        func confirm(_ shelf: ChatFileShelf, chat: UUID) async throws -> Outcome {
            do {
                return .removed(try await shelf.remove(chat, id: file?.id, revision: revision, reversible: true))
            } catch ChatFileShelf.Failure.stale {
                let state = try await shelf.state(chat)
                // Nie selbst wiederholen. Ein fehlender Eintrag ist kein „Alle entfernen“.
                let current = file.flatMap { old in state.files.first { $0.id == old.id } }
                guard !state.files.isEmpty, file == nil || current != nil else { return .changed(state, nil) }
                return .changed(state, Removal(file: current, revision: state.revision))
            }
        }
    }

    var body: some View {
        let colors = ShelfInk(scheme)
        GeometryReader { frame in
            VStack(alignment: .leading, spacing: 0) {
                if let page, !page.state.files.isEmpty, expanded && !focusMode {
                    ChatShelfList(state: page.state, search: $search, expanded: $expanded,
                                  add: choose, select: { run(.select($0)) }, remove: {
                        retryRemoval = nil
                        removal = Removal(file: $0, revision: page.state.revision)
                    }, arrange: { arrange($0, state: page.state) }, read: {
                        focusMode = true; run(.select($0))
                    }, reveal: inspect, thumbnail: { file in
                        try? await shelf.inspect(chatID, file: file).image
                    }, searchRequest: searchRequest, maxListHeight: max(38, min(194, frame.size.height * 0.24)))
                    colors.line.frame(height: 1)
                }
                if let page, page.skipped > 0 && page.content != nil {
                    Text("Some files could not be added. Select them individually for details.")
                        .foregroundStyle(colors.dim).padding(8)
                }
                if let conflict { ShelfConflictNotice(conflict: conflict) { self.conflict = nil } }
                if retained { Text("A changed local copy was kept.").padding(10) }
                if let retry = retryRemoval {
                    ShelfRemovalNotice(review: { retryRemoval = nil; removal = retry },
                                       cancel: { retryRemoval = nil })
                }
                if busy { ProgressView().controlSize(.small).padding() }
                else if let problem = issue ?? page?.problem {
                    let target = issue == nil ? page?.finderTarget : nil
                    ScrollView {
                        ChatFileNotice(problem: problem, name: target?.url.lastPathComponent,
                                       reveal: { if let target { reveal(target) } }, reload: { run(.restore) })
                    }
                } else if let page, let file = page.state.current, let content = page.content {
                    ChatFileReader(file: file, text: content.text, image: content.image, reveal: { reveal(content.target) },
                                   reading: reading, folded: !expanded || focusMode, focusMode: focusMode,
                                   fold: { expanded = !expanded || focusMode; focusMode = false },
                                   expand: { focusMode.toggle() }).id(load.id)
                } else if page?.state.files.isEmpty == true { empty }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(colors.panel).font(.system(size: 12))
            .overlay(alignment: .bottom) {
                if let undo = page?.state.undo {
                    HStack(spacing: 10) {
                        if undo.all { Text("Collection cleared") } else { Text("File removed") }
                        Button("Undo") { finish(undo.id, restore: true) }.buttonStyle(.link)
                            .accessibilityIdentifier("fileShelf.undo")
                            .disabled(finishing == undo.id)
                    }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, 34).task(id: undo.id) {
                            try? await Task.sleep(for: undoInterval)
                            if !Task.isCancelled { finish(undo.id, restore: false) }
                        }
                }
            }
        }
        .onKeyPress(keys: ["f", .escape]) { key in
            if key.key == .escape {
                guard focusMode || !expanded else { return .ignored }
                expanded = true; focusMode = false; return .handled
            }
            guard key.modifiers == .command, page?.state.current != nil else { return .ignored }
            expanded = true; focusMode = false
            DispatchQueue.main.async { searchRequest += 1 }
            return .handled
        }
        .onChange(of: expanded) { if !expanded && page?.content == nil { expanded = true } }
        .onChange(of: issue) { if issue != nil { expanded = true; focusMode = false } }
        .onAppear { active = true; consume() }
        .onChange(of: request?.id) { if request != nil { consume() } }
        .onChange(of: project?.path) { run(.restore) }
        .onReceive(NotificationCenter.default.publisher(for: ChatFileShelf.changed)) { note in
            if note.object as? UUID == chatID { refreshAfterRemoval() }
        }
        .onDisappear { active = false; load.stop(); task?.cancel() }
        .alert(Text("Remove from this chat?"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove(item) }
        } message: { item in
            if let file = item.file {
                Text(verbatim: file.name + "\n" + String(localized: "Only the entry and its local copy will be removed. The original stays where it is."))
            } else {
                Text("All entries and saved copies in this chat will be removed, including hidden search results. Original files stay where they are.")
            }
        }
    }

    private var empty: some View {
        let colors = ShelfInk(scheme)
        return VStack(spacing: 12) {
            Image(systemName: "folder").font(.system(size: 34)).foregroundStyle(colors.accent).accessibilityHidden(true)
            Text("Room for your files").font(.custom("IowanOldStyle-Bold", size: 23))
            Text("Files you ask to see in this chat stay here. You can also add your own.").foregroundStyle(colors.dim)
            Button(action: choose) { Label("Add file", systemImage: "plus") }.buttonStyle(.borderedProminent).tint(colors.accent)
            Text("Use ⇧⌘-click on a local file link in the terminal to preview it here.").font(.system(size: 11)).foregroundStyle(colors.dim)
        }.multilineTextAlignment(.center).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func arrange(_ change: ChatFileShelf.Arrangement, state: ChatFileShelf.State) {
        let token = load.id
        Task { @MainActor in
            do {
                let next = try await shelf.arrange(chatID, change, revision: state.revision)
                guard load.accepts(token, chat: chatID) else { return }
                if page?.state.selected == next.selected { page?.state = next } else { run(.restore) }
            } catch { if load.accepts(token, chat: chatID) { run(.restore) } }
        }
    }

    private func inspect(_ file: ChatFileShelf.Entry) {
        let token = load.id, window = NSApp.keyWindow
        Task { @MainActor in
            let result = try? await shelf.inspect(chatID, file: file)
            guard load.accepts(token, chat: chatID), window?.isKeyWindow == true else { return }
            if let result { reveal(result.target) } else { issue = .changed }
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
                guard restore else {
                    if page?.state.current == result.state.current { page?.state = result.state }
                    return
                }
                conflict = ShelfConflict(result)
                search = ""
                // Nur die Liste hat sich geändert: laufendes HTML, Lesestelle
                // und Quellansicht der weiterhin ausgewählten Datei erhalten.
                if !busy, issue == nil, page?.content != nil, page?.state.current == result.state.current {
                    page?.state = result.state
                } else {
                    expanded = true; focusMode = false; run(.restore)
                }
            } catch {
                if active && page?.state.undo?.id == token { issue = error as? RegieLocalText.Failure ?? .storage }
            }
        }
    }

    private func consume() {
        guard let incoming = request, incoming.chat == chatID else { run(.restore); return }
        request = nil; search = ""
        if let page = incoming.page {
            run(.restore, pending: page)
        } else { run(.link(incoming.url)) }
    }
    private func run(_ intent: ChatFileShelf.Intent, pending: ChatFileShelf.Page? = nil, selection: [URL] = []) {
        guard active else { return }
        task?.cancel()
        let token = load.begin(chatID)
        retryRemoval = nil; issue = nil; busy = true
        // Eine bewusst gewählte Aufnahme wird auch bei einem sofortigen Tabwechsel zu Ende
        // geschrieben. Nur das Anzeigeergebnis verfällt mit dem Fensterauftrag.
        let job = Task { @MainActor in
            do {
                var next: ChatFileShelf.Page
                if let pending { next = try await shelf.forDisplay(chatID, pending: pending) }
                else if selection.count > 1 { next = try await shelf.pick(chatID, urls: selection) }
                else { next = try await shelf.page(chatID, intent: intent) }
                guard load.accepts(token, chat: chatID), !Task.isCancelled else { return }
                if next.content == nil { expanded = true; focusMode = false }
                page = next; busy = false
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
    /// Eine Entnahme ändert zunächst nur die Liste. Den Reader samt Webansicht
    /// erst ersetzen, wenn tatsächlich eine andere Fassung gewählt wurde.
    private func refreshAfterRemoval() {
        let token = load.id
        Task { @MainActor in
            let state = try? await shelf.state(chatID)
            guard load.accepts(token, chat: chatID) else { return }
            if let state, !busy, issue == nil, page?.content != nil, page?.state.current == state.current {
                page?.state = state
            } else {
                expanded = true; focusMode = false; run(.restore)
            }
        }
    }

    private func remove(_ item: Removal) {
        let token = load.id
        Task { @MainActor in
            do {
                let outcome = try await item.confirm(shelf, chat: chatID)
                guard load.accepts(token, chat: chatID) else { return }
                switch outcome {
                case .removed(let complete):
                    retained = !complete; search = ""
                    refreshAfterRemoval()
                case .changed(let state, let retry):
                    if !busy, issue == nil, item.keepsReader(from: page, in: state) {
                        page?.state = state
                    } else { run(.restore) }
                    retryRemoval = retry
                }
            } catch {
                guard load.accepts(token, chat: chatID) else { return }
                busy = false; issue = error as? RegieLocalText.Failure ?? .storage
            }
        }
    }
    private func reveal(_ target: RegieLocalText.Target) {
        let token = load.id, window = NSApp.keyWindow
        Task { @MainActor in
            let same = await Task.detached { (try? RegieLocalText.Target(target.url)) == target }.value
            guard load.accepts(token, chat: chatID), window?.isKeyWindow == true else { return }
            guard same else { issue = .changed; return }
            NSWorkspace.shared.activateFileViewerSelecting([target.url])
        }
    }
    private func choose() {
        guard let window = NSApp.keyWindow else { return }
        let token = load.id, picker = NSOpenPanel()
        picker.allowsMultipleSelection = true; picker.canChooseDirectories = false; picker.resolvesAliases = false
        picker.allowedContentTypes = [.item]
        picker.directoryURL = project.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        picker.prompt = String(localized: "Add to collection")
        picker.message = String(localized: "Temporary files are saved locally. Other files stay in place. Nothing is attached to the chat.")
        picker.beginSheetModal(for: window) { response in
            guard load.accepts(token, chat: chatID), response == .OK, let url = picker.urls.first else { return }
            search = ""; run(.picked(url), selection: picker.urls)
        }
    }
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(ShelfInk(scheme).accent).accessibilityHidden(true)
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
        }.font(.system(size: 12)).padding(10).background(ShelfInk(scheme).chosen)
    }
}

/// Nur ein geprüftes Ziel bekommt den manuellen Weg über den Finder.
struct ChatFileNotice: View {
    let problem: RegieLocalText.Failure
    let name: String?
    let reveal: () -> Void
    let reload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let name, problem.offersFinder {
                Text(verbatim: name).font(.headline).lineLimit(2).truncationMode(.middle)
            }
            Text(verbatim: message(problem)).foregroundStyle(.secondary)
            if name != nil && problem.offersFinder {
                Text("Show the file in Finder to open it yourself.").foregroundStyle(.secondary)
                Button(action: reveal) { Label("Show in Finder", systemImage: "folder") }
            }
            if problem.offersFinder { Button("Back to collection", action: reload) }
            else { Button("Reload", action: reload) }
        }.font(.system(size: 12)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func message(_ problem: RegieLocalText.Failure) -> String {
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
