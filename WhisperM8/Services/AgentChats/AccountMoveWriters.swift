import Foundation

/// Nur der Umzug prüft auch Hintergrundprozesse. Ein laufender Worker
/// darf den Start zum Anhängen erlauben, aber keinen Wechsel des Verlaufsorts.
enum AccountMoveWriters {
    static func records(roots: [ClaudeSessionRegistry.Root],
                        alive: ClaudeSessionRegistry.LivenessCheck = ClaudeSessionRegistry.isProcessAlive,
                        processStart: (Int32) -> Date? = ProcessStartTime.of(pid:)) -> [ClaudeSessionRecord] {
        var records = ClaudeSessionRegistry.scan(roots: roots, isAlive: alive)
        for root in roots {
            let url = SupervisorRosterReader.rosterURL(configDir: root.url.deletingLastPathComponent())
            guard let data = try? Data(contentsOf: url) else { continue }
            let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            for worker in SupervisorRosterReader.workers(fromRosterData: data) {
                guard worker.pid > 0, alive(worker.pid, worker.procStart) else { continue }
                // startedAt ist kein zugesicherter OS-Prozessstempel. Bei alten
                // Einträgen ohne lesbaren procStart ist nur ein Start NACH dem
                // Schreiben der PID ein sicherer Gegenbeleg (mit Rundungspuffer).
                if worker.procStart.map({ ClaudeSessionRegistry.parseProcStartCandidates($0).isEmpty }) ?? true,
                   let saved, let actual = processStart(worker.pid), actual.timeIntervalSince(saved) > 2 { continue }
                // Während eines Respawn kann die App noch die alte ID führen.
                for id in [worker.sessionID, worker.forkedFromSessionID].compactMap({ $0 }) where !id.isEmpty {
                    records.append(.init(profileName: root.profileName, pid: worker.pid, sessionID: id, kind: "bg"))
                }
            }
        }
        return records
    }

    static func message(_ reason: String, stopped: Bool) -> String {
        stopped ? reason + " " + String(localized: "The chat remains stopped.") : reason
    }

    static func liveRecords() async -> [ClaudeSessionRecord] {
        guard AppInstance.isAppBundleProcess else { return [] }
        return await Task.detached { records(roots: ClaudeSessionRegistry.roots()) }.value
    }
}

extension AccountMoveWriters {
    /// Ein Abzug für alle Kandidaten eines Prüfschritts, auch ohne Statusbeobachter.
    struct Snapshot: Sendable {
        let records: [String: [ClaudeSessionRecord]]
        let scheduled: Set<String>?
        let ledger: ProcessTerminationLedger

        init(records: [ClaudeSessionRecord] = [], scheduled: Set<String>? = [], ledger: ProcessTerminationLedger = .shared) {
            self.records = Dictionary(grouping: records, by: { $0.sessionID.lowercased() })
            self.scheduled = scheduled
            self.ledger = ledger
        }

        func block(_ id: UUID, external: String?, ownPID: pid_t? = nil) -> AccountMovePlanner.SkipReason? {
            guard let key = external?.lowercased(), !key.isEmpty else { return nil }
            if records[key]?.contains(where: \.isBackground) == true { return .backgroundWriter }
            guard let scheduled else { return .scheduleUnavailable }
            return AccountMoveFacts.hasWriter(id, external: key, ownPID: ownPID, records: records[key] ?? [],
                scheduled: scheduled.contains(key), ledger: ledger) ? .externalWriter : nil
        }

        @MainActor func previewBlock(_ session: AgentChatSession) -> AccountMovePlanner.SkipReason? {
            let controller = AppInstance.isAppBundleProcess ? AgentTerminalRegistry.shared.controller(for: session.id) : nil
            return block(session.id, external: session.externalSessionID,
                         ownPID: controller?.isRunning == true ? controller?.processID : nil)
        }

        @MainActor func preventsMove(_ id: UUID, _ external: String?) -> Bool {
            block(id, external: external) != nil || AccountMoveFacts.liveWriter(id, external)
        }
    }

    @MainActor static func fresh() async -> Snapshot {
        await AccountSwitchCoordinator.RelocationDependencies.live.snapshot()
    }
}

extension AccountSwitchCoordinator.RelocationDependencies {
    @MainActor func snapshot() async -> AccountMoveWriters.Snapshot {
        let runs = try? await activeRuns()
        let records = await writers()
        return .init(records: records, scheduled: runs, ledger: ledger)
    }
}

extension AccountSwitchCoordinator.Dependencies {
    /// Auch der ältere Einzelwechsel darf weder einen fremden Schreiber stoppen
    /// noch nach einem blockierten Umzug einen zweiten Prozess anfordern.
    @MainActor func legacyWriterBlocks(_ ids: [UUID], beforeStop: Bool) async -> [UUID: String] {
        guard !ids.isEmpty else { return [:] }
        let snapshot = await relocation.snapshot()
        let requested = Set(ids)
        var blocked: [UUID: String] = [:]
        for session in workspace().sessions where requested.contains(session.id) {
            let id = session.id
            let own = beforeStop && isRunning(id) ? processID(id) : nil
            if let reason = snapshot.block(id, external: session.externalSessionID, ownPID: own) {
                blocked[id] = reason.label
            } else if !beforeStop && isRunning(id) {
                blocked[id] = AccountMovePlanner.SkipReason.running.label
            }
        }
        return blocked
    }
}
