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
        let plan = plan.protecting(sharedChats())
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

    /// ChatGPT wechselt nur den Stempel, der Verlauf bleibt liegen. Dort zählt
    /// ein geteiltes Gespräch nicht. Ein Neustart braucht aber weiter genau
    /// einen lebenden Prozess, sonst lehnte die Startsperre ihn danach ab.
    private func sharedChats(_ mode: Move.Mode = .claude) -> [UUID: String] {
        guard mode != .gptNext else { return [:] }
        return AccountMoveFacts.sharedConversations(in: dependencies.workspace().sessions, processesOnly: mode == .gptRestart)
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
        let shared = sharedChats()
        let selected = decision.moveNow + decision.switchNow + decision.waitForTurn.map(\.candidate)
        for chat in selected {
            if let reason = shared[chat.id] { outcome.failed.append((chat.title, reason)) }
        }
        if !decision.moveNow.isEmpty {
            let blocked = await dependencies.legacyWriterBlocks(decision.moveNow.map(\.sessionID), beforeStop: false)
            let workspace = dependencies.workspace()
            let plan = AccountMovePlanner.Plan(
                targetProfile: decision.targetProfile, movable: decision.moveNow.filter { blocked[$0.id] == nil },
                skipped: []).protecting(shared)
            outcome.failed += decision.moveNow.compactMap { item in
                shared[item.id] == nil ? blocked[item.id].map { (item.title, $0) } : nil
            }
            let built = AccountMoveFacts.moves(for: plan, sessions: workspace.sessions, projects: workspace.projects)
            outcome.merge(dependencies.perform(built.moves, batchID))
            relocationHistory.resolveClaudeMoves(outcome.moved)
            outcome.failed += built.unresolved.map { ($0.title, "Projektpfad unbekannt") }
        }
        for (candidate, reason) in decision.waitForTurn where shared[candidate.id] == nil {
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
        for candidate in decision.switchNow where shared[candidate.id] == nil {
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
        var deferred: [UUID: PendingSwitch] = [:]
        let shared = sharedChats()
        for (id, entry) in pending where !inFlight.contains(id) {
            if (entry.approval?.destination.mode ?? .claude) == .claude, let reason = shared[id] {
                pending.removeValue(forKey: id)
                if entry.approval == nil {
                    reportDeferred(id, entry, workspace.sessions.first { $0.id == id }?.title, reason)
                } else { closePending(entry, failure: reason) }
                continue
            }
            guard let session = workspace.sessions.first(where: { $0.id == id }),
                  session.status != .archived else {
                pending.removeValue(forKey: id)
                closePending(entry, failure: String(localized: "Chat archived or removed"))
                continue
            }
            if expireIfNeeded(id, entry: entry, title: session.title) { continue }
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
                deferred[id] = entry
            } else if let reason = AccountSwitchPlanner.waitReason(
                status: dependencies.status(id),
                mayHaveUnsentInput: dependencies.mayHaveUnsentInput(id),
                openBackgroundTasks: dependencies.openBackgroundTasks(id)
            ) {
                pending[id]?.reason = reason
            } else {
                deferred[id] = entry
            }
        }
        pendingDidChange()
        checkingRelocations.formUnion(checked.keys)
        if !deferred.isEmpty { await runDeferred(deferred) }
        if !checked.isEmpty {
            await resumeRelocations(checked)
            checkingRelocations.subtract(checked.keys)
        }
    }

    /// Ein gemeinsamer Scan je Phase. Bis zum letzten Abgleich bleibt der
    /// Auftrag stornierbar. Ein neuer Turn ändert nur den Wartegrund.
    private func runDeferred(_ entries: [UUID: PendingSwitch]) async {
        let ids = Set(entries.keys)
        inFlight.formUnion(ids)
        defer { inFlight.subtract(ids); pendingDidChange() }
        let original = currentSources(ids)
        let sessions = dependencies.workspace().sessions.filter { ids.contains($0.id) }
        let items = sessions.compactMap { session -> Move.Item? in
            guard let source = original[session.id] else { return nil }
            return Move.Item(source: source, title: session.title, project: "", spaces: [:], active: true,
                running: dependencies.isRunning(session.id), runningGPT: dependencies.relocation.runningGPT(session.id))
        }
        let titles = Dictionary(sessions.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let pids = Dictionary(items.filter(\.running).compactMap { item in
            dependencies.processID(item.id).map { (item.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let proofs = await dependencies.relocation.proofs(items.filter(\.running))
        var before = await dependencies.legacyWriterBlocks(Array(ids), beforeStop: true)
        for (id, reason) in sharedChats() where ids.contains(id) { before[id] = reason }
        let current = currentSources(ids)
        var ready: [UUID] = [], closed: [UUID] = []
        let changed = String(localized: "Switch no longer safe. Review the chat and create a new preview.")
        for (id, entry) in entries where pending[id] == entry {
            let running = dependencies.isRunning(id)
            let valid = original[id] != nil && original[id] == current[id] && isEnabled &&
                (!running || (pids[id] != nil && pids[id] == dependencies.processID(id)))
            // Ein Weg für Ablaufhinweise, mit dem letzten Wartegrund.
            if expireIfNeeded(id, entry: entry, title: titles[id] ?? "") { continue }
            if !valid || before[id] != nil {
                pending[id] = nil
                reportDeferred(id, entry, titles[id], before[id] ?? changed)
            } else if running, let reason = relocationWaitReason(id) {
                pending[id]?.reason = reason
            } else {
                pending[id] = nil
                if running { ready.append(id) } else { closed.append(id) }
            }
        }
        guard !ready.isEmpty || !closed.isEmpty else { return }
        let (_, exited) = ready.isEmpty ? ([], Set<UUID>()) : await stopAndWait(ready)
        for id in ready where !exited.contains(id) {
            if let entry = entries[id] { reportDeferred(id, entry, titles[id], String(localized: "Process did not exit")) }
        }
        let candidates = closed + Array(exited)
        var failures = await dependencies.legacyWriterBlocks(candidates, beforeStop: false)
        for (id, reason) in sharedChats() where candidates.contains(id) { failures[id] = reason }
        let after = currentSources(Set(candidates))
        for id in candidates where after[id] != original[id] || pending[id] != nil { failures[id] = changed }
        let permitted = candidates.filter { failures[$0] == nil }
        for (target, group) in Dictionary(grouping: permitted, by: { entries[$0]?.targetName }) {
            guard let target else { continue }
            _ = moveStopped(group, targetName: target, batchID: UUID()) { failures[$0] = $1 }
        }
        let result = Move.Result()
        result.failures = failures
        let failed = items.filter { exited.contains($0.id) && failures[$0.id] != nil }
        for id in exited where failures[id] == nil {
            guard let entry = entries[id] else { continue }
            do { try dependencies.scheduleResume(id) }
            catch {
                reportDeferred(id, entry, titles[id], String(localized: "The account changed. Check the destination and resume the chat manually."), retry: false)
            }
        }
        if !failed.isEmpty {
            // Nie eine zweite Sitzung neben dem Schreiber starten. Ist er inzwischen
            // weg, muss auch der ursprüngliche Verlauf noch zum selben Login gehören.
            await recover(failed, mode: .claude, proofs: proofs, result: result)
        }
        for id in candidates {
            guard let entry = entries[id] else { continue }
            if let failure = result.failures[id] {
                let message = AccountMoveWriters.message(failure, stopped: exited.contains(id) && !result.recovered.contains(id))
                reportDeferred(id, entry, titles[id], message)
            }
        }
    }

    private func reportDeferred(_ id: UUID, _ entry: PendingSwitch, _ title: String?, _ failure: String, retry: Bool = true) {
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? String(id.uuidString.prefix(8))
        let details = Move.Expiration(sessionID: id, destination: .init(mode: .claude, name: entry.targetName),
                                      fromBulkMove: false, reason: entry.reason)
        relocationHistory.notices.append(.init(title: name, target: "Claude → " + entry.targetName,
                                               failure: failure, expiration: retry ? details : nil))
        Logger.agentStore.warning("account_switch_deferred_failed session=\(id.uuidString, privacy: .public) title=\(name, privacy: .private) reason=\(failure, privacy: .private)")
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

        let since = dependencies.now()
        let before = await dependencies.legacyWriterBlocks(ids, beforeStop: true)
        // Während des Scans kann ein neuer Turn begonnen haben. Erst danach
        // den letzten Zustand prüfen, ohne weiteres await vor dem Stoppen.
        let ready = ids.filter { id in
            guard before[id] == nil else { return false }
            guard dependencies.isRunning(id), let reason = relocationWaitReason(id) else { return true }
            // Ein neuer Turn während des Scans erneuert keine Freigabe.
            if pending[id] == nil {
                pending[id] = PendingSwitch(targetProfile: AccountMovePlanner.normalize(targetName), targetName: targetName,
                                            reason: reason, since: since)
                pendingDidChange()
            }
            return false
        }
        let (stopped, exited) = ready.isEmpty ? ([], Set<UUID>()) : await stopAndWait(ready)
        let after = await dependencies.legacyWriterBlocks(Array(exited), beforeStop: false)
        var outcome = moveStopped(ready.filter { exited.contains($0) && after[$0] == nil }, targetName: targetName, batchID: batchID)
        let titles = Dictionary(
            dependencies.workspace().sessions.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first })
        for (id, reason) in before.merging(after, uniquingKeysWith: { _, last in last }) {
            outcome.failed.append((titles[id] ?? id.uuidString, AccountMoveWriters.message(reason, stopped: exited.contains(id))))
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
    private func moveStopped(_ ids: [UUID], targetName: String, batchID: UUID,
                             failure: (UUID, String) -> Void = { _, _ in }) -> AccountMoveService.Outcome {
        guard !ids.isEmpty else { return AccountMoveService.Outcome() }
        let workspace = dependencies.workspace()
        let sessions = workspace.sessions.filter { ids.contains($0.id) }
        let plan = dependencies.plan(sessions, workspace.projects, targetName).protecting(sharedChats())
        let built = AccountMoveFacts.moves(for: plan, sessions: sessions, projects: workspace.projects)
        var outcome = dependencies.perform(built.moves, batchID)
        relocationHistory.resolveClaudeMoves(outcome.moved)
        let moved = Set(outcome.moved.map(\.sessionID))
        for (move, error) in zip(built.moves.filter({ !moved.contains($0.sessionID) }), outcome.failed) {
            failure(move.sessionID, error.message)
        }
        for item in built.unresolved { failure(item.id, String(localized: "Unknown project folder")) }
        for item in plan.skipped { failure(item.candidate.id, item.label) }
        outcome.failed += built.unresolved.map { ($0.title, "Projektpfad unbekannt") }
        outcome.failed += plan.skipped.map { ($0.candidate.title, $0.label) }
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
                return AgentSessionStatusCoordinator.shared.statusForAccountSwitch(id)
            },
            // Schätzung plus Bildschirm wie die Warteschlange (WM8-123): Ein
            // wieder gelöschtes Diktat hält den Wechsel nicht mehr bis zum
            // nächsten Enter auf.
            mayHaveUnsentInput: { id in
                AgentTerminalRegistry.shared.controller(for: id)?.mayHaveUnsentInputForAccountSwitch(
                    status: AgentSessionStatusCoordinator.shared.statusStore.status(for: id)) == true
            },
            openBackgroundTasks: { ClaudeBackgroundTaskMonitor.shared.openTaskCount(liveSessionID: $0) },
            workspace: { AgentSessionStore().loadWorkspace() },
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
            }, hasExited: ProcessExitWaiter.hasExited(pid:), runningGPT: Move.runningGPT, proofs: { items in
                   guard AppInstance.isAppBundleProcess else { return [:] }
                   return await Move.recoveryProofs(items)
               },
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
    private func writerBlocks(_ sources: [Move.Source], mode: Move.Mode,
                              beforeStop: Bool) async -> [UUID: String] {
        guard mode == .claude, !sources.isEmpty else { return [:] }
        let snapshot = await dependencies.relocation.snapshot()
        var reasons: [UUID: String] = [:]
        for source in sources {
            let ownPID = beforeStop && dependencies.isRunning(source.id) ? dependencies.processID(source.id) : nil
            reasons[source.id] = snapshot.block(source.id, external: source.externalID, ownPID: ownPID)?.label
        }
        return reasons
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

    struct RetryPreview: Identifiable {
        let inventory: Move.Inventory
        let preview: Move.Preview
        var id: UUID { inventory.id }
    }

    /// Auch „Zurück“ aus der Vorschau darf nicht die übrigen Chats auswählen.
    func previewExpiredRelocation(_ expired: Move.Expiration, inventory: Move.Inventory) async -> RetryPreview? {
        guard expired.fromBulkMove else { return nil }
        var selection = inventory
        selection.items = inventory.items.filter { $0.id == expired.sessionID }
        guard selection.items.count == 1 else { return nil }
        let preview = await previewRelocation(selection.items, to: expired.destination)
        return RetryPreview(inventory: selection, preview: preview)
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
        let blocked = await writerBlocks(candidates.map(\.source), mode: target.mode, beforeStop: true)
        let enabled = dependencies.relocation.enabled(target.mode)
        let shared = sharedChats(target.mode)
        let current = currentSources(seen)
        func action(_ item: Move.Item) -> Move.Action {
            let id = item.id
            if let reason = shared[id] { return .blocked(reason) }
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
            if let reason = blocked[id] { return .blocked(reason) }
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
        var blocked: [UUID: String] = [:]
        if !restart.isEmpty || target.mode == .claude {
            let all = direct + stopped
            var problems = await dependencies.relocation.inspect(all.map(\.source), target)
            blocked = await writerBlocks(all.map(\.source), mode: target.mode, beforeStop: false)
            for (id, reason) in sharedChats(target.mode) where reserved.contains(id) { problems[id] = reason }
            let current = currentSources(reserved)
            direct = all.filter { item in
                if let reason = blocked[item.id] {
                    result.failures[item.id] = AccountMoveWriters.message(reason, stopped: item.running)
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
                relocationHistory.resolveClaudeMoves(outcome.moved)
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
        let failed = stopped.filter { !result.moved.contains($0.id) && blocked[$0.id] == nil }
        if !failed.isEmpty { await recover(failed, mode: target.mode, proofs: preview.proofs, result: result) }
        relocationHistory.resolveExpirations(for: result.moved.subtracting(result.failures.keys), to: target)
        return result
    }

    private static var manualReturn: String {
        String(localized: "Check the process, original account, folder approval and history before manually resuming the chat.")
    }

    private func recover(_ failed: [Move.Item], mode: Move.Mode, proofs: [UUID: Move.RecoveryProof], result: Move.Result) async {
        let after = await dependencies.relocation.proofs(failed)
        let blocked = await writerBlocks(failed.map(\.source), mode: mode, beforeStop: false)
        let current = currentSources(Set(failed.map(\.id)))
        for item in failed {
            let id = item.id
            let problem = result.failures[id] ?? String(localized: "Not applied")
            // Kein Rückschreiben von Stempeln und kein Start auf Verdacht. Insbesondere
            // darf ein anderer vorgemerkter GPT-Stempel nicht unbemerkt aktiv werden.
            guard blocked[id] == nil, let before = proofs[id], before == after[id], current[id] == item.source,
                  mode != .claude || !AccountMoveFacts.liveWriter(id, item.source.externalID),
                  !dependencies.isRunning(id), pending[id] == nil,
                  item.runningGPT == nil || item.runningGPT == item.source.gpt,
                  mode == .claude || item.runningGPT != nil else {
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

    /// Auch Einzelwechsel und CLI-Vormerkungen haben keinen offenen Ergebnisdialog.
    /// Deshalb immer eine Meldung mit dem letzten Wartegrund in die Seitenleiste legen.
    private func expireIfNeeded(_ id: UUID, entry: PendingSwitch, title: String) -> Bool {
        guard dependencies.now().timeIntervalSince(entry.since) > Self.maxPendingAge else { return false }
        pending.removeValue(forKey: id)
        let expiration = Move.Expiration(sessionID: id,
            destination: entry.approval?.destination ?? .init(mode: .claude, name: entry.targetName),
            fromBulkMove: entry.approval != nil, reason: entry.reason)
        let name = title.isEmpty ? String(id.uuidString.prefix(8)) : title
        if var approval = entry.approval {
            approval.title = name
            publish(approval, owner: scheduledResults.removeValue(forKey: id), moved: false,
                    failure: expiration.message, expiration: expiration)
        } else {
            relocationHistory.notices.append(.init(title: name, target: "Claude → " + entry.targetName,
                failure: expiration.message, expiration: expiration))
        }
        Logger.agentStore.info(
            "account_switch_expired session=\(id.uuidString, privacy: .public) reason=\(entry.reason.rawValue, privacy: .public)")
        return true
    }

    private func closePending(_ entry: PendingSwitch, failure: String?) {
        guard let approval = entry.approval else { return }
        let owner = scheduledResults.removeValue(forKey: approval.source.id)
        publish(approval, owner: owner, moved: false, failure: failure)
    }

    private func publish(_ approval: Move.Approval, owner: Move.Result?, moved: Bool,
                         failure: String?, recovered: Bool = false, expiration: Move.Expiration? = nil) {
        let source = approval.source
        owner?.finish(source.id, moved: moved, failure: failure, recovered: recovered)
        let provider = approval.destination.mode == .claude ? "Claude" : "ChatGPT"
        let from = approval.destination.mode == .claude ? source.claude : approval.runningGPT ?? String(localized: "Unknown")
        let route = provider + " · " + from + " → " + approval.destination.name
        relocationHistory.notices.append(.init(title: approval.title ?? String(source.id.uuidString.prefix(8)),
                                               target: route, failure: failure, expiration: expiration))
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
            problems.merge(await writerBlocks(sources, mode: target.mode, beforeStop: true), uniquingKeysWith: { _, reason in reason })
            for (id, reason) in sharedChats(target.mode) where entries[id] != nil { problems[id] = reason }
            let current = currentSources(Set(sources.map(\.id)))
            var lines: [Move.Line] = []
            var owners: [UUID: Move.Result] = [:]
            for (approval, item) in zip(approvals, items) {
                let id = item.id
                guard let entry = pending[id], entry == entries[id], !inFlight.contains(id) else { continue }
                if expireIfNeeded(id, entry: entry, title: item.title) { continue }
                let running = dependencies.isRunning(id)
                guard dependencies.relocation.enabled(target.mode), isEnabled, target.mode != .gptNext,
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
