import SwiftUI
import XCTest
@testable import WhisperM8

final class ShelfReadingTests: XCTestCase {
    func testTableHandlesEscapesCRLFAndRegionalNumbers() {
        let table = ShelfTable("\u{feff}Ort;Preis;Text\r\n\"Insel; See\";3,50;\"Mehr\r\n\"\"Text\"\"\"\r\nWald;;")
        XCTAssertEqual(table.rows, [["Ort", "Preis", "Text"], ["Insel; See", "3,50", "Mehr\r\n\"Text\""], ["Wald", "", ""]])
        XCTAssertFalse(table.malformed); XCTAssertFalse(table.clipped)
        XCTAssertEqual(ShelfTable("a,b\n1,=2+3\n").rows.last, ["1", "=2+3"])
        XCTAssertEqual(ShelfTable("a\tb\nc,d\te", tsv: true).rows.last, ["c,d", "e"])
        XCTAssertTrue(ShelfTable("a,b\n\"not closed").malformed)
    }
    func testTableBudget() {
        let rows = ShelfTable(String(repeating: "abc,def\n", count: 201))
        XCTAssertEqual(rows.rows.count, 200); XCTAssertTrue(rows.clipped)
        let columns = ShelfTable(String(repeating: "x;", count: 24))
        XCTAssertEqual(columns.rows.first?.count, 24); XCTAssertTrue(columns.clipped)
        XCTAssertTrue(ShelfTable(String(repeating: "a", count: 4096)).clipped)
    }
    func testReadingPositionSurvivesLargerViewportAndSeparatesVersions() {
        let store = ShelfReading(), id = UUID()
        let key = ShelfReading.Key(id: id, digest: Data([0]), source: false)
        store.record(key, y: 520, end: 600)
        store.record(key, y: 400, end: 400)
        XCTAssertEqual(store.offset(key), 520)
        XCTAssertEqual(store.offset(.init(id: id, digest: Data([1]), source: false)), 0)
        XCTAssertEqual(store.offset(.init(id: id, digest: Data([0]), source: true)), 0)
        XCTAssertEqual(store.offset(.init(id: UUID(), digest: Data([0]), source: false)), 0)
        store.record(key, y: 180, end: 400)
        XCTAssertEqual(store.offset(key), 180)
    }

    @MainActor func testReaderRestoresScrollInNativeWindow() async throws {
        _ = NSApplication.shared
        let file = ChatFileShelf.Entry(id: UUID(), path: "/Example/Book.md", date: Date(), stamp: .init(stat()), digest: Data(), copy: nil)
        let reading = ShelfReading()
        let key = ShelfReading.Key(id: file.id, digest: file.digest, source: false)
        let paragraphs = String(repeating: "## Inseln\n\nEin langer Absatz über schöne Inseln.\n\n", count: 28)
        let host = NSHostingView(rootView: ChatFileReader(file: file, text: paragraphs, image: nil, reveal: {}, reading: reading).id(UUID()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 520), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        func find(_ view: NSView) -> NSScrollView? {
            if let view = view as? NSScrollView, (view.documentView?.bounds.height ?? 0) > 800 { return view }
            for subview in view.subviews { if let hit = find(subview) { return hit } }
            return nil
        }
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(120))
        let scroll = try XCTUnwrap(find(host))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 300)); scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(reading.offset(key), 300, accuracy: 2)
        host.rootView = ChatFileReader(file: file, text: paragraphs, image: nil, reveal: {}, reading: reading).id(UUID())
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(120))
        let restored = try XCTUnwrap(find(host))
        XCTAssertEqual(restored.contentView.bounds.minY, 300, accuracy: 2)
    }
}
