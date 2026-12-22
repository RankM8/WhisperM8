import Darwin
import Foundation

/// Führt einen Kontowechsel ohne Stoppen aus (Plan
/// `docs/plans/claude-account-switch-ohne-stopp.md`, Slice 2) und hält die
/// Vormerkungen der Chats, die erst nach ihrem Turn wechseln.
///
/// Ablauf je laufendem Chat — dieselbe Kette wie `chats move-account
/// --stop-and-resume`: graceful beenden (2× Ctrl+C, dann SIGTERM), aufs
/// nachweisliche Prozessende warten (erst dann schreibt er nicht mehr in die
/// alte Datei), frisch planen, umziehen (Journal → „Rückgängig" bleibt),
/// Neustart im Tab vormerken. `claude --resume` setzt im Zielkonto fort;
/// Claude zeigt dort selbst den Hinweis, dass früheres Thinking nicht
/// mitkommt (Prototyp P3).
///
/// Vormerkungen bleiben im Speicher. Nur bei einer Prozessübergabe werden sie
/// zusammen mit dem laufenden Chat übernommen.
@MainActor
final class AccountSwitchCoordinator {
    static let shared = AccountSwitchCoordinator()

    struct PendingSwitch: Equatable {
        var targetProfile: String?
        var targetName: String
        var reason: AccountSwitchPlanner.WaitReason
        var since: Date = Date()
        var approval: ChatRelocation.Approval? = nil
    }

    /// Länger wartet keine Vormerkung (Review 11.10.2026): ein Dev-Server im
    /// Hintergrund oder ein vergessener Entwurf hielte den Wechsel sonst ewig
    /// offen — und Stunden später würde der Chat überraschend neu gestartet.
    static let maxPendingAge: TimeInterval = 30 * 60

    /// Alles, was die Kette von außen braucht — als Closures, damit Tests ohne
    /// Terminals, Prozesse und Produktionsdaten auskommen.
    struct Dependencies {
        var isRunning: (UUID) -> Bool
        var processID: (UUID) -> pid_t?
        /// Graceful beenden (gemeinsam, eine Wartezeit für alle) und den
        /// Store-Status von `running` auf `closed` setzen.
        var terminate: ([UUID]) -> Void
        var waitForExit: @Sendable (pid_t) async -> Bool
        var status: (UUID) -> AgentSessionRuntimeStatus?
        var mayHaveUnsentInput: (UUID) -> Bool
        /// Offene Hintergrund-Tasks des laufenden Prozesses (Transcript).
        var openBackgroundTasks: (UUID) -> Int
        var workspace: () -> AgentWorkspace
        /// Fakten sammeln + `AccountMovePlanner` (inkl. Login-Prüfung des Ziels).
        var plan: (_ sessions: [AgentChatSession], _ projects: [AgentProject], _ targetName: String) -> AccountMovePlanner.Plan
        var perform: (_ moves: [AccountMoveService.Move], _ batchID: UUID) -> AccountMoveService.Outcome
        /// `shouldLaunchOnOpen` + Tab sicherstellen — Start beim Anzeigen.
        var scheduleResume: (UUID) throws -> Void
        var isEnabled: () -> Bool
        var now: () -> Date = Date.init
        var relocation: RelocationDependencies = .live
    }

    private let dependencies: Dependencies
    private(set) var pending: [UUID: PendingSwitch] = [:]
    /// Chats, deren Wechsel gerade läuft — gegen doppeltes Anstoßen.
    private var inFlight: Set<UUID> = []
    private var recheckTimer: Timer?
    private var checkingRelocations = Set<UUID>()
    let relocationHistory = ChatRelocation.History()
    private var scheduledResults: [UUID: ChatRelocation.Result] = [:]
    /// Wird nach jeder Änderung an `pending` gerufen (Anzeige, Menüs).
    var onPendingChanged: (() -> Void)?

    init(dependencies: Dependencies? = nil) {
        self.dependencies = dependencies ?? .live
    }

    var isEnabled: Bool { dependencies.isEnabled() }

    // MARK: - Entscheiden

    /// Entscheidung für eine Auswahl. Bei abgeschaltetem Feature bleibt es beim
    /// alten Verhalten: laufende Chats werden übersprungen.
    func decide(
        plan: AccountMovePlanner.Plan,
        isCaller: (UUID) -> Bool = { _ in false },
        targetTrustsProject: (UUID) -> Bool
    ) -> AccountSwitchPlanner.Decision {
        guard isEnabled else {
            return AccountSwitchPlanner.Decision(
                targetProfile: plan.targetProfile, moveNow: plan.movable, skipped: plan.skipped)
        }
        return AccountSwitchPlanner.decide(
            plan: plan,
            isCaller: isCaller,
            status: dependencies.status,
            mayHaveUnsentInput: dependencies.mayHaveUnsentInput,
            openBackgroundTasks: dependencies.openBackgroundTasks,
            targetTrustsProject: targetTrustsProject
        )
    }

