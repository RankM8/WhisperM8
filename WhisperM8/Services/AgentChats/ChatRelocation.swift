import Foundation
import Observation

/// Der Stempel für ChatGPT ist unabhängig vom Ablageort des Claude-Verlaufs.
/// Die Auswahl bezieht sich auf Chat-IDs, nie auf dargestellte Seitenleistenzeilen.
enum ChatRelocation {
    enum Mode: String, Codable { case claude, gptNext, gptRestart }
    struct Destination: Codable, Hashable {
        var mode: Mode
        var name: String
        var profile: String? { name == "main" ? nil : name }
    }

    struct Source: Codable, Equatable, Identifiable {
        var id: UUID
        var projectID: UUID
        var cwd: String
        var externalID: String?
        var claude: String
        var gpt: String

        init(_ session: AgentChatSession, project: AgentProject?) {
            id = session.id
            projectID = session.projectID
            cwd = session.subagentCwd ?? project?.path ?? ""
            externalID = session.externalSessionID
            claude = AccountMovePlanner.normalize(session.claudeProfileName) ?? "main"
            gpt = AccountMovePlanner.normalize(session.gptProfileName) ?? "main"
        }

        func account(_ mode: Mode) -> String { mode == .claude ? claude : gpt }
    }

    /// Auch nach einer App-Übergabe darf nur derselbe Prozess angehalten werden.
    struct Approval: Codable, Equatable {
        var source: Source
        var destination: Destination
        var pid: pid_t
        var title: String? = nil
        var runningGPT: String? = nil
    }

    struct Item: Identifiable, Equatable {
        var source: Source
        var title: String
        var project: String
        var spaces: [UUID: String]
        var active: Bool
        var running: Bool
        var runningGPT: String? = nil
        var parentID: UUID? = nil

        func account(_ mode: Mode) -> String? {
            if mode != .claude && running { return runningGPT }
            return source.account(mode)
        }

        func alreadyAssigned(to target: Destination) -> Bool {
            if target.mode == .gptRestart && running {
                return runningGPT == target.name && source.gpt == target.name
            }
            return source.account(target.mode) == target.name
        }

        var id: UUID { source.id }
    }

    struct Filter {
        var includeClosed = false
        var account: String?
        var project: UUID?
        var space: UUID?
        var query = ""

        func matches(_ item: Item, mode: Mode) -> Bool {
            if !includeClosed && !item.active { return false }
            if let account, item.account(mode) != account { return false }
            if let project, item.source.projectID != project && item.parentID != project { return false }
            if let space, item.spaces[space] == nil { return false }
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || ([item.title, item.project, item.account(mode) ?? "", item.source.account(mode)] + Array(item.spaces.values))
                .contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }

    struct Inventory: Identifiable {
        let id = UUID()
        var items: [Item]
        var claude: [String]
        var gpt: [String]
        let projects: [UUID: String]
        let workspaces: [UUID: String]
        let claudeSources: [String]
        let gptSources: [String]

