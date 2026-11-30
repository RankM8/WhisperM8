import AppKit
import XCTest
@testable import WhisperM8

/// LR-DIK-007: Scheitert die Aktivierung der Ziel-App, wird NICHT gepastet.
@MainActor
final class PasteServiceTests: XCTestCase {
    private func makeEnvironment(
        frontmost: Bool,
        pasteboard: NSPasteboard,
        posts: @escaping () -> Void
    ) -> PasteServiceEnvironment {
        PasteServiceEnvironment(
            hasAccessibilityPermission: { true },
            requestAccessibilityPermission: {},
            isFrontmost: { _ in frontmost },
            activate: { _ in },
            postPasteKeyEvent: { posts(); return true },
            pasteboard: pasteboard,
            activationTimeout: 0.1
        )
    }

    private func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("wm8-paste-test-\(UUID().uuidString)"))
    }

    func testActivationTimeoutDoesNotPasteAndKeepsTextOnClipboard() async {
        let pasteboard = privatePasteboard()
        var postCount = 0
        var missingTarget = 0
        let service = PasteService(environment: makeEnvironment(frontmost: false, pasteboard: pasteboard) { postCount += 1 })

        let result = await service.pastePayloadToActiveApp(
            .textOnly("Hallo Welt"),
            previousApp: NSRunningApplication.current,
            onMissingPermission: {},
            onMissingTarget: { missingTarget += 1 }
        )

        XCTAssertEqual(postCount, 0, "Ohne aktivierte Ziel-App darf kein Cmd+V gesendet werden")
        XCTAssertEqual(missingTarget, 1)
        XCTAssertFalse(result.textPasted)
        XCTAssertFalse(result.errors.isEmpty)
        XCTAssertEqual(pasteboard.string(forType: .string), "Hallo Welt")
    }

    func testActivatedTargetStillPastes() async {
        let pasteboard = privatePasteboard()
        var postCount = 0
        let service = PasteService(environment: makeEnvironment(frontmost: true, pasteboard: pasteboard) { postCount += 1 })

        let result = await service.pastePayloadToActiveApp(
            .textOnly("Hallo"),
            previousApp: NSRunningApplication.current,
            onMissingPermission: {},
            onMissingTarget: {}
        )

        XCTAssertEqual(postCount, 1)
        XCTAssertTrue(result.textPasted)
    }

    // MARK: Antigravity-Chat vorn (WM8-142)

    func testBlockedChatGetsNoCommandVAndTextStaysOnClipboard() async {
        let pasteboard = privatePasteboard()
        var posts = 0
        var environment = makeEnvironment(frontmost: true, pasteboard: pasteboard) { posts += 1 }
        environment.antigravityBlock = { _ in .stillWorking }
        let service = PasteService(environment: environment)

        let result = await service.pastePayloadToActiveApp(
            .textOnly("Diktat"), previousApp: .current, onMissingPermission: {}, onMissingTarget: { XCTFail("anderer Grund") })
        XCTAssertEqual(posts, 0)
        XCTAssertFalse(result.textPasted)
        XCTAssertEqual(result.blockedBy, .stillWorking)
        XCTAssertEqual(pasteboard.string(forType: .string), "Diktat")

        // Zwischenablage-Verlauf: Inhalt bleibt, eigener Rückruf.
        var blocked = 0
        let pasted = await service.pasteClipboardContents(
            to: .current, onMissingPermission: {}, onMissingTarget: { XCTFail("anderer Grund") }, onBlocked: { _ in blocked += 1 })
        XCTAssertFalse(pasted)
        XCTAssertEqual([blocked, posts], [1, 0])
        XCTAssertEqual(pasteboard.string(forType: .string), "Diktat")
    }

    /// Geprüft wird vor jedem Tastendruck, nicht nur einmal am Anfang.
    func testAttachmentIsWithheldWhenTheChatStopsAcceptingInput() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wm8-\(UUID().uuidString).png")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let pasteboard = privatePasteboard()
        var posts = 0
        var environment = makeEnvironment(frontmost: true, pasteboard: pasteboard) { posts += 1 }
        environment.antigravityBlock = { _ in posts == 0 ? nil : .stillWorking }
        let result = await PasteService(environment: environment).pastePayloadToActiveApp(
            PastePayload(text: "Text", attachments: [PasteAttachment(id: UUID(), label: "Bild", fileURL: file, kind: .screenshot)],
                         restoreTextToClipboardAfterPaste: true),
            previousApp: .current, onMissingPermission: {}, onMissingTarget: {})
        XCTAssertEqual(posts, 1, "nur der Text")
        XCTAssertTrue(result.textPasted)
        XCTAssertTrue(result.pastedAttachments.isEmpty)
        XCTAssertTrue(result.attachmentsWithheld)
        XCTAssertEqual(pasteboard.string(forType: .string), "Text")
    }

    /// Wechselt die vordere App nach der Bestätigung, ginge Cmd+V an die neue
    /// (etwa einen agy-Tab): kein Tastendruck, weder für Text noch im Verlauf.
    func testTargetMustStillBeInFrontAtTheKeystroke() async {
        var posts = 0, checks = 0, missing = 0
        let pasteboard = privatePasteboard()
        var environment = makeEnvironment(frontmost: true, pasteboard: pasteboard) { posts += 1 }
        environment.isFrontmost = { _ in checks += 1; return checks == 1 }
        let service = PasteService(environment: environment)
        let result = await service.pastePayloadToActiveApp(
            .textOnly("Text"), previousApp: .current, onMissingPermission: {}, onMissingTarget: { missing += 1 })
        XCTAssertFalse(result.textPasted)
        XCTAssertNil(result.blockedBy)
        XCTAssertEqual(pasteboard.string(forType: .string), "Text")
        checks = 0
        let pasted = await service.pasteClipboardContents(
            to: .current, onMissingPermission: {}, onMissingTarget: { missing += 1 })
        XCTAssertFalse(pasted)
        XCTAssertEqual([posts, missing], [0, 2])
    }

    func testAttachmentsStopWhenTheTargetIsNoLongerInFront() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wm8-\(UUID().uuidString).png")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var posts = 0
        let pasteboard = privatePasteboard()
        var environment = makeEnvironment(frontmost: true, pasteboard: pasteboard) { posts += 1 }
        environment.isFrontmost = { _ in posts == 0 }
        let images = (1...3).map { PasteAttachment(id: UUID(), label: "Bild \($0)", fileURL: file, kind: .screenshot) }
        let result = await PasteService(environment: environment).pastePayloadToActiveApp(
            PastePayload(text: "Text", attachments: images, restoreTextToClipboardAfterPaste: true),
            previousApp: .current, onMissingPermission: {}, onMissingTarget: {})
        XCTAssertEqual(posts, 1)
        XCTAssertTrue(result.attachmentsWithheld)
        XCTAssertEqual(pasteboard.string(forType: .string), "Text")
    }

    /// Das Ziel nennt AppKit: ein Panel mit Tastatur, aber ohne Textfeld,
    /// reicht das Einfügen an das Hauptfenster weiter.
    func testReceiversFollowTheRealPasteTarget() {
        let agy = NSView(), panel = NSView(), other = NSView(), search = NSTextView()
        agy.addSubview(search)
        func blocked(target: Any?, key: NSResponder?, visible: [NSResponder] = []) -> DictationChatState? {
            AntigravityPasteGuard.block(
                responders: AntigravityPasteGuard.receivers(actionTarget: target, keyResponder: key, visibleResponders: { visible }),
                terminals: [.init(view: agy, sessionID: UUID(), profile: .antigravityChat)], chatBlock: { _ in .stillWorking })
        }
        XCTAssertEqual(blocked(target: agy, key: panel), .stillWorking, "Panel hat die Tastatur, agy ist das Ziel")
        XCTAssertEqual(blocked(target: agy, key: nil), .stillWorking)
        XCTAssertEqual(blocked(target: nil, key: nil, visible: [other, agy]), .stillWorking, "noch kein Ziel bekannt")
        XCTAssertNil(blocked(target: search, key: search), "Suchfeld im Terminal nimmt den Text selbst")
        XCTAssertNil(blocked(target: other, key: other, visible: [agy]), "anderes Ziel")
    }

    /// Schnellaktion: kein Einfügen, eigener Grund.
    func testQuickActionReportsTheBlockedChat() async {
        var posts = 0
        var environment = makeEnvironment(frontmost: true, pasteboard: privatePasteboard()) { posts += 1 }
        environment.antigravityBlock = { _ in .awaitingInput }
        let replacer = QuickActionReplacer(pasteService: PasteService(environment: environment),
                                           pasteboard: environment.pasteboard)
        let result = await replacer.replaceSelection(with: "neu", in: .current, restore: .ifResultSaved(true))
        XCTAssertEqual(result, .chatBlocked(.awaitingInput))
        XCTAssertEqual(posts, 0)
    }

    func testGuardOnlyBlocksAFocusedAntigravityTerminal() {
        let agy = NSView(), inner = NSView(), claude = NSView(), field = NSView()
        agy.addSubview(inner)
        let agyID = UUID(), claudeID = UUID()
        let terminals = [AntigravityPasteGuard.Terminal(view: agy, sessionID: agyID, profile: .antigravityChat),
                         .init(view: claude, sessionID: claudeID, profile: .claudeCodeChat)]
        func block(_ focused: NSResponder..., state: DictationChatState? = .stillWorking) -> DictationChatState? {
            AntigravityPasteGuard.block(responders: focused, terminals: terminals) {
                XCTAssertEqual($0, agyID, "nur agy wird gefragt")
                return state
            }
        }
        XCTAssertEqual(block(agy), .stillWorking)
        XCTAssertEqual(block(inner), .stillWorking, "Ansicht im Terminal")
        XCTAssertEqual(block(claude, agy), .stillWorking, "eins der sichtbaren Fenster reicht")
        XCTAssertNil(block(agy, state: nil), "ruht sicher")
        XCTAssertNil(block(claude))
        XCTAssertNil(block(field), "Textfeld der App")
        XCTAssertNil(block(NSResponder()))
        XCTAssertNil(block())
    }
}
