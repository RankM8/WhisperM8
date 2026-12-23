import Foundation

// Bindung der externen Session-ID (Hook-SessionStart, Registry, übernommene
// Chats). Ausgelagert aus AgentSessionStatusCoordinator.swift, weil die Datei an
// die 1.500-Zeilen-Grenze kam (Vic, Gesamt-Review Teil 1, 13.11.2026); reine
// Verschiebung, verschobene Logik ist internal.
extension AgentSessionStatusCoordinator {
    // MARK: - Binding der externen Session-ID

    enum ExternalIDBindingDecision: Equatable {
        /// Neue ID sofort übernehmen.
        case bind
        /// Neue ID merken, erst beim ersten Turn-Event dieser ID übernehmen.
        case postpone
        /// Der Hook allein darf einen Fork einer gebundenen Sitzung nicht übernehmen.
        case ignoreFork
        /// Nichts zu tun (ID schon gebunden).
        case unchanged
    }

    /// Pure Bindungs-Regel für `SessionStart`. Früher übernahm JEDES
    /// SessionStart blind die neue ID — Vorfall 2026-09-30 (Chat 06760440):
    /// Beim Umwandeln in einen Background-Agent meldet erst der bg-Fork
    /// (`source: fork`, eigene ID) und danach die frische, leere
    /// Vordergrund-Session der TUI (`source: startup`) ein SessionStart über
    /// dieselbe Settings-Datei. Die leere Session schreibt ohne Prompt nie
    /// ein Transcript — der Chat zeigte danach auf eine nicht existierende
    /// Datei und hatte seinen Verlauf „verloren".
    ///
    /// - Erstbindung (noch keine ID, auch WhisperM8-Forks) → sofort.
    /// - `fork` bei bereits gebundener ID zunächst ignorieren. Nur ein
    ///   bestätigter Wechsel im selben Vordergrundprozess hebt die Sperre auf.
    ///   Früher „zurückstellen" — mit nur EINEM Pending-Platz überschrieb ein
    ///   nach der leeren Vordergrund-Session eintreffender Fork den Platz, und
    ///   sein erster Turn band den Chat an den Background-Agent (Review
    ///   2026-10-02: die Reihenfolge der beiden SessionStarts ist nicht
    ///   garantiert).
    /// - Bisherige ID ohne Transcript → nichts zu verlieren, sofort.
    /// - Neue ID mit Transcript (`/resume` in der TUI) → sofort.
    /// - Bisherige ID läuft laut Claudes Registry gerade in einem ANDEREN
    ///   Vordergrund-Prozess → sie war nie die eigene (Rückfall-Bindung an ein
    ///   fremdes Transcript, Befund 13.11.2026), sofort. Nur die Registry
    ///   entscheidet das, nicht eine zweite Bindung im Workspace: Alte
    ///   Doppel-Einträge gibt es dort viele, und beim echten Besitzer nach
    ///   `/background` muss die leere Session weiter zurückgestellt werden.
    /// - Sonst (`/clear`, leere Session nach `/background`) → zurückstellen,
    ///   bis die neue ID einen Turn zeigt.
    nonisolated static func externalIDBindingDecision(
        currentID: String?,
        newID: String,
        source: String?,
        newTranscriptExists: Bool,
        currentTranscriptExists: Bool,
        currentIDRunsInOtherProcess: Bool = false
    ) -> ExternalIDBindingDecision {
        guard let currentID, !currentID.isEmpty else { return .bind }
        if sameSessionID(currentID, newID) { return .unchanged }
        if source == "fork" { return .ignoreFork }
        if currentIDRunsInOtherProcess { return .bind }
        if !currentTranscriptExists { return .bind }
        if newTranscriptExists { return .bind }
        return .postpone
    }

    /// Führt ein lebender Vordergrund-Prozess außer dem eigenen die Sitzung?
    /// Hintergrund-Worker zählen nicht (`/background` gibt die Sitzung bewusst
    /// dorthin ab), ebenso Prozesse, die die App gerade beendet — wie in der
    /// Doppelstart-Sperre (`ClaudeSessionRunningGuard`). Ohne eigene PID lässt
    /// sich der eigene Prozess nicht ausnehmen — dann nie (der Registry-Cache
    /// kann den eigenen Prozess nach `/background` noch mit der alten ID führen).
    nonisolated static func runsInOtherForegroundProcess(
        sessionID: String,
        ownProcessID: Int32?,
        records: [ClaudeSessionRecord],
        isBeingTerminated: (Int32) -> Bool = { _ in false }
    ) -> Bool {
        guard !sessionID.isEmpty, let ownProcessID else { return false }
        return records.contains {
            !$0.isBackground && $0.pid != ownProcessID && !isBeingTerminated($0.pid)
                && $0.sessionID.caseInsensitiveCompare(sessionID) == .orderedSame
        }
    }

