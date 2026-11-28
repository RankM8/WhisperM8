import Foundation
import os

/// Status und Bindung der Antigravity-Chats aus agys Statuszeile (Plan
/// docs/plans/antigravity-chat.md, Paket 2). Die Brücke liefert je Chat den
/// letzten Zustand; hier wird er auf dieselben Signale abgebildet wie Claudes
/// Registry (agy meldet seinen Zustand ebenso selbst).
extension AgentSessionStatusCoordinator {
    /// Darf in diesen agy-Tab etwas mit Enter (oder Shift+Tab, Ctrl+J) gehen?
    /// Nur, wenn agys Statuszeile in diesem Lauf zuletzt sicher „ruht“
    /// gemeldet hat und der Zustand dazu passt. Nicht bei offener Freigabe,
    /// Plan-Freigabe, Arbeit, unbekanntem Zustand, ohne Lebenszeichen seit dem
    /// Start oder nach dem Sicherheitsnetz (Plan antigravity-chat.md, Paket 3).
    func antigravityAcceptsInput(_ sessionID: UUID) -> Bool {
        guard antigravityBridge.isTracking(sessionID),
              let line = antigravityBridge.lastLine(for: sessionID),
              Self.antigravityAcceptsInput(line: line, lifecycle: lifecycleState(for: sessionID)) else { return false }
        // Lebenszeichen: Hat agy seine Sitzungsdatei nach der letzten
        // Statuszeile weiter beschrieben (neuer Schritt, etwa eine Freigabe),
        // ist das gemeldete „ruht“ nicht mehr sicher — auch wenn die
        // Statuszeile ausgefallen ist. Ein `stat`, nur im Ereignis-Pfad.
        let conversation = line.conversationID
            ?? store.loadWorkspace().sessions.first { $0.id == sessionID }?.externalSessionID
        let activity = conversation.flatMap { AntigravityStatusBridge.conversationActivity(conversationID: $0) }
        return Self.antigravityStatusIsFresh(lastEvent: antigravityBridge.lastEventDate(for: sessionID),
                                             conversationActivity: activity)
    }

    /// Wie lange nach der letzten Statuszeile agy seine Sitzungsdatei noch
    /// schreiben darf, ohne dass das „ruht“ verfällt (Abschluss des Turns).
    nonisolated static let antigravityFreshnessTolerance: TimeInterval = 3

    /// Pur: Ist das letzte „ruht“ jünger als agys letzte Sitzungsänderung?
    nonisolated static func antigravityStatusIsFresh(lastEvent: Date?, conversationActivity: Date?) -> Bool {
        guard let lastEvent else { return false }
        guard let conversationActivity else { return true }
        return conversationActivity <= lastEvent.addingTimeInterval(antigravityFreshnessTolerance)
    }

    /// Pur: Statuszeile und Zustand → darf getippt werden. Nicht, solange agy
    /// selbst Nachrichten vorgemerkt hat (es nähme sie gleich auf) oder ein
    /// Hintergrund-Befehl läuft (agy könnte danach von selbst weitermachen).
    nonisolated static func antigravityAcceptsInput(
        line: AntigravityStatusLine?, lifecycle: AgentSessionLifecycleState?
    ) -> Bool {
        guard let line, line.observation == .idle, line.pendingInputCount == 0, line.taskCount == 0 else {
            return false
        }
        switch lifecycle {
        case .ready?, .turnDone?: return true
        default: return false
        }
    }

    /// Settings-Argumente für den Start (`--settings <datei>`); leer, wenn die
    /// Datei nicht geschrieben werden konnte (der Chat bleibt dann ohne Status).
    func prepareAntigravityLaunch(sessionID: UUID) -> [String] {
        guard let path = antigravityBridge.prepareLaunch(localSessionID: sessionID) else { return [] }
        return ["--settings", path]
    }

    /// Start oder Übernahme: Statusdatei lesen, Startfrist armieren (meldet
    /// agy nichts, wird der Chat nach der Frist „bereit“, nie „arbeitet“).
    /// - Parameter fresh: neuer Prozess — ein Stand aus einem früheren Lauf
    ///   zählt nicht (bei einer Übernahme läuft derselbe Prozess weiter).
    func antigravityTrackingStarted(sessionID: UUID, graceSeconds: TimeInterval?, fresh: Bool) {
        antigravityBridge.startTracking(localSessionID: sessionID, fresh: fresh)
        scheduleLaunchGrace(sessionID: sessionID, seconds: graceSeconds)
        AntigravityStaleWorkingCheck.shared.start { [weak self] in self?.checkStaleAntigravityWork() }
    }

    /// Prozess beendet: Beobachtung aus, Status- und Settings-Datei weg —
    /// auch wenn der Chat nie beobachtet wurde (Ende in der Lücke einer
    /// Übergabe) oder schon nicht mehr im Workspace steht (gelöscht, bevor der
    /// Prozess endete). Deshalb ohne Blick in den Workspace; für andere Chats
    /// ist es wirkungslos (keine Dateien, keine Beobachtung).
    func antigravityTrackingStopped(sessionID: UUID) {
        antigravityBridge.stopTracking(localSessionID: sessionID, removeFiles: true)
    }