    // MARK: - Ausführen

    /// Führt eine Entscheidung aus: Ruhendes sofort, Beschäftigtes vormerken.
    /// Alle sofortigen Bewegungen landen in EINEM Journal-Batch, damit
    /// „Rückgängig" die ganze Aktion zurücknimmt.
    func execute(
        _ decision: AccountSwitchPlanner.Decision,
        targetName: String,
        batchID: UUID = UUID()
    ) async -> AccountMoveService.Outcome {
        var outcome = AccountMoveService.Outcome()
        if !decision.moveNow.isEmpty {
            let blocked = await dependencies.legacyWriterBlocks(decision.moveNow.map(\.sessionID), beforeStop: false)
            let workspace = dependencies.workspace()
            let plan = AccountMovePlanner.Plan(
                targetProfile: decision.targetProfile, movable: decision.moveNow.filter { blocked[$0.id] == nil }, skipped: [])
            outcome.failed += decision.moveNow.compactMap { item in blocked[item.id].map { (item.title, $0) } }
            let built = AccountMoveFacts.moves(for: plan, sessions: workspace.sessions, projects: workspace.projects)
            outcome.merge(dependencies.perform(built.moves, batchID))
            outcome.failed += built.unresolved.map { ($0.title, "Projektpfad unbekannt") }
        }
        for (candidate, reason) in decision.waitForTurn {
            if pending[candidate.sessionID]?.approval != nil { cancel(sessionID: candidate.sessionID) }
            pending[candidate.sessionID] = PendingSwitch(
                targetProfile: decision.targetProfile, targetName: targetName, reason: reason,
                since: dependencies.now())
        }
        if !decision.waitForTurn.isEmpty {
            Logger.agentStore.info(
                "account_switch_scheduled count=\(decision.waitForTurn.count) target=\(targetName, privacy: .public)")
            pendingDidChange()
        }
        // Zwischen Öffnen des Sheets und dem Klick kann ein Turn begonnen haben
        // (Jarvis, Queue, Task-Notification) — dann nicht mitten hinein
        // anhalten, sondern vormerken (Review 11.10.2026).
        var stillIdle: [UUID] = []
        for candidate in decision.switchNow {
            let id = candidate.sessionID
            if let reason = AccountSwitchPlanner.waitReason(
                status: dependencies.status(id),
                mayHaveUnsentInput: dependencies.mayHaveUnsentInput(id),
                openBackgroundTasks: dependencies.openBackgroundTasks(id)
            ) {
                if pending[id]?.approval != nil { cancel(sessionID: id) }
                pending[id] = PendingSwitch(
                    targetProfile: decision.targetProfile, targetName: targetName, reason: reason,
                    since: dependencies.now())
                pendingDidChange()
            } else {
                stillIdle.append(id)
            }
        }
        if !stillIdle.isEmpty {
            outcome.merge(await switchRunning(stillIdle, targetName: targetName, batchID: batchID))
        }
        return outcome
    }

    /// Direkt vormerken (CLI `move-account --stop-and-resume` für Chats, die
    /// gerade arbeiten) — die Entscheidung hat der Aufrufer schon getroffen.
    func schedule(
        _ entries: [(sessionID: UUID, reason: AccountSwitchPlanner.WaitReason)],
        targetProfile: String?,
        targetName: String
    ) {
        guard !entries.isEmpty else { return }
        for entry in entries {
            if pending[entry.sessionID]?.approval != nil { cancel(sessionID: entry.sessionID) }
            pending[entry.sessionID] = PendingSwitch(
                targetProfile: targetProfile, targetName: targetName, reason: entry.reason,
                since: dependencies.now())
        }
        Logger.agentStore.info(
            "account_switch_scheduled count=\(entries.count) target=\(targetName, privacy: .public)")
        pendingDidChange()
    }

    func restore(_ entry: PendingSwitch, for id: UUID) {
        guard entry.approval == nil || entry.approval?.source.id == id else { return }
        pending[id] = entry
        pendingDidChange()
    }

    /// Vormerkung zurücknehmen (Kontextmenü).
    func cancel(sessionID: UUID) {
        guard let removed = pending.removeValue(forKey: sessionID) else { return }
        closePending(removed, failure: String(localized: "Switch cancelled"))
        Logger.agentStore.info("account_switch_cancelled session=\(sessionID.uuidString, privacy: .public)")
        pendingDidChange()
    }

