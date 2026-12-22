import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Nur reguläre Dateien lesen, keine Links, Verzeichnisse oder Geräte.
enum RegieLocalText {
    enum Failure: Error { case unsupported, tooLarge, changed }
    struct Target: Equatable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        init(_ url: URL) throws {
            guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw Failure.unsupported }
            // Foundation verkürzt z. B. /private/var wieder zu /var. Für O_NOFOLLOW_ANY
            // den tatsächlichen Kernel-Pfad ohne diese erneute Aliasbildung verwenden.
            guard let canonical = realpath(url.path, nil) else { throw Failure.unsupported }
            defer { free(canonical) }
            let resolved = URL(fileURLWithPath: String(cString: canonical), isDirectory: false)
            var info = stat()
            guard lstat(resolved.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.unsupported }
            self.url = resolved
            device = info.st_dev
            inode = info.st_ino
        }
    }
    static let byteLimit = 512 * 1024
    static func data(_ url: URL, limit: Int, expected: Target? = nil) throws -> Data {
        guard url.isFileURL else { throw Failure.unsupported }
        var original = stat()
        guard lstat(url.path, &original) == 0, (original.st_mode & S_IFMT) == S_IFREG else { throw Failure.unsupported }
        let target = try expected ?? Target(url)
        let fd = open(target.url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsupported }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.unsupported }
        guard original.st_dev == info.st_dev, original.st_ino == info.st_ino else { throw Failure.changed }
        guard target.inode == info.st_ino && target.device == info.st_dev else { throw Failure.changed }
        guard info.st_size <= limit else { throw Failure.tooLarge }
        let data = try handle.read(upToCount: limit+1) ?? Data()
        guard data.count <= limit else { throw Failure.tooLarge }
        return data
    }
    static func read(_ url: URL, expected: Target? = nil) throws -> String {
        let data = try data(url, limit: byteLimit, expected: expected)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw Failure.unsupported }
        return text
    }
}

