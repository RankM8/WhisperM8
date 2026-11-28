import Foundation
import os

/// Status und Bindung der Antigravity-Chats aus agys Statuszeile (Plan
/// docs/plans/antigravity-chat.md, Paket 2). Die Brücke liefert je Chat den
/// letzten Zustand; hier wird er auf dieselben Signale abgebildet wie Claudes
/// Registry (agy meldet seinen Zustand ebenso selbst).
extension AgentSessionStatusCoordinator {
    /// Settings-Argumente für den Start (`--settings <datei>`); leer, wenn die
    /// Datei nicht geschrieben werden konnte (der Chat bleibt dann ohne Status).
    func prepareAntigravityLaunch(sessionID: UUID) -> [String] {
        guard let path = antigravityBridge.prepareLaunch(localSessionID: sessionID) else { return [] }
        return ["--settings", path]
    }

    /// Start oder Übernahme: Statusdatei lesen, Startfrist armieren (meldet
    /// agy nichts, wird der Chat nach der Frist „bereit“, nie „arbeitet“).
    func antigravityTrackingStarted(sessionID: UUID, graceSeconds: TimeInterval?) {
        antigravityBridge.startTracking(localSessionID: sessionID)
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
        guard let signal = Self.antigravitySignal(for: line, interrupted: interrupted) else { return }
        apply(signal, to: sessionID)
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
        var anyTracked = false
        for session in workspace.sessions where session.provider == .antigravity && bridge.isTracking(session.id) {
            anyTracked = true
            guard lifecycleState(for: session.id) == .working else { continue }
            let activity = session.externalSessionID.flatMap {
                AntigravityStatusBridge.conversationActivity(conversationID: $0)
            }
            if AntigravityStatusBridge.isStale(lastEventAt: bridge.lastEventDate(for: session.id),
                                               conversationActivity: activity, now: now) {
                Logger.agentStore.notice("agy_status_stale session=\(session.id.uuidString, privacy: .public)")
                apply(.turnAborted, to: session.id)
            }
        }
        if !anyTracked { AntigravityStaleWorkingCheck.shared.stop() }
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
