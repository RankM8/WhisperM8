import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    static func chatFileFixtures() -> [Fixture] {
        let unsupported = Fixture(name: "chat-dateiablage-format", size: CGSize(width: 290, height: 290)) {
            AnyView(VStack(alignment: .leading, spacing: 0) {
                ChatSideTabBar(tab: .files, count: 0, choose: { _ in })
                Divider()
                ChatFileNotice(problem: .format, name: "Gartenplanung für den gemeinsamen Herbstmarkt.pdf", reveal: {}, reload: {})
                Spacer(minLength: 0)
            }.background(AgentTheme.background))
        }
        let modes = Fixture(name: "html-interaktiv", size: CGSize(width: 752, height: 234)) {
            AnyView(HStack(alignment: .top, spacing: 12) {
                ForEach([290, 440], id: \.self) { width in
                    VStack(alignment: .leading, spacing: 0) {
                        ChatSideTabBar(tab: .files, count: 0, choose: { _ in })
                        Divider()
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
            let file = ChatFileShelf.Entry(id: UUID(), path: "/Beispiel/Reisekasse.csv", date: Date(),
                                            stamp: .init(stat()), digest: Data(), copy: nil)
            return AnyView(ChatFileReader(file: file, text: "Posten;Personen;Betrag\nFähre;2;38,00 €\nBahn;2;86,00 €", image: nil,
                                          reveal: {}, folded: true, focusMode: true))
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
            })
        }
        let review = Fixture(name: "chat-dateiablage-rueckfrage", size: CGSize(width: 290, height: 200)) {
            AnyView(VStack(alignment: .leading, spacing: 0) {
                ChatSideTabBar(tab: .files, count: 2, choose: { _ in })
                Divider()
                ShelfRemovalNotice(review: {}, cancel: {})
                Divider()
                ChatHTMLControls(mode: .constant(.interactive))
                Spacer(minLength: 0)
            }.font(.system(size: 12)).background(AgentTheme.background))
        }
        return [unsupported, modes, table, conflicts, review] + [290, 440, 612].map { width in
            Fixture(name: "chat-dateiablage-\(width)", size: CGSize(width: CGFloat(width), height: 850)) {
                let names = ["Reiseplan.md", "Abendlicht.png", "Reisekasse.csv", "Packliste für das ganze Wochenende am Lago Maggiore.txt"]
                let files = names.enumerated().map { i, name in
                    var attributes = stat()
                    attributes.st_size = [1024, 1200000, 134, 146][i]
                    let stamp = RegieLocalText.Stamp(attributes)
                    return ChatFileShelf.Entry(id: UUID(), path: "/Beispiel/" + name, date: Date().addingTimeInterval(Double(-600 * i)),
                                               stamp: stamp, digest: Data(), copy: i == 0 ? .init(id: UUID(), stamp: stamp) : nil,
                                               pinned: i == 0)
                }
                let state = ChatFileShelf.State(chat: UUID(), files: files, selected: files[0].id)
                let text = """
                # Ein Wochenende am See

                Zwei Tage am Lago Maggiore. Wir lassen das Auto stehen und entdecken die kleinen Orte am Westufer zu Fuß und mit der Fähre.

                ## Samstag · Die Inseln

                Um **9:15 Uhr** legt das erste Boot in Stresa ab. Auf der Isola Madre sind die Gärten morgens noch ruhig. Zum Mittagessen fahren wir weiter zur Isola dei Pescatori.

                ## Sonntag · Hoch über dem Wasser

                Der Weg durch die Kastanienwälder beginnt hinter der Kirche. Oben öffnet sich der Blick über den See.

                - Wasser und Sonnencreme einpacken
                - Fahrkarten für den Rückweg besorgen
                - Vor der Abfahrt noch ein Eis essen

                ## Rückfahrt

                Der Zug fährt am späten Nachmittag. Für den Weg zum Bahnhof planen wir eine halbe Stunde ein.
                """
                let context = CGContext(data: nil, width: 44, height: 44, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.setFillColor(CGColor(red: 1, green: 0.76, blue: 0.65, alpha: 1))
                context?.fill(CGRect(x: 0, y: 0, width: 44, height: 44))
                context?.setFillColor(CGColor(gray: 1, alpha: 1)); context?.fillEllipse(in: CGRect(x: 24, y: 25, width: 11, height: 11))
                context?.setFillColor(CGColor(red: 0.21, green: 0.46, blue: 0.57, alpha: 1))
                context?.fill(CGRect(x: 0, y: 0, width: 44, height: 23))
                let image = context?.makeImage()
                return AnyView(VStack(spacing: 0) {
                    ChatSideTabBar(tab: .files, count: 2, fileCount: files.count, choose: { _ in })
                    ChatShelfList(state: state, search: .constant(""), expanded: .constant(true), add: {}, select: { _ in },
                                  remove: { _ in }, thumbnail: { _ in image })
                    Divider()
                    ChatFileReader(file: files[0], text: text, image: nil, reveal: {})
                })
            }
        }
    }
}
