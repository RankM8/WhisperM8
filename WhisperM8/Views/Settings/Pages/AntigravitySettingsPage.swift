import SwiftUI

/// Abhängigkeiten der Antigravity-Seite. Die Suche nach `agy` liest den
/// `PATH` der Login-Shell und die Platte; Snapshots ersetzen sie.
struct AntigravitySettingsDependencies {
    var resolveCommandPath: @Sendable () -> String?

    static let live = AntigravitySettingsDependencies(
        resolveCommandPath: { AgentCommandBuilder.commandPath(AgentProvider.antigravity.cliCommandName) }
    )
}

/// Labs-Seite „Antigravity-Chats“ (Plan docs/plans/antigravity-chat.md),
/// ab Werk aus. Der Schalter blendet „Neuer Antigravity-Chat“ im Plus-Menü
/// ein; im Tab läuft Googles eigenes `agy` mit seinem eigenen Login.
struct AntigravitySettingsPage: View {
    @AppStorage(PreferenceKeys.antigravityChatsEnabled) private var enabled = false
    @AppStorage(PreferenceKeys.antigravityExtraArguments) private var extraArguments = ""
    /// Fundort von `agy`: `nil` = noch nicht geprüft, `.some(nil)` = fehlt.
    @State private var resolvedPath: String??

    private let dependencies: AntigravitySettingsDependencies
    private static let binary = AgentProvider.antigravity.cliCommandName

    /// - Parameter resolvedPath: vorab bekannter Fundort (Snapshots); sonst
    ///   sucht die Seite beim Erscheinen abseits des Main Threads.
    init(dependencies: AntigravitySettingsDependencies = .live, resolvedPath: String?? = nil) {
        self.dependencies = dependencies
        _resolvedPath = State(initialValue: resolvedPath)
    }

    var body: some View {
        SettingsPageContainer(
            title: "Antigravity chats",
            subtitle: "Google's Antigravity CLI as a chat type next to Claude and Codex."
        ) {
            SettingsLabsNotice("New and experimental. Off by default.")

            SettingsSection("Chat type") {
                SettingsToggleRow(
                    title: "Antigravity chats",
                    subtitle: "Adds “New Antigravity chat” to the plus menu. The tab runs Google's own agy program with the login agy manages itself; WhisperM8 reads no token and never talks to Google's servers. The status dot stays grey for now, and a chat starts a new Antigravity conversation each time it is opened.",
                    isOn: $enabled
                )

                SettingsStatusRow(
                    title: "Antigravity CLI",
                    tone: statusTone,
                    detail: statusDetail
                )
            }

            SettingsSection("Advanced") {
                SettingsRow(
                    title: "agy · extra arguments",
                    subtitle: "Added to each agy launch, for example a mode. Whitespace-separated; quotes are supported."
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 6) {
                            TextField(AgentCLIArgumentsPreview.placeholder(binary: "agy"), text: $extraArguments)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .frame(width: 360)
                                .help("\(Self.binary) extra arguments")
                            Button("Reset") { extraArguments = "" }
                                .disabled(extraArguments.isEmpty)
                                .help("Remove all extra arguments")
                        }
                        let dropped = AgentCLIArgumentsPreview.droppedArguments(binary: Self.binary, extraArguments: extraArguments)
                        if !dropped.isEmpty {
                            SettingsHelpText(
                                String(localized: "WhisperM8 leaves out \(AgentCLIArgumentsPreview.rendered(dropped)): agy always runs with its interface, and the app sets the first task, the conversation and these settings itself."),
                                tone: .warning
                            )
                            .frame(width: 420, alignment: .trailing)
                        }
                        let dangerous = AgentCLIArgumentsPreview.dangerousArguments(in: extraArguments)
                        if !dangerous.isEmpty {
                            SettingsHelpText(
                                String(localized: "\(dangerous.joined(separator: " ")) turns off the agent's permission prompts for every chat. Remove it unless you know exactly why you need it."),
                                tone: .warning
                            )
                            .frame(width: 420, alignment: .trailing)
                        }
                    }
                }

                SettingsRow(title: "Command preview") {
                    Text(verbatim: AgentCLIArgumentsPreview.preview(binary: Self.binary, extraArguments: extraArguments))
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 520, alignment: .trailing)
                        .textSelection(.enabled)
                }
            }
        }
        .task {
            guard resolvedPath == nil else { return }
            let resolve = dependencies.resolveCommandPath
            let path = await Task.detached(priority: .utility) { resolve() }.value
            resolvedPath = .some(path)
        }
    }

    private var statusTone: SettingsStatusTone {
        switch resolvedPath {
        case .none: return .off
        case .some(.none): return .warn
        case .some(.some): return .ok
        }
    }

    private var statusDetail: String {
        switch resolvedPath {
        case .none: return String(localized: "Checking…")
        case .some(.none): return String(localized: "agy not found")
        case .some(.some(let path)): return path
        }
    }
}
