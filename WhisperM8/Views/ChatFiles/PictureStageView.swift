import SwiftUI

/// Hängt die Großansicht über das ganze Chatfenster. Liest das Modell selbst, damit das
/// Fenster beim Blättern und Zoomen nicht neu ausgewertet wird.
struct PictureStageHost: View {
    let stage: PictureStage
    var body: some View {
        if let source = stage.source { PictureStageView(stage: stage, source: source) }
    }
}

/// Zieht die rechte Spalte über das ganze Fenster, solange ein Dokument groß gelesen wird.
/// Dieselbe Ansicht in anderer Breite: Lesestelle und laufendes HTML bleiben stehen.
struct WideColumn: ViewModifier {
    let stage: PictureStage
    let windowWidth: CGFloat
    func body(content: Content) -> some View {
        content.frame(width: stage.readsWide ? windowWidth : nil)
            // An der Spalte, nicht am Dokument: Wechselt es oder scheitert das Laden, bleibt die Tastatur hier.
            .background { if stage.readsWide { StageKeys { key($0) } } }
    }

    private func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            guard event.charactersIgnoringModifiers == "f", let find = stage.find else { return false }
            find(); return true
        }
        let scroll = stage.wideScroll
        switch event.keyCode {
        case 53: stage.readsWide = false
        case 125: scroll?.scrollLineDown(nil)
        case 126: scroll?.scrollLineUp(nil)
        case 121, 49: scroll?.scrollPageDown(nil)
        case 116: scroll?.scrollPageUp(nil)
        case 115: scroll?.scrollToBeginningOfDocument(nil)
        case 119: scroll?.scrollToEndOfDocument(nil)
        default: return false
        }
        return true
    }
}

/// Der Ziehgriff der Spalte läge sonst mitten im groß gelesenen Dokument.
struct HiddenWhileWide<Content: View>: View {
    let stage: PictureStage
    @ViewBuilder let content: () -> Content
    var body: some View { if !stage.readsWide { content() } }
}

struct PictureStageView: View {
    let stage: PictureStage
    let source: PictureStageSource
    /// Platz für Schließen, Minimieren und Zoomen des Fensters.
    static let trafficLights: CGFloat = 78
    static let barHeight: CGFloat = 48
    static let filmHeight: CGFloat = 80

