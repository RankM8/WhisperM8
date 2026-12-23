import XCTest
@testable import WhisperM8

final class SingleInstanceCheckTests: XCTestCase {
    private func steps(running: [Int], current: Int) -> [String] {
        var log: [String] = []
        SingleInstanceCheck.run(
            running: running, current: current,
            activate: { log.append("activate \($0)") },
            notify: { log.append("notify") },
            quit: { log.append("quit") }
        )
        return log
    }

    func testSecondLaunchHandsOverAndQuitsLast() {
        XCTAssertEqual(steps(running: [1, 2], current: 2), ["activate 1", "notify", "quit"])
    }

    func testFirstLaunchContinues() {
        XCTAssertEqual(steps(running: [1], current: 1), [])
        XCTAssertEqual(steps(running: [], current: 1), [])
    }

    func testRestartContinuesWhileOnlyTheOldProcessIsListed() {
        XCTAssertEqual(steps(running: [1], current: 2), [])
    }

    /// In `App.init` ist `NSApp` noch leer, jeder Zugriff darauf beendet den Prozess.
    func testAppInitNeverTouchesNSApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("WhisperM8/WhisperM8App.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "    init() {"))
        let end = try XCTUnwrap(source.range(of: "    var body: some Scene", range: start.upperBound..<source.endIndex))
        let code = source[start.upperBound..<end.lowerBound].split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        XCTAssertFalse(code.contains { $0.contains("NSApp.") })
    }
}
