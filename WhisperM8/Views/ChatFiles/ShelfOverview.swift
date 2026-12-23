import SwiftUI

/// Was die Übersicht auslösen kann. Alles Weitere entscheidet `RegieFilePreview`.
@MainActor struct ShelfActions {
    var open: (ChatFileShelf.Entry) -> Void = { _ in }
    var compare: (UUID, UUID) -> Void = { _, _ in }
    var add: () -> Void = {}
    var sort: (ChatFileShelf.Order) -> Void = { _ in }
    var pin: ([ChatFileShelf.Entry], Bool) -> Void = { _, _ in }
    var info: (ChatFileShelf.Entry) -> Void = { _ in }
    var reveal: (ChatFileShelf.Entry) -> Void = { _ in }
    var copy: ([ChatFileShelf.Entry]) -> Void = { _ in }
    /// `nil` meint die ganze Ablage. Fragt immer nach.
    var remove: ([ChatFileShelf.Entry]?) -> Void = { _ in }
    /// `true`, wenn die Namen im Eingabefeld stehen.
    var mention: ([ChatFileShelf.Entry]) -> Bool = { _ in false }
    /// Diese Bilder stehen auf dem Bildschirm.
    var seen: (String, [ChatFileShelf.Entry]) -> Void = { _, _ in }
    /// Diese Reihe ist nicht mehr auf dem Bildschirm.
    var gone: (String) -> Void = { _ in }
}

/// Zustand der Übersicht. Bleibt stehen, während ein Dokument offen ist.
struct ShelfBrowse: Equatable {
    var filter = ShelfFilter.all
    var query = ""
    var searches = false
    var allDocuments = false
    var picking = false
    var chosen: Set<UUID> = []
    var cursor: UUID?

    mutating func toggle(_ id: UUID) {
        picking = true
        if chosen.remove(id) == nil { chosen.insert(id) }
    }
    /// Was Eingabe und Leertaste öffnen: nur, was Filter, Suche und „Alle zeigen“ gerade stehen lassen.
    func target(in rows: [[UUID]]) -> UUID? { cursor.flatMap { id in rows.contains { $0.contains(id) } ? id : nil } }
    mutating func endPicking() { picking = false; chosen = [] }
    mutating func endSearch() { searches = false; query = "" }

    /// Verschwundene Dateien dürfen nicht unsichtbar gewählt bleiben.
    mutating func keep(_ files: [ChatFileShelf.Entry]) {
        let ids = Set(files.map(\.id))
        chosen.formIntersection(ids)
        if let cursor, !ids.contains(cursor) { self.cursor = nil }
        if filter == .pinned, !files.contains(where: { $0.pinned == true }) { filter = .all }
    }
}

/// Welche Bildreihen gerade aufgebaut sind. Verbucht wird erst, wenn die Übersicht wirklich zu
/// sehen ist, und nur, was dann noch dasteht: Hinter einem Dokument kann eine Reihe kommen und gehen.
struct ShelfSeen {
    private var rows: [String: [UUID]] = [:]
    mutating func show(_ row: String, _ ids: [UUID]) { rows[row] = ids }
    mutating func hide(_ row: String) { rows[row] = nil }
    func due(_ unseen: [UUID]) -> Set<UUID> { Set(rows.values.joined()).intersection(unseen) }
}

struct ShelfOverview: View {
    let state: ChatFileShelf.State
    @Binding var browse: ShelfBrowse
    let thumbnails: ShelfThumbnails
    let new: Set<UUID>
    let actions: ShelfActions
    var searchRequest = 0
    /// Zählt hoch, wenn Neues oben steht.
    var topRequest = 0
    /// Nur für Messungen: Größe von außen statt aus dem Regler.
    var fixedHeight: Double?
    @AppStorage(PreferenceKeys.chatFilesPictureHeight) private var storedHeight = Double(ShelfRows.defaultHeight)
    /// Während des Ziehens am Regler. Gespeichert wird erst beim Loslassen.
    @State private var liveHeight: Double?
    @FocusState private var searching: Bool
    @FocusState private var focused: Bool

