import Foundation
import os

/// Status und Bindung der Antigravity-Chats aus agys Statuszeile (Plan
/// docs/plans/antigravity-chat.md, Paket 2). Die Brücke liefert je Chat den
/// letzten Zustand; hier wird er auf dieselben Signale abgebildet wie Claudes
/// Registry (agy meldet seinen Zustand ebenso selbst).
/// Urteil der Eingabe-Prüfung für agy-Chats (Grund für die CLI).
enum AntigravityInputVerdict: Equatable {
    case ready
    /// Arbeitet, startet, unbekannt oder nach dem Sicherheitsnetz.
    case notReady
    /// Freigabe oder Plan-Durchsicht offen.
    case awaitingDecision
    /// agy hat seit der letzten Bereit-Meldung in seine Sitzungsdatei geschrieben.
    case writtenSinceReady
    /// Konversation gebunden, ihre Sitzungsdatei fehlt.
    case conversationUnreadable
    /// Nach eigenem Enter oder einer Übernahme ohne Spur: agys nächste
    /// Statusmeldung steht aus.
    case awaitingStatus
}

extension AgentSessionStatusCoordinator {
    /// Darf in diesen agy-Tab etwas mit Enter (oder Shift+Tab, Ctrl+J) gehen?
    /// Nur, wenn agys Statuszeile in diesem Lauf zuletzt sicher „ruht“
    /// gemeldet hat und der Zustand dazu passt. Nicht bei offener Freigabe,
    /// Plan-Freigabe, Arbeit, unbekanntem Zustand, ohne Lebenszeichen seit dem
    /// Start oder nach dem Sicherheitsnetz (Plan antigravity-chat.md, Paket 3).
    func antigravityAcceptsInput(_ sessionID: UUID) -> Bool {
        antigravityInputVerdict(sessionID) == .ready
    }

    /// Wie `antigravityAcceptsInput`, mit Grund für die CLI.
    func antigravityInputVerdict(_ sessionID: UUID) -> AntigravityInputVerdict {
        guard antigravityBridge.isTracking(sessionID),
              let line = antigravityBridge.lastLine(for: sessionID) else { return .notReady }
        let lifecycle = lifecycleState(for: sessionID)
        guard Self.antigravityAcceptsInput(line: line, lifecycle: lifecycle) else {
            if case .awaitingInput? = lifecycle { return .awaitingDecision }
            return .notReady
        }
        guard !line.conversationIDInvalid else { return .notReady }
        // Lebenszeichen (Auflage D): Hat agy seit dem „ruht“ geschrieben
        // (neuer Schritt, etwa eine Freigabe), ist es nicht mehr sicher — auch
        // wenn die Statuszeile ausgefallen ist. Zwei `stat`, nur im Ereignis-Pfad.
        let conversation = antigravityBoundConversation(sessionID, line: line)
        let files = conversation.map {
            AntigravityStatusBridge.conversationFiles(conversationID: $0, home: antigravityHome)
        }
        switch AntigravityLifeSign.check(
            idleAt: antigravityBridge.lastEventDate(for: sessionID), conversationBound: conversation != nil,
            database: files?.database, wal: files?.wal, trace: antigravityWriteWatch.trace(for: sessionID)) {
        case .ok: return .ready
        case .written: return .writtenSinceReady
        case .unreadable: return .conversationUnreadable
        case .awaitingStatus: return .awaitingStatus
        }
    }

    /// Die App hat ein Enter in diesen agy-Tab geschickt: Bis agy danach eine
    /// Statusmeldung schreibt, gilt der Chat nicht als bereit.
    func antigravityInputSent(_ sessionID: UUID, at date: Date = Date()) {
        antigravityWriteWatch.noteSent(sessionID: sessionID, at: date)
    }

    /// Gebunden ist, was die Statuszeile dieses Laufs meldet; dann muss die
    /// Datei da sein. Die ID aus dem Workspace zählt nur, wenn ihre Datei noch
    /// existiert: Fehlt sie, startete agy frisch (ohne `--conversation`) und
    /// meldet bis zum ersten Auftrag keine ID — sonst bliebe der Chat gesperrt.
    func antigravityBoundConversation(_ sessionID: UUID, line: AntigravityStatusLine) -> String? {
        if let reported = line.conversationID { return reported }
        guard let stored = AntigravityConversationID.validated(
            store.loadWorkspace().sessions.first { $0.id == sessionID }?.externalSessionID),
            AntigravityStatusBridge.conversationFiles(conversationID: stored, home: antigravityHome).database != nil
        else { return nil }
        return stored
    }

    /// Wie lange eine Meldung „arbeitet“ fürs Diktat gilt, ohne dass sich
    /// Statusdatei oder agys Sitzungsdatei rühren.
    nonisolated static let antigravityBusyEvidenceSeconds: TimeInterval = 60

    /// Hat sich Statuszeile oder Sitzungsdatei in der letzten Minute gerührt?
    func antigravityRecentlyActive(_ sessionID: UUID, now: Date = Date()) -> Bool {
        let activity = antigravityBridge.lastLine(for: sessionID)
            .flatMap { antigravityBoundConversation(sessionID, line: $0) }
            .flatMap { antigravityConversationActivity($0) }
        let newest = [antigravityBridge.lastEventDate(for: sessionID), activity].compactMap { $0 }.max()
        guard let newest else { return false }
        return now.timeIntervalSince(newest) <= Self.antigravityBusyEvidenceSeconds
    }