        init(workspace: AgentWorkspace, running: Set<UUID>, tabs: Set<UUID>, pins: Set<UUID>,
             spaces: [AgentGridWorkspace], claude: [String], gpt: [String], runningGPT: [UUID: String] = [:]) {
            self.claude = claude
            self.gpt = gpt
            var active = running.union(tabs).union(pins)
            let children = AgentSidebarModelBuilder.subagentChildren(workspaceSessions: workspace.sessions)
            for (id, jobs) in children.byParentLocalID where jobs.contains(where: { active.contains($0.id) }) {
                active.insert(id)
            }
            let parents = AgentProjectDisplay.parentByProjectID(projects: workspace.projects)
            let projects = Dictionary(workspace.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var memberships: [UUID: [UUID: String]] = [:]
            for space in spaces {
                for id in space.slots.compactMap({ $0 }) { memberships[id, default: [:]][space.id] = space.name }
            }
            var seen = Set<UUID>()
            let rows: [Item] = workspace.sessions.compactMap { chat in
                guard eligible(chat), seen.insert(chat.id).inserted else { return nil }
                let project = projects[chat.projectID]
                return Item(source: Source(chat, project: project), title: chat.title,
                            project: project?.name ?? String(localized: "Unknown project"),
                            spaces: memberships[chat.id] ?? [:], active: active.contains(chat.id),
                            running: running.contains(chat.id), runningGPT: runningGPT[chat.id], parentID: parents[chat.projectID])
            }
            items = rows
            let projectIDs = Set(rows.map(\.source.projectID)).union(rows.compactMap(\.parentID))
            self.projects = projects.filter { projectIDs.contains($0.key) }.mapValues(\.name)
            workspaces = Dictionary(spaces.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            claudeSources = Set(rows.map(\.source.claude)).sorted()
            gptSources = Set(rows.compactMap { $0.account(.gptNext) }).sorted()
        }

        @MainActor static func current() -> Self {
            let windows = AgentWindowStore.shared
            let profiles = AccountProfileStore.shared
            let prefs = AppPreferences.shared
            let running = AgentTerminalRegistry.shared.activeSessionIDs
            let launched = Dictionary(uniqueKeysWithValues: running.compactMap { id in
                ChatRelocation.runningGPT(id).map { (id, $0) }
            })
            return Self(workspace: AgentWorkspaceUIModel.shared.workspace,
                        running: running,
                        tabs: windows.allWindowOpenTabIDs, pins: Set(windows.pinnedSessionIDs),
                        spaces: windows.gridWorkspaces, claude: profiles.claudeProfiles.filter(\.isLoggedIn).map(\.name),
                        gpt: prefs.claudeGPTBackendEnabled && prefs.isGPTAccountProfilesEnabled
                            ? profiles.gptProfiles.filter(\.isLoggedIn).map(\.name) : [], runningGPT: launched)
        }
    }

    static func eligible(_ session: AgentChatSession) -> Bool {
        session.provider == .claude && session.effectiveKind == .chat && session.status != .archived && session.archivedAt == nil
    }

    enum Action: Equatable {
        case move, next, restart(pid_t), wait(AccountSwitchPlanner.WaitReason, pid_t), blocked(String)
        var allowed: Bool { if case .blocked = self { return false }; return true }
        var label: String {
            switch self {
            case .move: return String(localized: "Move now")
            case .next: return String(localized: "Next launch")
            case .restart: return String(localized: "Restart now")
            case .wait: return String(localized: "Scheduled")
            case .blocked: return String(localized: "Blocked")
            }
        }
        var reason: String? {
            switch self {
            case .wait(let reason, _): return reason.label
            case .blocked(let reason): return reason
            case .move: return String(localized: "No running process")
            case .restart: return String(localized: "Idle, no draft or pending tasks")
            case .next: return String(localized: "Without a restart")
            }
        }
    }

    struct Line: Equatable, Identifiable {
        let item: Item
        var action: Action
        var id: UUID { item.id }
    }

    struct Preview: Equatable {
        let target: Destination
        var lines: [Line]
        var proofs: [UUID: RecoveryProof] = [:]
        var allowed: [Line] { lines.filter { $0.action.allowed } }
        var blockedCount: Int { lines.count - allowed.count }
    }

    @Observable final class Result {
        var moved = Set<UUID>()
        var scheduled = Set<UUID>()
        var failures: [UUID: String] = [:]
        var recovered = Set<UUID>()

        // Ein fehlgeschlagener Neustart ändert die Profilzuordnung nicht zurück.
        var resumeFailureCount: Int { failures.keys.filter { moved.contains($0) }.count }
        var errorCount: Int { failures.count - resumeFailureCount }

        func finish(_ id: UUID, moved didMove: Bool, failure: String?, recovered didRecover: Bool = false) {
            scheduled.remove(id)
            if didMove { moved.insert(id) }
            if didRecover { recovered.insert(id) }
            failures[id] = failure
        }
    }

    /// Nur Ziel und Chat merken, nie eine alte Freigabe erneut verwenden.
    struct Expiration: Equatable {
        let sessionID: UUID
        let destination: Destination
        let fromBulkMove: Bool
        let reason: AccountSwitchPlanner.WaitReason

        var explanation: String {
            switch reason {
            case .turnRunning: return String(localized: "The chat was not confirmed idle.")
            case .awaitingInput: return String(localized: "A question or approval was still open.")
            case .unsentInput: return String(localized: "The input field was not clearly empty.")
            case .backgroundTasks: return String(localized: "Background tasks were still running.")
            }
        }

        var message: String {
            String(localized: "Account switch expired after 30 minutes.") + " " + explanation
        }
    }

    struct Notice: Identifiable {
        let id = UUID()
        var title: String
        var target: String
        var failure: String?
        var expiration: Expiration? = nil

        /// Ein gesperrter Versuch lässt sich ebenso wiederholen, ist aber nicht abgelaufen.
        var hasExpired: Bool { expiration.map { $0.message == failure } ?? false }
    }

    @Observable final class History {
        var notices: [Notice] = []

        /// Erst ein gelungener Wechsel an dasselbe Ziel erledigt den Hinweis.
        /// Titel sind nicht eindeutig, und ein Chat kann beide Kontoarten wechseln.
        func resolveClaudeMoves(_ moved: [AccountMoveJournal.Entry]) {
            guard !notices.isEmpty else { return }
            for (name, entries) in Dictionary(grouping: moved, by: { $0.toProfile ?? "main" }) {
                resolveExpirations(for: Set(entries.map(\.sessionID)), to: .init(mode: .claude, name: name))
            }
        }

        func resolveExpirations(for ids: Set<UUID>, to destination: Destination) {
            guard !ids.isEmpty, !notices.isEmpty else { return }
            notices.removeAll { notice in
                guard let expired = notice.expiration else { return false }
                return ids.contains(expired.sessionID) && expired.destination == destination
            }
        }
    }

    // Nur den Profilnamen aus dem eingefrorenen Startbefehl übernehmen. Ohne
    // eindeutigen Profil-Header ist das laufende Konto nicht bekannt.
    static func startedGPT(_ command: AgentLaunchCommand) -> String? {
        guard let headers = command.environmentOverrides[AgentCommandBuilder.customHeadersEnvironmentKey] else { return nil }
        let prefix = ClaudeGPTMixRouter.profileHeaderName + ":"
        let matches = headers.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(prefix) }
        guard matches.count == 1 else { return nil }
        let name = matches[0].dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return name == GPTAccountProfiles.mainProfileName || GPTAccountProfiles.isValidProfileName(name) ? name : nil
    }