    private var height: CGFloat {
        CGFloat(min(Double(ShelfRows.sizes.upperBound), max(Double(ShelfRows.sizes.lowerBound), fixedHeight ?? liveHeight ?? storedHeight)))
    }
    private static let visibleDocuments = 3

    var body: some View {
        let contents = ShelfContents(state, filter: browse.filter, query: browse.query)
        GeometryReader { frame in
            let width = frame.size.width
            let scroller = NSScroller.preferredScrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let inner = max(1, width - 2 * ShelfRows.edge - scroller)
            let documents = shownDocuments(contents)
            let rows = pictureRows(contents, width: inner)
            VStack(spacing: 0) {
                ShelfToolbar(counts: contents.counts, order: state.order ?? .recent, browse: $browse, width: width, actions: actions,
                             search: { browse.searches ? browse.endSearch() : openSearch() })
                if browse.searches { searchField }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                            Color.clear.frame(height: 1).id(Self.top)
                            if contents.isEmpty { nothing }
                            if !documents.isEmpty {
                                Section {
                                    ForEach(documents) { file in
                                        ShelfDocumentRow(file: file, width: width, picking: browse.picking,
                                                         chosen: browse.chosen.contains(file.id), cursor: focused && browse.cursor == file.id,
                                                         actions: actions) { press(file) }
                                    }
                                } header: { documentsHeader(contents, shown: documents.count) }
                            }
                            if !rows.isEmpty {
                                Section {
                                    ForEach(rows) { row in
                                        if let round = row.round {
                                            ShelfRoundHeader(round: round, new: !new.isDisjoint(with: round.files.map(\.id)))
                                        }
                                        pictures(row)
                                    }
                                } header: { picturesHeader(contents) }
                            }
                        }
                        .padding(.horizontal, ShelfRows.edge).padding(.bottom, 20).frame(width: width - scroller)
                    }
                    .onChange(of: topRequest) { proxy.scrollTo(Self.top, anchor: .top) }
                    .onChange(of: browse.cursor) { _, id in if focused, let id { proxy.scrollTo(id) } }
                }
                if browse.picking {
                    ShelfSelectionBar(files: state.files.filter { browse.chosen.contains($0.id) }, width: width, actions: actions) { browse.endPicking() }
                }
            }
            .contentShape(Rectangle())
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space, .escape]) { key in
                press(key.key, documents.map { [$0.id] } + rows.map { $0.files.map(\.id) })
            }
        }
        .font(.system(size: 13)).foregroundStyle(AppTheme.textPrimary).background(AppTheme.background)
        .onChange(of: searchRequest) { openSearch() }
    }

    private static let top = "top"

    /// Eine flache Liste mit eindeutigen Kennungen. Verschachtelte Listen mit gleichen
    /// Nummern je Runde ließ `LazyVStack` stellenweise leer.
    private struct PictureRow: Identifiable {
        let id: String
        let files: [ChatFileShelf.Entry]
        let layout: ShelfRows.Row
        /// Nur an der ersten Reihe einer Runde.
        let round: ShelfRound?
        let endsRound: Bool
    }
    private func pictureRows(_ contents: ShelfContents, width: CGFloat) -> [PictureRow] {
        contents.pictures.flatMap { round in
            let rows = ShelfRows.layout(ratios: round.files.map(\.ratio), width: width, target: height)
            return rows.enumerated().map { index, row in
                let files = Array(round.files[row.items])
                return PictureRow(id: "row-" + files[0].id.uuidString, files: files, layout: row,
                                  round: index == 0 && contents.groupsByTime ? round : nil, endsRound: index == rows.count - 1)
            }
        }
    }

    private func shownDocuments(_ contents: ShelfContents) -> [ChatFileShelf.Entry] {
        folds(contents) && !browse.allDocuments ? Array(contents.documents.prefix(Self.visibleDocuments)) : contents.documents
    }
    /// Nur in „Alle“ ohne Suche: Sonst hat man die Dokumente gerade selbst verlangt.
    private func folds(_ contents: ShelfContents) -> Bool {
        browse.filter == .all && browse.query.isEmpty && contents.documents.count > Self.visibleDocuments
    }

    // MARK: Klick und Tasten

    private func press(_ file: ChatFileShelf.Entry) {
        focused = true
        browse.cursor = file.id
        if browse.picking || NSEvent.modifierFlags.contains(.command) { browse.toggle(file.id) } else { actions.open(file) }
    }

    private func press(_ key: KeyEquivalent, _ rows: [[UUID]]) -> KeyPress.Result {
        switch key {
        case .escape:
            if browse.picking { browse.endPicking() } else if browse.searches { browse.endSearch() } else { return .ignored }
        case .return, .space:
            guard let target = browse.target(in: rows), let file = state.files.first(where: { $0.id == target }) else { return .ignored }
            if browse.picking { browse.toggle(file.id) } else { actions.open(file) }
        default:
            let direction: ShelfCursor.Direction = key == .leftArrow ? .left : key == .rightArrow ? .right : key == .upArrow ? .up : .down
            browse.cursor = ShelfCursor.move(browse.cursor, direction, in: rows)
        }
        return .handled
    }

    private func openSearch() {
        browse.searches = true
        DispatchQueue.main.async { searching = true }
    }

    // MARK: Teile

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.textSecondary).accessibilityHidden(true)
            TextField("Search files", text: $browse.query).textFieldStyle(.plain).focused($searching)
                .accessibilityLabel(Text("Search files")).onExitCommand { browse.endSearch(); focused = true }
            if !browse.query.isEmpty {
                Button { browse.query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill").frame(width: 20, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(AppTheme.textSecondary)
                    .accessibilityLabel(Text("Clear search")).help(Text("Clear search"))
            }
        }.padding(.horizontal, 10).frame(height: 32).background(AppTheme.control, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, ShelfRows.edge).padding(.bottom, 10)
    }

    private var nothing: some View {
        VStack(spacing: 8) {
            Text("No matching files").foregroundStyle(AppTheme.textSecondary)
            Button("Clear search") { browse.endSearch(); browse.filter = .all }.buttonStyle(.plain).foregroundStyle(AppTheme.accent)
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private func header(_ title: Text, _ count: Int, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 6) {
            title.fontWeight(.semibold)
            Text(verbatim: String(count)).monospacedDigit()
            Spacer(minLength: 4)
            trailing()
        }.foregroundStyle(AppTheme.textSecondary).padding(.horizontal, 2).frame(height: 36).background(AppTheme.background)
            .accessibilityElement(children: .contain)
    }

    private func documentsHeader(_ contents: ShelfContents, shown: Int) -> some View {
        header(Text("Documents"), contents.documents.count) {
            if folds(contents) {
                Button { browse.allDocuments.toggle() } label: {
                    Group { if browse.allDocuments { Text("Show fewer") } else { Text("Show all") } }
                        .fontWeight(.medium).padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(AppTheme.accent)
            }
        }
    }

    private func picturesHeader(_ contents: ShelfContents) -> some View {
        header(Text("Pictures"), contents.pictureFiles.count) {
            Slider(value: Binding(get: { Double(height) }, set: { liveHeight = $0 }),
                   in: Double(ShelfRows.sizes.lowerBound)...Double(ShelfRows.sizes.upperBound)) { editing in
                if !editing, let liveHeight { storedHeight = liveHeight; self.liveHeight = nil }
            }.controlSize(.small).tint(AppTheme.accent).frame(width: 84)
                .accessibilityLabel(Text("Picture size")).help(Text("Picture size"))
        }
    }

    private func pictures(_ row: PictureRow) -> some View {
        HStack(alignment: .top, spacing: ShelfRows.gap) {
            ForEach(Array(row.files.enumerated()), id: \.element.id) { index, file in
                ShelfTile(file: file, size: CGSize(width: row.layout.widths[index], height: row.layout.height), caption: height >= ShelfRows.captionHeight,
                          picking: browse.picking, chosen: browse.chosen.contains(file.id), cursor: focused && browse.cursor == file.id,
                          thumbnails: thumbnails, actions: actions) { press(file) }.id(file.id)
            }
        }.padding(.bottom, row.endsRound ? ShelfRows.gap + 8 : ShelfRows.gap).onAppear { actions.seen(row.id, row.files) }
            .onDisappear { actions.gone(row.id) }
            // Ein neues oder erneut gezeigtes Bild kann in eine Reihe rutschen, die schon steht.
            .onChange(of: row.files) { actions.seen(row.id, row.files) }
    }
}

// MARK: - Leiste

private struct ShelfToolbar: View {
    let counts: ShelfContents.Counts
    let order: ChatFileShelf.Order
    @Binding var browse: ShelfBrowse
    let width: CGFloat
    let actions: ShelfActions
    let search: () -> Void

    var body: some View {
        let narrow = width < 400, tiny = width < 280
        HStack(spacing: narrow ? 0 : 4) {
            HStack(spacing: 0) {
                segment(.all, Text("All"), counts.all, narrow, tiny)
                segment(.pictures, Text("Pictures"), counts.pictures, narrow, tiny)
                segment(.documents, Text("Documents"), counts.documents, narrow, tiny)
                if counts.pinned > 0 { pinned(narrow) }
            }.padding(2).background(AppTheme.control, in: RoundedRectangle(cornerRadius: 8)).fixedSize()
            Spacer(minLength: 0)
            icon("Search files", "magnifyingglass", narrow, on: browse.searches, help: "Search files (⌘F)", search)
            icon("Select several files", "checkmark.circle", narrow, on: browse.picking, help: "Select several files (or ⌘-click)") {
                if browse.picking { browse.endPicking() } else { browse.picking = true }
            }
            if !narrow { icon("Add file", "plus", narrow, help: "Add file", actions.add) }
            Menu {
                if narrow { Button("Add file", systemImage: "plus", action: actions.add); Divider() }
                Picker("Sort by", selection: Binding(get: { order }, set: { actions.sort($0) })) {
                    Text("Recently added").tag(ChatFileShelf.Order.recent)
                    Text("File name").tag(ChatFileShelf.Order.name)
                    Text("File type").tag(ChatFileShelf.Order.type)
                }.pickerStyle(.inline)
                Divider()
                Button("Clear collection", systemImage: "trash", role: .destructive) { actions.remove(nil) }
            } label: { Image(systemName: "ellipsis").font(.system(size: 14)).frame(width: narrow ? 26 : 30, height: 30).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(Text("Manage collection")).help(Text("Sort by, clear collection"))
        }.foregroundStyle(AppTheme.textSecondary).padding(.horizontal, narrow ? 8 : ShelfRows.edge).frame(height: 50)
    }

    private func segment(_ filter: ShelfFilter, _ title: Text, _ count: Int, _ narrow: Bool, _ tiny: Bool) -> some View {
        let on = browse.filter == filter
        return Button { browse.filter = filter } label: {
            HStack(spacing: 4) {
                title.fontWeight(on ? .semibold : .regular)
                if !narrow { Text(verbatim: String(count)).monospacedDigit().foregroundStyle(AppTheme.textSecondary) }
            }.modifier(Segment(on: on, padding: tiny ? 3 : narrow ? 5 : 10))
        }.buttonStyle(.plain).font(.system(size: narrow ? 12 : 13)).accessibilityValue(Text(verbatim: String(count)))
            .accessibilityAddTraits(on ? [.isSelected] : [])
    }
    private func pinned(_ narrow: Bool) -> some View {
        let on = browse.filter == .pinned
        return Button { browse.filter = on ? .all : .pinned } label: {
            HStack(spacing: 4) {
                Image(systemName: on ? "pin.fill" : "pin").font(.system(size: 11))
                if !narrow { Text(verbatim: String(counts.pinned)).monospacedDigit() }
            }.modifier(Segment(on: on, padding: narrow ? 5 : 8))
        }.buttonStyle(.plain).accessibilityLabel(Text("Pinned")).accessibilityValue(Text(verbatim: String(counts.pinned)))
            .help(Text("Pinned only")).accessibilityAddTraits(on ? [.isSelected] : [])
    }
    private struct Segment: ViewModifier {
        let on: Bool, padding: CGFloat
        func body(content: Content) -> some View {
            content.lineLimit(1).foregroundStyle(on ? AppTheme.textPrimary : AppTheme.textSecondary)
                .padding(.horizontal, padding).frame(height: 26)
                .background(on ? AppTheme.segmentActive : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(AppTheme.border, lineWidth: 0.5) } }
                .contentShape(Rectangle())
        }
    }
    private func icon(_ title: LocalizedStringKey, _ name: String, _ narrow: Bool, on: Bool = false, help: LocalizedStringKey,
                      _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14)).frame(width: narrow ? 26 : 30, height: 30).contentShape(Rectangle())
                .foregroundStyle(on ? AppTheme.accent : AppTheme.textSecondary)
        }.buttonStyle(.plain).accessibilityLabel(Text(title)).help(Text(help)).accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

