import CoreGraphics
import Foundation

/// Vorschaubilder der Galerie: nur auf Anforderung sichtbarer Kacheln, höchstens drei
/// gleichzeitig, das zuletzt sichtbare zuerst. Der Zwischenspeicher ist nach Bytes begrenzt.
@MainActor final class ShelfThumbnails {
    typealias Load = (ChatFileShelf.Entry, Int) async throws -> CGImage

    /// Längste Kante in Bildpunkten. Wenige Stufen, damit der Regler nicht ständig neu lädt.
    static let sizes = [320, 640, 1280]
    static let parallel = 3
    static let limit = 96 * 1024 * 1024

    static func size(for points: CGFloat, scale: CGFloat) -> Int {
        let need = Int(points * scale)
        return sizes.first { $0 >= need } ?? sizes[sizes.count - 1]
    }

    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private struct Key: Hashable { let id: UUID, digest: Data, size: Int }
    private struct Waiting { let id: UUID, go: CheckedContinuation<Bool, Never> }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = limit
        return cache
    }()
    private var running: [Key: Task<CGImage?, Never>] = [:]
    private var busy = 0
    private var waiting: [Waiting] = []
    private let load: Load

    init(load: @escaping Load) { self.load = load }

    private static func name(_ key: Key) -> NSString {
        "\(key.id.uuidString)-\(key.digest.base64EncodedString())-\(key.size)" as NSString
    }

    /// Ohne Laden: die gewünschte Größe oder die nächstbeste, damit nie ein leeres Feld aufblitzt.
    func ready(_ file: ChatFileShelf.Entry, size: Int) -> CGImage? {
        for size in [size] + Self.sizes.reversed().filter({ $0 != size }) {
            if let hit = Self.cache.object(forKey: Self.name(Key(id: file.id, digest: file.digest, size: size))) { return hit.image }
        }
        return nil
    }

    func image(_ file: ChatFileShelf.Entry, size: Int) async -> CGImage? {
        let key = Key(id: file.id, digest: file.digest, size: size)
        if let hit = Self.cache.object(forKey: Self.name(key)) { return hit.image }
        if let task = running[key] { return await task.value }
        guard await slot() else { return nil }
        defer { release() }
        if let hit = Self.cache.object(forKey: Self.name(key)) { return hit.image }
        if let task = running[key] { return await task.value }
        // Eigene Aufgabe: Schiebt der Regler die Kachel in eine andere Reihe, geht die Arbeit nicht verloren.
        let task = Task { [load] in try? await load(file, size) }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { keep(image, for: file, size: size) }
        return image
    }

    func keep(_ image: CGImage, for file: ChatFileShelf.Entry, size: Int) {
        let key = Key(id: file.id, digest: file.digest, size: size)
        Self.cache.setObject(Box(image), forKey: Self.name(key), cost: image.bytesPerRow * image.height)
    }

    private func slot() async -> Bool {
        if busy < Self.parallel { busy += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { go in
                if Task.isCancelled { go.resume(returning: false) } else { waiting.append(Waiting(id: id, go: go)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                self.waiting.remove(at: index).go.resume(returning: false)
            }
        }
    }
    private func release() {
        // Der Platz geht direkt weiter, zuletzt angefragt zuerst.
        if let next = waiting.popLast() { next.go.resume(returning: true) } else { busy -= 1 }
    }
}
