import SwiftUI

/// Farben des Leseraums. Das Papier ist etwas wärmer als die Dateiliste.
struct ShelfInk {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    func shade(_ light: Int, _ night: Int) -> Color {
        let rgb = dark ? night : light
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    var panel: Color { shade(0xf5f5f8, 0x202126) }
    var bar: Color { shade(0xf0f0f4, 0x1c1d22) }
    var paper: Color { shade(0xfdfcf9, 0x191a1e) }
    var ink: Color { shade(0x25252e, 0xf0f0f3) }
    var body: Color { shade(0x393a45, 0xd0d0d7) }
    var dim: Color { shade(0x5c5e70, 0xacadb8) }
    var line: Color { shade(0xd7d7df, 0x34353d) }
    var well: Color { shade(0xeaeaf0, 0x16171b) }
    var accent: Color { shade(0x6341b0, 0xbba9ff) }
    var chosen: Color { shade(0xe6dff9, 0x353148) }
    var contrast: Color { shade(0xfaf7ff, 0x24184a) }
}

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
}

struct ChatShelfList: View {
    let state: ChatFileShelf.State
    @Binding var search: String
    @Binding var expanded: Bool
    let add: () -> Void
    let select: (UUID) -> Void
    let remove: (ChatFileShelf.Entry?) -> Void
    var arrange: (ChatFileShelf.Arrangement) -> Void = { _ in }
    var read: (UUID) -> Void = { _ in }
    var reveal: (ChatFileShelf.Entry) -> Void = { _ in }
    var thumbnail: (ChatFileShelf.Entry) async -> CGImage? = { _ in nil }
    var searchRequest = 0
    var maxListHeight: CGFloat = 194
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searching: Bool
    @FocusState private var focused: UUID?
    @State private var info: ChatFileShelf.Entry?
    private var colors: ShelfInk { ShelfInk(scheme) }