private struct ShelfSelectionBar: View {
    let files: [ChatFileShelf.Entry]
    let width: CGFloat
    let actions: ShelfActions
    let done: () -> Void

    var body: some View {
        let photos = files.filter(\.photo)
        let pin = files.contains { $0.pinned != true }
        HStack(spacing: 2) {
            Group {
                if files.isEmpty { Text("Click files") }
                else if width < 340 { Text(verbatim: String(files.count)).accessibilityLabel(Text("\(files.count) selected")) }
                else { Text("\(files.count) selected") }
            }.fontWeight(.semibold).lineLimit(1).padding(.leading, 6).monospacedDigit()
            Spacer(minLength: 0)
            icon("Compare", "rectangle.split.2x1", help: "Compare two pictures", photos.count == 2) {
                actions.compare(photos[0].id, photos[1].id); done()
            }
            if pin || files.isEmpty { icon("Pin to top", "pin", help: "Pin to top", !files.isEmpty) { actions.pin(files, true); done() } }
            else { icon("Unpin", "pin.slash", help: "Unpin", true) { actions.pin(files, false); done() } }
            icon("Copy", "doc.on.doc", help: "Copy", !files.isEmpty) { actions.copy(files); done() }
            // Die Auswahl bleibt bis zur Antwort stehen: „Abbrechen“ soll sie nicht verlieren.
            icon("Remove from collection", "trash", help: "Remove from collection", !files.isEmpty) { actions.remove(files) }
            if !files.isEmpty {
                Button { if actions.mention(files) { done() } } label: { Text("Mention in chat") }.buttonStyle(ShelfPrimaryButton()).padding(.leading, 4)
            }
        }.font(.system(size: width < 340 ? 12 : 13)).padding(.horizontal, width < 340 ? 6 : 10).frame(height: 46).background(AppTheme.sidebar)
            .overlay(alignment: .top) { AppTheme.border.frame(height: 1) }
    }
    private func icon(_ title: LocalizedStringKey, _ name: String, help: LocalizedStringKey, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13)).frame(width: width < 340 ? 25 : 30, height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(AppTheme.textSecondary).opacity(enabled ? 1 : 0.4).disabled(!enabled)
            .accessibilityLabel(Text(title)).help(Text(help))
    }
}

