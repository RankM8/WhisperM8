import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CLISkillsSettingsPage: View {
    @State private var installState: CLIInstallStatus.State = .missing(expectedPath: "~/.local/bin/whisperm8")

    var body: some View {
        SettingsPageContainer(
            title: "CLI & Skills",
            subtitle: "Command line access and installable agent skills."
        ) {
            // Skills zuerst: die installierbaren Karten sind die Hauptaktion
            // der Seite (User-Wunsch 2026-07-06), CLI-Details folgen darunter.
            agentSkillsSection
            statuslineSection
            commandLineSection
            MidTurnMessagesSection()
            DesktopChatSendersSection()
            transcriptionQuickstartSection
            codexSubagentsQuickstartSection
        }
        .onAppear { installState = CLIInstallStatus.current() }
    }

    private var commandLineSection: some View {
        SettingsSection("Command Line") {
            SettingsStatusRow(
                title: statusTitle,
                tone: statusTone,
                detail: statusDetail
            ) {
                if needsInstallAction {
                    Button("Create Link") {
                        CLISymlinkInstaller.installIfNeeded()
                        installState = CLIInstallStatus.current()
                    }
                    .buttonStyle(SettingsButtonStyle.primary)
                }
            }

            SettingsHelpText("Uses the same Keychain API key as the app.")
                .padding(.vertical, 10)
                .padding(.horizontal, 2)
        }
    }

    private var transcriptionQuickstartSection: some View {
        SettingsSection("Quickstart · Transcription") {
            SettingsCopyCommandRow(
                command: "whisperm8 transcribe aufnahme.m4a",
                caption: "Audio → Text (stdout)"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 transcribe video.mp4 -f srt -o video.srt",
                caption: "Video → subtitles (audio track is extracted automatically)"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 transcribe meeting.mp3 --mode clean -o meeting.txt",
                caption: "Transcript + post-processing through an output mode"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 transcribe workshop.mp4 --dry-run",
                caption: "Duration, chunks, and cost estimate only — no API calls"
            )

            SettingsHelpText("Formats: txt, json, srt, vtt · Providers: Groq (default) and OpenAI · long files are chunked automatically and merged again. All options: `whisperm8 --help`.")
                .padding(.vertical, 10)
                .padding(.horizontal, 2)
        }
    }

    private var codexSubagentsQuickstartSection: some View {
        SettingsSection("Quickstart · Codex Subagents") {
            SettingsHelpText("WhisperM8 is the supervisor for headless Codex agents; Codex does not have its own background system. Jobs run detached, can be continued across turns, appear live in Agent Chats, and can be taken over there as an interactive chat at any time.")
                .padding(.vertical, 10)
                .padding(.horizontal, 2)

            SettingsCopyCommandRow(
                command: "whisperm8 agent run --wait --json \"Review the diff from HEAD~3 for regressions.\"",
                caption: "Synchronous job — blocks until the report (JSON on stdout)"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 agent run --worktree \"Implement X, test it, and commit when green.\"",
                caption: "Detached job in an isolated Git worktree (branch subagent/<id>)"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 agent send <id> --wait \"Please cover the edge cases too.\"",
                caption: "Follow-up turn — the session keeps its context (codex exec resume)"
            )
            SettingsCopyCommandRow(
                command: "whisperm8 agent list",
                caption: "All jobs with state · status/logs/stop/rm for details and management"
            )

            SettingsHelpText("Sandbox: workspace-write (default, commits yes / pushes no) or read-only. Exit codes: 0 done · 2 failed · 3 conflict · 4 environment. All options: `whisperm8 agent help`.")
                .padding(.vertical, 10)
                .padding(.horizontal, 2)
        }
    }

    private var agentSkillsSection: some View {
        SettingsSection("Agent Skills") {
            VStack(alignment: .leading, spacing: 12) {
                if AppPreferences.shared.isClaudePluginEnabled {
                    // Seit dem Plugin `whisperm8` (08.10.2026) bringt die App die
                    // Skills selbst in jede Session; „Install“ legte nur noch eine
                    // zweite, doppelt geladene Kopie an.
                    SettingsHelpText("Claude Code sessions started by WhisperM8 get all of these skills automatically through the whisperm8 plugin (as /whisperm8:<skill>, in every account profile). Nothing to install. Save, Copy, and View remain for other tools.")
                }

                CLISkillSettingsCard(
                    title: "Transcription Skill",
                    definition: .transcription,
                    summary: "Teaches AI assistants what the transcription CLI can do and how to call it correctly, for example transcribing a meeting video and summarizing it."
                )

                CLISkillSettingsCard(
                    title: "GPT & Codex Subagent Skill",
                    definition: .codexAgent,
                    summary: "Routes GPT subagent requests: native `gpt` agent type by default (WhisperM8 GPT backend), plus the full Codex CLI path — commands, flags, exit codes, image generation, and workflows."
                )

                CLISkillSettingsCard(
                    title: "Agent Chats Skill",
                    definition: .chats,
                    summary: "Lets any chat see and manage all your agent sessions via `whisperm8 chats` — overview, read transcripts, send prompts, wait for events, interrupt, rename/archive. Includes the supervisor loop and safety rules (send confirmation, one-hop)."
                )

                CLISkillSettingsCard(
                    title: "Jarvis Supervisor Skill",
                    definition: .jarvis,
                    summary: "Permanent supervisor mode over all agent sessions: naming, status reports, Active workspace, delegation, and verification. Turns on the Jarvis board above the prompt. Loads the Agent Chats Skill for the CLI mechanics."
                )

                CLISkillSettingsCard(
                    title: "GPT Coworker Skill",
                    definition: .gptCoworker,
                    summary: "Enables a session-wide delegation mode that proactively assigns well-defined implementation, planning, and review tasks to GPT subagents. Works together with the GPT & Codex Subagent Skill."
                )

                CLISkillSettingsCard(
                    title: "GPT Workflow Skill",
                    definition: .gptWorkflow,
                    summary: "Orchestrates GPT-only multi-agent code and documentation reviews through native workflows. Includes reusable templates for finding, adversarial verification, and documentation updates."
                )
            }
            .padding(.vertical, 10)
        }
    }

    private var statuslineSection: some View {
        SettingsSection("Statusline") {
            StatuslineSettingsCard()
                .padding(.vertical, 10)
        }
    }

    private var statusTitle: String {
        switch installState {
        case .linked:
            return "whisperm8 is installed"
        case .linkedElsewhere:
            return "Link points to another app copy"
        case .missing:
            return "CLI link has not been created yet"
        }
    }

    private var statusDetail: String {
        switch installState {
        case .linked(let path):
            return path
        case .linkedElsewhere(let path, let destination):
            return "\(path) → \(destination)"
        case .missing(let expectedPath):
            return expectedPath
        }
    }

    private var statusTone: SettingsStatusTone {
        switch installState {
        case .linked:
            return .ok
        case .linkedElsewhere:
            return .warn
        case .missing:
            return .off
        }
    }

    private var needsInstallAction: Bool {
        if case .linked = installState { return false }
        return true
    }
}