    /// Die App hat den Prozess selbst beendet (Tab schließen, Neustart des
    /// Tabs, Archivieren); SwiftTerm meldet das nicht zurück.
    func antigravityStoppedByApp(sessionID: UUID) {
        antigravityTrackingStopped(sessionID: sessionID)
        apply(.processTerminated(exitCode: nil), to: sessionID)
    }

    /// Neuer Zustand aus der Statusdatei.
    func handleAntigravityStatus(sessionID: UUID, line: AntigravityStatusLine?) {
        bindAntigravityConversation(sessionID: sessionID, line: line)
        // Ein beobachtetes Escape kurz vorher macht aus „ruht“ ein „abgebrochen“
        // (kein „fertig“); der Merker wird nur beim Wechsel nach „ruht“ verbraucht.
        let interrupted = line?.observation == .idle ? consumeInterruptMark(sessionID) : false
        if let signal = Self.antigravitySignal(for: line, interrupted: interrupted) {
            apply(signal, to: sessionID)
        }
        // Ruht agy jetzt sicher, Vorgemerktes zustellen. Sonst stieße nur ein
        // Turn-Ende an, und nach einer abgelehnten Freigabe, der Startfrist
        // oder dem Sicherheitsnetz käme keins.
        if antigravityAcceptsInput(sessionID) { deliverQueued(sessionID) }
    }

    /// Pur: Zustand → Signal. `nil` = nichts tun (agy startet noch). Eine
    /// unlesbare Datei oder ein unbekannter Zustand beendet einen Lauf ohne
    /// „fertig“ (`turnAborted`): der Punkt ist dann nie grün.
    nonisolated static func antigravitySignal(
        for line: AntigravityStatusLine?, interrupted: Bool
    ) -> AgentSessionSignal? {
        guard let line else { return .turnAborted }
        switch line.observation {
        case .starting: return nil
        case .busy: return .registryStatus(.busy)
        case .waitingForPermission: return .registryStatus(.waiting(.permission))
        case .waitingForPlanReview: return .registryStatus(.waiting(.planApproval))
        case .idle: return .registryStatus(.idle(interrupted: interrupted))
        case .unknown: return .turnAborted
        }
    }

    /// Die Sitzung, die agy im eigenen Tab meldet, an den Chat binden. Wechselt
    /// sie (`/clear` beginnt eine neue Konversation), gilt die neue.
    private func bindAntigravityConversation(sessionID: UUID, line: AntigravityStatusLine?) {
        guard let conversationID = line?.conversationID else { return }
        do {
            if try store.bindAntigravityConversation(localSessionID: sessionID, conversationID: conversationID) != nil {
                Logger.agentStore.info(
                    "agy_conversation_bound session=\(sessionID.uuidString, privacy: .public) conversation=\(conversationID, privacy: .public)")
            }
        } catch {
            Logger.agentStore.error(
                "agy_conversation_bind_failed session=\(sessionID.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }
    }

    /// Eine Minute nach dem App-Start Reste vom letzten Lauf wegräumen (nur in
    /// der echten App; ein Testlauf löschte sonst Dateien der laufenden App).
    func scheduleAntigravityStartupCleanup(after seconds: TimeInterval = 60) {
        guard AppInstance.isAppBundleProcess else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self?.antigravityBridge.removeUntrackedFiles()
        }
    }

    /// Sicherheitsnetz: Ein Chat, der „arbeitet“, ohne dass sich Statuszeile
    /// oder agys Sitzungsdatei seit zehn Minuten rühren, gilt nicht mehr als
    /// arbeitend (agy schaltet die Statuszeile nach 30 Fehlern ab).
    func checkStaleAntigravityWork(now: Date = Date()) {
        let bridge = antigravityBridge
        let workspace = store.loadWorkspace()
        let tracked = workspace.sessions.filter { $0.provider == .antigravity && bridge.isTracking($0.id) }
        if tracked.isEmpty { AntigravityStaleWorkingCheck.shared.stop() }
        // Zweiter Anstoß für Vorgemerktes, falls ein Übergang verpasst wurde.
        for session in tracked where antigravityAcceptsInput(session.id) { deliverQueued(session.id) }
        let working = tracked.filter { lifecycleState(for: $0.id) == .working }
            .map { (id: $0.id, conversationID: $0.externalSessionID, lastEvent: bridge.lastEventDate(for: $0.id)) }
        guard !working.isEmpty else { return }
        // Das Datum der Sitzungsdatei abseits des Main Threads lesen.
        Task.detached(priority: .utility) { [weak self] in
            let stale = working.filter { item in
                let activity = item.conversationID.flatMap {
                    AntigravityStatusBridge.conversationActivity(conversationID: $0)
                }
                return AntigravityStatusBridge.isStale(lastEventAt: item.lastEvent, conversationActivity: activity, now: now)
            }.map(\.id)
            guard !stale.isEmpty else { return }
            await MainActor.run {
                guard let self else { return }
                for id in stale where self.lifecycleState(for: id) == .working {
                    Logger.agentStore.notice("agy_status_stale session=\(id.uuidString, privacy: .public)")
                    self.apply(.turnAborted, to: id)
                }
            }
        }
    }

}

/// Minütlicher Takt für das Sicherheitsnetz, nur solange Antigravity-Chats
/// beobachtet werden.
@MainActor
final class AntigravityStaleWorkingCheck {
    static let shared = AntigravityStaleWorkingCheck()
    private var timer: Timer?

    func start(_ tick: @escaping @MainActor () -> Void) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}
