import Foundation

/// Faktensammlung und Move-Aufbau fuer den Konto-Umzug — geteilt von der
/// Oberflaeche (`AgentChatsView+AccountMove`) und dem Control-Server
/// (`whisperm8 chats move-account`). Beide Wege muessen dieselben Fakten an
/// den `AccountMovePlanner` geben, sonst entschieden GUI und CLI fuer
/// denselben Chat verschieden.
///
/// Prüft Zielkonflikte und fremde Schreiber. Nur eigene Prozesse dürfen
/// als Kandidaten für einen geplanten Neustart gelten.
enum AccountMoveFacts {
    /// Pfad, unter dem Claude das Transcript ablegt: Subagent-Jobs arbeiten
    /// ggf. in einem eigenen cwd (Worktree), alle anderen im Projektpfad.
    static func cwd(for session: AgentChatSession, projects: [AgentProject]) -> String? {
        session.subagentCwd ?? projects.first(where: { $0.id == session.projectID })?.path
    }

    /// Die Seitenleiste zeigt manuelle Chats und angepinnte Zeilen. Offene
    /// Tabs sind ebenfalls sichtbar. Ein bloßer Indexfund ist kein zweiter Tab.
    /// Beim Neustart eines Tabs stehen Vorgänger und neuer Prozess kurz
    /// nebeneinander in der Registry. Der auslaufende zählt nicht als zweiter,
    /// ob er noch schreibt, prüft `hasWriter` je Chat.
    static func sharing(in sessions: [AgentChatSession], records: [ClaudeSessionRecord],
                        visibleIDs: Set<UUID> = [], processesOnly: Bool = false,
                        isEnding: (Int32) -> Bool = { _ in false }) -> [UUID: String] {
        var firstPID: [String: Int32] = [:]
        var multiple = Set<String>()
        for record in records where !isEnding(record.pid) {
            let key = record.sessionID.lowercased()
            if let pid = firstPID.updateValue(record.pid, forKey: key), pid != record.pid { multiple.insert(key) }
        }
        var first: [String: AgentChatSession] = [:]
        var blocked: [UUID: String] = [:]
        func reason(_ peer: AgentChatSession) -> String {
            let name = peer.title.isEmpty ? String(peer.id.uuidString.prefix(8)) : peer.title
            return String(localized: "Also open in chat “\(name)”. Switch conversations there before moving this chat.")
        }
        for session in sessions where session.provider == .claude && session.effectiveKind == .chat {
            guard let key = session.externalSessionID?.lowercased(), !key.isEmpty else { continue }
            if multiple.contains(key) { blocked[session.id] = AccountMovePlanner.SkipReason.sharedConversation.label }
            guard !processesOnly, session.status != .archived, session.archivedAt == nil,
                  session.isManuallyCreated || session.status == .running || visibleIDs.contains(session.id) else { continue }
            if let peer = first[key], peer.id != session.id {
                blocked[session.id] = reason(peer)
                blocked[peer.id] = reason(session)
            } else { first[key] = session }
        }
        return blocked
    }

    @MainActor static func sharedConversations(in sessions: [AgentChatSession], processesOnly: Bool = false) -> [UUID: String] {
        var visible = Set<UUID>()
        if AppInstance.isAppBundleProcess {
            let state = AgentWindowStore.shared.state
            visible.formUnion(AgentTerminalRegistry.shared.activeSessionIDs)
            visible.formUnion(state.pinnedSessionIDs)
            for window in state.windows { visible.formUnion(window.openTabIDs) }
        }
        return sharing(in: sessions, records: Array(ClaudeRegistryStatusSource.shared.recordsByPID.values), visibleIDs: visible,
                       processesOnly: processesOnly, isEnding: { ProcessTerminationLedger.shared.isBeingTerminated(pid: $0) })
    }

