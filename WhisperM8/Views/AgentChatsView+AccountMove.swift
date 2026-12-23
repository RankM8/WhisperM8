import SwiftUI

/// Konto-Umzug bestehender Chats (Slice 6): Vorschau bauen, Sheet fuehren,
/// Ausfuehrung anstossen, Rueckgaengig. Die Entscheidungslogik liegt pur im
/// `AccountMovePlanner`, die Ausfuehrung im `AccountMoveService` — hier bleibt
/// nur die Verdrahtung mit dem View-State.
extension AgentChatsView {
    // MARK: - Vorschau

    /// Ein neuer Versuch öffnet nur die passende Vorschau. Der alte Wechsel
    /// gilt nicht als Zustimmung für den aktuellen Chat oder Prozess.
    func retryAccountSwitch(_ expired: ChatRelocation.Expiration) {
        let coordinator = AccountSwitchCoordinator.shared
        guard coordinator.pending[expired.sessionID] == nil else {
            errorMessage = String(localized: "Another switch is pending")
            return
        }
        guard let session = workspace.sessions.first(where: { $0.id == expired.sessionID }),
              ChatRelocation.eligible(session) else {
            errorMessage = String(localized: "Chat archived or removed")
            return
        }
        if expired.fromBulkMove {
            Task { @MainActor in
                guard let retry = await coordinator.previewExpiredRelocation(expired, inventory: .current()) else {
                    errorMessage = String(localized: "Chat archived or removed")
                    return
                }
                retryAccountPreview = retry
            }
        } else {
            requestAccountMove([session], toProfileNamed: expired.destination.name)
        }
    }

    /// Sammelt die Fakten fuer den Planer — derselbe Baustein wie
    /// `whisperm8 chats move-account`, damit GUI und CLI gleich entscheiden.
    func accountMoveCandidates(for sessions: [AgentChatSession], target: String?, writers: AccountMoveWriters.Snapshot) -> [AccountMovePlanner.Candidate] {
        AccountMoveFacts.candidates(
            for: sessions,
            projects: workspace.projects,
            target: target, writers: writers,
            shared: AccountMoveFacts.sharedConversations(in: workspace.sessions),
            isRunning: { terminalRegistry.controller(for: $0)?.isRunning == true }
        )
    }

    /// Einstieg aus dem Kontextmenue — fuer einen Chat wie fuer eine Auswahl
    /// derselbe Weg. Oeffnet immer die Vorschau; auch ein Einzel-Umzug hat
    /// Nebenwirkungen, die benannt gehoeren.
    func requestAccountMove(_ sessions: [AgentChatSession], toProfileNamed targetName: String) {
        guard !sessions.isEmpty else { return }
        // Hintergrund-Task-Scan laufender Chats off-main vorwärmen (der erste
        // Durchlauf liest das ganze Transcript), dann synchron entscheiden.
        let runningIDs = sessions.map(\.id).filter { terminalRegistry.controller(for: $0)?.isRunning == true }
        Task { @MainActor in
            if !runningIDs.isEmpty { await ClaudeBackgroundTaskMonitor.shared.prefetch(liveSessionIDs: runningIDs) }
            let writers = await AccountMoveWriters.fresh()
            let selected = Set(sessions.map(\.id))
            let current = workspace.sessions.filter { selected.contains($0.id) && $0.status != .archived }
            guard !current.isEmpty, pendingAccountMove == nil else { return }
            presentAccountMove(current, toProfileNamed: targetName, writers: writers)
        }
    }

