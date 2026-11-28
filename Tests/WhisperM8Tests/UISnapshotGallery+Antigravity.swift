import SwiftUI
@testable import WhisperM8

/// Fixtures der Labs-Seite „Antigravity-Chats“ (WM8-142): aus (ab Werk),
/// an mit gefundenem `agy` samt Zusatz-Argumenten, und ohne `agy`.
extension UISnapshotGallery {
    @MainActor
    static func antigravitySettingsFixtures() -> [Fixture] {
        let size = CGSize(width: 760, height: 560)
        let offline = AntigravitySettingsDependencies(resolveCommandPath: { nil })
        return [
            Fixture(name: "antigravity-einstellungen-aus", size: size,
                    storage: [PreferenceKeys.antigravityChatsEnabled: false,
                              PreferenceKeys.antigravityExtraArguments: ""]) {
                AnyView(AntigravitySettingsPage(dependencies: offline, resolvedPath: .some("/Users/demo/.local/bin/agy")))
            },
            Fixture(name: "antigravity-einstellungen-an", size: size,
                    storage: [PreferenceKeys.antigravityChatsEnabled: true,
                              PreferenceKeys.antigravityExtraArguments: "--mode accept-edits -p \"fix bug\""]) {
                AnyView(AntigravitySettingsPage(dependencies: offline, resolvedPath: .some("/Users/demo/.local/bin/agy")))
            },
            Fixture(name: "antigravity-einstellungen-ohne-agy", size: size,
                    storage: [PreferenceKeys.antigravityChatsEnabled: true,
                              PreferenceKeys.antigravityExtraArguments: "--dangerously-skip-permissions"]) {
                AnyView(AntigravitySettingsPage(dependencies: offline, resolvedPath: .some(nil)))
            },
        ]
    }
}
