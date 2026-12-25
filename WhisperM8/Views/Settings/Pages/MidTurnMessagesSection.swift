import SwiftUI

/// Was der Abschnitt von außen braucht; im Snapshot fest vorgegeben.
struct MidTurnMessagesDependencies {
    var isEnabled: () -> Bool
    var setEnabled: (Bool) throws -> Void

    static let live = MidTurnMessagesDependencies(
        isEnabled: { ClaudeQuietSubmitKey.isBound(configDir: mainConfigDir) },
        setEnabled: {
            try ClaudeQuietSubmitKey.setEnabled(
                $0, configDir: mainConfigDir,
                backupDir: AppInstance.applicationSupport.appendingPathComponent("WhisperM8/claude-backups", isDirectory: true))
        })

    private static var mainConfigDir: URL {
        ClaudeAccountProfiles().configDir(forProfile: ClaudeAccountProfiles.mainProfileName)
    }
}

/// Einstellungen › CLI & Skills: Nachrichten auch in arbeitende Chats schreiben.
struct MidTurnMessagesSection: View {
    private let dependencies: MidTurnMessagesDependencies
    @State private var isEnabled: Bool
    @State private var failure: ClaudeQuietSubmitKey.WriteError?

    init(dependencies: MidTurnMessagesDependencies = .live, failure: ClaudeQuietSubmitKey.WriteError? = nil) {
        self.dependencies = dependencies
        _isEnabled = State(initialValue: dependencies.isEnabled())
        _failure = State(initialValue: failure)
    }

    var body: some View {
        SettingsSection("Messages Between Chats") {
            SettingsToggleRow(
                title: String(localized: "Deliver while a chat is working"),
                subtitle: String(localized: "Messages sent with “chats send” reach a working Claude chat after its current step instead of waiting until it stops. They never answer a question or an approval. Adds the shortcut Ctrl+X Ctrl+Q to Claude Code’s keybindings.json."),
                isOn: Binding(get: { isEnabled }, set: set))
            if let failure {
                SettingsHelpText(Self.message(failure), tone: .error)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
            }
        }
        .onAppear { isEnabled = dependencies.isEnabled() }
    }

    private func set(_ value: Bool) {
        do {
            try dependencies.setEnabled(value)
            failure = nil
        } catch {
            failure = error as? ClaudeQuietSubmitKey.WriteError ?? .unreadable
        }
        isEnabled = dependencies.isEnabled()
    }

    private static func message(_ failure: ClaudeQuietSubmitKey.WriteError) -> String {
        switch failure {
        case .unreadable: return String(localized: "Claude Code’s keybindings.json could not be read or written. Nothing was changed.")
        case .taken: return String(localized: "Ctrl+X Ctrl+Q is already used for something else in Claude Code’s keybindings.json. Nothing was changed.")
        case .changedMeanwhile: return String(localized: "Claude Code’s keybindings.json changed at the same moment. Please try again.")
        }
    }
}
