import AppKit
import UniformTypeIdentifiers

/// Kopieren aus der Dateien-Ansicht. Ein Dokument als Text, ein Bild als Bild, mehrere als Dateien.
/// Geschrieben wird erst, wenn alles gelesen ist, und nur, wenn der Auftrag dann noch gilt. Ein
/// Chatwechsel beendet ihn nicht: Man kopiert ja oft, um woanders einzufügen.
@MainActor final class ShelfCopier {
    /// Alle Ansichten schreiben in dieselbe Zwischenablage. Mit eigenen Kopierern könnte ein älterer
    /// Auftrag aus Chat A den neueren aus Chat B verdrängen.
    static let shared = ShelfCopier()

    typealias Load = (ChatFileShelf.Entry) async throws -> (target: RegieLocalText.Target, bytes: Data)
    enum Outcome: Equatable {
        case copied, failed
        /// Inzwischen liegt etwas anderes in der Zwischenablage. Es bleibt dort.
        case replaced
        /// Ein neuerer Auftrag hat ihn abgelöst.
        case dropped
    }

    /// Für Programme, die nur TIFF annehmen: höchstens 24 Millionen Bildpunkte, unkomprimiert rund 96 MB.
    nonisolated static let mostPixels = 24_000_000

    private struct Part: Sendable { var text: String?; var tiff: Data? }
    private let board: NSPasteboard
    private let convert: @Sendable (Data) -> Data?
    private var latest = 0
    /// Ein begonnenes Entpacken lässt sich nicht anhalten. Der nächste Auftrag wartet es ab, statt daneben Speicher zu belegen.
    private var work: Task<Part, Error>?

    init(board: NSPasteboard = .general, convert: @escaping @Sendable (Data) -> Data? = { ShelfCopier.tiff($0) }) {
        self.board = board; self.convert = convert
    }

    func copy(_ files: [ChatFileShelf.Entry], load: Load) async throws -> Outcome {
        latest += 1
        let mine = latest, before = board.changeCount
        var items: [NSPasteboardItem] = []
        for file in files {
            let (target, bytes) = try await load(file)
            let type = UTType(filenameExtension: file.ext) ?? .png
            // Viele Programme nehmen von Bildern nur PNG oder TIFF an. Beides geht unverändert weiter.
            let needsTIFF = file.photo && files.count == 1 && type != .png && type != .tiff
            let photo = file.photo, convert = convert
            while let running = work {
                _ = await running.result
                // Selbst abräumen: Auf einen fertigen Auftrag zu warten gibt den Main Thread nicht her.
                if work == running { work = nil }
            }
            guard mine == latest else { return .dropped }
            let task = Task.detached(priority: .userInitiated) {
                Part(text: photo ? nil : try ChatFileContent(target: target, bytes: bytes).text, tiff: needsTIFF ? convert(bytes) : nil)
            }
            work = task
            let result = await task.result
            if work == task { work = nil }
            let part = try result.get()
            guard mine == latest else { return .dropped }
            let item = NSPasteboardItem()
            if files.count > 1 { item.setString(target.url.absoluteString, forType: .fileURL) }
            if let text = part.text { item.setString(text, forType: .string) }
            if photo, files.count == 1 { item.setData(bytes, forType: .init(type.identifier)) }
            if let tiff = part.tiff { item.setData(tiff, forType: .tiff) }
            items.append(item)
        }
        guard board.changeCount == before else { return .replaced }
        board.clearContents()
        let done = board.writeObjects(items)
        ClipboardInternalWrites.claim(board)
        return done ? .copied : .failed
    }

    nonisolated static func tiff(_ bytes: Data) -> Data? {
        guard let size = RegieMedia.pixels(bytes) else { return nil }
        let area = Double(size[0]) * Double(size[1]), longest = Double(max(size[0], size[1]))
        let most = area > Double(mostPixels) ? longest * (Double(mostPixels) / area).squareRoot() : longest
        guard let image = try? RegieMedia.photo(bytes, maxPixelSize: Int(most)) else { return nil }
        return NSBitmapImageRep(cgImage: image).tiffRepresentation
    }
}
