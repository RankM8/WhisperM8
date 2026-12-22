import XCTest
@testable import WhisperM8

extension ShelfIndependentTests {
    func testThreeRevisionsSurviveReopeningAndIndependentRemoval() async throws {
        let shelf = ChatFileShelf(base: root)
        let url = try make("Plan.md", "Fassung 1")
        let first = try await shelf.page(chat, intent: .present(url.path))
        var ids = [try XCTUnwrap(first.state.selected)]
        var timers: [UUID] = []
        for i in 2...3 {
            let before = try await shelf.state(chat)
            _ = try await shelf.remove(chat, id: nil, revision: before.revision, reversible: true)
            _ = try make("Plan.md", "Fassung \(i)")
            let prepared = try await shelf.page(chat, intent: .present(url.path))
            let token = try XCTUnwrap(prepared.state.undo?.id)
            timers.append(token)
            let restored = try await ChatFileShelf(base: root).finishRemoval(chat, token: token, restore: true)
            XCTAssertEqual(restored.state.selected, prepared.state.selected)
            XCTAssertEqual(restored.state.files.count, i)
            XCTAssertEqual(restored.state.files.filter { $0.earlierCopy == true }.count, i - 1)
            ids.append(try XCTUnwrap(restored.state.selected))
        }
        for token in timers {
            do { _ = try await shelf.finishRemoval(chat, token: token, restore: false); XCTFail("Alter Timer noch aktiv") }
            catch ChatFileShelf.Failure.stale {}
        }
        XCTAssertEqual(Set(ids).count,3)
        for (i,id) in ids.enumerated() {
            let p = try await ChatFileShelf(base: root).page(chat, intent: .select(id))
            XCTAssertEqual(p.content?.text, "Fassung \(i + 1)")
        }
        let state = try await shelf.state(chat)
        _ = try await shelf.remove(chat, id: ids[1], revision: state.revision, reversible: true)
        let pending = try await shelf.state(chat)
        _ = try await shelf.finishRemoval(chat, token: XCTUnwrap(pending.undo?.id), restore: false)
        let current = try await ChatFileShelf(base: root).page(chat, intent: .restore)
        XCTAssertEqual(current.content?.text, "Fassung 3")
        XCTAssertEqual(Set(current.state.files.map(\.id)), Set([ids[0],ids[2]]))
        let old = try await ChatFileShelf(base: root).page(chat, intent: .select(ids[0]))
        XCTAssertEqual(old.content?.text, "Fassung 1")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Fassung 3")
    }
}