struct RegieFilePreview: View {
    let project: AgentProject?
    @Binding var request: RegieFileRequest?
    let chatID: UUID
    @State private var photo: CGImage?
    @State private var zoom = false
    @State private var loadID = UUID()
    @State private var proposed: RegieLocalText.Target?
    @State private var url: URL?
    @State private var displayedTarget: RegieLocalText.Target?
    @State private var finderError = false
    @State private var result: String?
    @State private var error: String?
    @State private var source = false
    @State private var active = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Choose file…") { choose() }
                Spacer()
                if let url {
                    if photo != nil {
                        Button { zoom.toggle() } label: { Image(systemName: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") }.help("Zoom")
                    }
                    if ["htm","html"].contains(url.pathExtension.lowercased()) ||
                        (["md","markdown"].contains(url.pathExtension.lowercased()) && (result?.utf8.count ?? 0) < 32000) {
                        Toggle("Source", isOn: $source).toggleStyle(.button)
                    }
                    Button { clear() } label: { Image(systemName: "xmark") }.help("Close file")
                }
            }.controlSize(.small)
            if let proposed {
                Text("Preview this file?").font(.headline)
                Text(verbatim: AgentWorkspaceUIModel.shared.session(id: chatID)?.title ?? "").font(.headline)
                Text(verbatim: proposed.url.path).textSelection(.enabled).font(.system(size: 11))
                Text("Only this file will be shown. No folder access or chat attachment.").foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { self.proposed = nil }
                    Button("Preview once") { load(proposed.url, expected: proposed) }
                }
            } else if let url {
                Text(verbatim: url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle).help(url.path)
                Button { revealInFinder() } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .controlSize(.small).disabled(displayedTarget == nil).help(url.path)
                if finderError {
                    Text("File changed. Choose the file again.").foregroundStyle(.secondary)
                }
                if let photo {
                    if zoom {
                        ScrollView([.horizontal,.vertical]) { Image(decorative: photo, scale: 1) }
                    } else {
                        Image(decorative: photo, scale: 1).resizable().scaledToFit()
                    }
                } else if let result {
                    if !source && ["htm", "html"].contains(url.pathExtension.lowercased()) {
                        RegieHTML(source: result).id(loadID).frame(maxWidth: .infinity, maxHeight: .infinity)
                        Text("Local HTML · scripts and network disabled").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if !source && ["md","markdown"].contains(url.pathExtension.lowercased()) && result.utf8.count < 32000 {
                        ScrollView { TranscriptMarkdownView(text: result).frame(maxWidth: .infinity, alignment: .leading) }
                            .environment(\.openURL, OpenURLAction { _ in .discarded })
                    } else {
                        if ["md", "markdown"].contains(url.pathExtension.lowercased()), result.utf8.count >= 32000 {
                            Text("Source only for large documents.").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        TranscriptTextView(document: NSAttributedString(string: result, attributes: [
                            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor
                        ]), revision: 1, startsAtEnd: false).id(loadID)
                    }
                } else if let error { Text(verbatim: error).foregroundStyle(.secondary) }
                else { ProgressView() }
            } else {
                Text("Ask in the chat: “Show me the file here.”").font(.headline)
                Text("Or choose a file yourself. The preview stays local.").foregroundStyle(.secondary)
                Text("Use ⇧⌘-click on a local file link in the terminal to preview it here.").foregroundStyle(.secondary)
                if let project, RegieExample.isSampleProject(project) {
                    Button("Open sample document") { presentSample("Freigabe.md", in: project) }
                    Button("Open sample HTML") { presentSample("Vorschau.html", in: project) }
                    Button("Open sample image") { presentSample("Abendlicht.png", in: project) }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12)).padding(12)
        .onAppear { active = true; consumeRequest() }
        .onChange(of: request?.id) { consumeRequest() }
        .onDisappear { active = false; clear() }
    }
    private func consumeRequest() {
        guard let request, request.chat == chatID else { return }
        clear()
        self.request = nil
        if let plan = request.plan {
            if plan.requiresConfirmation { proposed = plan.target }
            else { load(plan.target.url, expected: plan.target) }
            return
        }
        let token = loadID
        Task {
            let target = await Task.detached(priority: .userInitiated) { try? RegieLocalText.Target(request.url) }.value
            guard active, token == loadID else { return }
            if let target { proposed = target }
            else { url = request.url; error = String(localized: "File changed. Choose the file again.") }
        }
    }
    /// Die drei lokalen Beispiele durchlaufen denselben Anzeigeweg wie ein Chat-Aufruf.
    private func presentSample(_ name: String, in project: AgentProject) {
        guard RegieExample.isSampleProject(project) else { return }
        let path = URL(fileURLWithPath: project.path).appendingPathComponent(name).path
        let token = loadID
        Task {
            let plan = await Task.detached(priority: .userInitiated) {
                try? RegiePreviewPlan.prepare(path: path, project: project.path)
            }.value
            guard active, token == loadID else { return }
            guard let plan else { error = String(localized: "File changed. Choose the file again."); url = URL(fileURLWithPath: path); return }
            let offer = RegiePreviewOffer(chat: chatID, project: project.path, plan: plan)
            NotificationCenter.default.post(name: RegiePreviewOffer.notification, object: offer)
            if !offer.accepted {
                error = String(localized: "This preview requires an active chat.")
                url = plan.target.url
            }
        }
    }
    private func revealInFinder() {
        guard let target = displayedTarget else { return }
        let token = loadID
        Task {
            let same = await Task.detached(priority: .userInitiated) {
                (try? RegieLocalText.Target(target.url)) == target
            }.value
            guard active, token == loadID else { return }
            guard same else { finderError = true; displayedTarget = nil; return }
            NSWorkspace.shared.activateFileViewerSelecting([target.url])
        }
    }
    private func choose() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.text, .json, .html, .xml, .sourceCode, UTType(filenameExtension: "md") ?? .plainText] + RegieMedia.images.compactMap { UTType(filenameExtension: $0) }
        picker.directoryURL = project.map { URL(fileURLWithPath: $0.path) }
        picker.prompt = String(localized: "Preview once")
        picker.message = String(localized: "Only this file will be shown. No folder access or chat attachment.")
        picker.begin { response in
            guard active, response == .OK, let selected = picker.url else { return }
            load(selected)
        }
    }
    private func clear() {
        loadID = UUID(); url = nil; result = nil; error = nil; source = false
        photo = nil; zoom = false; proposed = nil
        displayedTarget = nil; finderError = false
    }
    private func load(_ selected: URL, expected: RegieLocalText.Target? = nil) {
        clear(); url = selected
        let token = loadID
        Task {
            do {
                let target = try await Task.detached(priority: .userInitiated) {
                    let target = try RegieLocalText.Target(selected)
                    if let expected, target != expected { throw RegieLocalText.Failure.changed }
                    return target
                }.value
                guard active, loadID == token else { return }
                displayedTarget = target
                if RegieMedia.images.contains(selected.pathExtension.lowercased()) {
                    let preview = try await Task.detached(priority: .userInitiated) { try RegieMedia.photo(selected, expected: target) }.value
                    guard active, loadID == token else { return }
                    photo = preview
                    return
                }
                let text = try await Task.detached(priority: .userInitiated) { try RegieLocalText.read(selected, expected: target) }.value
                guard active, loadID == token else { return }
                result = text
                if text.utf8.count >= 32000 && ["md", "markdown"].contains(selected.pathExtension.lowercased()) { source = true }
            } catch {
                guard active, loadID == token else { return }
                self.error = String(localized: "Cannot preview this file. Use a local UTF-8 file up to 512 KB or an image up to 24 MB.")
            }
        }
    }
}