    /// Das Ergebnis ist ein Snapshot: die Kollisionspruefung wird beim
    /// tatsaechlichen Move erneut gemacht, weil zwischen Vorschau und
    /// Ausfuehrung Zeit vergeht.
    @MainActor static func candidates(
        for sessions: [AgentChatSession],
        projects: [AgentProject],
        target: String?,
        profiles: ClaudeAccountProfiles = ClaudeAccountProfiles(),
        writers: AccountMoveWriters.Snapshot = .init(),
        shared: [UUID: String] = [:],
        isRunning: (UUID) -> Bool
    ) -> [AccountMovePlanner.Candidate] {
        sessions.map { session in
            let conflict: Bool = {
                guard let externalID = session.externalSessionID, !externalID.isEmpty,
                      let cwd = cwd(for: session, projects: projects) else { return false }
                return profiles.transcriptConflictExists(
                    externalSessionID: externalID, cwd: cwd, toProfile: target,
                    origin: .profile(session.claudeProfileName)
                )
            }()
            let block = writers.previewBlock(session)
            return AccountMovePlanner.Candidate(
                sessionID: session.id,
                title: session.title,
                currentProfile: session.claudeProfileName,
                provider: session.provider,
                kind: session.effectiveKind,
                isRunning: isRunning(session.id),
                hasTargetConflict: conflict,
                externalWriter: block == .externalWriter || liveWriter(session.id, session.externalSessionID, excludingOwnProcess: true),
                backgroundWriter: block == .backgroundWriter,
                scheduleUnavailable: block == .scheduleUnavailable,
                sharingReason: shared[session.id]
            )
        }
    }

    /// Externe Schreiber sind nie über „Anhalten und fortsetzen“ steuerbar.
    /// Nur in der Vorschau darf das eigene, noch laufende Terminal dabei sein.
    @MainActor static func liveWriter(_ id: UUID, _ external: String?, excludingOwnProcess: Bool = false) -> Bool {
        guard AppInstance.isAppBundleProcess else { return false }
        let controller = AgentTerminalRegistry.shared.controller(for: id)
        if !excludingOwnProcess && controller?.isRunning == true { return true }
        guard let external, !external.isEmpty else { return false }
        return hasWriter(id, external: external, ownPID: controller?.isRunning == true ? controller?.processID : nil,
                         records: ClaudeRegistryStatusSource.shared.records(forExternalSessionID: external),
                         scheduled: ScheduledTasksOverviewModel.shared.activeRunTasksBySession[external.lowercased()] != nil,
                         ledger: .shared)
    }

    static func hasWriter(_ id: UUID, external: String, ownPID: pid_t?, records: [ClaudeSessionRecord],
                          scheduled: Bool, ledger: ProcessTerminationLedger) -> Bool {
        scheduled || records.contains { record in
            guard record.sessionID.caseInsensitiveCompare(external) == .orderedSame else { return false }
            // Ein Attach-Terminal ist nicht der im Hintergrund weiterschreibende Worker.
            return record.isBackground || (record.pid != ownPID && !ledger.isOwnPredecessor(pid: record.pid, of: id))
        }
    }

    /// Auch ohne geöffnete Zeitplanansicht kann ein Lauf bereits gestartet sein.
    /// Wie im Planer zählt der letzte gestartete Lauf, nicht ein übersprungener Termin.
    static func runningTasks(in store: ScheduledTaskStore, now: Date = Date()) throws -> Set<String> {
        var sessions = Set<String>()
        for task in try store.load().tasks {
            guard let run = store.latestStartedRun(for: task.id), let id = run.record.sessionID,
                  run.exit == nil, ScheduledTaskRunEvaluator.outcome(of: run, now: now,
                    isProcessAlive: { ScheduledTaskRunEvaluator.isProcessAlive(pid: $0, startedAt: $1) }).isActive
            else { continue }
            sessions.insert(id.uuidString.lowercased())
        }
        return sessions
    }

    /// Baut aus den umziehbaren Kandidaten eines Plans die ausfuehrungs-
    /// fertigen Bewegungen. Kandidaten ohne auffindbare Session oder ohne
    /// Projektpfad landen in `unresolved` — die Oberflaeche liess sie frueher
    /// wortlos fallen, die CLI meldet sie als Fehler.
    static func moves(
        for plan: AccountMovePlanner.Plan,
        sessions: [AgentChatSession],
        projects: [AgentProject]
    ) -> (moves: [AccountMoveService.Move], unresolved: [AccountMovePlanner.Candidate]) {
        let sessionsByID = Dictionary(
            sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var moves: [AccountMoveService.Move] = []
        var unresolved: [AccountMovePlanner.Candidate] = []
        for candidate in plan.movable {
            guard let session = sessionsByID[candidate.sessionID],
                  let cwd = cwd(for: session, projects: projects) else {
                unresolved.append(candidate)
                continue
            }
            moves.append(AccountMoveService.Move(
                sessionID: session.id,
                title: session.title,
                externalSessionID: session.externalSessionID,
                cwd: cwd,
                fromProfile: session.claudeProfileName,
                toProfile: plan.targetProfile
            ))
        }
        return (moves, unresolved)
    }
}