    var body: some View {
        GeometryReader { frame in
            let area = CGSize(width: frame.size.width, height: max(1, frame.size.height - Self.barHeight - Self.filmHeight))
            let canvas = stage.comparing ? CGSize(width: max(1, (area.width - 2) / 2), height: area.height) : area
            ZStack {
                StageKeys { key($0, canvas) }
                VStack(spacing: 0) {
                    bar(frame.size.width, canvas).frame(height: Self.barHeight)
                    pictures(canvas).frame(height: area.height)
                    film.frame(height: Self.filmHeight)
                }
                if let text = source.note.text {
                    ShelfNoteLabel(text: text).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, Self.filmHeight + 12)
                }
            }
        }
        // Immer dunkel und neutral, damit die Farben des Bilds stimmen.
        .background(AppTheme.background).foregroundStyle(AppTheme.textPrimary)
        .environment(\.colorScheme, .dark)
        .font(.system(size: 13))
        .onExitCommand { stage.close() }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .accessibilityLabel(Text("View picture large"))
        .accessibilityAction(.escape) { stage.close() }
    }

    // MARK: Kopf

    private func bar(_ width: CGFloat, _ canvas: CGSize) -> some View {
        let file = stage.active
        let narrow = width < 820
        return HStack(spacing: 4) {
            HStack(spacing: 10) {
                if stage.comparing { Text("Comparison").fontWeight(.semibold) }
                else { Text(verbatim: file?.name ?? "").fontWeight(.semibold).truncationMode(.middle).help(file?.name ?? "") }
                if !narrow {
                    Group {
                        if stage.comparing { Text("Click a side, then choose a picture below") } else { Text(verbatim: facts(file)) }
                    }.font(.system(size: 12).monospacedDigit()).foregroundStyle(AppTheme.textSecondary)
                }
            }.lineLimit(1)
            Spacer(minLength: 8)
            StageButton("Zoom out", "minus", help: "Zoom out (−)") { zoom(1 / 1.4, canvas) }
            Button { original(canvas) } label: {
                Text(verbatim: "\(percent(canvas)) %").monospacedDigit().frame(width: 58, height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help(Text("Fit or original size")).accessibilityLabel(Text("Fit or original size"))
                .accessibilityValue(Text(verbatim: "\(percent(canvas)) %"))
            StageButton("Zoom in", "plus", help: "Zoom in (+)") { zoom(1.4, canvas) }
            divider
            StageButton("Compare two pictures", "rectangle.split.2x1", help: "Compare two pictures (V)", on: stage.comparing) { stage.toggleComparing() }
                .disabled(stage.files.count < 2)
            if let file {
                if file.pinned == true { StageButton("Unpin", "pin.fill", help: "Unpin (A)", on: true) { source.pin(file) } }
                else { StageButton("Pin to top", "pin", help: "Pin to top (A)") { source.pin(file) } }
                Button { mention() } label: { Text("Mention in chat") }.buttonStyle(ShelfPrimaryButton()).padding(.horizontal, 2)
                StageButton("Copy picture", "doc.on.doc", help: "Copy picture") { source.copy([file]) }
                StageButton("Show in Finder", "folder", help: "Show in Finder") { reveal(file) }
                Menu {
                    Button("File information", systemImage: "info.circle") { source.info(file) }
                    Divider()
                    Button("Remove from collection", systemImage: "minus.circle", role: .destructive) { source.remove(file) }
                } label: { Image(systemName: "ellipsis").frame(width: 30, height: 30).contentShape(Rectangle()) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(Text("File actions")).help(Text("File actions"))
            }
            divider
            StageButton("Close", "xmark", help: "Close (Esc)") { stage.close() }
        }.padding(.leading, Self.trafficLights + 6).padding(.trailing, 10)
    }

    private var divider: some View { AppTheme.borderStrong.frame(width: 1, height: 18).padding(.horizontal, 6) }

    private func facts(_ file: ChatFileShelf.Entry?) -> String {
        guard let file else { return "" }
        let place = String(localized: "\(stage.first + 1) of \(stage.files.count)")
        let size = file.pixels.flatMap { $0.count == 2 ? "\($0[0]) × \($0[1])" : nil }
        return [place, size, file.sizeText].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Bild

    private func pictures(_ canvas: CGSize) -> some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(Array(stage.visible.enumerated()), id: \.offset) { index, file in
                    side(file, second: index == 1).frame(width: canvas.width, height: canvas.height)
                }
            }
            if !stage.comparing && stage.files.count > 1 {
                HStack {
                    arrow("Previous picture", "chevron.left", -1)
                    Spacer()
                    arrow("Next picture", "chevron.right", 1)
                }.padding(.horizontal, 14)
            }
        }
    }

    private func arrow(_ label: LocalizedStringKey, _ icon: String, _ step: Int) -> some View {
        Button { stage.step(step) } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44)
                .background(AppTheme.background.opacity(0.65), in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(Text(label)).help(Text(label))
    }

    private func side(_ file: ChatFileShelf.Entry, second: Bool) -> some View {
        let image = stage.images[file.id]
        let pixels = PictureStage.pixels(file, image)
        let active = stage.comparing && stage.secondSide == second
        return ZStack {
            PictureCanvas(image: image ?? source.thumbnails.ready(file, size: ShelfThumbnails.sizes[0]), pixels: pixels, zoom: stage.zoom, label: file.name, actions: .init(
                click: { point, view in
                    if stage.comparing && !active { stage.choose(secondSide: second) }
                    else { stage.zoom.toggle(at: point, view: view, pixels: pixels) }
                },
                zoomBy: { factor, point, view in stage.zoom.zoom(to: stage.zoom.level * factor, at: point, view: view, pixels: pixels) },
                pan: { offset, view in stage.zoom.pan(by: offset, view: view, pixels: pixels) },
                toggle: { point, view in stage.zoom.toggle(at: point, view: view, pixels: pixels) },
                settled: { view, scale in stage.loadFull(file, view: view, scale: scale) }))
            if image == nil {
                if let problem = stage.problems[file.id] {
                    VStack(spacing: 10) {
                        Text(verbatim: ChatFileNotice.message(problem.reason)).multilineTextAlignment(.center)
                        if problem.reason.offersFinder { Button("Show in Finder") { reveal(file) } }
                    }.frame(maxWidth: 420).padding(16).background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                } else { ProgressView().controlSize(.small) }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if stage.comparing {
                Text(verbatim: file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(AppTheme.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 6)).padding(12)
                    .allowsHitTesting(false)
            }
        }
        .overlay { if active { Rectangle().strokeBorder(AppTheme.accent, lineWidth: 2).allowsHitTesting(false) } }
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    // MARK: Filmstreifen

    private var film: some View {
        let shown = Set(stage.visible.map(\.id))
        return GeometryReader { frame in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(Array(stage.files.enumerated()), id: \.element.id) { index, file in
                            let on = shown.contains(file.id)
                            Button { stage.pick(index) } label: {
                                ShelfPicture(file: file, points: 56 * max(1, file.ratio), thumbnails: source.thumbnails)
                                    .frame(width: 56 * file.ratio, height: 56).clipShape(RoundedRectangle(cornerRadius: 6))
                                    .opacity(on ? 1 : 0.6)
                                    .overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(AppTheme.accent, lineWidth: 2) } }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(file.id).help(file.name)
                                .accessibilityLabel(Text(verbatim: file.name)).accessibilityAddTraits(on ? [.isSelected] : [])
                        }
                    }.padding(.horizontal, 16).frame(minWidth: frame.size.width).frame(height: 76)
                }
                .onAppear { if let id = stage.active?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: stage.active?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    // MARK: Zoom und Tasten

    private var pixels: CGSize { stage.active.map { PictureStage.pixels($0, stage.images[$0.id]) } ?? CGSize(width: 3, height: 2) }
    private func percent(_ canvas: CGSize) -> Int { stage.zoom.percent(view: canvas, pixels: pixels) }
    private func zoom(_ factor: CGFloat, _ canvas: CGSize) {
        stage.zoom.zoom(to: stage.zoom.level * factor, at: nil, view: canvas, pixels: pixels)
    }
    private func original(_ canvas: CGSize) { stage.zoom.toggle(at: nil, view: canvas, pixels: pixels, exact: true) }

    /// Ein beschädigtes Bild lässt sich nicht mehr als Eintrag prüfen, sein gemerktes Ziel schon.
    private func reveal(_ file: ChatFileShelf.Entry) {
        if let target = stage.problems[file.id]?.target { source.revealTarget(target) } else { source.reveal(file) }
    }

    private func mention() {
        guard let file = stage.active else { return }
        if source.mention([file]) { stage.close() }
    }

    private func key(_ event: NSEvent, _ canvas: CGSize) -> Bool {
        let command = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if command {
            guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c", let file = stage.active else { return false }
            // Gehalten heißt nicht: immer wieder kopieren.
            if !event.isARepeat { source.copy([file]) }
            return true
        }
        switch event.keyCode {
        case 123: stage.step(-1)
        case 124: stage.step(1)
        case 53, 49: stage.close()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": zoom(1.4, canvas)
            case "-": zoom(1 / 1.4, canvas)
            case "0": original(canvas)
            case "v": if stage.files.count > 1 { stage.toggleComparing() }
            case "a": if let file = stage.active { source.pin(file) }
            default: return false
            }
        }
        return true
    }
}

private struct StageButton: View {
    let title: LocalizedStringKey, icon: String, help: LocalizedStringKey
    let on: Bool
    let action: () -> Void
    init(_ title: LocalizedStringKey, _ icon: String, help: LocalizedStringKey, on: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.help = help; self.on = on; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13)).frame(width: 30, height: 30)
                .foregroundStyle(on ? AppTheme.accent : AppTheme.textPrimary.opacity(0.8))
                .background(on ? AppTheme.accentTint : Color.clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text(title)).help(Text(help)).accessibilityAddTraits(on ? [.isSelected] : [])
    }
}
