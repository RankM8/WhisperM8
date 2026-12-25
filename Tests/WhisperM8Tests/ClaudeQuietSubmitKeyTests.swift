import XCTest
@testable import WhisperM8

/// Eintrag der eigenen Tastenfolge in Claudes `keybindings.json`: fremde Einträge
/// bleiben, Unlesbares wird nie überschrieben.
final class ClaudeQuietSubmitKeyTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }
    private let foreign = #"{"$docs":"x","bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}}]}"#

    func testAddAndRemoveKeepForeignEntries() throws {
        let on = try XCTUnwrap(ClaudeQuietSubmitKey.updated(data(foreign), enabled: true))
        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(on))
        XCTAssertNil(try ClaudeQuietSubmitKey.updated(on, enabled: true), "Schon an: nichts schreiben")
        let off = try XCTUnwrap(ClaudeQuietSubmitKey.updated(on, enabled: false))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: off) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: data(foreign)) as? NSDictionary)
    }

    func testRemovingLeavesTheUsersOwnEntryAlone() throws {
        let users = data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit","ctrl+e":"chat:externalEditor"}}]}"#)
        XCTAssertNil(try ClaudeQuietSubmitKey.updated(users, enabled: true), "Schon da: nichts schreiben")
        XCTAssertNil(try ClaudeQuietSubmitKey.updated(users, enabled: false))
    }

    func testMissingFile() throws {
        XCTAssertNil(try ClaudeQuietSubmitKey.updated(nil, enabled: false))
        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(try XCTUnwrap(ClaudeQuietSubmitKey.updated(nil, enabled: true))))
    }

    func testNeverOverwritesBrokenOrTakenEntries() {
        XCTAssertThrowsError(try ClaudeQuietSubmitKey.updated(data("{ kaputt"), enabled: true)) {
            XCTAssertEqual($0 as? ClaudeQuietSubmitKey.WriteError, .unreadable)
        }
        let taken = data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:stash"}}]}"#)
        XCTAssertFalse(ClaudeQuietSubmitKey.isBound(taken))
        XCTAssertThrowsError(try ClaudeQuietSubmitKey.updated(taken, enabled: true)) {
            XCTAssertEqual($0 as? ClaudeQuietSubmitKey.WriteError, .taken)
        }
    }

    /// Dieselbe Folge in einem Dialog belegt: Dann könnte sie eine Freigabe bestätigen.
    func testForeignUseInAnyOtherContextBlocksTheKey() {
        let own = #"{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit"}}"#
        for foreign in [
            #"{"context":"Confirmation","bindings":{"ctrl+x ctrl+q":"confirm:yes"}}"#,
            #"{"context":"Select","bindings":{"Control+X control+Q":"select:accept"}}"#,
            #"{"context":"Confirmation","bindings":{"ctrl+q":"confirm:yes"}}"#,
            #"{"context":"Global","bindings":{"ctrl+x":"app:redraw"}}"#,
        ] {
            XCTAssertFalse(ClaudeQuietSubmitKey.isBound(data("{\"bindings\":[\(own),\(foreign)]}")), foreign)
            XCTAssertThrowsError(try ClaudeQuietSubmitKey.updated(data("{\"bindings\":[\(foreign)]}"), enabled: true))
        }
        let unbound = #"{"context":"Confirmation","bindings":{"ctrl+q":null}}"#
        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(data("{\"bindings\":[\(own),\(unbound)]}")))
    }

    /// Kürzel, die die Entwurfs-Schätzung übergeht, zählen trotzdem als Eingabe:
    /// über die echten Eingänge des Terminals (Tastatur, Einfügen, Diktierfunktion).
    @MainActor
    func testEveryUserInputCounts() throws {
        let fixture = try QueueFlowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.controller
        func assertCounts(_ name: String, _ action: () -> Void) {
            let before = controller.userActivity.events
            action()
            XCTAssertGreaterThan(controller.userActivity.events, before, name)
        }
        let paste = try XCTUnwrap(controller.terminal.onPaste)
        assertCounts("Einfügen") { paste(true) }
        let keyDown = try XCTUnwrap(controller.keyboardShortcutHandler?.onTerminalKeyDownEvent)
        let ctrlS = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{13}", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        assertCounts("Ctrl+S") { keyDown(ctrlS) }
        // Ohne Tastaturereignis: so schreiben Diktierfunktion und Eingabehilfen.
        let none = NSRange(location: NSNotFound, length: 0)
        assertCounts("Text vom System") { controller.terminal.insertText("hallo", replacementRange: none) }
        assertCounts("Zusammensetzen") {
            controller.terminal.setMarkedText("ha", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        }
        XCTAssertTrue(controller.terminal.hasMarkedText())
        XCTAssertNotNil(controller.userActivity.lastAt)
    }

    /// Diktierter Systemtext gilt als Entwurf, auch lange nach der Ruhefrist und
    /// ohne dass vorher etwas eingefügt wurde. Bloßes Zusammensetzen noch nicht.
    @MainActor
    func testTextFromTheSystemIsADraft() throws {
        let fixture = try QueueFlowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.controller
        let none = NSRange(location: NSNotFound, length: 0)
        XCTAssertFalse(controller.composerDraft.mayHaveUnsentInput)
        controller.terminal.setMarkedText("ha", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        XCTAssertFalse(controller.composerDraft.mayHaveUnsentInput)
        controller.terminal.insertText("", replacementRange: none)
        XCTAssertFalse(controller.composerDraft.mayHaveUnsentInput)
        controller.terminal.insertText("hallo", replacementRange: none)
        XCTAssertTrue(controller.composerDraft.mayHaveUnsentInput)
        XCTAssertFalse(controller.terminal.hasMarkedText())
    }

    func testOnlyTheChatContextAndTheLastEntryCount() {
        XCTAssertFalse(ClaudeQuietSubmitKey.isBound(
            data(#"{"bindings":[{"context":"Global","bindings":{"ctrl+x ctrl+q":"chat:submit"}}]}"#)))
        XCTAssertFalse(ClaudeQuietSubmitKey.isBound(data(
            #"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit"}},{"context":"Chat","bindings":{"ctrl+x ctrl+q":null}}]}"#)))
    }

    func testWritesThroughTheSymlinkWithBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main"), profile = root.appendingPathComponent("profil")
        let backups = root.appendingPathComponent("backups")
        for dir in [main, profile] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try data(foreign).write(to: main.appendingPathComponent("keybindings.json"))
        let link = profile.appendingPathComponent("keybindings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: main.appendingPathComponent("keybindings.json"))

        try ClaudeQuietSubmitKey.setEnabled(true, configDir: profile, backupDir: backups)

        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(configDir: main))
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "Der Link bleibt ein Link")
        let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: saved), data(foreign))
    }

    func testConfigDirOfTranscript() {
        XCTAssertEqual(ClaudeQuietSubmitKey.configDir(ofTranscript: URL(fileURLWithPath: "/h/.claude/projects/-a-b/s.jsonl")).path, "/h/.claude")
    }

    /// Mitten in der Arbeit geht nie mit, was der Nutzer nach dem Einfügen tippt.
    func testTypingAfterThePasteStopsTheSubmit() {
        func step(touched: Bool) -> DelayedEnterLanding.Step {
            DelayedEnterLanding.step(profile: .claudeCodeChat, statusAtPaste: .working, field: nil, elapsed: 0.08,
                                     waited: false, touched: touched, quietSubmit: true)
        }
        XCTAssertEqual(step(touched: false), .send)
        XCTAssertEqual(step(touched: true), .skip)
    }
}
