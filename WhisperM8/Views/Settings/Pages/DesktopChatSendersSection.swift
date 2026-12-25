import AppKit
import SwiftUI

/// Was der Abschnitt von außen braucht; im Snapshot fest vorgegeben.
struct DesktopChatSendersDependencies {
    var allowed: () -> [DesktopChatSender]
    var running: () async -> [ClaudeSessionRecord]
    /// Fragt mit Touch ID oder Mac-Passwort.
    var allow: @MainActor (ClaudeSessionRecord) async -> DesktopIntroductionDesk.State
    var revoke: (String) -> Void

    static let live = DesktopChatSendersDependencies(
        allowed: { DesktopChatSenderStore.shared.all() },
        running: { await Task.detached(priority: .userInitiated) { DesktopChatSenderCheck.runningChats() }.value },
        allow: { await DesktopIntroductionDesk.shared.allowFromSettings($0) },
        revoke: { DesktopChatSenderStore.shared.revoke(sessionID: $0) })
}

/// Einstellungen › CLI & Skills: Chats der Claude-Desktop-App, die unter
/// eigenem Namen an die Chats schreiben dürfen.
struct DesktopChatSendersSection: View {
    private let dependencies: DesktopChatSendersDependencies
    @State private var allowed: [DesktopChatSender]
    /// `nil`, solange noch gesucht wird.
    @State private var running: [ClaudeSessionRecord]?
    @State private var isConfirming = false
    @State private var confirmationUnavailable = false

    init(dependencies: DesktopChatSendersDependencies = .live, running: [ClaudeSessionRecord]? = nil) {
        self.dependencies = dependencies
        _allowed = State(initialValue: dependencies.allowed())
        _running = State(initialValue: running)
    }

    private var candidates: [ClaudeSessionRecord] {
        (running ?? []).filter { record in !allowed.contains { $0.sessionID == record.sessionID.lowercased() } }
    }

    var body: some View {
        SettingsSection("Claude Desktop Chats") {
            SettingsHelpText("Chats in the Claude desktop app normally appear as “extern” when they write to your chats. Allow a chat and it appears under its own name. Your supervisor chats can then accept decisions it passes on from you, so allow only a chat you trust. This lasts until WhisperM8 or the desktop app restarts.")
                .padding(.vertical, 10)
                .padding(.horizontal, 2)

            ForEach(allowed) { sender in
                SettingsStatusRow(
                    title: sender.label, subtitle: Self.subtitle(sender.folder, sender.sessionID),
                    tone: .ok, detail: String(localized: "Allowed")
                ) {
                    Button("Revoke") { revoke(sender) }
                        .buttonStyle(SettingsButtonStyle.standard)
                }
            }
            ForEach(candidates, id: \.sessionID) { record in
                SettingsStatusRow(
                    title: record.name ?? DesktopChatSender.displayName(from: nil),
                    subtitle: Self.subtitle(record.cwd, record.sessionID),
                    tone: .off, detail: String(localized: "Appears as “extern”")
                ) {
                    Button("Allow…") { Task { await allow(record) } }
                        .buttonStyle(SettingsButtonStyle.primary)
                        .disabled(isConfirming)
                }
            }
            if allowed.isEmpty, running?.isEmpty == true {
                SettingsHelpText("No chat is running in the Claude desktop app right now.")
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
            }
            if confirmationUnavailable {
                SettingsHelpText("This Mac cannot confirm you right now. Touch ID or a login password is required.", tone: .error)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
            }
        }
        .task { await reload() }
        // Oft startet der User den Desktop-Chat erst jetzt und kommt dann zurück.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    private static func subtitle(_ folder: String?, _ sessionID: String) -> String {
        let project = folder.map { URL(fileURLWithPath: $0).lastPathComponent }
        return [project, String(sessionID.prefix(8))].compactMap { $0 }.joined(separator: " · ")
    }

    private func reload() async {
        allowed = dependencies.allowed()
        running = await dependencies.running()
    }

    private func allow(_ record: ClaudeSessionRecord) async {
        isConfirming = true
        defer { isConfirming = false }
        confirmationUnavailable = await dependencies.allow(record) == .unavailable
        allowed = dependencies.allowed()
    }

    private func revoke(_ sender: DesktopChatSender) {
        dependencies.revoke(sender.sessionID)
        allowed = dependencies.allowed()
    }
}
