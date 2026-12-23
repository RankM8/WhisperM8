import Darwin
import Foundation

// MARK: - session.moveAccount (`whisperm8 chats move-account`)

/// Konto-Umzug bestehender Chats ueber die CLI. Dieselbe Kette wie das
/// Kontextmenue „Zu Account verschieben": `AccountMoveFacts` sammelt die
/// Fakten, `AccountMovePlanner` entscheidet (identische Skip-Regeln),
/// `AccountMoveService` bewegt Transcript + Stempel und schreibt das Journal —
/// „Letzten Kontowechsel rückgängig machen" in der App nimmt einen CLI-Umzug
/// deshalb genauso zurueck.
///
/// `stopAndResume` erweitert NUR die Regel „läuft gerade": ein solcher Chat
/// wird angehalten (graceful wie `close --stop`), erst nach dem nachweislichen
/// Prozessende umgezogen und danach zum Neustart vorgemerkt. Geschuetzt
/// bleiben arbeitende Chats und Chats mit vermutlich ungesendetem Entwurf
/// (beide nur mit `force`) sowie die aufrufende Session (nie).
extension AgentControlRequestHandler {
    /// Ergebnis je angefragter Session — wird 1:1 zur JSON-Zeile.
    struct MoveAccountItem {
        var id: UUID
        var title: String?
        var project: String?
        var fromProfile: String?
        /// moved | wouldMove | scheduled | wouldSchedule (Vorschau) | skipped | failed | notFound
        var outcome: String
        /// Skip-Grund des Planers (`AccountMovePlanner.SkipReason.rawValue`)
        /// oder Fehlerart (`stopTimeout`, `moveFailed`, `projectPathMissing`).
        var reason: String?
        var reasonLabel: String?
        /// Wird (bzw. wuerde) angehalten, umgezogen und neu gestartet.
        var stopAndResume = false
        /// Nur „läuft gerade" steht im Weg — mit `--stop-and-resume` ginge es.
        var stopAndResumePossible = false
        /// Warum `--stop-and-resume` diesen laufenden Chat nicht anfasst.
        var stopBlocked: String?
        var movedTranscript: Bool?
        /// Neustart vorgemerkt (`shouldLaunchOnOpen`).
        var resumeScheduled = false
        /// Das Zielkonto hat den Projektordner nie im Trust-Dialog
        /// freigegeben: beim nächsten Start fragt Claude danach.
        var targetTrustMissing = false

        var dictionary: [String: Any] {
            var dict: [String: Any] = [
                "id": id.uuidString,
                "outcome": outcome,
                "fromProfile": fromProfile ?? ClaudeAccountProfiles.mainProfileName,
                "stopAndResume": stopAndResume,
                "stopAndResumePossible": stopAndResumePossible,
                "resumeScheduled": resumeScheduled,
            ]
            if let title { dict["title"] = title }
            if let project { dict["project"] = project }
            if let reason { dict["reason"] = reason }
            if let reasonLabel { dict["reasonLabel"] = reasonLabel }
            if let stopBlocked { dict["stopBlocked"] = stopBlocked }
            if let movedTranscript { dict["movedTranscript"] = movedTranscript }
            if targetTrustMissing { dict["targetTrustMissing"] = true }
            return dict
        }
    }

    /// Zustand zwischen Planung (MainActor), Warten aufs Prozessende (off-main)
    /// und Ausfuehrung (MainActor).
    private struct MoveAccountPreparation {
        var targetName: String
        var target: String?
        var targetIsLoggedIn: Bool
        /// `notLoggedIn` | `loginEnded` — warum das Ziel nicht taugt.
        var targetLoginProblem: String?
        var requestedIDs: [UUID]
        /// Vorlaeufiges Ergebnis je ID — die Ausfuehrung ueberschreibt die
        /// Eintraege, die sie tatsaechlich anfasst.
        var items: [UUID: MoveAccountItem]
        /// Aus der Planung umziehbar (ohne Stop).
        var movableIDs: [UUID]
        /// Angehalten, mit PID fuer das Warten aufs Prozessende.
        var stopped: [(id: UUID, pid: pid_t?)]
    }