    private func presentAccountMove(_ sessions: [AgentChatSession], toProfileNamed targetName: String,
                                    writers: AccountMoveWriters.Snapshot) {
        let target = AccountMovePlanner.normalize(targetName)
        let profiles = ClaudeAccountProfiles()
        let targetIsLoggedIn = target == nil || profiles.profile(named: targetName).isLoggedIn
        let plan = AccountMovePlanner.plan(
            candidates: accountMoveCandidates(for: sessions, target: target, writers: writers),
            targetProfile: target,
            targetIsLoggedIn: targetIsLoggedIn
        )
        // Vorab-Prüfungen nur lesend gegen die `.claude.json` des Ziels:
        // Trust einmal lesen, für alle Chats prüfen (Prototyp P3).
        let trusted = ClaudeAccountPreflight.trustedPaths(claudeJSON: profiles.claudeJSONURL(forProfile: targetName))
        let cwdByID = Dictionary(
            sessions.compactMap { session in
                AccountMoveFacts.cwd(for: session, projects: workspace.projects).map { (session.id, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let trusts: (UUID) -> Bool = { id in
            cwdByID[id].map { ClaudeAccountPreflight.trustsProject(cwd: $0, trustedPaths: trusted) } ?? true
        }
        let decision = AccountSwitchCoordinator.shared.decide(plan: plan, targetTrustsProject: trusts)
        let startsInTarget = decision.moveNow + decision.switchNow + decision.waitForTurn.map(\.candidate)
        accountMovePhase = .preview
        accountMoveCancelRequested = false
        pendingAccountMove = PendingAccountMove(
            plan: plan,
            decision: decision,
            targetDisplayName: targetName,
            untrustedTitles: (decision.moveNow + decision.switchNow)
                .filter { !trusts($0.sessionID) }
                .map(\.title),
            missingMCPServers: ClaudeAccountPreflight.missingMCPServers(
                sourceProfiles: Set(startsInTarget.map { AccountMovePlanner.normalize($0.currentProfile) }),
                targetProfile: target,
                cwds: Array(Set(startsInTarget.compactMap { cwdByID[$0.sessionID] })),
                profiles: profiles
            )
        )
    }

    // MARK: - Ausfuehrung

    func commitAccountMove(_ pending: PendingAccountMove) {
        accountMovePhase = .running(done: 0, total: pending.decision.actionableCount)
        Task { @MainActor in
            let writers = await AccountMoveWriters.fresh()
            guard pendingAccountMove?.id == pending.id else { return }
            if accountMoveCancelRequested {
                accountMovePhase = .finished(AccountMoveService.Outcome(wasCancelled: true))
                return
            }
            commitAccountMove(pending, writers: writers)
        }
    }

    private func commitAccountMove(_ pending: PendingAccountMove, writers: AccountMoveWriters.Snapshot) {
        guard writers.scheduled != nil else {
            let issue = AccountMovePlanner.SkipReason.scheduleUnavailable.label
            accountMovePhase = .finished(AccountMoveService.Outcome(failed: [(pending.targetDisplayName, issue)]))
            return
        }
        let decision = pending.decision
        guard decision.actionableCount > 0 else { return }
        let batchID = UUID()
        let plan = AccountMovePlanner.Plan(
            targetProfile: decision.targetProfile, movable: decision.moveNow, skipped: [])
        let moves = AccountMoveFacts.moves(
            for: plan,
            sessions: workspace.sessions,
            projects: workspace.projects
        ).moves

        accountMovePhase = .running(done: 0, total: moves.count + decision.switchNow.count)
        // Synchron auf dem MainActor: der Store ist MainActor-gebunden, und die
        // Bewegungen sind Dateisystem-Renames innerhalb desselben Volumes.
        // Der Fortschritt wird trotzdem gefuehrt — bei sehr grossen Auswahlen
        // bleibt so sichtbar, wo der Vorgang steht.
        var service = AccountMoveService()
        service.hasWriter = writers.preventsMove
        let outcome = service.perform(
            moves,
            batchID: batchID,
            progress: { done, total in
                accountMovePhase = .running(done: done, total: total + decision.switchNow.count)
            },
            shouldCancel: { accountMoveCancelRequested }
        )
        AccountSwitchCoordinator.shared.relocationHistory.resolveClaudeMoves(outcome.moved)
        AccountProfileStore.shared.refresh()
        guard !outcome.wasCancelled, !decision.switchNow.isEmpty || !decision.waitForTurn.isEmpty else {
            accountMovePhase = .finished(outcome)
            return
        }
        // Laufende Chats: ruhende jetzt anhalten, umziehen und im Tab
        // fortsetzen, arbeitende vormerken — derselbe Journal-Batch, damit
        // „Rückgängig“ die ganze Aktion zurücknimmt.
        var running = decision
        running.moveNow = []
        Task { @MainActor in
            var combined = outcome
            combined.merge(await AccountSwitchCoordinator.shared.execute(
                running, targetName: pending.targetDisplayName, batchID: batchID))
            accountMovePhase = .finished(combined)
            AccountProfileStore.shared.refresh()
        }
    }

    /// Nimmt den zuletzt protokollierten Umzug zurueck.
    func undoLastAccountMove() {
        Task { @MainActor in
            let writers = await AccountMoveWriters.fresh()
            undoLastAccountMove(writers: writers)
        }
    }

    private func undoLastAccountMove(writers: AccountMoveWriters.Snapshot) {
        guard writers.scheduled != nil else {
            errorMessage = AccountMovePlanner.SkipReason.scheduleUnavailable.label
            return
        }
        let sessionsByID = Dictionary(
            workspace.sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let projectsByID = Dictionary(
            workspace.projects.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var service = AccountMoveService()
        service.hasWriter = writers.preventsMove
        let outcome = service.undoLastBatch(
            isRunning: { terminalRegistry.controller(for: $0)?.isRunning == true },
            cwdResolver: { id in
                guard let session = sessionsByID[id] else { return nil }
                return session.subagentCwd ?? projectsByID[session.projectID]?.path
            },
            externalIDResolver: { sessionsByID[$0]?.externalSessionID }
        )
        if !outcome.skippedRunning.isEmpty {
            // Auch ohne offenes Sheet sichtbar (Rueckgaengig aus dem Kontextmenue).
            errorMessage = String(localized: "Not reverted because still running: \(outcome.skippedRunning.joined(separator: ", ")) — pause the chat and choose “Undo last account switch” again.")
        } else if let failure = outcome.failed.first, pendingAccountMove == nil {
            errorMessage = failure.title + ": " + failure.message
        } else if outcome.moved.isEmpty, outcome.failed.isEmpty {
            errorMessage = String(localized: "There is no account switch that could be reverted.")
        }
        accountMovePhase = .finished(outcome)
        AccountProfileStore.shared.refresh()
    }

    /// `true`, sobald ein zuruecknehmbarer Batch im Journal liegt. Dieser
    /// Getter haengt im `.contextMenu`-Builder und laeuft bei jedem
    /// Body-Rebuild (CPU-Befund 2026-08-23); er liest deshalb nur den
    /// `AccountProfileStore`, nie die Platte (WM8-101).
    var hasUndoableAccountMove: Bool {
        AccountProfileStore.shared.hasUndoableAccountMove
    }

    // MARK: - Menue

    /// Untermenue „Zu Account verschieben" — fuer einen Chat wie fuer eine
    /// Auswahl. Anders als frueher ist der Eintrag auch bei laufenden Chats
    /// sichtbar: die Vorschau erklaert dann, warum sie uebersprungen werden,
    /// statt den Eintrag wortlos zu sperren.
    @ViewBuilder
    func moveToAccountMenu(_ session: AgentChatSession, allowsBulk: Bool = false) -> some View {
        if canMoveToAccount(session) {
            let group = allowsBulk && AppPreferences.shared.isAccountBulkMoveEnabled
                ? actionGroup(for: session)
                : [session.id]
            // Ohne Mehrfachauswahl (der Normalfall jeder Zeile) direkt die
            // Session selbst — kein Scan ueber alle Sessions pro Render.
            let sessions = group == [session.id] ? [session] : self.sessions(in: group)
            let currentProfiles = Set(sessions.map { $0.claudeProfileName ?? ClaudeAccountProfiles.mainProfileName })
            let label = sessions.count == 1
                ? String(localized: "Move to account")
                : String(localized: "Move \(sessions.count) chats to account")
            Menu(label, systemImage: "person.crop.circle.badge.checkmark") {
                ForEach(AccountProfileStore.shared.claudeProfiles) { profile in
                    // Ziel ausblenden, wenn ALLE ausgewaehlten Chats schon dort
                    // sind — bei gemischter Auswahl bleibt es sichtbar.
                    if currentProfiles != [profile.name] {
                        Button(moveTargetLabel(profile)) {
                            requestAccountMove(sessions, toProfileNamed: profile.name)
                        }
                        .disabled(!profile.isLoggedIn)
                    }
                }
                if let pendingSwitch = AccountSwitchCoordinator.shared.pending[session.id] {
                    Divider()
                    Button("Cancel account switch to \(pendingSwitch.targetName)", systemImage: "xmark.circle") {
                        AccountSwitchCoordinator.shared.cancel(sessionID: session.id)
                    }
                }
                if hasUndoableAccountMove {
                    Divider()
                    Button("Undo last account switch", systemImage: "arrow.uturn.backward") {
                        undoLastAccountMove()
                    }
                }
            }
        }
    }
}

/// State-Snapshot des Umzugs-Sheets.
struct PendingAccountMove: Identifiable, Equatable {
    let id = UUID()
    let plan: AccountMovePlanner.Plan
    /// Wie jeder Chat ins Ziel kommt (sofort, angehalten + fortgesetzt, nach dem Turn).
    let decision: AccountSwitchPlanner.Decision
    let targetDisplayName: String
    /// Chats, die im Ziel beim Start nach Freigabe des Ordners fragen werden.
    var untrustedTitles: [String] = []
    /// User-MCP-Server der Herkunftskonten, die dem Ziel fehlen.
    var missingMCPServers: [String] = []
}
