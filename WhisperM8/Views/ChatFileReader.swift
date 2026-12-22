import SwiftUI

struct ChatFileReader: View {
    let file: ChatFileShelf.Entry
    let text: String?
    let image: CGImage?
    let reveal: () -> Void
    var reading = ShelfReading()
    var folded = false
    var focusMode = false
    var fold: () -> Void = {}
    var expand: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @State private var source = false
    @State private var htmlMode = ChatHTMLMode.preview
    @State private var zoom = false
    @State private var typography = false
    @State private var copied: Bool?
    @State private var table: ShelfTable?
    @State private var words: Int?
    @State private var scroll = ShelfScroll()
    private var colors: ShelfInk { ShelfInk(scheme) }
    private var html: Bool { ["html", "htm"].contains(file.ext) }
    private var large: Bool { (text?.utf8.count ?? 0) >= 32000 }
    private var prose: Bool { file.markdown && !large && !source }
    private var raw: Bool { html ? htmlMode == .source : !prose && (!file.table || source) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            VStack(spacing: 0) {
                bar(width)
                colors.line.opacity(0.65).frame(height: 1)
                if html {
                    ChatHTMLControls(mode: $htmlMode)
                    colors.line.frame(height: 1)
                }
                if file.markdown && large { Text("Source only for large documents.").font(.system(size: 11)).foregroundStyle(colors.dim) }
                document(width).id(raw).frame(maxWidth: .infinity, maxHeight: .infinity)
                colors.line.opacity(0.65).frame(height: 1)
                ShelfFooter(file: file, words: words, width: width, colors: colors, scroll: scroll)
            }.foregroundStyle(colors.ink).background(colors.paper)
                .overlay(alignment: .bottom) {
                    if let copied {
                        Group {
                            if copied { Text("Text copied") } else { Text("Could not copy text.") }
                        }.padding(9).background(.regularMaterial, in: Capsule()).padding(.bottom, 36)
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
    }

    @ViewBuilder private func document(_ width: CGFloat) -> some View {
        if let image {
            GeometryReader { available in
                let fit = min(max(1, width - 32) / CGFloat(image.width), max(1, available.size.height - 32) / CGFloat(image.height))
                let scale = zoom ? max(1, fit * 2) : fit
                ScrollView([.vertical, .horizontal]) {
                    Button { zoom.toggle() } label: {
                        Image(decorative: image, scale: 1).resizable()
                            .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                    }.buttonStyle(.plain).accessibilityLabel(Text("Zoom")).help(Text("Zoom"))
                        .padding(16).frame(minWidth: width, minHeight: available.size.height)
                        .background(ShelfScrollAnchor(attach: attach))
                }
            }
        } else if let text {
            if html && htmlMode == .interactive { ChatInteractiveHTML(source: text) }
            else if html && htmlMode == .preview { RegieHTML(source: text) }
            else if prose {
                ScrollView {
                    ShelfProse(text: text, width: width, colors: colors, face: reading.face, size: reading.size)
                        .background(ShelfScrollAnchor(attach: attach))
                }
            } else if file.table && !source {
                if let table {
                    if table.malformed { Text("This table could not be parsed. Switch to Source.").padding() }
                    else { ScrollView([.horizontal, .vertical]) { ShelfGrid(table: table, colors: colors).background(ShelfScrollAnchor(attach: attach)) } }
                } else { ProgressView().controlSize(.small) }
            } else {
                TranscriptTextView(document: NSAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.labelColor
                ]), revision: 1, startsAtEnd: false, onScrollView: attach)
            }
        }
    }

    private func bar(_ width: CGFloat) -> some View {
        let narrow = width < 380, compact = width < 490
        let label = folded ? String(localized: "Show file list") : String(localized: "Hide file list")
        let focusLabel = focusMode ? String(localized: "Exit reading mode (Esc)") : String(localized: "Reading mode")
        let segmented = (file.markdown && !large) || file.table
        return HStack(spacing: narrow ? 0 : compact ? 2 : 4) {
            action(label, folded ? "list.bullet" : "rectangle.topthird.inset.filled", fold)
            if folded {
                Text(verbatim: file.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(file.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if segmented {
                if (folded && compact) || width < 280 {
                    Button { source.toggle() } label: {
                        if source { Text("Preview") } else { Text("Source") }
                    }.foregroundStyle(colors.accent).padding(.horizontal, 4).fixedSize()
                } else {
                    HStack(spacing: 1) {
                        segment(Text("Preview"), false, narrow)
                        segment(Text("Source"), true, narrow)
                    }.padding(3).background(colors.well, in: RoundedRectangle(cornerRadius: 7)).fixedSize()
                }
            }
            if !folded {
                Spacer(minLength: 0)
                if !narrow {
                    Image(systemName: file.copy == nil ? "folder" : "checkmark.square").help(file.origin).accessibilityLabel(Text(verbatim: file.origin))
                    if !compact { Text(verbatim: file.origin).lineLimit(1) }
                    colors.line.frame(width: 1, height: 15).padding(.horizontal, 5)
                }
            }
            if prose {
                Button { typography.toggle() } label: { Text(verbatim: "Aa").font(.custom("Charter", size: 17)).frame(width: 28, height: 28) }
                    .accessibilityLabel(Text("Font and size")).help(Text("Font and size"))
                    .popover(isPresented: $typography) { preferences }
            }
            if image != nil { action(String(localized: "Zoom"), zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") { zoom.toggle() } }
            if let text { action(String(localized: "Copy contents"), "doc.on.doc") { copy(text) } }
            if !narrow || !segmented || folded { action(String(localized: "Show in Finder"), "folder", reveal) }
            action(focusLabel, focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", expand)
        }.font(.custom("Seravek", size: 12)).foregroundStyle(colors.dim).buttonStyle(.plain)
            .padding(.horizontal, narrow ? 6 : 10).frame(height: focusMode ? 46 : 43)
            .background(folded ? colors.panel : colors.paper)
    }
    private func action(_ title: String, _ icon: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon).font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .help(title).accessibilityLabel(Text(verbatim: title))
    }
    private func segment(_ title: Text, _ value: Bool, _ narrow: Bool) -> some View {
        Button { source = value } label: {
            title.fontWeight(.medium).foregroundStyle(source == value ? colors.ink : colors.dim)
                .padding(.horizontal, narrow ? 6 : 10).frame(height: 23)
                .background(source == value ? colors.shade(0xfdfdff, 0x303139) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }.accessibilityAddTraits(source == value ? [.isSelected] : [])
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
    let colors: ShelfInk
    @ObservedObject var scroll: ShelfScroll
    var body: some View {
        HStack(spacing: 7) {
            Text(verbatim: file.format + " · " + file.sizeText).truncationMode(.middle)
            if width >= 380, let words {
                Text(verbatim: "·")
                if words == 1 { Text("1 word") } else { Text("\(words) words") }
            }
            Spacer(minLength: 0)
            if let percent = scroll.percent {
                ProgressView(value: Double(percent), total: 100).progressViewStyle(.linear).controlSize(.small)
                    .tint(colors.accent).frame(width: width < 380 ? 52 : 70).accessibilityLabel(Text("Reading progress"))
                Text(verbatim: "\(percent) %").monospacedDigit().frame(width: 44, alignment: .trailing).accessibilityHidden(true)
            }
        }.lineLimit(1).font(.custom("Seravek", size: 12)).foregroundStyle(colors.dim)
            .padding(.horizontal, width < 380 ? 12 : 18).frame(height: 31)
    }
}