    /// Prüft alle Vormerkungen: wer jetzt ruht, wechselt. Läuft per Timer,
    /// solange es Vormerkungen gibt; Tests rufen es direkt.
    func recheckPending() async {
        guard !pending.isEmpty else { return }
        let workspace = dependencies.workspace()
        var checked: [UUID: PendingSwitch] = [:]
        var ready: [String: [UUID]] = [:]
        var endedOnTheirOwn: [String: [UUID]] = [:]
        for (id, entry) in pending where !inFlight.contains(id) {
            guard let session = workspace.sessions.first(where: { $0.id == id }),
                  session.status != .archived else {
                pending.removeValue(forKey: id)
                closePending(entry, failure: String(localized: "Chat archived or removed"))
                continue
            }
            if dependencies.now().timeIntervalSince(entry.since) > Self.maxPendingAge {
                pending.removeValue(forKey: id)
                closePending(entry, failure: String(localized: "Switch expired after 30 minutes. Check the chat and try again."))
                Logger.agentStore.info(
                    "account_switch_expired session=\(id.uuidString, privacy: .public) reason=\(entry.reason.rawValue, privacy: .public)")
                continue
            }
            if let approval = entry.approval {
                guard !checkingRelocations.contains(id) else { continue }
                // Beim manuellen Stoppen verschwindet der Controller unter Umständen
                // vor dem Prozess. Bis zum nachgewiesenen Ende bleibt der Verlauf liegen.
                if !dependencies.isRunning(id), !dependencies.relocation.hasExited(approval.pid) { continue }
                if dependencies.isRunning(id), let reason = relocationWaitReason(id) {
                    pending[id]?.reason = reason
                } else {
                    checked[id] = entry
                }
                continue
            }
            if !dependencies.isRunning(id) {
                // Selbst beendet, während er vorgemerkt war: nur umziehen, nicht
                // neu starten — gestoppt hat ihn der User.
                endedOnTheirOwn[entry.targetName, default: []].append(id)
                pending.removeValue(forKey: id)
            } else if let reason = AccountSwitchPlanner.waitReason(
                status: dependencies.status(id),
                mayHaveUnsentInput: dependencies.mayHaveUnsentInput(id),
                openBackgroundTasks: dependencies.openBackgroundTasks(id)
            ) {
                pending[id]?.reason = reason
            } else {
                ready[entry.targetName, default: []].append(id)
                pending.removeValue(forKey: id)
            }
        }
        pendingDidChange()
        for (targetName, ids) in endedOnTheirOwn {
            let blocked = await dependencies.legacyWriterBlocks(ids, beforeStop: false)
            _ = moveStopped(ids.filter { blocked[$0] == nil }, targetName: targetName, batchID: UUID())
        }
        for (targetName, ids) in ready {
            Logger.agentStore.info(
                "account_switch_after_turn count=\(ids.count) target=\(targetName, privacy: .public)")
            _ = await switchRunning(ids, targetName: targetName, batchID: UUID())
        }
        if !checked.isEmpty {
            checkingRelocations.formUnion(checked.keys)
            await resumeRelocations(checked)
            checkingRelocations.subtract(checked.keys)
        }
    }

    // MARK: - Kette