    private enum MoveAccountPhase {
        case fail(ChatsControlErrorCode, String)
        case ready(MoveAccountPreparation)
    }

    func sessionMoveAccount(_ request: ChatsControlRequest) async -> ChatsControlResponse {
        let rawIDs = request.params["targetSessionIDs"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        let parsedIDs = rawIDs.compactMap(UUID.init(uuidString:))
        guard !rawIDs.isEmpty, parsedIDs.count == rawIDs.count else {
            return .failure(requestID: request.requestID, code: .invalid,
                            message: "targetSessionIDs fehlt/ungültig (Array von Session-UUIDs)")
        }
        guard let requestedTarget = request.params["toProfile"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines), !requestedTarget.isEmpty else {
            return .failure(requestID: request.requestID, code: .invalid, message: "toProfile fehlt")
        }
        // Ziel auf den echten Profilnamen bringen (`rankm8` → `RankM8`) und
        // seinen Login prüfen — abseits des Main Threads, weil dafür der
        // Keychain gelesen wird. Ein abgelaufener Login zählt wie abgemeldet:
        // der Umzug gelänge, der Chat stünde danach aber vor dem Login.
        let targetCheck = Self.moveAccountTarget(requestedTarget)
        guard let targetName = targetCheck.name else {
            await audit(request.actor, method: "move-account", target: requestedTarget,
                        outcome: ChatsControlErrorCode.notFound.rawValue, prompt: nil)
            return .failure(requestID: request.requestID, code: .notFound,
                            message: "Unbekanntes Claude-Konto „\(requestedTarget)“ — vorhanden: "
                                + targetCheck.known.joined(separator: ", "))
        }
        let dryRun = request.params["dryRun"]?.boolValue ?? false
        let stopAndResume = request.params["stopAndResume"]?.boolValue ?? false
        let force = request.params["force"]?.boolValue ?? false
        guard !force || stopAndResume else {
            return .failure(requestID: request.requestID, code: .invalid,
                            message: "force nur zusammen mit stopAndResume")
        }
        var deduped: [UUID] = []
        for id in parsedIDs where !deduped.contains(id) { deduped.append(id) }
        let requestedIDs = deduped
        let actorID = request.actor.sessionID.flatMap(UUID.init(uuidString:))

        // Hintergrund-Task-Scan off-main vorwärmen — Phase 1 liest danach nur
        // noch angehängte Bytes (der erste Durchlauf liest das ganze Transcript).
        await ClaudeBackgroundTaskMonitor.shared.prefetch(liveSessionIDs: requestedIDs)

        // Freigaben des Zielkontos hier lesen, nicht im MainActor-Block: die
        // `.claude.json` von main ist schnell mehrere MB groß. Ein Ziel ohne
        // Login sperrt ohnehin alles — dann gar nicht lesen.
        let trustedPaths: Set<String> = targetCheck.loginProblem != nil
            ? []
            : ClaudeAccountPreflight.trustedPaths(
                claudeJSON: ClaudeAccountProfiles().claudeJSONURL(forProfile: targetName))

        // Phase 1 — planen und (nur bei echter Ausfuehrung) anhalten. EIN
        // MainActor-Block: Laufzustand, Status und Stop sehen denselben Stand.
        let previewWriters = await AccountMoveWriters.fresh()
        let phase: MoveAccountPhase = await MainActor.run {
            // Erste Zeile im Block, vor dem ersten Anhalten: Hing die App, bis der
            // Client aufgab, nichts anfangen (WM8-85). Später nicht mehr abbrechen,
            // sonst blieben Chats angehalten, ohne umzuziehen.
            if request.isExpired() { return .fail(.expired, Self.expiredMessage) }
            let profiles = ClaudeAccountProfiles()
            let target = AccountMovePlanner.normalize(targetName)
            let targetIsLoggedIn = targetCheck.loginProblem == nil

            let workspace = AgentSessionStore().loadWorkspace()
            let registry = AgentTerminalRegistry.shared
            let coordinator = AgentSessionStatusCoordinator.shared
            let projectNames = Dictionary(
                workspace.projects.map { ($0.id, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )

            var items: [UUID: MoveAccountItem] = [:]
            var sessions: [AgentChatSession] = []
            for id in requestedIDs {
                guard let session = workspace.sessions.first(where: { $0.id == id }),
                      session.status != .archived else {
                    items[id] = MoveAccountItem(id: id, outcome: "notFound",
                                                reasonLabel: "Session nicht gefunden oder archiviert")
                    continue
                }
                sessions.append(session)
                items[id] = MoveAccountItem(
                    id: id, title: session.title, project: projectNames[session.projectID],
                    fromProfile: session.claudeProfileName, outcome: "skipped")
            }

            let plan = AccountMovePlanner.plan(
                candidates: AccountMoveFacts.candidates(
                    for: sessions, projects: workspace.projects, target: target,
                    profiles: profiles, writers: previewWriters,
                    shared: AccountMoveFacts.sharedConversations(in: workspace.sessions),
                    isRunning: { registry.controller(for: $0)?.isRunning == true }),
                targetProfile: target,
                targetIsLoggedIn: targetIsLoggedIn
            )
            // Auch ohne Flag auswerten: so kann die Vorschau sagen, welche
            // laufenden Chats `--stop-and-resume` mitnehmen wuerde.
            let selection = AccountMoveStopResumePlanner.select(
                plan: plan,
                force: stopAndResume && force,
                isCaller: { $0 == actorID },
                // Gleiche Regel wie in der App: arbeitet, Rückfrage offen,
                // Status unbekannt oder offene Hintergrund-Tasks (sie stürben
                // mit dem Prozess) zählt als beschäftigt — sonst schösse die
                // CLI einen Chat mitten im Permission-Dialog ab, den die App
                // vormerken würde.
                isWorking: { id in
                    AccountMoveStopResumePlanner.isBusy(
                        status: coordinator.statusForAccountSwitch(id),
                        openBackgroundTasks: ClaudeBackgroundTaskMonitor.shared.openTaskCount(liveSessionID: id))
                },
                // Wie der Kontowechsel in der App: Schätzung plus Bildschirm (WM8-123).
                mayHaveUnsentInput: { id in
                    registry.controller(for: id)?.mayHaveUnsentInputForAccountSwitch(
                        status: coordinator.statusStore.status(for: id)) == true
                }
            )
            let blockedByID = Dictionary(
                selection.blocked.map { ($0.candidate.sessionID, $0.reason) },
                uniquingKeysWith: { first, _ in first }
            )

            // Kontowechsel nach dem Turn (Slice 2): Statt „arbeitet gerade —
            // nur mit --force" merkt sich die App den Chat vor und wechselt ihn,
            // sobald sein Turn fertig ist. Nicht, wenn das Zielkonto den Ordner
            // nie freigegeben hat — ein unbeobachteter Neustart landete im
            // Trust-Dialog mit Vorauswahl „No, exit". Aus demselben Grund hält
            // die CLI ohne --force auch ruhende Chats ohne Freigabe nicht an.
            // Die Vorschau rechnet genauso, merkt aber nichts vor.
            let switchCoordinator = AccountSwitchCoordinator.shared
            let afterTurnEnabled = switchCoordinator.isEnabled
            let trust = AccountMoveStopResumePlanner.trustDecision(
                movable: plan.movable.map(\.sessionID),
                selection: selection,
                cwd: { id in
                    sessions.first(where: { $0.id == id })
                        .flatMap { AccountMoveFacts.cwd(for: $0, projects: workspace.projects) }
                },
                trustedPaths: trustedPaths,
                force: stopAndResume && force,
                mayScheduleAfterTurn: stopAndResume && afterTurnEnabled)
            let stoppableIDs = Set(selection.toStop.map(\.sessionID)).subtracting(trust.stopHeldByTrust)

            for candidate in plan.movable {
                items[candidate.sessionID]?.outcome = "wouldMove"
                items[candidate.sessionID]?.targetTrustMissing = trust.trustMissing.contains(candidate.sessionID)
            }
            for skip in plan.skipped {
                let id = skip.candidate.sessionID
                items[id]?.reason = skip.reason.rawValue
                items[id]?.reasonLabel = skip.label
                if skip.reason == .targetNotLoggedIn, let problem = targetCheck.loginProblem {
                    items[id]?.reasonLabel = Self.targetLoginLabel(problem)
                }
                if stopAndResume, stoppableIDs.contains(id) {
                    items[id]?.outcome = "wouldMove"
                    items[id]?.reason = nil
                    items[id]?.reasonLabel = nil
                    items[id]?.stopAndResume = true
                    items[id]?.targetTrustMissing = trust.trustMissing.contains(id)
                } else if stoppableIDs.contains(id) {
                    items[id]?.stopAndResumePossible = true
                    items[id]?.targetTrustMissing = trust.trustMissing.contains(id)
                } else if trust.stopHeldByTrust.contains(id) {
                    // Ruht, würde aber im Trust-Dialog neu starten — ohne
                    // --force nicht anhalten.
                    items[id]?.stopBlocked = AccountSwitchPlanner.BlockReason.trustMissing.rawValue
                    items[id]?.targetTrustMissing = true
                    if stopAndResume {
                        items[id]?.reasonLabel = "\(skip.reason.label) — nicht angehalten: "
                            + AccountMoveStopResumePlanner.trustMissingHint
                    }
                } else if let blocked = blockedByID[id] {
                    // Ein beschäftigter Chat wird nur vorgemerkt, wenn das
                    // Zielkonto den Ordner freigegeben hat — das sagt die
                    // Antwort auch, schon in der Vorschau.
                    if trust.blockedByTrust.contains(id) {
                        items[id]?.stopBlocked = AccountSwitchPlanner.BlockReason.trustMissing.rawValue
                        items[id]?.targetTrustMissing = true
                        if stopAndResume {
                            // Nur von „kein Wechsel nach dem Turn“ sprechen,
                            // wenn es den sonst gäbe (Notbremse nicht gezogen).
                            let consequence = afterTurnEnabled
                                ? "deshalb kein Wechsel nach dem Turn. "
                                : ""
                            items[id]?.reasonLabel = "\(skip.reason.label) — \(blocked.label); "
                                + "Ordner im Zielkonto nicht freigegeben, \(consequence)"
                                + "Ausweg: einmal einen Chat in diesem Ordner im Zielkonto öffnen und die "
                                + "Freigabe bestätigen, dann erneut umziehen"
                        }
                    } else {
                        items[id]?.stopBlocked = blocked.rawValue
                        if stopAndResume {
                            items[id]?.reasonLabel = "\(skip.reason.label) — \(blocked.label)"
                        }
                    }
                }
            }

            if !trust.scheduleAfterTurn.isEmpty {
                var toSchedule: [(sessionID: UUID, reason: AccountSwitchPlanner.WaitReason)] = []
                for id in trust.scheduleAfterTurn {
                    let reason = AccountSwitchPlanner.waitReason(
                        status: coordinator.statusForAccountSwitch(id),
                        mayHaveUnsentInput: registry.controller(for: id)?.mayHaveUnsentInputForAccountSwitch(
                            status: coordinator.statusStore.status(for: id)) == true,
                        openBackgroundTasks: ClaudeBackgroundTaskMonitor.shared.openTaskCount(liveSessionID: id)
                    ) ?? .turnRunning
                    toSchedule.append((id, reason))
                    // Vorschau: zeigen, was der echte Lauf täte, ohne
                    // vorzumerken.
                    items[id]?.outcome = dryRun ? "wouldSchedule" : "scheduled"
                    items[id]?.reason = reason.rawValue
                    items[id]?.reasonLabel = reason.label
                    items[id]?.stopBlocked = nil
                }
                if !dryRun {
                    switchCoordinator.schedule(toSchedule, targetProfile: target, targetName: targetName)
                }
            }

            var stopped: [(id: UUID, pid: pid_t?)] = []
            if stopAndResume, !dryRun {
                let store = AgentSessionStore()
                let ids = selection.toStop.map(\.sessionID).filter { stoppableIDs.contains($0) }
                // PIDs vor dem Anhalten sichern — danach ist der Controller weg.
                stopped = ids.map { ($0, registry.controller(for: $0)?.processID) }
                // Graceful wie `close --stop` (2× Ctrl+C, letzter Flush, dann
                // SIGTERM), aber gemeinsam: eine Wartezeit für alle Chats.
                // Die Tabs bleiben offen.
                registry.terminate(sessionIDs: ids)
                for id in ids {
                    try? store.updateSession(id: id) { updated in
                        if updated.status == .running { updated.status = .closed }
                    }
                }
            }

            return .ready(MoveAccountPreparation(
                targetName: targetName, target: target, targetIsLoggedIn: targetIsLoggedIn,
                targetLoginProblem: targetCheck.loginProblem.map(Self.targetLoginCode),
                requestedIDs: requestedIDs, items: items,
                movableIDs: plan.movable.map(\.sessionID), stopped: stopped))
        }

        var preparation: MoveAccountPreparation
        switch phase {
        case .fail(let code, let message):
            await audit(request.actor, method: "move-account", target: targetName,
                        outcome: code.rawValue, prompt: nil)
            return .failure(requestID: request.requestID, code: code, message: message)
        case .ready(let ready):
            preparation = ready
        }

        if dryRun {
            return moveAccountResponse(request, preparation: preparation, dryRun: true)
        }

        // Phase 2 — aufs Prozessende warten (off-main). Erst ein beendeter
        // Prozess schreibt garantiert nicht mehr in die alte Datei.
        let exitedIDs: Set<UUID> = await withTaskGroup(of: UUID?.self) { group in
            for entry in preparation.stopped {
                group.addTask {
                    guard let pid = entry.pid else { return nil }
                    return await ProcessExitWaiter.waitForExit(pid: pid) ? entry.id : nil
                }
            }
            var exited: Set<UUID> = []
            for await id in group {
                if let id { exited.insert(id) }
            }
            return exited
        }
        for entry in preparation.stopped where !exitedIDs.contains(entry.id) {
            preparation.items[entry.id]?.outcome = "failed"
            preparation.items[entry.id]?.reason = "stopTimeout"
            preparation.items[entry.id]?.reasonLabel =
                "angehalten, aber der Prozess hat sich nicht beendet — nicht umgezogen, nicht neu gestartet; "
                + "bitte in der App prüfen"
        }

        // Phase 3 — frisch planen und ausfuehren. Frisch, weil zwischen
        // Phase 1 und hier Zeit vergangen ist (ein Chat kann wieder laufen,
        // im Ziel kann eine Datei aufgetaucht sein); der Service prueft die
        // Kollision beim Bewegen ohnehin noch einmal.
        let attemptIDs = preparation.movableIDs
            + preparation.stopped.map(\.id).filter { exitedIDs.contains($0) }
        let prepared = preparation
        let executionWriters = await AccountMoveWriters.fresh()
        let executed: [UUID: MoveAccountItem] = await MainActor.run {
            let workspace = AgentSessionStore().loadWorkspace()
            let registry = AgentTerminalRegistry.shared
            let profiles = ClaudeAccountProfiles()
            let sessions = workspace.sessions.filter { attemptIDs.contains($0.id) }
            let targetIsLoggedIn = Self.executionTargetIsLoggedIn(
                plannedLoggedIn: prepared.targetIsLoggedIn,
                targetName: prepared.targetName, profiles: profiles)
            let plan = AccountMovePlanner.plan(
                candidates: AccountMoveFacts.candidates(
                    for: sessions, projects: workspace.projects, target: prepared.target,
                    profiles: profiles, writers: executionWriters,
                    shared: AccountMoveFacts.sharedConversations(in: workspace.sessions),
                    isRunning: { registry.controller(for: $0)?.isRunning == true }),
                targetProfile: prepared.target,
                targetIsLoggedIn: targetIsLoggedIn
            )
            var results: [UUID: MoveAccountItem] = [:]
            for id in attemptIDs {
                guard var item = prepared.items[id] else { continue }
                if !sessions.contains(where: { $0.id == id }) {
                    item.outcome = "notFound"
                    item.reasonLabel = "Session während des Umzugs verschwunden"
                }
                results[id] = item
            }
            for skip in plan.skipped {
                results[skip.candidate.sessionID]?.outcome = "skipped"
                results[skip.candidate.sessionID]?.reason = skip.reason.rawValue
                let stopped = [.externalWriter, .backgroundWriter, .scheduleUnavailable].contains(skip.reason)
                    && exitedIDs.contains(skip.candidate.sessionID)
                results[skip.candidate.sessionID]?.reasonLabel = AccountMoveWriters.message(skip.label, stopped: stopped)
            }

            let built = AccountMoveFacts.moves(for: plan, sessions: sessions, projects: workspace.projects)
            for candidate in built.unresolved {
                results[candidate.sessionID]?.outcome = "failed"
                results[candidate.sessionID]?.reason = "projectPathMissing"
                results[candidate.sessionID]?.reasonLabel = "Projektpfad unbekannt"
            }
            let outcome = AccountMoveService().perform(built.moves)
            AccountSwitchCoordinator.shared.relocationHistory.resolveClaudeMoves(outcome.moved)
            let movedByID = Dictionary(
                outcome.moved.map { ($0.sessionID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // `perform` arbeitet die Moves in Reihenfolge ab und haengt je
            // Fehlschlag genau einen Eintrag an — die Fehlschlaege sind also
            // die nicht bewegten Moves, in derselben Reihenfolge.
            let failedMoves = built.moves.filter { movedByID[$0.sessionID] == nil }
            for (move, failure) in zip(failedMoves, outcome.failed) {
                results[move.sessionID]?.outcome = "failed"
                results[move.sessionID]?.reason = "moveFailed"
                results[move.sessionID]?.reasonLabel = failure.message
            }
            for entry in outcome.moved {
                results[entry.sessionID]?.outcome = "moved"
                results[entry.sessionID]?.reason = nil
                results[entry.sessionID]?.reasonLabel = nil
                results[entry.sessionID]?.movedTranscript = entry.movedTranscript
            }

            // Neustart fuer ALLE angehaltenen und beendeten Chats — auch fuer
            // die, deren Umzug scheiterte: dann im bisherigen Konto, denn
            // gelaufen sind sie vorher auch. Mechanik wie `chats resume` bzw.
            // die Absturz-Wiederaufnahme: Start beim Anzeigen des Tabs.
            let store = AgentSessionStore()
            let windowStore = AgentWindowStore.shared
            for entry in prepared.stopped where exitedIDs.contains(entry.id) {
                let id = entry.id
                guard let session = sessions.first(where: { $0.id == id }),
                      !executionWriters.preventsMove(id, session.externalSessionID) else { continue }
                do {
                    try store.updateSession(id: id) { $0.shouldLaunchOnOpen = true }
                    if windowStore.windowID(containingTab: id) == nil {
                        windowStore.openTab(id, in: windowStore.primaryWindowID, select: false)
                    }
                    results[id]?.resumeScheduled = true
                } catch {
                    Logger.agentStore.warning(
                        "move_account_resume_flag_failed session=\(id.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                }
            }
            return results
        }
        for (id, item) in executed {
            preparation.items[id] = item
        }

        for id in preparation.requestedIDs {
            guard let item = preparation.items[id], item.outcome == "moved" else { continue }
            let label = [item.project, item.title].compactMap { $0 }.joined(separator: "/")
            let method = item.stopAndResume
                ? (force ? "move-account --stop-and-resume --force" : "move-account --stop-and-resume")
                : "move-account"
            await audit(request.actor, method: method,
                        target: "\(label) → \(preparation.targetName)", outcome: "ok", prompt: nil)
        }
        return moveAccountResponse(request, preparation: preparation, dryRun: false)
    }

    /// Ziel eines Umzugs: echter Profilname plus Login-Zustand. Liest den
    /// Keychain (ein `security`-Aufruf) — nur abseits des Main Threads rufen.
    struct MoveAccountTarget {
        /// `nil` = kein solches Konto.
        var name: String?
        var known: [String]
        var loginProblem: ClaudeAccountProfiles.NewChatAccountError.Reason?
    }

    static func moveAccountTarget(
        _ requested: String,
        profiles: ClaudeAccountProfiles = ClaudeAccountProfiles(),
        loginReading: ((String) -> ClaudeLoginExpiryReading)? = nil,
        now: Date = Date()
    ) -> MoveAccountTarget {
        let known = profiles.profileNames()
        guard let name = profiles.canonicalProfileName(requested) else {
            return MoveAccountTarget(name: nil, known: known, loginProblem: nil)
        }
        let reading = loginReading ?? { profiles.readLoginExpiry(forProfile: $0) }
        return MoveAccountTarget(
            name: name, known: known,
            loginProblem: profiles.loginProblem(forProfile: name, loginReading: reading, now: now))
    }

    /// Login-Prüfung kurz vor dem Umzug (Phase 3). Die Planung hat den Login
    /// schon samt Keychain geprüft (`plannedLoggedIn`); hier nur noch, ob ein
    /// Zusatzprofil inzwischen seine Kontodaten verloren hat (abgemeldet).
    /// main bleibt ohne Kontodaten erlaubt (API-Key, Proxy) — wie in der
    /// Planung (`loginProblem`) — und wird gar nicht gelesen: seine
    /// `.claude.json` ist schnell mehrere MB groß, und das hier läuft auf
    /// dem Main Thread.
    static func executionTargetIsLoggedIn(
        plannedLoggedIn: Bool,
        targetName: String,
        profiles: ClaudeAccountProfiles
    ) -> Bool {
        guard plannedLoggedIn else { return false }
        guard AccountMovePlanner.normalize(targetName) != nil else { return true }
        return profiles.profile(named: targetName).isLoggedIn
    }

    static func targetLoginCode(_ reason: ClaudeAccountProfiles.NewChatAccountError.Reason) -> String {
        switch reason {
        case .loginEnded: return "loginEnded"
        case .notLoggedIn, .unknownProfile, .activeProfileMissing, .activeProfileUnreadable: return "notLoggedIn"
        }
    }

    static func targetLoginLabel(_ reason: ClaudeAccountProfiles.NewChatAccountError.Reason) -> String {
        switch reason {
        case .loginEnded:
            return "Login des Zielkontos abgelaufen — in Einstellungen → Konten erneuern"
        case .notLoggedIn, .unknownProfile, .activeProfileMissing, .activeProfileUnreadable:
            return "Zielkonto ist nicht angemeldet"
        }
    }

    private func moveAccountResponse(
        _ request: ChatsControlRequest,
        preparation: MoveAccountPreparation,
        dryRun: Bool
    ) -> ChatsControlResponse {
        let items = preparation.requestedIDs.compactMap { preparation.items[$0] }
        func count(_ outcome: String) -> Int { items.filter { $0.outcome == outcome }.count }
        return .success(requestID: request.requestID, result: .object([
            "ok": true,
            "dryRun": dryRun,
            "toProfile": preparation.targetName,
            "targetLoggedIn": preparation.targetIsLoggedIn,
            "targetLoginProblem": preparation.targetLoginProblem ?? NSNull(),
            "movedCount": count("moved"),
            "wouldMoveCount": count("wouldMove"),
            "scheduledCount": count("scheduled"),
            "wouldScheduleCount": count("wouldSchedule"),
            "skippedCount": count("skipped"),
            "failedCount": count("failed"),
            "journal": AccountMoveJournal.defaultFileURL().path,
            "results": items.map(\.dictionary),
        ]))
    }
}