    // MARK: Prozess und Gespräch

    /// Die ID ist kein Prozessschlüssel. Zwei Terminals dürfen denselben
    /// Verlauf anzeigen, ihre Registry-Ereignisse gehören aber jeweils nur einem.
    func foregroundOwner(of record: ClaudeSessionRecord) -> UUID? {
        if let owner = registryRecords.first(where: { $0.value.pid == record.pid && terminalProcessID($0.key) == record.pid }) {
            return owner.key
        }
        let key = record.sessionID.lowercased()
        return adoptedSessions.first { terminalProcessID($0) == record.pid }
            ?? forkExternalIDs.first { $0.value.contains(key) && terminalProcessID($0.key) == record.pid }?.key
            ?? pendingExternalIDs.first { Self.sameSessionID($0.value, record.sessionID) && terminalProcessID($0.key) == record.pid }?.key
    }

    /// Der Hook kann nach dem Registry-Ereignis eintreffen. Der nächste Scan
    /// prüft verbliebene Marken auch dann, wenn die Datei unverändert blieb.
    func checkCachedFork(localID: UUID, id: String) {
        guard isRegistryStatusEnabled(), let pid = terminalProcessID(localID),
              let record = foregroundRecordsLookup(id).first(where: { $0.pid == pid && Self.sameSessionID($0.sessionID, id) })
        else { return }
        handleRegistryRecord(record)
    }

    func reconcileForkBindings(_ records: [Int32: ClaudeSessionRecord]) {
        // Die Quelle kann schon vor der Übergabe laufen. Auch ohne Hook
        // muss ein unveränderter Eintrag den übernommenen Tab erreichen.
        for id in adoptedSessions where registryRecords[id] == nil {
            if let pid = terminalProcessID(id), let record = records[pid] { handleRegistryRecord(record) }
        }
        for (id, marks) in forkExternalIDs {
            guard let pid = terminalProcessID(id), let record = records[pid],
                  marks.contains(record.sessionID.lowercased()) else { continue }
            handleRegistryRecord(record)
        }
    }

    func statusForAccountSwitch(_ id: UUID) -> AgentSessionRuntimeStatus? {
        if case .launching = states[id] { return nil }
        // Leeres /clear stellt nur die Verlaufsbindung zurück. Ob der Tab
        // tatsächlich ruht, meldet weiterhin sein eigener Prozess.
        if let pending = pendingExternalIDs[id], let record = registryRecords[id],
           record.sessionID == pending, record.status != .idle { return nil }
        return statusStore.status(for: id)
    }

    /// Der reduzierte Hook-Satz allein belegt keinen Registry-Eintrag.
    private func usesRegistryBinding(_ id: UUID, candidate: String? = nil) -> Bool {
        guard isRegistryStatusEnabled() else { return false }
        if registryLiveSessions.contains(id) { return true }
        guard let candidate, let pid = terminalProcessID(id) else { return false }
        return foregroundRecordsLookup(candidate).contains {
            $0.pid == pid && $0.kind == "interactive" && $0.status != nil && Self.sameSessionID($0.sessionID, candidate)
        }
    }

    /// Nur der eigene Prozess entscheidet über den Status. Die bisherige
    /// Sitzung bleibt nach einem leeren /clear oder /background fortsetzbar,
    /// bis die neue Sitzung tatsächlich verwendet wird.
    enum ConversationChange { case unchanged, deferred, switched }