    /// Anhalten → Prozessende abwarten → frisch planen und umziehen → Neustart
    /// vormerken. Neu gestartet werden ALLE beendeten Chats, auch wenn ihr
    /// Umzug scheiterte — dann im bisherigen Konto, gelaufen sind sie vorher auch.
    private func switchRunning(_ ids: [UUID], targetName: String, batchID: UUID) async -> AccountMoveService.Outcome {
        let ids = ids.filter { !inFlight.contains($0) }
        guard !ids.isEmpty else { return AccountMoveService.Outcome() }
        inFlight.formUnion(ids)
        defer { inFlight.subtract(ids) }

        let before = await dependencies.legacyWriterBlocks(ids, beforeStop: true)
        // Während des Scans kann ein neuer Turn begonnen haben. Erst danach
        // den letzten Zustand prüfen, ohne weiteres await vor dem Stoppen.
        let ready = ids.filter { id in
            guard before[id] == nil else { return false }
            guard dependencies.isRunning(id), let reason = relocationWaitReason(id) else { return true }
            schedule([(sessionID: id, reason: reason)], targetProfile: AccountMovePlanner.normalize(targetName), targetName: targetName)
            return false
        }
        let (stopped, exited) = ready.isEmpty ? ([], Set<UUID>()) : await stopAndWait(ready)
        let after = await dependencies.legacyWriterBlocks(Array(exited), beforeStop: false)
        var outcome = moveStopped(ready.filter { exited.contains($0) && after[$0] == nil }, targetName: targetName, batchID: batchID)
        let titles = Dictionary(
            dependencies.workspace().sessions.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first })
        for (id, reason) in before.merging(after, uniquingKeysWith: { _, last in last }) {
            outcome.failed.append((titles[id] ?? id.uuidString, reason))
        }
        for entry in stopped where !exited.contains(entry.id) {
            outcome.failed.append((titles[entry.id] ?? entry.id.uuidString,
                                   "angehalten, aber der Prozess hat sich nicht beendet — nicht umgezogen, nicht neu gestartet"))
            Logger.agentStore.warning(
                "account_switch_stop_timeout session=\(entry.id.uuidString, privacy: .public)")
        }
        for id in ready where exited.contains(id) && after[id] == nil {
            try? dependencies.scheduleResume(id)
        }
        return outcome
    }

    private func stopAndWait(_ ids: [UUID]) async -> ([(id: UUID, pid: pid_t?)], Set<UUID>) {
        // PIDs VOR dem Anhalten sichern — danach ist der Controller weg.
        let stopped: [(id: UUID, pid: pid_t?)] = ids.map { ($0, dependencies.processID($0)) }
        dependencies.terminate(ids)

        let waitForExit = dependencies.waitForExit
        let exited: Set<UUID> = await withTaskGroup(of: UUID?.self) { group in
            for entry in stopped {
                guard let pid = entry.pid else { continue }
                let id = entry.id
                group.addTask { await waitForExit(pid) ? id : nil }
            }
            var exited: Set<UUID> = []
            for await id in group {
                if let id { exited.insert(id) }
            }
            return exited
        }

        return (stopped, exited)
    }

    /// Umzug für Chats, deren Prozess nicht (mehr) läuft — frisch geplant, weil
    /// zwischen Entscheidung und hier Zeit vergangen ist.
    private func moveStopped(_ ids: [UUID], targetName: String, batchID: UUID) -> AccountMoveService.Outcome {
        guard !ids.isEmpty else { return AccountMoveService.Outcome() }
        let workspace = dependencies.workspace()
        let sessions = workspace.sessions.filter { ids.contains($0.id) }
        let plan = dependencies.plan(sessions, workspace.projects, targetName)
        let built = AccountMoveFacts.moves(for: plan, sessions: sessions, projects: workspace.projects)
        var outcome = dependencies.perform(built.moves, batchID)
        outcome.failed += built.unresolved.map { ($0.title, "Projektpfad unbekannt") }
        outcome.failed += plan.skipped.map { ($0.candidate.title, $0.reason.label) }
        return outcome
    }

    private func pendingDidChange() {
        onPendingChanged?()
        if pending.isEmpty {
            recheckTimer?.invalidate()
            recheckTimer = nil
        } else if recheckTimer == nil {
            // Nur In-Memory-Lookups je Vormerkung — 2 s sind reaktionsschnell
            // genug und kosten nichts, solange niemand vorgemerkt ist.
            recheckTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.recheckPending() }
            }
        }
    }
}

extension AccountMoveService.Outcome {
    mutating func merge(_ other: AccountMoveService.Outcome) {
        moved += other.moved
        failed += other.failed
        wasCancelled = wasCancelled || other.wasCancelled
        skippedRunning += other.skippedRunning
    }
}

