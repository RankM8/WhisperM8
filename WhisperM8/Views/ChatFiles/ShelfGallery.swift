import Foundation
import CoreGraphics

/// Was die Übersicht zeigt. Pur, damit Filter, Runden und Reihen ohne Fenster prüfbar sind.
enum ShelfFilter: CaseIterable { case all, pictures, documents, pinned }

/// Bilder, die zeitlich zusammen aufgenommen wurden.
struct ShelfRound: Identifiable, Equatable {
    /// Größere Pausen beginnen eine neue Runde. Reicht für Bilder, die der Chat
    /// nacheinander erzeugt und einzeln zeigt.
    static let pause: TimeInterval = 180

    let files: [ChatFileShelf.Entry]
    /// Beginn der Runde. Er bleibt gleich, wenn weitere Bilder dazukommen.
    let date: Date
    let id: UUID

    static func group(_ files: [ChatFileShelf.Entry]) -> [ShelfRound] {
        var rounds: [[ChatFileShelf.Entry]] = []
        for file in files.sorted(by: { $0.date > $1.date }) {
            if let last = rounds.last?.last, last.date.timeIntervalSince(file.date) <= pause {
                rounds[rounds.count - 1].append(file)
            } else { rounds.append([file]) }
        }
        return rounds.map { round in
            let first = round[round.count - 1]
            return ShelfRound(files: round.pinnedFirst(), date: first.date, id: first.id)
        }
    }
}

extension Array where Element == ChatFileShelf.Entry {
    func pinnedFirst() -> [Element] { filter { $0.pinned == true } + filter { $0.pinned != true } }
}

struct ShelfContents: Equatable {
    struct Counts: Equatable { var all = 0, pictures = 0, documents = 0, pinned = 0 }
    /// Zähler der ganzen Ablage, unabhängig von Suche und Filter.
    let counts: Counts
    let documents: [ChatFileShelf.Entry]
    let pictures: [ShelfRound]
    /// Nur bei Sortierung nach Aufnahme. Sonst stehen alle Bilder in einer Gruppe ohne Uhrzeit.
    let groupsByTime: Bool

    init(_ state: ChatFileShelf.State, filter: ShelfFilter, query: String) {
        counts = Counts(all: state.files.count, pictures: state.files.count { $0.photo },
                        documents: state.files.count { !$0.photo }, pinned: state.files.count { $0.pinned == true })
        groupsByTime = (state.order ?? .recent) == .recent
        let shown = state.listing(query).filter { filter != .pinned || $0.pinned == true }
        documents = filter == .pictures ? [] : shown.filter { !$0.photo }
        let photos = filter == .documents ? [] : shown.filter(\.photo)
        if groupsByTime { pictures = ShelfRound.group(photos) }
        else { pictures = photos.first.map { [ShelfRound(files: photos, date: $0.date, id: $0.id)] } ?? [] }
    }

    var isEmpty: Bool { documents.isEmpty && pictures.isEmpty }
    /// Reihenfolge der Großansicht.
    var pictureFiles: [ChatFileShelf.Entry] { pictures.flatMap(\.files) }
}

/// Reihen mit gleicher Höhe. Jedes Bild behält sein Seitenverhältnis, nichts wird abgeschnitten.
struct ShelfRows: Equatable {
    static let gap: CGFloat = 6
    static let edge: CGFloat = 12
    static let sizes: ClosedRange<CGFloat> = 58...210
    static let defaultHeight: CGFloat = 88
    /// Ab dieser Größe stehen die Namen unter den Bildern.
    static let captionHeight: CGFloat = 84
    /// So viel darf eine Reihe wachsen, um die Breite zu füllen.
    static let growth: CGFloat = 1.75

    struct Row: Equatable {
        let items: Range<Int>
        let height: CGFloat
        let widths: [CGFloat]
    }

    static func layout(ratios: [CGFloat], width: CGFloat, target: CGFloat) -> [Row] {
        guard width > 0, target > 0 else { return [] }
        var rows: [Row] = [], start = 0, sum: CGFloat = 0
        // Höhe, bei der `count` Bilder die Breite genau füllen.
        func fill(_ sum: CGFloat, _ count: Int) -> CGFloat { max(1, width - CGFloat(count - 1) * gap) / sum }
        func close(_ end: Int, _ sum: CGFloat, last: Bool = false) {
            let full = fill(sum, end - start)
            // Die letzte Reihe wird nicht aufgeblasen, nur ein kleiner Rest geschlossen.
            let height = min(full, target * (last && full > target * 1.15 ? 1 : growth))
            rows.append(Row(items: start..<end, height: height, widths: ratios[start..<end].map { $0 * height }))
        }
        for index in ratios.indices {
            let next = sum + ratios[index]
            guard fill(next, index - start + 1) < target else { sum = next; continue }
            // Mit diesem Bild wird die Reihe zu niedrig, ohne es zu hoch. Näher am Wunsch gewinnt.
            let low = target / fill(next, index - start + 1)
            if index == start || low <= fill(sum, index - start) / target {
                close(index + 1, next); start = index + 1; sum = 0
            } else {
                close(index, sum); start = index; sum = ratios[index]
                if fill(sum, 1) < target { close(index + 1, sum); start = index + 1; sum = 0 }
            }
        }
        if start < ratios.count { close(ratios.count, sum, last: true) }
        return rows
    }
}

/// Pfeiltasten in der Übersicht. Hoch und runter folgen den sichtbaren Reihen.
enum ShelfCursor {
    enum Direction { case left, right, up, down }

    static func move(_ id: UUID?, _ direction: Direction, in rows: [[UUID]]) -> UUID? {
        guard let id, let row = rows.firstIndex(where: { $0.contains(id) }), let column = rows[row].firstIndex(of: id)
        else { return rows.first?.first }
        switch direction {
        case .left, .right:
            let flat = rows.flatMap { $0 }
            let index = (flat.firstIndex(of: id) ?? 0) + (direction == .left ? -1 : 1)
            return flat.indices.contains(index) ? flat[index] : id
        case .up, .down:
            let target = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(target), !rows[target].isEmpty else { return id }
            // Gleiche Stelle in der Breite, nicht dieselbe Nummer: Reihen sind verschieden lang.
            let share = rows[row].count > 1 ? Double(column) / Double(rows[row].count - 1) : 0
            return rows[target][Int((share * Double(rows[target].count - 1)).rounded())]
        }
    }
}
