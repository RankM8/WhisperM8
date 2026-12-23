import SwiftUI

/// Kopf eines Dokuments: zurück, Name, wenige Knöpfe. Füllt es das ganze Fenster, bleibt
/// links Platz für die Fensterknöpfe.
struct ShelfDocumentHeader<Trailing: View>: View {
    let name: String
    let wide: Bool
    let back: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 2) {
            Button(action: back) {
                HStack(spacing: 4) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .medium)); Text("Files") }
                    .padding(.leading, 4).padding(.trailing, 8).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(AppTheme.textSecondary).fixedSize()
                .accessibilityLabel(Text("Back to files")).help(Text("Back to files (Esc)"))
            Text(verbatim: name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(name)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }.font(.system(size: 13)).foregroundStyle(AppTheme.textPrimary)
            .padding(.leading, wide ? PictureStageView.trafficLights : 8).padding(.trailing, 8).frame(height: 44)
            .overlay(alignment: .bottom) { AppTheme.border.frame(height: 1) }
    }
}

struct ChatFileReader: View {
    let file: ChatFileShelf.Entry
    let text: String?
    let reveal: () -> Void
    var reading = ShelfReading()
    /// Füllt das ganze Chatfenster.
    var wide = false
    var back: () -> Void = {}
    var expand: () -> Void = {}
    var actions = ShelfActions()
    /// Meldet den Scrollbereich, damit die Tasten im großen Dokument blättern.
    var scrolls: (NSScrollView) -> Void = { _ in }
    @State private var source = false
    @State private var htmlMode = ChatHTMLMode.preview
    @State private var typography = false
    @State private var copied: Bool?
    @State private var table: ShelfTable?
    @State private var words: Int?
    @State private var scroll = ShelfScroll()
    private var html: Bool { ["html", "htm"].contains(file.ext) }
    private var large: Bool { (text?.utf8.count ?? 0) >= 32000 }
    private var prose: Bool { file.markdown && !large && !source }
    private var raw: Bool { html ? htmlMode == .source : !prose && (!file.table || source) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            VStack(spacing: 0) {
                bar(width)
                if html {
                    ChatHTMLControls(mode: $htmlMode)
                    AppTheme.border.frame(height: 1)
                } else if (file.markdown && !large) || file.table { modes }
                if file.markdown && large { Text("Source only for large documents.").foregroundStyle(AppTheme.textSecondary).padding(6) }
                document(width).id(raw).frame(maxWidth: .infinity, maxHeight: .infinity)
                AppTheme.border.frame(height: 1)
                ShelfFooter(file: file, words: words, width: width, scroll: scroll)
            }.foregroundStyle(AppTheme.textPrimary).background(AppTheme.background)
                .overlay(alignment: .bottom) {
                    if let copied {
                        ShelfNoteLabel(text: copied ? String(localized: "Text copied") : String(localized: "Could not copy text."))
                            .padding(.bottom, 40)
                            .task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { self.copied = nil } }
                    }
                }
        }
        .task {
            guard let text else { return }
            let csv = file.table, tsv = file.ext == "tsv"
            let result = await Task.detached(priority: .userInitiated) {
                (csv ? ShelfTable(text, tsv: tsv) : nil, text.split(whereSeparator: { $0.isWhitespace }).count)
            }.value
            guard !Task.isCancelled else { return }
            table = result.0; words = result.1
        }
        .onChange(of: htmlMode) { if htmlMode != .source { scroll.disconnect() } }
        .onDisappear { htmlMode = .preview; scroll.disconnect() }
    }

    private func attach(_ view: NSScrollView) {
        scroll.connect(view, reading: reading, key: .init(id: file.id, digest: file.digest, source: raw))
        scrolls(view)
    }

    @ViewBuilder private func document(_ width: CGFloat) -> some View {
        if let text {
            if html && htmlMode == .interactive { ChatInteractiveHTML(source: text) }
            else if html && htmlMode == .preview { RegieHTML(source: text) }
            else if prose {
                ScrollView {
                    ShelfProse(text: text, width: width, face: reading.face, size: reading.size)
                        .background(ShelfScrollAnchor(attach: attach))
                }
            } else if file.table && !source {
                if let table {
                    if table.malformed { Text("This table could not be parsed. Switch to Source.").padding() }
                    else { ScrollView([.horizontal, .vertical]) { ShelfGrid(table: table).background(ShelfScrollAnchor(attach: attach)) } }
                } else { ProgressView().controlSize(.small) }
            } else {
                TranscriptTextView(document: NSAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.labelColor
                ]), revision: 1, startsAtEnd: false, onScrollView: attach)
            }
        }
    }

    private func bar(_ width: CGFloat) -> some View {
        let label = wide ? String(localized: "Back to the column (Esc)") : String(localized: "Read large")
        return ShelfDocumentHeader(name: file.name, wide: wide, back: back) {
            Group {
                if let text { action(String(localized: "Copy contents"), "doc.on.doc") { copy(text) } }
                if width >= 340 { action(String(localized: "Show in Finder"), "folder", reveal) }
                action(label, wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", expand)
                Menu {
                    Button("Mention in chat", systemImage: "text.cursor") { _ = actions.mention([file]) }
                    if file.pinned == true { Button("Unpin", systemImage: "pin.slash") { actions.pin([file], false) } }
                    else { Button("Pin to top", systemImage: "pin") { actions.pin([file], true) } }
                    Button("File information", systemImage: "info.circle") { actions.info(file) }
                    Button("Show in Finder", systemImage: "folder", action: reveal)
                    Divider()
                    Button("Remove from collection", systemImage: "minus.circle", role: .destructive) { actions.remove([file]) }
                } label: { Image(systemName: "ellipsis").font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(Text("File actions")).help(Text("File actions"))
            }.foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var modes: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                segment(Text("Preview"), false)
                segment(Text("Source"), true)
            }.padding(2).background(AppTheme.control, in: RoundedRectangle(cornerRadius: 7)).fixedSize()
            Spacer(minLength: 0)
            if prose {
                Button { typography.toggle() } label: { Text(verbatim: "Aa").font(.system(size: 14)).frame(width: 30, height: 26).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(AppTheme.textSecondary)
                    .accessibilityLabel(Text("Font and size")).help(Text("Font and size"))
                    .popover(isPresented: $typography) { preferences }
            }
        }.font(.system(size: 12)).padding(.horizontal, 12).frame(height: 40)
    }
    private func action(_ title: String, _ icon: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon).font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(title).accessibilityLabel(Text(verbatim: title))
    }
    private func segment(_ title: Text, _ value: Bool) -> some View {
        Button { source = value } label: {
            title.fontWeight(source == value ? .semibold : .regular)
                .foregroundStyle(source == value ? AppTheme.textPrimary : AppTheme.textSecondary)
                .padding(.horizontal, 10).frame(height: 23)
                .background(source == value ? AppTheme.segmentActive : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(source == value ? [.isSelected] : [])
    }
    private var preferences: some View {
        @Bindable var reading = reading
        return VStack(spacing: 10) {
            HStack {
                Button { reading.size -= 1 } label: { Text(verbatim: "A−") }.disabled(reading.size <= 13).accessibilityLabel(Text("Smaller"))
                Spacer(); Text(verbatim: "\(Int(reading.size)) pt").monospacedDigit(); Spacer()
                Button { reading.size += 1 } label: { Text(verbatim: "A+") }.disabled(reading.size >= 22).accessibilityLabel(Text("Larger"))
            }
            Divider()
            Picker("Typeface", selection: $reading.face) {
                Text("Editorial").tag(ShelfReading.Face.editorial)
                Text("Sans serif").tag(ShelfReading.Face.plain)
                Text("Book").tag(ShelfReading.Face.serif)
            }.pickerStyle(.radioGroup).labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }.padding(14).frame(width: 190)
    }
    private func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(text, forType: .string)
        ClipboardInternalWrites.claim(board)
    }
}

private struct ShelfFooter: View {
    let file: ChatFileShelf.Entry
    let words: Int?
    let width: CGFloat
    @ObservedObject var scroll: ShelfScroll
    var body: some View {
        HStack(spacing: 7) {
            Text(verbatim: file.format + " · " + file.sizeText).truncationMode(.middle)
            if width >= 490 { Text(verbatim: "· " + file.origin) }
            if width >= 380, let words {
                Text(verbatim: "·")
                if words == 1 { Text("1 word") } else { Text("\(words) words") }
            }
            Spacer(minLength: 0)
            if let percent = scroll.percent {
                ProgressView(value: Double(percent), total: 100).progressViewStyle(.linear).controlSize(.small)
                    .tint(AppTheme.accent).frame(width: width < 380 ? 52 : 70).accessibilityLabel(Text("Reading progress"))
                Text(verbatim: "\(percent) %").monospacedDigit().frame(width: 44, alignment: .trailing).accessibilityHidden(true)
            }
        }.lineLimit(1).font(.system(size: 12)).foregroundStyle(AppTheme.textSecondary)
            .padding(.horizontal, width < 380 ? 12 : 18).frame(height: 31)
    }
}