extension AccountSwitchCoordinator.Dependencies {
    @MainActor static var live: Self {
        Self(
            isRunning: { AgentTerminalRegistry.shared.controller(for: $0)?.isRunning == true },
            processID: { AgentTerminalRegistry.shared.controller(for: $0)?.processID },
            terminate: { ids in
                AgentTerminalRegistry.shared.terminate(sessionIDs: ids)
                let store = AgentSessionStore()
                for id in ids {
                    try? store.updateSession(id: id) { updated in
                        if updated.status == .running { updated.status = .closed }
                    }
                }
            },
            waitForExit: { pid in await ProcessExitWaiter.waitForExit(pid: pid) },
            status: { id in
                // Startzustand heißt „noch ohne Beleg“ (übernommener Chat nach
                // dem Neustart, WM8-97): nicht als ruhend werten, sonst hielte
                // ein vorgemerkter Wechsel einen arbeitenden Chat an.
                let coordinator = AgentSessionStatusCoordinator.shared
                if case .launching = coordinator.lifecycleState(for: id) { return nil }
                return coordinator.statusStore.status(for: id)
            },
            // Schätzung plus Bildschirm wie die Warteschlange (WM8-123): Ein
            // wieder gelöschtes Diktat hält den Wechsel nicht mehr bis zum
            // nächsten Enter auf.
            mayHaveUnsentInput: { id in
                AgentTerminalRegistry.shared.controller(for: id)?.mayHaveUnsentInputForAccountSwitch(
                    status: AgentSessionStatusCoordinator.shared.statusStore.status(for: id)) == true
            },
            openBackgroundTasks: { ClaudeBackgroundTaskMonitor.shared.openTaskCount(liveSessionID: $0) },
            workspace: { AgentWorkspaceUIModel.shared.workspace },
            plan: { sessions, projects, targetName in
                let profiles = ClaudeAccountProfiles()
                let target = AccountMovePlanner.normalize(targetName)
                return AccountMovePlanner.plan(
                    candidates: AccountMoveFacts.candidates(
                        for: sessions, projects: projects, target: target, profiles: profiles,
                        isRunning: { AgentTerminalRegistry.shared.controller(for: $0)?.isRunning == true }),
                    targetProfile: target,
                    targetIsLoggedIn: target == nil || profiles.profile(named: targetName).isLoggedIn
                )
            },
            perform: { moves, batchID in
                let outcome = AccountMoveService().perform(moves, batchID: batchID)
                AccountProfileStore.shared.refresh()
                return outcome
            },
            scheduleResume: { id in
                do {
                    try AgentSessionStore().updateSession(id: id) { $0.shouldLaunchOnOpen = true }
                    let windows = AgentWindowStore.shared
                    if windows.windowID(containingTab: id) == nil {
                        windows.openTab(id, in: windows.primaryWindowID, select: false)
                    }
                } catch {
                    Logger.agentStore.warning(
                        "account_switch_resume_flag_failed session=\(id.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                    throw error
                }
            },
            isEnabled: { AppPreferences.shared.isAccountSwitchAfterTurnEnabled }
        )
    }
}

// MARK: - Geprüfte Sammelwechsel aus den Kontolimits

extension AccountSwitchCoordinator {
    typealias Move = ChatRelocation

    struct RelocationDependencies {
        var enabled: (Move.Mode) -> Bool
        var inspect: ([Move.Source], Move.Destination) async -> [UUID: String]
        var prefetch: ([UUID]) async -> Void
        var stampGPT: ([UUID], String?) throws -> Void
        var canMonitorTasks: @MainActor (UUID) -> Bool
        var hasExited: (pid_t) -> Bool
        var runningGPT: @MainActor (UUID) -> String?
        var proofs: ([Move.Item]) async -> [UUID: Move.RecoveryProof]
        var writers: @MainActor () async -> [ClaudeSessionRecord] = { [] }
        var activeRuns: @MainActor () async throws -> Set<String> = { [] }
        var ledger: ProcessTerminationLedger = .shared

        static var live: Self {
            Self(enabled: { mode in
                let prefs = AppPreferences.shared
                return prefs.isAccountBulkMoveEnabled && (mode == .claude ||
                    (prefs.claudeGPTBackendEnabled && prefs.isGPTAccountProfilesEnabled))
            }, inspect: Move.inspect, prefetch: { ids in
                await ClaudeBackgroundTaskMonitor.shared.prefetch(liveSessionIDs: ids)
            }, stampGPT: { ids, name in
                try AgentSessionStore().setGPTSessionProfile(ids: ids, profileName: name)
            }, canMonitorTasks: { id in
                ClaudeBackgroundTaskMonitor.shared.liveTarget(sessionID: id).url != nil
            }, hasExited: ProcessExitWaiter.hasExited(pid:), runningGPT: Move.runningGPT, proofs: Move.recoveryProofs,
               writers: AccountMoveWriters.liveRecords,
               activeRuns: {
                   guard AppInstance.isAppBundleProcess else { return [] }
                   let fresh = try await Task.detached { try AccountMoveFacts.runningTasks(in: ScheduledTaskStore()) }.value
                   return fresh.union(ScheduledTasksOverviewModel.shared.activeRunTasksBySession.keys)
               })
        }
    }

    /// Nur ein Scan pro Auswahl. Ist der Stand der geplanten Läufe unklar,
    /// bleiben alle betroffenen Verläufe an ihrem bisherigen Ort.
    private func writerBlocks(_ sources: [Move.Source], target: Move.Destination,
                              beforeStop: Bool) async -> Set<UUID> {
        guard target.mode == .claude, !sources.isEmpty else { return [] }
        let snapshot = await dependencies.relocation.snapshot()
        return Set(sources.compactMap { source in
            guard let external = source.externalID?.lowercased(), !external.isEmpty else { return nil }
            let ownPID = beforeStop && dependencies.isRunning(source.id) ? dependencies.processID(source.id) : nil
            return snapshot.block(source.id, external: external, ownPID: ownPID) == nil ? nil : source.id
        })
    }

