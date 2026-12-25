import SwiftUI

/// Was der Abschnitt von außen braucht; im Snapshot fest vorgegeben.
struct MidTurnMessagesDependencies {
    /// Der Wunsch des Users.
    var isEnabled: () -> Bool
    /// Ist die Tastenfolge gerade so belegt, dass die Funktion wirkt?
    var isKeyReady: () -> Bool
    var setEnabled: (Bool) throws -> Void

    static let live = MidTurnMessagesDependencies(
        isEnabled: { AppPreferences.shared.midTurnDelivery.isOn },
        isKeyReady: { ClaudeQuietSubmitKey.isBound(configDir: mainConfigDir) },
        setEnabled: { try setEnabled($0) })

    private static func setEnabled(_ enabled: Bool) throws {
        let mode = AppPreferences.shared.midTurnDelivery
        let ownsKey = mode == .ownKey || mode == .offOwnKeyLeft
        if enabled {
            let added = try write(true)
            AppPreferences.shared.midTurnDelivery = added || ownsKey ? .ownKey : .usersKey
            // Gab es die Datei bisher nicht, fehlt den Profilen noch der Link darauf.
            if added {
                _ = ClaudeAccountProfiles().healSharedItems(backupRoot: backupDir, items: ["keybindings.json"])
            }
        } else {
            // Aus gilt sofort. Entfernt wird nur der Eintrag der App; misslingt das,
            // merkt sie sich, dass er ihr gehört.
            AppPreferences.shared.midTurnDelivery = ownsKey ? .offOwnKeyLeft : .off
            guard ownsKey else { return }
            try write(false)
            AppPreferences.shared.midTurnDelivery = .off
        }
    }

    @discardableResult
    private static func write(_ enabled: Bool) throws -> Bool {
        try ClaudeQuietSubmitKey.setEnabled(
            enabled, configDir: mainConfigDir,
            backupDir: backupDir)
    }

    private static var backupDir: URL {
        AppInstance.applicationSupport.appendingPathComponent("WhisperM8/claude-backups", isDirectory: true)
    }

    private static var mainConfigDir: URL {
        ClaudeAccountProfiles().configDir(forProfile: ClaudeAccountProfiles.mainProfileName)
    }
}

/// Einstellungen › CLI & Skills: Nachrichten auch in arbeitende Chats schreiben.
struct MidTurnMessagesSection: View {
    private let dependencies: MidTurnMessagesDependencies
    @State private var isEnabled: Bool
    @State private var isKeyReady: Bool
    @State private var failure: ClaudeQuietSubmitKey.WriteError?

    init(dependencies: MidTurnMessagesDependencies = .live, failure: ClaudeQuietSubmitKey.WriteError? = nil) {
        self.dependencies = dependencies
        _isEnabled = State(initialValue: dependencies.isEnabled())
        _isKeyReady = State(initialValue: dependencies.isKeyReady())
        _failure = State(initialValue: failure)
    }

    var body: some View {
        SettingsSection("Messages Between Chats") {
            SettingsToggleRow(
                title: String(localized: "Deliver while a chat is working"),
                subtitle: String(localized: "Messages sent with “chats send” reach a working Claude chat after its current step instead of waiting until it stops. They never answer a question or an approval. Adds the shortcut Ctrl+X Ctrl+Q to Claude Code’s keybindings.json."),
                isOn: Binding(get: { isEnabled }, set: set))
            if isEnabled, failure == nil, !isKeyReady {
                SettingsHelpText("Not active right now: Ctrl+X Ctrl+Q is missing or used for something else in Claude Code’s keybindings.json. Messages wait until the chat stops.", tone: .warning)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
            }
            if let failure {
                SettingsHelpText(Self.message(failure), tone: .error)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
            }
        }
        .onAppear(perform: reload)
    }

    private func set(_ value: Bool) {
        do {
            try dependencies.setEnabled(value)
            failure = nil
        } catch {
            failure = error as? ClaudeQuietSubmitKey.WriteError ?? .unreadable
        }
        reload()
    }

    private func reload() {
        isEnabled = dependencies.isEnabled()
        isKeyReady = dependencies.isKeyReady()
    }

    private static func message(_ failure: ClaudeQuietSubmitKey.WriteError) -> String {
        switch failure {
        case .unreadable: return String(localized: "Claude Code’s keybindings.json could not be read or written. Nothing was changed.")
        case .taken: return String(localized: "Ctrl+X Ctrl+Q is already used for something else in Claude Code’s keybindings.json. Nothing was changed.")
        case .changedMeanwhile: return String(localized: "Claude Code’s keybindings.json changed at the same moment. Please try again.")
        }
    }
}
