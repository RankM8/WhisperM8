import SwiftUI
@testable import WhisperM8

/// Dateien-Ansicht (WM8-184). Alle Bilder sind hier gezeichnet, alle Namen erfunden.
extension UISnapshotGallery {
    @MainActor enum ShelfDemo {
        /// Berge, See und Sonne in wechselnden Farben und Formaten.
        static func scene(_ seed: Int, _ width: Int, _ height: Int) -> CGImage {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let w = CGFloat(width), h = CGFloat(height)
            func color(_ hue: Double, _ saturation: Double, _ brightness: Double) -> CGColor {
                NSColor(calibratedHue: hue.truncatingRemainder(dividingBy: 1), saturation: saturation, brightness: brightness, alpha: 1).cgColor
            }
            let hue = 0.55 + Double(seed) * 0.137
            context.setFillColor(color(hue, 0.35, 0.85)); context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.setFillColor(color(hue + 0.5, 0.15, 1))
            context.fillEllipse(in: CGRect(x: w * (0.2 + 0.09 * CGFloat(seed % 6)), y: h * 0.7, width: h * 0.13, height: h * 0.13))
            for (layer, base) in [0.62, 0.48].enumerated() {
                context.setFillColor(color(hue + 0.08, 0.45, 0.6 - 0.2 * Double(layer)))
                context.move(to: CGPoint(x: 0, y: 0))
                for step in 0...8 {
                    let peak = CGFloat((seed * 31 + step * 47 + layer * 13) % 17) / 100
                    context.addLine(to: CGPoint(x: w * CGFloat(step) / 8, y: h * (CGFloat(base) - peak)))
                }
                context.addLine(to: CGPoint(x: w, y: 0)); context.fillPath()
            }
            context.setFillColor(color(hue, 0.5, 0.45)); context.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.26))
            return context.makeImage()!
        }

        static let start = Calendar.current.date(bySettingHour: 21, minute: 56, second: 0, of: Date())!

        static func entry(_ name: String, _ minutes: Double, bytes: Int64 = 1_300_000, size: [Int]? = nil, pinned: Bool? = nil) -> ChatFileShelf.Entry {
            var attributes = stat(); attributes.st_size = bytes
            return .init(id: UUID(), path: "/Beispiel/" + name, date: start.addingTimeInterval(-60 * minutes), stamp: .init(attributes),
                         digest: Data(name.utf8), copy: nil, pinned: pinned, pixels: size)
        }

        static let pictures: [ChatFileShelf.Entry] = [
            ("Variante 1 warm", 1536, 1024), ("Variante 2 kühl", 1536, 1024), ("Variante 3 hoch", 1024, 1536),
            ("Variante 4 Nebel", 1254, 1254), ("Variante 5 breit", 2048, 820), ("Variante 6 Dämmerung", 1536, 1024),
            ("01 Morgennebel", 1536, 1024), ("02 Abendrot", 1536, 1024), ("03 Mittagslicht", 1536, 1024), ("04 Mondnacht", 1536, 1024),
            ("05 Hochformat Herbst", 1024, 1536), ("06 Quadrat Winter", 1254, 1254), ("07 Gewitter", 1536, 1024),
            ("08 Panorama", 2048, 820), ("09 Frühling", 1536, 1024)
        ].enumerated().map { i, item in
            entry(item.0 + ".png", i < 6 ? Double(i) * 0.1 : 14 + Double(i) * 0.1, bytes: Int64(1_200_000 + i * 90_000),
                  size: [item.1, item.2], pinned: i == 7 ? true : nil)
        }
        static let documents: [ChatFileShelf.Entry] = [
            entry("Bildliste.csv", 0, bytes: 412), entry("Entwurf Titelseite.html", 6, bytes: 18_000), entry("Reiseplan.md", 36, bytes: 1024),
            entry("Reisekasse.csv", 44, bytes: 134), entry("Packliste für das ganze Wochenende am Lago Maggiore.txt", 51, bytes: 146)
        ]
        static var state: ChatFileShelf.State {
            var state = ChatFileShelf.State(chat: UUID())
            state.files = (pictures + documents).sorted { $0.date > $1.date }
            return state
        }

        /// Vorschaubilder ohne Wartezeit: Der Zwischenspeicher ist vor dem Zeichnen gefüllt.
        static let thumbnails: ShelfThumbnails = {
            let loader = ShelfThumbnails { _, _ in throw RegieLocalText.Failure.missing }
            for (i, file) in pictures.enumerated() {
                let size = file.pixels!, factor = 640 / Double(max(size[0], size[1]))
                for bucket in ShelfThumbnails.sizes {
                    loader.keep(scene(i, Int(Double(size[0]) * factor), Int(Double(size[1]) * factor)), for: file, size: bucket)
                }
            }
            return loader
        }()

        static func overview(_ browse: ShelfBrowse = .init(), new: Bool = true) -> some View {
            VStack(spacing: 0) {
                ChatSideTabBar(tab: .files, count: 2, fileCount: state.files.count, choose: { _ in })
                ShelfOverview(state: state, browse: .constant(browse), thumbnails: thumbnails,
                              new: new ? Set(pictures.prefix(6).map(\.id)) : [], actions: .init())
            }.background(AppTheme.background)
        }

        static func stage(_ build: (PictureStage, PictureStageSource) -> Void) -> some View {
            let stage = PictureStage()
            let source = PictureStageSource(chat: UUID(), thumbnails: thumbnails, note: ShelfNote(),
                                            picture: { _, _, _ in try await Task.sleep(for: .seconds(60)); throw RegieLocalText.Failure.missing },
                                            pin: { _ in }, mention: { _ in true }, copy: { _ in }, reveal: { _ in }, info: { _ in }, remove: { _ in })
            build(stage, source)
            for (i, file) in pictures.enumerated() where stage.visible.contains(where: { $0.id == file.id }) {
                stage.showForSnapshot(scene(i, file.pixels![0], file.pixels![1]), for: file)
            }
            return PictureStageHost(stage: stage)
        }

        static let plan = """
        # Ein Wochenende am See

        Zwei Tage am Lago Maggiore. Wir lassen das Auto stehen und entdecken die kleinen Orte am Westufer zu Fuß und mit der Fähre.

        ## Samstag: die Inseln

        Um **9:15 Uhr** legt das erste Boot in Stresa ab. Zum Mittagessen fahren wir weiter zur Isola dei Pescatori.

        ## Sonntag: hoch über dem Wasser

        - Wasser und Sonnencreme einpacken
        - Fahrkarten für den Rückweg besorgen
        - Vor der Abfahrt noch ein Eis essen

        > Der letzte Zug fährt am späten Nachmittag.
        """
    }

    static func chatFileFixtures() -> [Fixture] {
        let unsupported = Fixture(name: "chat-dateiablage-format", size: CGSize(width: 290, height: 290)) {
            AnyView(VStack(alignment: .leading, spacing: 0) {
                ChatSideTabBar(tab: .files, count: 0, choose: { _ in })
                ShelfDocumentHeader(name: "Gartenplanung.pdf", wide: false, back: {}) {}
                ChatFileNotice(problem: .format, name: "Gartenplanung für den gemeinsamen Herbstmarkt.pdf", reveal: {}, reload: {})
                Spacer(minLength: 0)
            }.background(AgentTheme.background))
        }
        let modes = Fixture(name: "html-interaktiv", size: CGSize(width: 752, height: 234)) {
            AnyView(HStack(alignment: .top, spacing: 12) {
                ForEach([290, 440], id: \.self) { width in
                    VStack(alignment: .leading, spacing: 0) {
                        ChatSideTabBar(tab: .files, count: 0, choose: { _ in })
                        ForEach([ChatHTMLMode.preview, .interactive, .source], id: \.self) { mode in
                            ChatHTMLControls(mode: .constant(mode))
                            Divider()
                        }
                        Spacer(minLength: 0)
                    }.frame(width: CGFloat(width)).background(AgentTheme.background)
                }
            })
        }
        let table = Fixture(name: "chat-dateiablage-tabelle", size: CGSize(width: 440, height: 400)) {
            AnyView(ChatFileReader(file: ShelfDemo.documents[3], text: "Posten;Personen;Betrag\nFähre;2;38,00 €\nBahn;2;86,00 €", reveal: {}))
        }
        let conflicts = Fixture(name: "chat-dateiablage-konflikt", size: CGSize(width: 290, height: 280)) {
            let state = ChatFileShelf.State(chat: UUID())
            return AnyView(VStack(spacing: 10) {
                ForEach([true, false], id: \.self) { saved in
                    if let conflict = ShelfConflict(.init(state: state, conflicts: ["Reiseplan.md", "Bilder für den Ausflug nach Stresa.png"], savedEarlier: saved)) {
                        ShelfConflictNotice(conflict: conflict, dismiss: {})
                    }
                }
                Spacer(minLength: 0)
            }.background(AgentTheme.background))
        }
        let review = Fixture(name: "chat-dateiablage-rueckfrage", size: CGSize(width: 290, height: 200)) {
            AnyView(VStack(alignment: .leading, spacing: 0) {
                ChatSideTabBar(tab: .files, count: 2, choose: { _ in })
                ShelfRemovalNotice(review: {}, cancel: {})
                Divider()
                ChatHTMLControls(mode: .constant(.interactive))
                Spacer(minLength: 0)
            }.font(.system(size: 12)).background(AgentTheme.background))
        }
        let overviews = [("schmal", 290), ("mittel", 460), ("breit", 820)].map { name, width in
            Fixture(name: "dateien-uebersicht-\(name)", size: CGSize(width: width, height: 820)) { AnyView(ShelfDemo.overview()) }
        }
        let selection = [("schmal", 290), ("mittel", 460)].map { name, width in
            Fixture(name: "dateien-auswahl-\(name)", size: CGSize(width: width, height: 820)) {
                var browse = ShelfBrowse()
                for file in [ShelfDemo.pictures[0], ShelfDemo.pictures[1], ShelfDemo.documents[0]] { browse.toggle(file.id) }
                return AnyView(ShelfDemo.overview(browse))
            }
        }
        let search = Fixture(name: "dateien-suche", size: CGSize(width: 460, height: 420)) {
            AnyView(ShelfDemo.overview(ShelfBrowse(query: "variante", searches: true), new: false))
        }
        let large = Fixture(name: "dateien-grossansicht", size: CGSize(width: 1280, height: 800)) {
            AnyView(ShelfDemo.stage { $0.open(ShelfDemo.pictures, at: ShelfDemo.pictures[0].id, source: $1) })
        }
        let zoomed = Fixture(name: "dateien-grossansicht-zoom", size: CGSize(width: 760, height: 560)) {
            AnyView(ShelfDemo.stage {
                $0.open(ShelfDemo.pictures, at: ShelfDemo.pictures[4].id, source: $1)
                $0.zoom.level = 3
            })
        }
        let compare = Fixture(name: "dateien-vergleich", size: CGSize(width: 1280, height: 800)) {
            AnyView(ShelfDemo.stage { $0.compare(ShelfDemo.pictures, ShelfDemo.pictures[0].id, ShelfDemo.pictures[2].id, source: $1) })
        }
        let documents = [("schmal", 290, false), ("mittel", 460, false), ("gross", 1100, true)].map { name, width, wide in
            Fixture(name: "dateien-dokument-\(name)", size: CGSize(width: width, height: 700)) {
                AnyView(VStack(spacing: 0) {
                    if !wide { ChatSideTabBar(tab: .files, count: 2, fileCount: 20, choose: { _ in }) }
                    ChatFileReader(file: ShelfDemo.documents[2], text: ShelfDemo.plan, reveal: {}, wide: wide)
                })
            }
        }
        let empty = Fixture(name: "dateien-leer", size: CGSize(width: 460, height: 520)) {
            AnyView(VStack(spacing: 0) {
                ChatSideTabBar(tab: .files, count: 0, fileCount: 0, choose: { _ in })
                ShelfEmpty(add: {})
            }.background(AppTheme.background))
        }
        return [unsupported, modes, table, conflicts, review] + overviews + selection + [search, large, zoomed, compare] + documents + [empty]
    }
}