    /// Diktat in einen agy-Tab (Auflage A): `nil` = darf hinein (das Enter
    /// regelt `LiveDictationChatWriter.submits`), sonst der Zustand, unter dem
    /// es in der Zwischenablage landet.
    func antigravityDictationBlock(_ sessionID: UUID) -> DictationChatState? {
        Self.antigravityDictationBlock(
            acceptsInput: antigravityAcceptsInput(sessionID),
            observation: antigravityBridge.isTracking(sessionID)
                ? antigravityBridge.lastLine(for: sessionID)?.observation : nil,
            lifecycle: lifecycleState(for: sessionID),
            recentlyActive: antigravityRecentlyActive(sessionID),
            writtenSinceStatus: antigravityWrittenSinceStatus(sessionID))
    }

    /// Hat agy nach seiner letzten Statusmeldung noch geschrieben? Die
    /// Schreibung, mit der agy einen Freigabe-Dialog öffnet, liegt 0,2 s vor
    /// „Dialog offen“ (D2); fällt die Statuszeile mitten im Turn aus, bleibt
    /// davon nur diese Spur.
    func antigravityWrittenSinceStatus(_ sessionID: UUID) -> Bool {
        guard let statusAt = antigravityBridge.lastEventDate(for: sessionID) else { return true }
        let limit = statusAt.addingTimeInterval(AntigravityLifeSign.tolerance)
        if let written = antigravityWriteWatch.trace(for: sessionID).lastWriteAt, written > limit { return true }
        if let line = antigravityBridge.lastLine(for: sessionID),
           let conversation = antigravityBoundConversation(sessionID, line: line),
           let wal = AntigravityStatusBridge.conversationFiles(conversationID: conversation, home: antigravityHome).wal,
           wal > limit {
            return true
        }
        return false
    }

    /// Pur: Text geht nur hinein, wenn agy sicher ruht oder die Statuszeile
    /// nachweislich „arbeitet“ meldet und der Chat noch als arbeitend gilt (nach
    /// dem Sicherheitsnetz nicht mehr; dann nur Text, nie Enter). Alles andere —
    /// offene Freigabe, Plan, unbekannt, ausgefallene Statuszeile — gilt als
    /// „wartet“; ohne jede Meldung oder beim Hochfahren als „startet“.
    /// „Arbeitet“ zählt nur mit frischem Lebenszeichen (letzte Minute): Fällt
    /// die Statuszeile aus, könnte agy längst einen Dialog zeigen. Dann kein
    /// Text, aber mit dem Hinweis „arbeitet noch“ (`stillWorking`).
    nonisolated static func antigravityDictationBlock(
        acceptsInput: Bool, observation: AntigravityStatusObservation?, lifecycle: AgentSessionLifecycleState?,
        recentlyActive: Bool, writtenSinceStatus: Bool = false
    ) -> DictationChatState? {
        if acceptsInput { return nil }
        // „Arbeitet“ nur, solange agy nach seiner letzten Statusmeldung nicht
        // weitergeschrieben hat (sonst könnte ein Dialog offen sein).
        if observation == .busy, lifecycle == .working {
            return recentlyActive && !writtenSinceStatus ? nil : .stillWorking
        }
        if observation == nil || observation == .starting { return .starting }
        return .awaitingInput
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

    /// Letzte Änderung von agys Sitzungsdatei (Test-Naht über `antigravityHome`).
    func antigravityConversationActivity(_ conversationID: String) -> Date? {
        AntigravityStatusBridge.conversationActivity(conversationID: conversationID, home: antigravityHome)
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
        // Neuer Prozess: keine Spur eines früheren Laufs (falls ein Ende verpasst wurde).
        if fresh { antigravityWriteWatch.stop(sessionID: sessionID) }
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
        antigravityWriteWatch.stop(sessionID: sessionID)
    }

    /// Übernahme beim Neustart: die Spur der alten App fortsetzen. Ohne Spur
    /// (älteres Manifest) gesperrt bis zur nächsten Statusmeldung.
    func antigravityWriteTraceAdopted(sessionID: UUID, conversationID: String?, trace: AntigravityWriteTrace?) {
        if let sent = trace?.lastSentAt { antigravityWriteWatch.noteSent(sessionID: sessionID, at: sent) }
        guard let conversationID = AntigravityConversationID.validated(conversationID) else { return }
        antigravityWriteWatch.watch(sessionID: sessionID, conversationID: conversationID, adopted: trace)
        if trace == nil { antigravityWriteWatch.markUnknown(sessionID: sessionID) }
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
        // Schreibungen der gebundenen Konversation beobachten (`/clear` gibt
        // eine neue ID und damit eine neue Spur).
        if let line, let conversation = antigravityBoundConversation(sessionID, line: line) {
            antigravityWriteWatch.watch(sessionID: sessionID, conversationID: conversation)
        }
        if let statusAt = antigravityBridge.lastEventDate(for: sessionID) {
            antigravityWriteWatch.noteStatus(sessionID: sessionID, at: statusAt)
        }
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
        let home = antigravityHome
        // Das Datum der Sitzungsdatei abseits des Main Threads lesen.
        Task.detached(priority: .utility) { [weak self] in
            let stale = working.filter { item in
                let activity = item.conversationID.flatMap {
                    AntigravityStatusBridge.conversationActivity(conversationID: $0, home: home)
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
