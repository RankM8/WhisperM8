import Foundation

/// Nur der Umzug prüft auch Hintergrundprozesse. Ein laufender Worker
/// darf den Start zum Anhängen erlauben, aber keinen Wechsel des Verlaufsorts.
enum AccountMoveWriters {
    static func records(roots: [ClaudeSessionRegistry.Root],
                        alive: ClaudeSessionRegistry.LivenessCheck = ClaudeSessionRegistry.isProcessAlive) -> [ClaudeSessionRecord] {
        var records = ClaudeSessionRegistry.scan(roots: roots, isAlive: alive)
        for root in roots {
            let url = SupervisorRosterReader.rosterURL(configDir: root.url.deletingLastPathComponent())
            guard let data = try? Data(contentsOf: url) else { continue }
            for worker in SupervisorRosterReader.workers(fromRosterData: data) where worker.pid > 0 && alive(worker.pid, nil) {
                // Während eines Respawn kann die App noch die alte ID führen.
                for id in [worker.sessionID, worker.forkedFromSessionID].compactMap({ $0 }) where !id.isEmpty {
                    records.append(.init(profileName: root.profileName, pid: worker.pid, sessionID: id, kind: "bg"))
                }
            }
        }
        return records
    }

    static func liveRecords() async -> [ClaudeSessionRecord] {
        guard AppInstance.isAppBundleProcess else { return [] }
        return await Task.detached { records(roots: ClaudeSessionRegistry.roots()) }.value
    }
}
