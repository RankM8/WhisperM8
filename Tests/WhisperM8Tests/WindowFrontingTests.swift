import XCTest
@testable import WhisperM8

/// Zuordnung AppKit-Fenster → SwiftUI-Szene für das Nach-vorn-Holen
/// (Einstellungen blieben hinter Agent Chats liegen).
final class WindowFrontingTests: XCTestCase {
    func testWindowIdentifierMatchesSceneExactlyOrWithAppWindowSuffix() {
        XCTAssertTrue(WindowActivationService.windowIdentifier("settings", belongsTo: "settings"))
        XCTAssertTrue(WindowActivationService.windowIdentifier("settings-AppWindow-1", belongsTo: "settings"))
        XCTAssertFalse(WindowActivationService.windowIdentifier(nil, belongsTo: "settings"))
        XCTAssertFalse(WindowActivationService.windowIdentifier("onboarding", belongsTo: "settings"))
    }

    func testPrimaryChatsSceneDoesNotMatchSecondaryWindows() {
        let primary = WindowRequest.agentChats.targetWindowID
        let secondary = WindowRequest.agentChatWindowGroupID + "-AppWindow-2"
        XCTAssertFalse(WindowActivationService.windowIdentifier(secondary, belongsTo: primary))
        XCTAssertTrue(WindowActivationService.windowIdentifier(primary, belongsTo: primary))
    }
}