/// Was eine Skill-Karte von außen liest; im Snapshot (UISnapshotGallery)
/// fest vorgegeben, damit nichts Echtes aus `~/.claude/skills` einfließt.
struct CLISkillCardDependencies {
    var pluginEnabled: () -> Bool
    var installState: (CLISkillExporter.SkillDefinition) -> CLISkillExporter.InstallState

    static let live = CLISkillCardDependencies(
        pluginEnabled: { AppPreferences.shared.isClaudePluginEnabled },
        installState: { CLISkillExporter(definition: $0).installState() }
    )
}

struct CLISkillSettingsCard: View {
    let title: String
    let definition: CLISkillExporter.SkillDefinition
    let summary: String
    private let dependencies: CLISkillCardDependencies

    @State private var installState: CLISkillExporter.InstallState
    @State private var markdown = ""
    @State private var feedback: SettingsFeedbackState
    @State private var feedbackMessage: String?
    @State private var errorMessage: String?
    @State private var isPreviewPresented = false
    @State private var isReplaceConfirmPresented = false
    @State private var isTerminalInstallConfirmPresented = false
    @State private var pluginEnabled: Bool

    @MainActor
    init(
        title: String,
        definition: CLISkillExporter.SkillDefinition,
        summary: String,
        dependencies: CLISkillCardDependencies = .live
    ) {
        self.title = title
        self.definition = definition
        self.summary = summary
        self.dependencies = dependencies
        self._installState = State(initialValue: dependencies.installState(definition))
        self._pluginEnabled = State(initialValue: dependencies.pluginEnabled())
        self._feedback = State(initialValue: SettingsFeedbackState(duration: .milliseconds(2500)))
    }

