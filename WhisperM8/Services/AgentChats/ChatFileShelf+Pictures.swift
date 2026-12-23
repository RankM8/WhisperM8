import Foundation
import CoreGraphics

/// Ein geprüftes Bild in der gewünschten Größe.
struct ChatPicture {
    let image: CGImage
    let target: RegieLocalText.Target
}

/// Bilder der Galerie und Großansicht. Gelesen und geprüft wird in der Schreibspur der
/// Ablage, entpackt daneben: So wartet ein Dokument nie auf hundert Vorschaubilder.
extension ChatFileShelf {
    nonisolated func picture(_ chat: UUID, file: Entry, maxPixels: Int) async throws -> ChatPicture {
        let (target, bytes) = try await verified(chat, file: file)
        try Task.checkCancellation()
        guard target.isImage, let image = try? RegieMedia.photo(bytes, maxPixelSize: max(1, maxPixels)) else { throw Failure.image }
        return ChatPicture(image: image, target: target)
    }

    /// Maße für Einträge aus älteren Versionen. Unlesbare Bilder bekommen `[]`, damit
    /// sie nicht bei jedem Öffnen erneut gelesen werden. `nil`, wenn nichts zu tun war.
    nonisolated func measure(_ chat: UUID) async throws -> State? {
        let open = try await state(chat).files.filter { $0.photo && $0.pixels == nil }
        guard !open.isEmpty else { return nil }
        var found: [(Entry, [Int])] = []
        for file in open {
            try Task.checkCancellation()
            // Eine fehlende oder geänderte Datei misst der nächste Klick, der sie neu lädt.
            guard let bytes = try? await verified(chat, file: file).bytes else { continue }
            found.append((file, RegieMedia.pixels(bytes) ?? []))
        }
        return found.isEmpty ? nil : try await record(chat, found)
    }

    /// Wie die Auswahl ohne neue Revision: Eine offene Rückfrage bleibt gültig.
    private func record(_ chat: UUID, _ sizes: [(Entry, [Int])]) throws -> State {
        try update(chat) { state in
            for (file, pixels) in sizes {
                if let i = state.files.firstIndex(where: { $0.sameVersion(file) }) { state.files[i].pixels = pixels }
            }
        } ?? state(chat)
    }

    /// `nil`, wenn keins davon neu war.
    func markSeen(_ chat: UUID, _ ids: Set<UUID>) throws -> State? {
        try update(chat) { state in
            let rest = (state.unseen ?? []).filter { !ids.contains($0) }
            state.unseen = rest.isEmpty ? nil : rest
        }
    }
}