    func reconcileForegroundBinding(localID: UUID, record: ClaudeSessionRecord) -> ConversationChange? {
        let previous = registryRecords[localID]
        if let previous, previous.pid == record.pid,
           Self.sameSessionID(previous.sessionID, record.sessionID), pendingExternalIDs[localID] == nil,
           forkExternalIDs[localID]?.contains(record.sessionID.lowercased()) != true {
            guard previous.profileName == record.profileName, previous.procStart == record.procStart,
                  previous.kind == record.kind, record.jobID == nil else { return nil }
            return .unchanged
        }
        let workspace = store.loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == localID }),
              session.provider == .claude, session.effectiveKind == .chat, session.status != .archived else { return nil }
        let current = session.externalSessionID ?? ""
        let next = record.sessionID
        if Self.sameSessionID(current, next) {
            if let previous, !Self.sameSessionID(previous.sessionID, next) {
                guard confirmsForegroundProcess(record, localID: localID, previous: previous) else { return nil }
                pendingExternalIDs[localID] = nil
                attachWatch(sessionID: localID)
                return .switched
            }
            return .unchanged
        }
        guard confirmsForegroundProcess(record, localID: localID, previous: previous) else { return nil }
        let marked = forkExternalIDs[localID]?.contains(next.lowercased()) == true
        let inUse = record.status == .busy || record.status == .waiting
        let returning = session.originalExternalSessionID.map { Self.sameSessionID($0, next) } == true
            || session.supersededExternalSessionIDs?.contains(where: { Self.sameSessionID($0, next) }) == true
        let known = !marked && !inUse && !returning && workspace.sessions.contains {
            $0.id != localID && $0.provider == .claude && $0.effectiveKind == .chat &&
                (Self.sameSessionID($0.originalExternalSessionID ?? "", next) ||
                 Self.sameSessionID($0.confirmedExternalSessionID ?? "", next))
        }
        let foreignOriginal = previous == nil && Self.runsInOtherForegroundProcess(
            sessionID: current, ownProcessID: record.pid, records: foregroundRecordsLookup(current),
            isBeingTerminated: { [isBeingTerminated] in isBeingTerminated($0, localID) })
        guard marked || returning || inUse || current.isEmpty || foreignOriginal || known else {
            pendingExternalIDs[localID] = next
            return .deferred
        }
        guard setExternalSessionID(localID: localID, newID: next, adoptRecord: false,
                                   confirmedProfile: record.profileName) else { return .deferred }
        pendingExternalIDs[localID] = nil
        return .switched
    }

    private func confirmsForegroundProcess(_ record: ClaudeSessionRecord, localID: UUID,
                                           previous: ClaudeSessionRecord?) -> Bool {
        guard record.kind == "interactive", record.jobID == nil, record.status != nil,
              !record.sessionID.isEmpty, !record.sessionID.contains("/"), let stamp = record.procStart,
              !isBeingTerminated(record.pid, localID),
              !states.keys.contains(where: { $0 != localID && terminalProcessID($0) == record.pid }),
              let identity = foregroundIdentity(localID, record.pid), identity.profile == record.profileName,
              ClaudeSessionRegistry.parseProcStartCandidates(stamp).contains(where: {
                  abs($0.timeIntervalSince(identity.start)) < 2
              }),
              let updated = record.statusUpdatedAt, updated >= identity.start.addingTimeInterval(-2),
              updated >= (previous?.statusUpdatedAt ?? .distantPast) else { return false }
        return true
    }

    /// Nimmt `id` aus der Fork-Merkliste des Chats (LR-AK-020).
    func releaseForkMark(localID: UUID, id: String) {
        guard forkExternalIDs[localID]?.remove(id.lowercased()) != nil else { return }
        if forkExternalIDs[localID]?.isEmpty == true { forkExternalIDs[localID] = nil }
    }

    func bindExternalSessionID(localID: UUID, event: ClaudeHookEvent) {
        guard let newID = event.sessionID, !newID.isEmpty else { return }
        let workspace = store.loadWorkspace()
        let currentID = workspace.sessions.first(where: { $0.id == localID })?.externalSessionID
        let isReplacement = currentID.map { !$0.isEmpty && !Self.sameSessionID($0, newID) && event.source != "fork" } ?? false
        // Ein Resume im laufenden Terminal braucht denselben Prozessbeleg wie
        // ein Fork. Ohne Registry gelten weiter die bisherigen Hook-Regeln.
        if isReplacement, event.source == "resume", usesRegistryBinding(localID, candidate: newID) {
            markForkAndCheckRegistry(localID: localID, newID: newID)
            return
        }
        if isReplacement, event.source == "clear", usesRegistryBinding(localID) {
            pendingExternalIDs[localID] = newID
            checkCachedFork(localID: localID, id: newID)
            return
        }
        let runsElsewhere = isReplacement && Self.runsInOtherForegroundProcess(
            sessionID: currentID ?? "", ownProcessID: terminalProcessID(localID),
            records: foregroundRecordsLookup(currentID ?? ""),
            isBeingTerminated: { [isBeingTerminated] in isBeingTerminated($0, localID) })
        // Dateisystem nur befragen, wo die Regel es wirklich braucht.
        let needsFileCheck = isReplacement && !runsElsewhere
        let currentExists = needsFileCheck
            && transcriptExists(localID: localID, externalID: currentID ?? "", transcriptPath: nil)
        let newExists = currentExists
            && transcriptExists(localID: localID, externalID: newID, transcriptPath: event.transcriptPath)
        let decision = Self.externalIDBindingDecision(
            currentID: currentID,
            newID: newID,
            source: event.source,
            newTranscriptExists: newExists,
            currentTranscriptExists: currentExists,
            currentIDRunsInOtherProcess: runsElsewhere
        )
        if runsElsewhere, decision == .bind {
            Logger.claudeBinding.notice("binding_foreign_id_replaced localID=\(localID.uuidString, privacy: .public) foreign=\(currentID ?? "nil", privacy: .public) new=\(newID, privacy: .public)")
        }
        switch decision {
        case .unchanged:
            pendingExternalIDs[localID] = nil
        case .bind:
            pendingExternalIDs[localID] = nil
            setExternalSessionID(localID: localID, newID: newID)
        case .ignoreFork:
            markForkAndCheckRegistry(localID: localID, newID: newID)
        case .postpone:
            guard forkExternalIDs[localID]?.contains(newID.lowercased()) != true else { return }
            pendingExternalIDs[localID] = newID
            Logger.claudeBinding.notice("binding_postponed localID=\(localID.uuidString, privacy: .public) current=\(currentID ?? "nil", privacy: .public) new=\(newID, privacy: .public) source=\(event.source ?? "nil", privacy: .public)")
        }
    }

    private func markForkAndCheckRegistry(localID: UUID, newID: String) {
        let key = newID.lowercased()
        forkExternalIDs[localID, default: []].insert(key)
        if pendingExternalIDs[localID]?.lowercased() == key { pendingExternalIDs[localID] = nil }
        checkCachedFork(localID: localID, id: newID)
        guard forkExternalIDs[localID]?.contains(key) == true else { return }
        Logger.claudeBinding.notice("binding_fork_ignored localID=\(localID.uuidString, privacy: .public) fork=\(newID, privacy: .public)")
    }

    /// Zurückgestellte ID: übernehmen, sobald sie einen echten Turn zeigt
    /// (Prompt, Tool, Stop) — dann schreibt sie nachweislich ein Transcript.
    /// Endet sie vorher, wird sie verworfen.
    func resolvePendingBinding(localID: UUID, event: ClaudeHookEvent) {
        guard let pendingID = pendingExternalIDs[localID], event.sessionID == pendingID,
              forkExternalIDs[localID]?.contains(pendingID.lowercased()) != true else { return }
        switch event.hookEventName {
        case .sessionEnd:
            pendingExternalIDs[localID] = nil
            if !usesRegistryBinding(localID) { forkExternalIDs[localID] = nil }
            Logger.claudeBinding.info("binding_postponed_dropped localID=\(localID.uuidString, privacy: .public) id=\(pendingID, privacy: .public)")
        case .userPromptSubmit, .preToolUse, .postToolUse, .postToolUseFailure,
             .permissionRequest, .stop:
            if usesRegistryBinding(localID) {
                checkCachedFork(localID: localID, id: pendingID)
            } else {
                pendingExternalIDs[localID] = nil
                setExternalSessionID(localID: localID, newID: pendingID)
            }
        case .sessionStart, .notification, .other, .taskCreated, .taskCompleted:
            break
        }
    }

    func transcriptExists(localID: UUID, externalID: String, transcriptPath: String?) -> Bool {
        if let transcriptExistsOverride {
            return transcriptExistsOverride(localID, externalID, transcriptPath)
        }
        if let transcriptPath, FileManager.default.fileExists(atPath: transcriptPath) {
            return true
        }
        let workspace = store.loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == localID }),
              let project = workspace.projects.first(where: { $0.id == session.projectID }) else {
            return false
        }
        // Ohne Glob-Fallback: läuft auf dem MainActor, und der Glob listet
        // jeden Projekt-Ordner aller Profil-Roots (Review 2026-10-02). Stufe 1
        // deckt alle Profile ab; der Hook-Pfad oben den Rest.
        return AgentTranscriptLocator.locate(
            provider: .claude, externalSessionID: externalID, cwd: project.path,
            globFallback: false) != nil
    }

    @discardableResult
    func setExternalSessionID(localID: UUID, newID: String, adoptRecord: Bool = true,
                              confirmedProfile: String? = nil) -> Bool {
        do {
            var didChange = false
            if let confirmedProfile {
                didChange = try store.bindForegroundConversation(localID: localID, newID: newID, profile: confirmedProfile)
            } else {
                try store.updateSession(id: localID) { session in
                    guard !Self.sameSessionID(session.externalSessionID ?? "", newID) else { return }
                    session.externalSessionID = newID
                    didChange = true
                }
            }
            if didChange {
                // Crash-safe: das Binding ist die wichtigste Einzelmutation —
                // geht es im Debounce-Fenster verloren, ist die Session nach
                // App-Tod eine unsichtbare Waise (Review-Befund 2026-07-13).
                store.flushNow(reason: "binding")
                releaseForkMark(localID: localID, id: newID)
                if confirmedProfile != nil { ClaudeBackgroundTaskMonitor.shared.forget(sessionID: localID) }
                terminalExternalIDUpdater(localID, newID)
                activityStore.setTranscriptDetail(nil, for: localID)
                activityStore.setAwaiting(nil, toolName: nil, for: localID)
                attachWatch(sessionID: localID, externalID: newID)
                if adoptRecord { adoptRegistryRecord(sessionID: localID) }
            }
            return didChange
        } catch {
            Logger.claudeBinding.warning("binding_launch_set_failed localID=\(localID.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