    private func relocationWaitReason(_ id: UUID) -> AccountSwitchPlanner.WaitReason? {
        AccountSwitchPlanner.waitReason(status: dependencies.status(id),
            mayHaveUnsentInput: dependencies.mayHaveUnsentInput(id), openBackgroundTasks: dependencies.openBackgroundTasks(id))
    }

    private func currentSources(_ ids: Set<UUID>) -> [UUID: Move.Source] {
        let workspace = dependencies.workspace()
        let projects = Dictionary(workspace.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [UUID: Move.Source] = [:]
        for session in workspace.sessions where ids.contains(session.id) && Move.eligible(session) {
            guard session.status != .running || dependencies.isRunning(session.id) else { continue }
            result[session.id] = Move.Source(session, project: projects[session.projectID])
        }
        return result
    }

    func previewRelocation(_ items: [Move.Item], to target: Move.Destination) async -> Move.Preview {
        var seen = Set<UUID>()
        let unique = items.filter { seen.insert($0.id).inserted }.map { item in
            var current = item
            current.running = dependencies.isRunning(item.id)
            current.runningGPT = current.running ? dependencies.relocation.runningGPT(item.id) : nil
            return current
        }
        let candidates = unique.filter { !$0.alreadyAssigned(to: target) }
        if target.mode != .gptNext {
            let live = candidates.map(\.id).filter(dependencies.isRunning)
            if !live.isEmpty { await dependencies.relocation.prefetch(live) }
        }
        let proofItems = target.mode == .gptNext ? [] : candidates.filter(\.running)
        let proofs = proofItems.isEmpty ? [:] : await dependencies.relocation.proofs(proofItems)
        let problems = await dependencies.relocation.inspect(candidates.map(\.source), target)
        let blocked = await writerBlocks(candidates.map(\.source), target: target, beforeStop: true)
        let enabled = dependencies.relocation.enabled(target.mode)
        let current = currentSources(seen)
        func action(_ item: Move.Item) -> Move.Action {
            let id = item.id
            guard enabled, current[id] == item.source, item.running == dependencies.isRunning(id),
                  !item.running || item.runningGPT == dependencies.relocation.runningGPT(id) else {
                return .blocked(String(localized: "Chat or settings changed"))
            }
            guard pending[id] == nil, !inFlight.contains(id) else {
                return .blocked(String(localized: "Another switch is pending"))
            }
            if item.alreadyAssigned(to: target) {
                if target.mode == .gptNext, item.running, item.runningGPT != target.name {
                    return .blocked(String(localized: "Already set for next launch. Choose safe restart to switch sooner."))
                }
                return .blocked(AccountMovePlanner.SkipReason.alreadyInTarget.label)
            }
            if blocked.contains(id) { return .blocked(AccountMovePlanner.SkipReason.externalWriter.label) }
            if let problem = problems[id] { return .blocked(problem) }
            if target.mode == .gptNext || (target.mode == .gptRestart && item.runningGPT == target.name) { return .next }
            if !dependencies.isRunning(id) { return .move }
            guard isEnabled, let pid = dependencies.processID(id), pid > 0,
                  item.source.externalID?.isEmpty == false, dependencies.relocation.canMonitorTasks(id) else {
                return .blocked(String(localized: "Safe restart unavailable"))
            }
            if let reason = relocationWaitReason(id) { return .wait(reason, pid) }
            return .restart(pid)
        }
        return Move.Preview(target: target, lines: unique.map { .init(item: $0, action: action($0)) }, proofs: proofs)
    }

    enum Confirmation { case changed(Move.Preview), finished(Move.Result) }

    func confirmRelocation(_ preview: Move.Preview) async -> Confirmation {
        // Durch die erneute Prüfung kann kein nachträglich hinzugekommener Chat
        // und kein inzwischen neu gestarteter Prozess in die Freigabe rutschen.
        let fresh = await previewRelocation(preview.lines.map(\.item), to: preview.target)
        guard fresh == preview else { return .changed(fresh) }
        return .finished(await applyRelocation(fresh))
    }

    private func applyRelocation(_ preview: Move.Preview) async -> Move.Result {
        let target = preview.target
        let result = Move.Result()
        var direct: [Move.Item] = [], restart: [Move.Item] = []
        for line in preview.lines {
            switch line.action {
            case .blocked: continue
            case .wait(let reason, let pid):
                let approval = Move.Approval(source: line.item.source, destination: target, pid: pid,
                                             title: line.item.title, runningGPT: line.item.runningGPT)
                scheduledResults[line.id] = result
                pending[line.id] = PendingSwitch(targetProfile: target.profile,
                    targetName: target.mode == .claude ? target.name : "ChatGPT · " + target.name,
                    reason: reason, since: dependencies.now(), approval: approval)
                result.scheduled.insert(line.id)
            case .restart: restart.append(line.item)
            case .move, .next: direct.append(line.item)
            }
        }
        let reserved = Set(restart.map(\.id) + direct.map(\.id))
        inFlight.formUnion(reserved)
        defer { inFlight.subtract(reserved) }
        if !result.scheduled.isEmpty { pendingDidChange() }
        let nextOnly = Set(preview.lines.filter { $0.action == .next }.map(\.id))
        var stopped: [Move.Item] = []
        if !restart.isEmpty {
            let (_, exited) = await stopAndWait(restart.map(\.id))
            stopped = restart.filter { exited.contains($0.id) }
            for item in restart where !exited.contains(item.id) {
                result.failures[item.id] = String(localized: "Process did not exit") + " " + Self.manualReturn
            }
        }
        var blocked = Set<UUID>()
        if !restart.isEmpty || target.mode == .claude {
            let all = direct + stopped
            let problems = await dependencies.relocation.inspect(all.map(\.source), target)
            blocked = await writerBlocks(all.map(\.source), target: target, beforeStop: false)
            let current = currentSources(reserved)
            direct = all.filter { item in
                if blocked.contains(item.id) {
                    result.failures[item.id] = AccountMovePlanner.SkipReason.externalWriter.label
                    return false
                }
                guard current[item.id] == item.source, pending[item.id] == nil,
                      nextOnly.contains(item.id) || !dependencies.isRunning(item.id),
                      dependencies.relocation.enabled(target.mode), problems[item.id] == nil else {
                    result.failures[item.id] = problems[item.id] ?? String(localized: "Chat or settings changed")
                    return false
                }
                return true
            }
        }
        if !direct.isEmpty {
            if target.mode == .claude {
                let moves = direct.map { item in
                    AccountMoveService.Move(sessionID: item.id, title: item.title, externalSessionID: item.source.externalID,
                        cwd: item.source.cwd, fromProfile: AccountMovePlanner.normalize(item.source.claude), toProfile: target.profile)
                }
                let outcome = dependencies.perform(moves, UUID())
                result.moved.formUnion(outcome.moved.map(\.sessionID))
                // perform arbeitet in Eingabereihenfolge. Auch identische Titel
                // dürfen den Fehler nicht dem falschen Chat zuordnen.
                var errors = outcome.failed.makeIterator()
                for item in direct where !result.moved.contains(item.id) {
                    result.failures[item.id] = errors.next()?.message ?? String(localized: "Not applied")
                }
            } else {
                do {
                    let changed = direct.filter { $0.source.gpt != target.name }.map(\.id)
                    if !changed.isEmpty { try dependencies.relocation.stampGPT(changed, target.profile) }
                    result.moved.formUnion(direct.map(\.id))
                } catch {
                    for item in direct { result.failures[item.id] = error.localizedDescription }
                }
            }
        }
        for item in stopped where result.moved.contains(item.id) {
            do { try dependencies.scheduleResume(item.id) }
            catch {
                result.failures[item.id] = error.localizedDescription + " " + String(localized: "The account changed. Check the destination and resume the chat manually.")
            }
        }
        // Kein automatischer Wiederanlauf neben einem fremden Schreiber.
        let failed = stopped.filter { !result.moved.contains($0.id) && !blocked.contains($0.id) }
        if !failed.isEmpty { await recover(failed, preview: preview, result: result) }
        return result
    }

    private static var manualReturn: String {
        String(localized: "Check the process, original account, folder approval and history before manually resuming the chat.")
    }

    private func recover(_ failed: [Move.Item], preview: Move.Preview, result: Move.Result) async {
        let after = await dependencies.relocation.proofs(failed)
        let blocked = await writerBlocks(failed.map(\.source), target: preview.target, beforeStop: false)
        let current = currentSources(Set(failed.map(\.id)))
        for item in failed {
            let id = item.id
            let problem = result.failures[id] ?? String(localized: "Not applied")
            // Kein Rückschreiben von Stempeln und kein Start auf Verdacht. Insbesondere
            // darf ein anderer vorgemerkter GPT-Stempel nicht unbemerkt aktiv werden.
            guard !blocked.contains(id), let before = preview.proofs[id], before == after[id], current[id] == item.source,
                  !dependencies.isRunning(id), pending[id] == nil,
                  item.runningGPT == nil || item.runningGPT == item.source.gpt,
                  preview.target.mode == .claude || item.runningGPT != nil else {
                var guidance = Self.manualReturn
                if let original = item.runningGPT, original != item.source.gpt {
                    let next = item.source.gpt
                    guidance += " " + String(localized: "ChatGPT was using \(original). Before resuming, change the next launch from \(next) back to \(original).")
                }
                result.failures[id] = problem + " " + guidance
                continue
            }
            do {
                try dependencies.scheduleResume(id)
                result.recovered.insert(id)
                result.failures[id] = problem + " " + String(localized: "Resume requested in the original account.")
            } catch {
                result.failures[id] = problem + " " + error.localizedDescription + " " + Self.manualReturn
            }
        }
    }

    private func closePending(_ entry: PendingSwitch, failure: String?) {
        guard let approval = entry.approval else { return }
        let owner = scheduledResults.removeValue(forKey: approval.source.id)
        publish(approval, owner: owner, moved: false, failure: failure)
    }

    private func publish(_ approval: Move.Approval, owner: Move.Result?, moved: Bool,
                         failure: String?, recovered: Bool = false) {
        let source = approval.source
        owner?.finish(source.id, moved: moved, failure: failure, recovered: recovered)
        let provider = approval.destination.mode == .claude ? "Claude" : "ChatGPT"
        let from = approval.destination.mode == .claude ? source.claude : approval.runningGPT ?? String(localized: "Unknown")
        let route = provider + " · " + from + " → " + approval.destination.name
        relocationHistory.notices.append(.init(title: approval.title ?? String(source.id.uuidString.prefix(8)),
                                               target: route, failure: failure))
    }

    private func resumeRelocations(_ entries: [UUID: PendingSwitch]) async {
        let groups = Dictionary(grouping: entries.values.compactMap(\.approval), by: \.destination)
        for (target, approvals) in groups {
            let sources = approvals.map(\.source)
            let live = sources.map(\.id).filter(dependencies.isRunning)
            if !live.isEmpty { await dependencies.relocation.prefetch(live) }
            let items = approvals.map { approval in
                Move.Item(source: approval.source, title: approval.title ?? "", project: "", spaces: [:], active: true,
                          running: dependencies.isRunning(approval.source.id), runningGPT: approval.runningGPT)
            }
            let proofs = await dependencies.relocation.proofs(items.filter(\.running))
            var problems = await dependencies.relocation.inspect(sources, target)
            for id in await writerBlocks(sources, target: target, beforeStop: true) {
                problems[id] = AccountMovePlanner.SkipReason.externalWriter.label
            }
            let current = currentSources(Set(sources.map(\.id)))
            var lines: [Move.Line] = []
            var owners: [UUID: Move.Result] = [:]
            for (approval, item) in zip(approvals, items) {
                let id = item.id
                guard let entry = pending[id], entry == entries[id], !inFlight.contains(id) else { continue }
                let running = dependencies.isRunning(id)
                guard dependencies.relocation.enabled(target.mode), isEnabled, target.mode != .gptNext,
                      dependencies.now().timeIntervalSince(entry.since) <= Self.maxPendingAge,
                      current[id] == approval.source, problems[id] == nil,
                      !running || (item.running && dependencies.processID(id) == approval.pid
                        && dependencies.relocation.runningGPT(id) == approval.runningGPT
                        && dependencies.relocation.canMonitorTasks(id)) else {
                    pending.removeValue(forKey: id)
                    closePending(entry, failure: problems[id] ?? String(localized: "Switch no longer safe. Review the chat and create a new preview."))
                    continue
                }
                if !running, !dependencies.relocation.hasExited(approval.pid) { continue }
                if running, let reason = relocationWaitReason(id) { pending[id]?.reason = reason; continue }
                pending.removeValue(forKey: id)
                owners[id] = scheduledResults.removeValue(forKey: id)
                lines.append(.init(item: item, action: running ? .restart(approval.pid) : .move))
            }
            pendingDidChange()
            guard !lines.isEmpty else { continue }
            let outcome = await applyRelocation(.init(target: target, lines: lines, proofs: proofs))
            for line in lines {
                guard let approval = entries[line.id]?.approval else { continue }
                publish(approval, owner: owners[line.id], moved: outcome.moved.contains(line.id),
                        failure: outcome.failures[line.id], recovered: outcome.recovered.contains(line.id))
            }
        }
    }
}