// MARK: - Einträge

private struct ShelfItemMenu: View {
    let file: ChatFileShelf.Entry
    let actions: ShelfActions
    var body: some View {
        Button("Open", systemImage: "arrow.up.left.and.arrow.down.right") { actions.open(file) }
        Button("Mention in chat", systemImage: "text.cursor") { _ = actions.mention([file]) }
        if file.pinned == true { Button("Unpin", systemImage: "pin.slash") { actions.pin([file], false) } }
        else { Button("Pin to top", systemImage: "pin") { actions.pin([file], true) } }
        Button("Copy", systemImage: "doc.on.doc") { actions.copy([file]) }
        Button("File information", systemImage: "info.circle") { actions.info(file) }
        Button("Show in Finder", systemImage: "folder") { actions.reveal(file) }
        Divider()
        Button("Remove from collection", systemImage: "minus.circle", role: .destructive) { actions.remove([file]) }
    }
}

private struct ShelfCheck: View {
    let on: Bool
    /// Auf einem Bild braucht der leere Kreis einen eigenen Grund.
    var overPicture = false
    var body: some View {
        ZStack {
            Circle().fill(on ? AppTheme.accentStrong : overPicture ? Color.black.opacity(0.45) : Color.clear)
            Circle().strokeBorder(on ? Color.clear : overPicture ? Color.white : AppTheme.textSecondary, lineWidth: 1.5)
            if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
        }.frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

private struct ShelfDocumentRow: View {
    let file: ChatFileShelf.Entry
    let width: CGFloat
    let picking: Bool, chosen: Bool, cursor: Bool
    let actions: ShelfActions
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            HStack(spacing: 10) {
                if picking { ShelfCheck(on: chosen) }
                Image(systemName: file.icon).font(.system(size: 14)).foregroundStyle(AppTheme.textSecondary).frame(width: 18).accessibilityHidden(true)
                Text(verbatim: file.name).fontWeight(.medium).truncationMode(.middle)
                Spacer(minLength: 0)
                if file.pinned == true { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(AppTheme.accent).accessibilityLabel(Text("Pinned")) }
                Group {
                    if width >= 490 { Text(verbatim: file.sizeText) }
                    Text(file.date, format: Calendar.current.isDateInToday(file.date) ? .dateTime.hour().minute() : .dateTime.day().month(.twoDigits))
                }.font(.system(size: 12).monospacedDigit()).foregroundStyle(AppTheme.textSecondary).fixedSize()
            }.lineLimit(1).padding(.horizontal, 8).frame(height: 32)
                .background(chosen ? AppTheme.accentTint : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay { if cursor { RoundedRectangle(cornerRadius: 7).strokeBorder(AppTheme.accent, lineWidth: 1.5) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(file.id).help(file.path + " · " + file.origin + " · " + file.sizeText)
            .accessibilityValue(Text(verbatim: file.origin)).accessibilityAddTraits(chosen ? [.isSelected] : [])
            .contextMenu { ShelfItemMenu(file: file, actions: actions) }
    }
}

private struct ShelfRoundHeader: View {
    let round: ShelfRound
    let new: Bool
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium; formatter.timeStyle = .short; formatter.doesRelativeDateFormatting = true
        return formatter
    }()
    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: Self.time.string(from: round.date))
            Group { if round.files.count == 1 { Text("1 picture") } else { Text("\(round.files.count) pictures") } }
            if new { Text("New").fontWeight(.semibold).foregroundStyle(AppTheme.accent) }
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
            .padding(.horizontal, 2).padding(.top, 2).padding(.bottom, 6)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

private struct ShelfTile: View {
    let file: ChatFileShelf.Entry
    let size: CGSize
    let caption: Bool, picking: Bool, chosen: Bool, cursor: Bool
    let thumbnails: ShelfThumbnails
    let actions: ShelfActions
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            VStack(alignment: .leading, spacing: 4) {
                ShelfPicture(file: file, points: max(size.width, size.height), thumbnails: thumbnails)
                    .frame(width: size.width, height: size.height).clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(alignment: .topLeading) { if picking { ShelfCheck(on: chosen, overPicture: true).padding(6) } }
                    .overlay(alignment: .topTrailing) {
                        if file.pinned == true {
                            Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.white).frame(width: 20, height: 20)
                                .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).padding(5)
                                .accessibilityLabel(Text("Pinned"))
                        }
                    }
                    .overlay {
                        if chosen || cursor {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(AppTheme.accent, lineWidth: chosen ? 3 : 2)
                        }
                    }
                if caption {
                    Text(verbatim: file.caption).font(.system(size: 12)).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
                        .truncationMode(.tail).padding(.horizontal, 2).frame(width: size.width, height: 16, alignment: .leading)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(file.name + " · " + file.sizeText)
            .accessibilityLabel(Text("View large") + Text(verbatim: ": " + file.name)).accessibilityAddTraits(chosen ? [.isSelected] : [])
            .contextMenu { ShelfItemMenu(file: file, actions: actions) }
    }
}