    @MainActor static func runningGPT(_ id: UUID) -> String? {
        guard let command = AgentTerminalRegistry.shared.controller(for: id)?.command else { return nil }
        return startedGPT(command)
    }

    /// Nur für die kurze Zeit zwischen Stopp und Wiederaufnahme. Keine Ablage
    /// im Manifest. Der Verlauf muss wirklich im ursprünglichen Profil liegen.
    struct RecoveryProof: Equatable {
        var claudeAccount: String
        var organization: String?
        var gptAccount: String?
        var gptMember: String?
        var fileNumber: UInt64
    }

    static func recoveryProofs(_ items: [Item]) async -> [UUID: RecoveryProof] {
        let profiles = ClaudeAccountProfiles()
        var claude: [String: ClaudeAccountProfile] = [:]
        var grants: [String: GPTAccountProfile] = [:]
        var trusted: [String: Set<String>] = [:]
        var proofs: [UUID: RecoveryProof] = [:]
        for item in items {
            let source = item.source, name = source.claude
            guard name == "main" || ClaudeAccountProfiles.isValidProfileName(name),
                  let external = source.externalID, UUID(uuidString: external) != nil,
                  source.cwd.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: source.cwd) else { continue }
            if claude[name] == nil {
                claude[name] = profiles.profile(named: name)
                trusted[name] = ClaudeAccountPreflight.trustedPaths(claudeJSON: profiles.claudeJSONURL(forProfile: name))
            }
            guard let profile = claude[name], let email = profile.emailAddress, !email.isEmpty,
                  ClaudeAccountPreflight.trustsProject(cwd: source.cwd, trustedPaths: trusted[name] ?? []),
                  let file = AgentTranscriptLocator.locateClaude(externalSessionID: external, cwd: source.cwd,
                    roots: [profile.configDir.appendingPathComponent("projects")], globFallback: false),
                  FileManager.default.isReadableFile(atPath: file.path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let number = attributes[.systemFileNumber] as? NSNumber else { continue }
            if let gpt = item.runningGPT {
                guard gpt == source.gpt else { continue }
                if grants[gpt] == nil { grants[gpt] = GPTAccountProfiles().profile(named: gpt) }
                guard grants[gpt]?.isLoggedIn == true else { continue }
            } else if AppPreferences.shared.claudeGPTBackendEnabled { continue }
            let grant = item.runningGPT.flatMap { grants[$0] }
            proofs[item.id] = RecoveryProof(claudeAccount: email, organization: profile.organizationName,
                gptAccount: grant?.accountID, gptMember: grant?.emailAddress, fileNumber: number.uint64Value)
        }
        return proofs
    }

    /// Nur lokale Metadaten, keine Anbieterabfragen. Bei GPT bleibt das Claude-Profil
    /// für die Ordnerfreigabe maßgeblich. Pro Profil nur einmal die Freigaben lesen.
    static func inspect(_ sources: [Source], _ target: Destination) async -> [UUID: String] {
        let profiles = ClaudeAccountProfiles()
        let loggedIn: Bool
        if target.mode == .claude {
            loggedIn = (target.profile == nil || ClaudeAccountProfiles.isValidProfileName(target.name))
                && profiles.profile(named: target.name).isLoggedIn
        } else {
            loggedIn = (target.profile == nil || GPTAccountProfiles.isValidProfileName(target.name))
                && GPTAccountProfiles().profile(named: target.name).isLoggedIn
        }
        var trusted: [String: Set<String>] = [:]
        var problems: [UUID: String] = [:]
        for source in sources {
            guard loggedIn else { problems[source.id] = AccountMovePlanner.SkipReason.targetNotLoggedIn.label; continue }
            let name = target.mode == .claude ? target.name : source.claude
            guard name == "main" || ClaudeAccountProfiles.isValidProfileName(name), source.cwd.hasPrefix("/") else {
                problems[source.id] = String(localized: "Unknown project folder"); continue
            }
            if trusted[name] == nil {
                trusted[name] = ClaudeAccountPreflight.trustedPaths(claudeJSON: profiles.claudeJSONURL(forProfile: name))
            }
            guard ClaudeAccountPreflight.trustsProject(cwd: source.cwd, trustedPaths: trusted[name] ?? []) else {
                problems[source.id] = String(localized: "Project folder not approved for this Claude profile"); continue
            }
            if target.mode == .claude, let external = source.externalID, !external.isEmpty,
               profiles.transcriptConflictExists(externalSessionID: external, cwd: source.cwd,
                                                 toProfile: target.profile, origin: .profile(AccountMovePlanner.normalize(source.claude))) {
                problems[source.id] = AccountMovePlanner.SkipReason.targetConflict.label
            }
        }
        return problems
    }
}
