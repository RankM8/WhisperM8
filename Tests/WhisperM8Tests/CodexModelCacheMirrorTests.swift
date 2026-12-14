import XCTest
@testable import WhisperM8

/// Eigene Kopie des Codex-Katalogs: Eine ältere Codex-Version darf die Modelle
/// nicht schrumpfen lassen (Vorfall 13.12.2026, ChatGPT-App 0.177.1 neben
/// Homebrew 0.153.4).
final class CodexModelCacheMirrorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexModelCacheMirrorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("codex"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var mirror: CodexModelCacheMirror {
        CodexModelCacheMirror(
            sourceURL: root.appendingPathComponent("codex/models_cache.json"),
            directory: root.appendingPathComponent("mirror", isDirectory: true)
        )
    }

    private func cache(version: String?, fetchedAt: String = "2026-12-13T12:24:08.277775Z", slugs: [String]) -> Data {
        var object: [String: Any] = [
            "fetched_at": fetchedAt,
            "models": slugs.enumerated().map { index, slug in
                [
                    "slug": slug, "display_name": slug, "visibility": "list", "priority": index + 1,
                    "supported_in_api": true, "context_window": 272_000, "max_context_window": 872_000,
                ] as [String: Any]
            },
        ]
        if let version { object["client_version"] = version }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    private let newer = ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-astra"]
    private let older = ["gpt-6-astra", "gpt-5.6-luna"]

    // MARK: Entscheidung

    func testOlderClientVersionDoesNotReplaceNewerCopy() {
        let existing = cache(version: "0.177.1", fetchedAt: "2026-12-12T10:26:41.549667Z", slugs: newer)
        let candidate = cache(version: "0.153.4", fetchedAt: "2026-12-13T12:21:01.771807Z", slugs: older)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: candidate), .keep)
    }

    func testSameOrNewerClientVersionReplacesCopy() {
        let existing = cache(version: "0.177.1", slugs: newer)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: cache(version: "0.177.1", slugs: older)), .adopt)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: cache(version: "0.177.4", slugs: newer)), .adopt)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: cache(version: "0.1000.0", slugs: newer)), .adopt,
                       "numerisch vergleichen, nicht als Text")
    }

    func testOrphanedCopyGivesWayAfterTwoWeeks() {
        let existing = cache(version: "0.177.1", fetchedAt: "2026-12-01T00:00:00Z", slugs: newer)
        let candidate = cache(version: "0.153.4", fetchedAt: "2026-12-20T00:00:00Z", slugs: older)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: candidate), .adopt)
    }

    func testBrokenOrEmptySourceNeverReplacesCopy() {
        let existing = cache(version: "0.177.1", slugs: newer)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: Data("müll".utf8)), .keep)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: cache(version: "0.180.0", slugs: [])), .keep)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: existing, candidate: cache(version: nil, slugs: older)), .keep,
                       "ohne Version lässt sich nicht beurteilen, ob die Datei älter ist")
    }

    func testFirstCopyAndCopyWithoutVersionAreReplaced() {
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: nil, candidate: cache(version: "0.153.4", slugs: older)), .adopt)
        XCTAssertEqual(CodexModelCacheMirror.decision(existing: cache(version: nil, slugs: newer), candidate: cache(version: "0.153.4", slugs: older)), .adopt)
    }

    // MARK: Abgleich auf der Platte

    func testSyncKeepsNewerCopyAndAdoptsNewerSource() throws {
        let source = mirror.sourceURL
        try cache(version: "0.177.1", slugs: newer).write(to: source)
        XCTAssertEqual(mirror.sync(), mirror.mirrorURL)
        XCTAssertEqual(try Data(contentsOf: mirror.mirrorURL), try Data(contentsOf: source))

        try cache(version: "0.153.4", slugs: older).write(to: source)
        XCTAssertEqual(mirror.sync(), mirror.mirrorURL)
        XCTAssertEqual(CodexModelCacheMirror.header(try Data(contentsOf: mirror.mirrorURL))?.clientVersion, "0.177.1")

        try cache(version: "0.177.4", slugs: newer).write(to: source)
        mirror.sync()
        XCTAssertEqual(CodexModelCacheMirror.header(try Data(contentsOf: mirror.mirrorURL))?.clientVersion, "0.177.4")
    }

    func testSyncWithoutSourceUsesExistingCopyOrNothing() throws {
        XCTAssertNil(mirror.sync())
        try cache(version: "0.177.1", slugs: newer).write(to: mirror.sourceURL)
        mirror.sync()
        try FileManager.default.removeItem(at: mirror.sourceURL)
        XCTAssertEqual(mirror.sync(), mirror.mirrorURL)
    }

    // MARK: Store

    func testStoreKeepsNewModelsWhenOldCodexShrinksTheSource() throws {
        let source = mirror.sourceURL
        let store = CodexModelCatalogStore(fileURL: source, mirror: mirror)
        try cache(version: "0.177.1", fetchedAt: "2026-12-12T10:26:41.549667Z", slugs: newer).write(to: source)
        XCTAssertNotNil(store.catalog().model(slug: "gpt-6.3-astra"))

        // Die alte Version schreibt die Datei neu (andere Größe → neuer Stat).
        try cache(version: "0.153.4", fetchedAt: "2026-12-13T12:21:01.771807Z", slugs: older).write(to: source)
        let catalog = store.catalog()
        XCTAssertNotNil(catalog.model(slug: "gpt-6.3-astra"), "6.3 bleibt verfügbar")
        XCTAssertEqual(ClaudeGPTModelAlias.maximumContextWindow(for: "gpt-6.3-astra", catalog: catalog), 900_000)
    }

    func testStoreWithoutMirrorReadsSourceDirectly() throws {
        let source = mirror.sourceURL
        try cache(version: "0.153.4", slugs: older).write(to: source)
        let store = CodexModelCatalogStore(fileURL: source)
        XCTAssertNil(store.catalog().model(slug: "gpt-6.3-astra"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.mirrorURL.path))
    }
}
