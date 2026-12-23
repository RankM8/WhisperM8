import SwiftUI

extension ChatFileShelf.State {
    func listing(_ query: String) -> [ChatFileShelf.Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = q.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(q) }
        // Stabil: Ohne weiteres Kriterium gilt die Reihenfolge der Präsentationen.
        return matches.sorted { a, b in
            if (a.pinned == true) != (b.pinned == true) { return a.pinned == true }
            switch order ?? .recent {
            case .recent: return false
            case .name: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .type: return a.ext.localizedStandardCompare(b.ext) == .orderedAscending
            }
        }
    }
}

extension ChatFileShelf.Entry {
    var markdown: Bool { ["md", "markdown"].contains(ext) }
    var table: Bool { ["csv", "tsv"].contains(ext) }
    var photo: Bool { RegieMedia.images.contains(ext) }
    var sizeText: String {
        if stamp.bytes < 1000 { return "\(stamp.bytes) B" }
        return ByteCountFormatter.string(fromByteCount: stamp.bytes, countStyle: .file)
    }
    var format: String {
        if markdown { return "Markdown" }
        if photo { return String(localized: "Image") }
        if table { return String(localized: "Table") }
        if ext == "txt" || ext.isEmpty { return String(localized: "Text") }
        return ext.uppercased()
    }
    var origin: String { copy == nil ? String(localized: "Original") : String(localized: "Saved copy") }
    var icon: String { photo ? "photo" : table ? "tablecells" : "doc.text" }
    /// Name unter dem Bild, ohne Endung.
    var caption: String { (name as NSString).deletingPathExtension }
    /// Seitenverhältnis der Kachel. Extreme Streifen stehen vollständig in einer begrenzten Fläche.
    var ratio: CGFloat {
        guard let pixels, pixels.count == 2, pixels[1] > 0 else { return 1.5 }
        return min(4, max(0.3, CGFloat(pixels[0]) / CGFloat(pixels[1])))
    }
}

/// Ein Vorschaubild. Lädt erst, wenn es zu sehen ist, und zeigt bis dahin die nächstbeste Größe.
struct ShelfPicture: View {
    let file: ChatFileShelf.Entry
    /// Längste Kante auf dem Bildschirm.
    let points: CGFloat
    let thumbnails: ShelfThumbnails
    @Environment(\.displayScale) private var scale
    @State private var loaded: Loaded?

    /// Gehört zu genau einer Fassung. Nach einem Austausch der Datei zeigt die Kachel lieber nichts als das alte Bild.
    private struct Loaded { let id: UUID, digest: Data, image: CGImage }

    private struct Request: Equatable { let id: UUID, digest: Data, size: Int }

    var body: some View {
        let size = ShelfThumbnails.size(for: points, scale: scale)
        ZStack {
            AppTheme.control
            if let image = thumbnails.ready(file, size: size) ?? loaded.flatMap({ $0.id == file.id && $0.digest == file.digest ? $0.image : nil }) {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium).scaledToFit()
            } else { Image(systemName: "photo").foregroundStyle(AppTheme.textTertiary) }
        }.task(id: Request(id: file.id, digest: file.digest, size: size)) {
            let next = await thumbnails.image(file, size: size)
            if !Task.isCancelled { loaded = next.map { Loaded(id: file.id, digest: file.digest, image: $0) } }
        }
    }
}

struct ShelfNoteLabel: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.system(size: 13)).foregroundStyle(AppTheme.textPrimary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.borderStrong) }
            .padding(.horizontal, 12)
    }
}

/// Der eine hervorgehobene Knopf je Fläche. Weiß auf `accentStrong` trägt in beiden Modi.
struct ShelfPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize().foregroundStyle(.white)
            .padding(.horizontal, 11).frame(height: 30)
            .background(AppTheme.accentStrong.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.4).contentShape(Rectangle())
    }
}

struct ShelfFileInfo: View {
    let file: ChatFileShelf.Entry
    let reveal: () -> Void
    let done: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: file.name).font(.headline).textSelection(.enabled)
            Text(verbatim: ([file.format, file.pixels.flatMap { $0.count == 2 ? "\($0[0]) × \($0[1])" : nil }, file.sizeText,
                             file.date.formatted()] as [String?]).compactMap { $0 }.joined(separator: " · "))
            Text(verbatim: file.origin).foregroundStyle(.secondary)
            Text(verbatim: file.path).textSelection(.enabled).font(.system(size: 12))
            HStack {
                Button("Show in Finder", action: reveal)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 360)
    }
}
