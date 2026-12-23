import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import WhisperM8

/// Reine Rechnung der Dateien-Ansicht (WM8-184): Filter, Runden, Reihen, Zoom.
final class ShelfGalleryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(_ name: String, minute: Double = 0, pinned: Bool? = nil) -> ChatFileShelf.Entry {
        .init(id: UUID(), path: "/Beispiel/" + name, date: start.addingTimeInterval(minute * 60),
              stamp: .init(stat()), digest: Data(name.utf8), copy: nil, pinned: pinned)
    }

    // MARK: Runden

    func testPicturesTakenTogetherFormOneRoundNewestFirst() {
        let old = [file("a.png", minute: 0), file("b.png", minute: 1), file("c.png", minute: 3.5)]
        let new = [file("d.png", minute: 14), file("e.png", minute: 14.2)]
        let rounds = ShelfRound.group((old + new).shuffled())
        XCTAssertEqual(rounds.map { $0.files.map(\.name) }, [["e.png", "d.png"], ["c.png", "b.png", "a.png"]])
        XCTAssertEqual(rounds.map(\.date), [new[0].date, old[0].date], "Uhrzeit der Runde ist ihr Beginn")
        XCTAssertEqual(rounds.map(\.id), [new[0].id, old[0].id])
    }

    func testPinnedPicturesLeadTheirOwnRoundOnly() {
        let files = [file("a.png", minute: 0, pinned: true), file("b.png", minute: 1), file("c.png", minute: 30)]
        XCTAssertEqual(ShelfRound.group(files).map { $0.files.map(\.name) }, [["c.png"], ["a.png", "b.png"]])
    }

    // MARK: Filter und Dokumente

    func testFilterKeepsDocumentsAndPicturesApart() {
        var state = ChatFileShelf.State(chat: UUID())
        state.files = [file("Bild.png", minute: 5), file("Plan.md", minute: 4, pinned: true), file("Liste.csv", minute: 3),
                       file("Foto.heic", minute: -20, pinned: true), file("Notiz.txt", minute: -30)]
        func names(_ filter: ShelfFilter, _ query: String = "") -> [[String]] {
            let view = ShelfContents(state, filter: filter, query: query)
            return [view.documents.map(\.name), view.pictures.flatMap(\.files).map(\.name)]
        }
        XCTAssertEqual(names(.all), [["Plan.md", "Liste.csv", "Notiz.txt"], ["Bild.png", "Foto.heic"]])
        XCTAssertEqual(names(.pictures), [[], ["Bild.png", "Foto.heic"]])
        XCTAssertEqual(names(.documents), [["Plan.md", "Liste.csv", "Notiz.txt"], []])
        XCTAssertEqual(names(.pinned), [["Plan.md"], ["Foto.heic"]])
        XCTAssertEqual(names(.all, "  LI "), [["Liste.csv"], []])
        let counts = ShelfContents(state, filter: .all, query: "x").counts
        XCTAssertEqual([counts.all, counts.pictures, counts.documents, counts.pinned], [5, 2, 3, 2], "Zähler gelten für die ganze Ablage")
    }

    func testSortingByNameShowsOneGroupWithoutTime() {
        var state = ChatFileShelf.State(chat: UUID())
        state.files = [file("b10.png", minute: 60), file("b2.png", minute: 0)]
        state.order = .name
        let groups = ShelfContents(state, filter: .all, query: "").pictures
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["b2.png", "b10.png"]])
        XCTAssertFalse(ShelfContents(state, filter: .all, query: "").groupsByTime)
    }

    // MARK: Reihen

    func testDefaultSizeShowsThreeToFourPicturesPerRow() {
        let mixed: [CGFloat] = [1.5, 1.5, 2 / 3, 1, 2.5, 1.5, 1.5, 1.5, 1.5, 1.5, 2 / 3, 1, 1.5, 2.5, 1.5]
        let rows = ShelfRows.layout(ratios: mixed, width: 460 - 2 * ShelfRows.edge, target: ShelfRows.defaultHeight)
        XCTAssertTrue(rows.dropLast().allSatisfy { (2...4).contains($0.items.count) }, "\(rows.map(\.items.count))")
        let landscape = ShelfRows.layout(ratios: Array(repeating: 1.5, count: 9), width: 460 - 2 * ShelfRows.edge,
                                         target: ShelfRows.defaultHeight)
        XCTAssertEqual(landscape.map(\.items.count), [3, 3, 3])
    }

    func testRowsNeverCropNeverOverflowAndKeepEveryPicture() {
        var random = SystemRandomNumberGenerator()
        for width in [266, 300, 436, 700, 1200] as [CGFloat] {
            for target in [58, 88, 140, 210] as [CGFloat] {
                let ratios = (0..<40).map { _ in CGFloat.random(in: 0.4...2.6, using: &random) }
                let rows = ShelfRows.layout(ratios: ratios, width: width, target: target)
                XCTAssertEqual(rows.flatMap { Array($0.items) }, Array(0..<40))
                for row in rows {
                    let total = row.widths.reduce(0, +) + CGFloat(row.items.count - 1) * ShelfRows.gap
                    XCTAssertLessThanOrEqual(total, width + 0.5)
                    XCTAssertLessThanOrEqual(row.height, target * ShelfRows.growth + 0.5)
                    for (index, item) in row.items.enumerated() {
                        XCTAssertEqual(row.widths[index] / row.height, ratios[item], accuracy: 0.01, "nichts abschneiden")
                    }
                }
            }
        }
    }

    func testNarrowColumnFillsItsRows() {
        let rows = ShelfRows.layout(ratios: Array(repeating: 1.5, count: 6), width: 290 - 2 * ShelfRows.edge,
                                    target: ShelfRows.defaultHeight)
        XCTAssertEqual(rows.map(\.items.count), [2, 2, 2])
        XCTAssertEqual(rows[0].widths.reduce(0, +) + ShelfRows.gap, 290 - 2 * ShelfRows.edge, accuracy: 0.5)
    }

    func testArrowKeysFollowTheRowsOnScreen() {
        let ids = (0..<7).map { _ in UUID() }
        let grid = [[ids[0]], [ids[1]], [ids[2], ids[3], ids[4]], [ids[5], ids[6]]]
        XCTAssertEqual(ShelfCursor.move(ids[0], .down, in: grid), ids[1])
        XCTAssertEqual(ShelfCursor.move(ids[1], .right, in: grid), ids[2])
        XCTAssertEqual(ShelfCursor.move(ids[4], .down, in: grid), ids[6])
        XCTAssertEqual(ShelfCursor.move(ids[6], .up, in: grid), ids[4])
        XCTAssertEqual(ShelfCursor.move(ids[2], .left, in: grid), ids[1])
        XCTAssertEqual(ShelfCursor.move(ids[6], .right, in: grid), ids[6])
        XCTAssertEqual(ShelfCursor.move(nil, .down, in: grid), ids[0])
        XCTAssertEqual(ShelfCursor.move(UUID(), .up, in: grid), ids[0])
        XCTAssertNil(ShelfCursor.move(nil, .down, in: []))
    }

    // MARK: Zoom

    private let view = CGSize(width: 1000, height: 700), pixels = CGSize(width: 3000, height: 2000)

    func testPictureStartsFittedAndSmallOnesAreNotBlownUp() {
        let zoom = PictureZoom()
        let frame = zoom.frame(view: view, pixels: pixels)
        XCTAssertEqual(frame.width / frame.height, 1.5, accuracy: 0.001)
        XCTAssertEqual(frame.midX, 500, accuracy: 0.01); XCTAssertEqual(frame.midY, 350, accuracy: 0.01)
        XCTAssertLessThanOrEqual(frame.width, 1000 - 48 + 0.01)
        let small = zoom.frame(view: view, pixels: CGSize(width: 100, height: 60))
        XCTAssertEqual(small.size, CGSize(width: 100, height: 60))
        XCTAssertEqual(zoom.percent(view: view, pixels: CGSize(width: 100, height: 60)), 100)
    }

    func testZoomKeepsTheSpotUnderThePointer() {
        var zoom = PictureZoom()
        let pointer = CGPoint(x: 700, y: 260)
        func spot() -> CGPoint {
            let frame = zoom.frame(view: view, pixels: pixels)
            return CGPoint(x: (pointer.x - frame.minX) / frame.width, y: (pointer.y - frame.minY) / frame.height)
        }
        let before = spot()
        for level in [2, 3.5, 6, 4] as [CGFloat] {
            zoom.zoom(to: level, at: pointer, view: view, pixels: pixels)
            XCTAssertEqual(spot().x, before.x, accuracy: 0.002); XCTAssertEqual(spot().y, before.y, accuracy: 0.002)
        }
        zoom.zoom(to: 0.2, at: pointer, view: view, pixels: pixels)
        XCTAssertEqual(zoom, PictureZoom(), "Kleiner als eingepasst geht nicht, danach steht das Bild wieder mittig")
    }

    func testPanStopsAtTheEdges() {
        var zoom = PictureZoom()
        zoom.zoom(to: 4, at: nil, view: view, pixels: pixels)
        zoom.pan(by: CGSize(width: 90_000, height: -90_000), view: view, pixels: pixels)
        let frame = zoom.frame(view: view, pixels: pixels)
        XCTAssertEqual(frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(frame.maxY, view.height, accuracy: 0.01)
        // Am Rand bleibt nichts „aufgestaut“: Der nächste Zug zurück wirkt sofort.
        zoom.pan(by: CGSize(width: -10, height: 0), view: view, pixels: pixels)
        XCTAssertEqual(zoom.frame(view: view, pixels: pixels).minX, -10, accuracy: 0.01)
    }

    func testClickTogglesBetweenFittedAndOriginalSize() {
        var zoom = PictureZoom()
        zoom.toggle(at: CGPoint(x: 500, y: 350), view: view, pixels: pixels)
        XCTAssertEqual(zoom.percent(view: view, pixels: pixels), 100)
        zoom.toggle(at: nil, view: view, pixels: pixels)
        XCTAssertEqual(zoom, PictureZoom())
    }

    func testFullResolutionIsNeededOnlyBeyondThePreview() {
        var zoom = PictureZoom()
        let large = CGSize(width: 6000, height: 4000)
        XCTAssertFalse(zoom.needsFullImage(view: view, pixels: large, loaded: 2048, scale: 2))
        zoom.zoom(to: 3, at: nil, view: view, pixels: large)
        XCTAssertTrue(zoom.needsFullImage(view: view, pixels: large, loaded: 2048, scale: 2))
        XCTAssertFalse(zoom.needsFullImage(view: view, pixels: large, loaded: 6000, scale: 2))
        XCTAssertFalse(zoom.needsFullImage(view: view, pixels: CGSize(width: 1500, height: 1000), loaded: 1500, scale: 2))
        XCTAssertEqual(PictureZoom.fullPixelSize(large), 6000)
        XCTAssertLessThan(PictureZoom.fullPixelSize(CGSize(width: 30_000, height: 20_000)), 12_000, "Speicher bleibt begrenzt")
    }
}