    var body: some View {
        let items = state.listing(search)
        let height = items.isEmpty ? 38 : min(maxListHeight, CGFloat(items.count) * 39 - 1)
        VStack(spacing: 9) {
            GeometryReader { geometry in tools(geometry.size.width) }.frame(height: 31)
            if items.isEmpty {
                HStack {
                    Text("No matching files")
                    Button("Clear search") { search = ""; searching = true }.buttonStyle(.link)
                }.frame(height: 38)
            } else {
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(items) { file in row(file, width: geometry.size.width, items: items).id(file.id) }
                            }.padding(.horizontal, geometry.size.width < 490 ? 7 : 10)
                        }
                        .onAppear { if let id = state.selected { proxy.scrollTo(id) } }
                        .onChange(of: state.selected) { if let id = state.selected { proxy.scrollTo(id) } }
                        .onChange(of: items.map(\.id)) { if let first = items.first { proxy.scrollTo(first.id, anchor: .top) } }
                    }
                }.frame(height: height)
            }
        }
        .padding(.top, 12).padding(.bottom, 11)
        .font(.custom("Seravek", size: 13)).foregroundStyle(colors.ink).background(colors.panel)
        .onChange(of: searchRequest) { searching = true }
        .onKeyPress(.escape) { search = ""; searching = false; return .handled }
        .sheet(item: $info) { file in
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: file.name).font(.headline).textSelection(.enabled)
                Text(verbatim: file.format + " · " + file.sizeText + " · " + file.date.formatted())
                Text(verbatim: file.origin).foregroundStyle(.secondary)
                Text(verbatim: file.path).textSelection(.enabled).font(.system(size: 12))
                HStack {
                    Button("Show in Finder") { info = nil; DispatchQueue.main.async { reveal(file) } }
                    Spacer()
                    Button("Done") { info = nil }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 360)
        }
    }

    private func tools(_ width: CGFloat) -> some View {
        HStack(spacing: width < 380 ? 3 : 7) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(colors.dim).accessibilityHidden(true)
                TextField("Search files", text: $search).textFieldStyle(.plain).focused($searching)
                    .accessibilityLabel(Text("Search files"))
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: { Image(systemName: "xmark.circle.fill").frame(width: 20, height: 26) }
                        .accessibilityLabel(Text("Clear search")).help(Text("Clear search"))
                } else if width >= 490 { Text(verbatim: "⌘ F").foregroundStyle(colors.dim).accessibilityHidden(true) }
            }.padding(.horizontal, 8).frame(height: 31).background(colors.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(searching ? colors.accent : colors.line))
            Menu {
                Picker("Sort by", selection: Binding(get: { state.order ?? .recent }, set: { arrange(.order($0)) })) {
                    Text("Recently added").tag(ChatFileShelf.Order.recent)
                    Text("File name").tag(ChatFileShelf.Order.name)
                    Text("File type").tag(ChatFileShelf.Order.type)
                }.pickerStyle(.inline)
            } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 28, height: 29) }.fixedSize()
                .accessibilityLabel(Text("Sort by")).help(Text("Sort by"))
            Button(action: add) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                    if width >= 380 { Text("Add").fontWeight(.semibold) }
                }.padding(.horizontal, 10).frame(height: 30)
                    .foregroundStyle(colors.contrast).background(colors.accent, in: RoundedRectangle(cornerRadius: 7))
            }.accessibilityLabel(Text("Add file")).help(Text("Add file"))
            Menu {
                Button("Collapse list", systemImage: "rectangle.topthird.inset.filled") { expanded = false }
                Button("Clear collection", systemImage: "trash", role: .destructive) { remove(nil) }
            } label: { dots }.fixedSize().accessibilityLabel(Text("Manage collection")).help(Text("Manage collection"))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain)
            .padding(.horizontal, width < 490 ? 10 : 14).lineLimit(1)
    }

    private var dots: some View { Image(systemName: "ellipsis").frame(width: 26, height: 28).contentShape(Rectangle()) }

    private func move(_ id: UUID, by step: Int, in items: [ChatFileShelf.Entry]) -> KeyPress.Result {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return .ignored }
        let next = i + step
        if items.indices.contains(next) { focused = items[next].id; select(items[next].id) }
        return .handled
    }

    private func row(_ file: ChatFileShelf.Entry, width: CGFloat, items: [ChatFileShelf.Entry]) -> some View {
        let selected = file.id == state.selected
        let nameSize: CGFloat = width < 490 ? 13 : 14
        let nameFont = selected ? Font.custom("Seravek-Medium", size: nameSize) : Font.custom("Seravek", size: nameSize)
        return HStack(spacing: 3) {
            Button { select(file.id) } label: {
                HStack(spacing: width < 380 ? 6 : 10) {
                    ShelfIcon(file: file, thumbnail: thumbnail).frame(width: 23, height: 24).accessibilityHidden(true)
                    Text(verbatim: file.name).truncationMode(.middle).font(nameFont)
                    Spacer(minLength: 0)
                    if file.pinned == true { Image(systemName: "pin.fill").foregroundStyle(colors.accent).accessibilityLabel(Text("Pinned")) }
                    if file.copy != nil && width >= 380 { Image(systemName: "checkmark.square").foregroundStyle(colors.dim).accessibilityHidden(true) }
                    if width >= 490 { Text(verbatim: file.sizeText).foregroundStyle(colors.dim).frame(width: 66, alignment: .trailing) }
                    Text(file.date, format: Calendar.current.isDateInToday(file.date) ? .dateTime.hour().minute() : .dateTime.day().month(.twoDigits))
                        .foregroundStyle(colors.dim).fixedSize().monospacedDigit()
                }.font(.custom("Seravek", size: width < 380 ? 11 : 12)).frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).help(file.path + " · " + file.origin + " · " + file.sizeText)
                .accessibilityValue(Text(verbatim: file.origin)).accessibilityAddTraits(selected ? [.isSelected] : [])
                .focused($focused, equals: file.id)
                .onKeyPress(.upArrow) { move(file.id, by: -1, in: items) }
                .onKeyPress(.downArrow) { move(file.id, by: 1, in: items) }
            Menu {
                Text(verbatim: file.name + " · " + file.sizeText)
                Button("Open in reading mode", systemImage: "arrow.up.left.and.arrow.down.right") { read(file.id) }
                if file.pinned == true {
                    Button("Unpin", systemImage: "pin.slash") { arrange(.pin(file.id, false)) }
                } else { Button("Pin to top", systemImage: "pin") { arrange(.pin(file.id, true)) } }
                Button("File information", systemImage: "info.circle") { info = file }
                Button("Show in Finder", systemImage: "folder") { reveal(file) }
                Divider()
                Button("Remove from collection", systemImage: "minus.circle", role: .destructive) { remove(file) }
            } label: { dots.foregroundStyle(selected ? colors.accent : colors.dim) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(Text("File actions") + Text(verbatim: ": " + file.name)).help(Text("File actions"))
        }.lineLimit(1).padding(.leading, 7).padding(.trailing, 4)
            .background(selected ? colors.chosen : Color.clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct ShelfIcon: View {
    let file: ChatFileShelf.Entry
    let thumbnail: (ChatFileShelf.Entry) async -> CGImage?
    @State private var image: CGImage?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let colors = ShelfInk(scheme)
        Group {
            if file.photo {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill().frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else { Image(systemName: "photo").foregroundStyle(colors.dim) }
            } else if file.table {
                Image(systemName: "tablecells").foregroundStyle(colors.shade(0x197455, 0x75d7b0))
            } else {
                Image(systemName: file.markdown ? "doc.richtext" : "doc.text")
                    .foregroundStyle(file.markdown ? colors.shade(0x2563a4, 0x86bbfd) : file.ext == "txt" ? colors.shade(0xa45d15, 0xf7bb77) : colors.shade(0xad416a, 0xfc9fbd))
            }
        }.font(.system(size: 19)).task(id: file) {
            image = nil
            guard file.photo else { return }
            let next = await thumbnail(file)
            if !Task.isCancelled { image = next }
        }
    }
}