    private var exporter: CLISkillExporter {
        CLISkillExporter(definition: definition)
    }

    private var hasAttachments: Bool {
        !definition.references.isEmpty || !definition.assets.isEmpty
    }

    private var mode: ClaudePluginSkillCardMode {
        .resolve(pluginEnabled: pluginEnabled, installState: installState)
    }

    private var locationText: String {
        switch mode {
        case .legacy:
            return hasAttachments
                ? "Claude Code reads from ~/.claude/skills; Save exports the complete skill folder including its supporting files."
                : "Claude Code reads from ~/.claude/skills; other tools need the file copied manually."
        case .viaPlugin:
            return String(localized: "Comes with the plugin as /whisperm8:\(definition.name). Install a loose copy only if you also run Claude outside the app (terminal).")
        case .duplicate:
            return "Also installed as a loose copy in ~/.claude/skills — sessions started by WhisperM8 load this skill twice (plugin + copy). Keep the copy only for Claude outside the app."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(settingsLocalized: title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)

                Text("Skill · \(definition.name)")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.textSecondary)

                SettingsHelpText(summary)

                SettingsHelpText(locationText)

                if mode == .legacy, let stateDetail {
                    SettingsHelpText(stateDetail)
                }
            }

            HStack(spacing: 8) {
                switch mode {
                case .legacy:
                    Button {
                        if requiresReplaceConfirmation {
                            isReplaceConfirmPresented = true
                        } else {
                            install()
                        }
                    } label: {
                        Text(settingsLocalized: installButtonTitle)
                    }
                    .buttonStyle(SettingsButtonStyle.primary)
                    .disabled(installState == .current)
                case .viaPlugin:
                    Button("Install for Terminal…") {
                        isTerminalInstallConfirmPresented = true
                    }
                    .buttonStyle(SettingsButtonStyle.standard)
                case .duplicate:
                    Button("Remove Loose Copy") {
                        removeLooseCopy()
                    }
                    .buttonStyle(SettingsButtonStyle.primary)
                    .help("Moves the copy to ~/.claude/skills/.whisperm8-backup/ — nothing is deleted.")
                }

                Button("Save…") {
                    saveToDisk()
                }
                .buttonStyle(SettingsButtonStyle.standard)

                Button("Copy") {
                    copyToPasteboard()
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(markdown.isEmpty || hasAttachments)
                .help(hasAttachments ? String(localized: "Use Save to export the complete skill folder.") : String(localized: "Copy SKILL.md"))

                Button("View") {
                    isPreviewPresented = true
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(markdown.isEmpty)

                if let feedbackMessage, feedback.isActive {
                    Text(settingsLocalized: feedbackMessage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppTheme.statusWorking)
                        .transition(.opacity)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.border, lineWidth: 1)
        }
        .onAppear(perform: refresh)
        .sheet(isPresented: $isPreviewPresented) {
            CLISkillPreviewSheet(
                title: String(localized: "Skill · \(definition.name)"),
                markdown: markdown.isEmpty ? String(localized: "Skill resource not found.") : markdown
            )
        }
        .confirmationDialog(
            "Replace installed skill?",
            isPresented: $isReplaceConfirmPresented
        ) {
            Button("Replace Skill", role: .destructive) { install(force: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(settingsLocalized: replaceConfirmationMessage)
        }
        .confirmationDialog(
            "Install a loose copy for the terminal?",
            isPresented: $isTerminalInstallConfirmPresented
        ) {
            Button("Install Anyway") { install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only Claude sessions outside WhisperM8 need this. Sessions started by the app already get the skill from the plugin and would then load it twice.")
        }
        .alert("Error", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(settingsLocalized: errorMessage ?? "")
        }
    }

    private var installButtonTitle: String {
        switch installState {
        case .notInstalled:
            return "Install"
        case .current:
            return "Installed"
        case .modifiedLocally, .repoSynced, .unknownDrift:
            return "Replace…"
        }
    }

    /// Zustände, in denen ein Install lokale Änderungen bzw. einen neueren
    /// Repo-Stand überschreiben würde — nie ohne Rückfrage.
    private var requiresReplaceConfirmation: Bool {
        switch installState {
        case .modifiedLocally, .repoSynced, .unknownDrift:
            return true
        case .notInstalled, .current:
            return false
        }
    }

    private var stateDetail: String? {
        switch installState {
        case .notInstalled, .current:
            return nil
        case .modifiedLocally:
            return "The installed skill was modified locally since the last managed install. Replacing overwrites those changes."
        case .repoSynced:
            return "Synced from the repository via `make skills` — the installed version is at least as new as this app's bundled copy."
        case .unknownDrift:
            return "The installed skill differs from this app's version, and no install record exists — it may be locally modified. Replacing overwrites it."
        }
    }

    private var replaceConfirmationMessage: String {
        switch installState {
        case .modifiedLocally:
            return "The installed skill contains local changes that are not part of this app. Replacing overwrites them with the bundled version."
        case .repoSynced:
            return "The installed skill was synced from the repository and may be newer than this app's bundled version. Replace it anyway?"
        default:
            return "The installed skill differs from this app's version and the direction is unknown. Replacing overwrites it with the bundled version."
        }
    }

    private func removeLooseCopy() {
        do {
            try ClaudePluginSkillMigration().moveToBackup(definition)
            refresh()
            showFeedback("Moved to backup")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refresh() {
        pluginEnabled = dependencies.pluginEnabled()
        installState = dependencies.installState(definition)
        if markdown.isEmpty {
            markdown = (try? exporter.skillMarkdown()) ?? ""
        }
    }

    private func install(force: Bool = false) {
        do {
            try exporter.installForClaudeCode(force: force)
            refresh()
            showFeedback("Installed")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveToDisk() {
        guard !markdown.isEmpty else {
            errorMessage = CLISkillExporter.SkillError.resourceMissing(definition.resourceName).localizedDescription
            return
        }
        if hasAttachments {
            saveCompleteSkillFolder()
            return
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SKILL.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.title = String(localized: "Save Skill File")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            showFeedback("Saved")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveCompleteSkillFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Export")
        panel.title = String(localized: "Choose Parent Folder")
        guard panel.runModal() == .OK, let parent = panel.url else { return }

        do {
            try exporter.exportSkillDirectory(
                to: parent.appendingPathComponent(definition.name, isDirectory: true)
            )
            showFeedback("Folder saved")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        showFeedback("Copied")
    }

    private func showFeedback(_ text: String) {
        feedbackMessage = text
        withAnimation { feedback.trigger() }
    }
}

private struct StatuslineSettingsCard: View {
    @State private var status: StatuslineInstaller.Status = .missing
    @State private var wiredCount = 0
    @State private var totalConfigs = 0
    @State private var foreignSettings = 0
    @State private var script = ""
    @State private var feedback: SettingsFeedbackState
    @State private var feedbackMessage: String?
    @State private var errorMessage: String?
    @State private var isPreviewPresented = false
    @State private var isReplaceConfirmPresented = false
    @State private var isManagedReplaceConfirmPresented = false
    @State private var isForeignSettingsConfirmPresented = false

    @MainActor
    init() {
        self._feedback = State(initialValue: SettingsFeedbackState(duration: .milliseconds(2500)))
    }

    private var installer: StatuslineInstaller { StatuslineInstaller() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("WhisperM8 Statusline")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)

                Text("~/.claude/\(StatuslineInstaller.scriptFileName) · ~/.claude/\(StatuslineInstaller.subagentScriptFileName)")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.textSecondary)

                SettingsHelpText("Claude Code status line: repo/branch, context usage with exact token count (incl. GPT sessions via the 272k window), model, effort, account usage limits, active subagents (Claude & GPT), and the active account profile. Native subagent rows also show the model actually used for each task.")

                SettingsHelpText(wiringSummary)

                if status == .foreign {
                    SettingsHelpText("A custom status line script exists at one of the two target paths. Installing replaces both managed scripts — save copies first if you want to keep them.")
                } else if let stateDetail {
                    SettingsHelpText(stateDetail)
                }
            }

            HStack(spacing: 8) {
                Button {
                    if status == .foreign {
                        isReplaceConfirmPresented = true
                    } else if status == .modifiedLocally || status == .repoSynced {
                        isManagedReplaceConfirmPresented = true
                    } else if foreignSettings > 0, wiredCount < totalConfigs {
                        isForeignSettingsConfirmPresented = true
                    } else {
                        install()
                    }
                } label: {
                    Text(settingsLocalized: installButtonTitle)
                }
                .buttonStyle(SettingsButtonStyle.primary)
                .disabled(status == .current && wiredCount == totalConfigs)

                Button("View") {
                    isPreviewPresented = true
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(script.isEmpty)

                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(script, forType: .string)
                    showFeedback("Copied")
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(script.isEmpty)

                if let feedbackMessage, feedback.isActive {
                    Text(settingsLocalized: feedbackMessage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppTheme.statusWorking)
                        .transition(.opacity)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.border, lineWidth: 1)
        }
        .onAppear(perform: refresh)
        .sheet(isPresented: $isPreviewPresented) {
            CLISkillPreviewSheet(
                title: String(localized: "Statusline · \(StatuslineInstaller.scriptFileName)"),
                markdown: script.isEmpty ? String(localized: "Statusline resource not found.") : script
            )
        }
        .confirmationDialog(
            "Replace existing status line script?",
            isPresented: $isReplaceConfirmPresented
        ) {
            Button("Replace Script", role: .destructive) { install(replaceScript: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("One or both scripts at the two target paths were not installed by WhisperM8 and will be overwritten. Custom status line entries in settings.json are NOT touched by this.")
        }
        .confirmationDialog(
            "Replace managed status line script?",
            isPresented: $isManagedReplaceConfirmPresented
        ) {
            Button("Replace Script", role: .destructive) { install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(settingsLocalized: managedReplaceConfirmationMessage)
        }
        .confirmationDialog(
            "Replace custom status line entries?",
            isPresented: $isForeignSettingsConfirmPresented
        ) {
            Button("Replace Entries", role: .destructive) { install(replaceSettings: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(foreignSettings) config(s) contain a different status line command. Replacing switches both entries to the WhisperM8 status lines.")
        }
        .alert("Error", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(settingsLocalized: errorMessage ?? "")
        }
    }

    private var installButtonTitle: String {
        switch status {
        case .current:
            if wiredCount == totalConfigs { return "Installed" }
            return foreignSettings > 0 ? "Repair Settings…" : "Repair Settings"
        case .outdated:
            return "Update"
        case .modifiedLocally, .repoSynced:
            return "Replace…"
        case .foreign:
            return "Replace…"
        case .missing:
            return "Install"
        }
    }

    private var stateDetail: String? {
        switch status {
        case .modifiedLocally:
            return "The installed status line script was modified locally since the last managed install. Replacing overwrites those changes."
        case .repoSynced:
            return "Synced from the repository via `make skills` — the installed version is at least as new as this app's bundled copy."
        case .missing, .current, .outdated, .foreign:
            return nil
        }
    }

    private var managedReplaceConfirmationMessage: String {
        switch status {
        case .modifiedLocally:
            return "The installed status line script contains local changes. Replacing overwrites them with the bundled version."
        case .repoSynced:
            return "The installed status line script was synced from the repository and may be newer than this app's bundled version. Replace it anyway?"
        default:
            return "Replacing overwrites the installed status line script with the bundled version."
        }
    }

    private var wiringSummary: String {
        guard totalConfigs > 0 else { return "" }
        var text = String(localized: "Status line entries active in \(wiredCount) of \(totalConfigs) Claude configs (main + account profiles; symlinked profiles follow main automatically).")
        if foreignSettings > 0 {
            text += " " + String(localized: "\(foreignSettings) config(s) use a different status line command.")
        }
        return text
    }

    private func refresh() {
        status = installer.status()
        wiredCount = installer.wiredSettingsCount()
        totalConfigs = installer.settingsDirectories().count
        foreignSettings = installer.foreignSettingsCount()
        if script.isEmpty {
            script = (try? installer.bundledScript()) ?? ""
        }
    }

    private func install(replaceScript: Bool = false, replaceSettings: Bool = false) {
        do {
            try installer.install(
                replaceForeignScript: replaceScript,
                replaceForeignSettings: replaceSettings
            )
            refresh()
            showFeedback("Installed")
        } catch {
            refresh()
            errorMessage = error.localizedDescription
        }
    }

    private func showFeedback(_ text: String) {
        feedbackMessage = text
        withAnimation { feedback.trigger() }
    }
}

private struct CLISkillPreviewSheet: View {
    let title: String
    let markdown: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(settingsLocalized: title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)

                Spacer()

                Button("Close") {
                    dismiss()
                }
                .buttonStyle(SettingsButtonStyle.standard)
            }

            SettingsCodeBlock(text: markdown, minHeight: 420)
        }
        .padding(20)
        .frame(width: 720, height: 540)
        .background(AppTheme.background)
    }
}
