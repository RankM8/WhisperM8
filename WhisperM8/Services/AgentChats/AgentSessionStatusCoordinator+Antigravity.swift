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
    /// Konversation gebunden, ihre Sitzungsdatei fehlt oder ist nicht lesbar.
    case conversationUnreadable
    /// Uhr zurückgestellt oder eine Zeit in der Zukunft.
    case clockUnsure
    /// Nach eigenem Enter: agys nächste Statusmeldung steht aus.
    case awaitingStatus
    /// Übernahme ohne Spur beim Neustart: Seitdem hat agy nichts gemeldet. Ein
    /// ruhender agy meldet von selbst nichts; dann braucht es eine Taste im Tab.
    case awaitingStatusAfterRestart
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

    /// Wie `antigravityAcceptsInput`, mit Grund für die CLI. Eine Ablehnung
    /// wegen „geschrieben“ steht mit Regel und Zeiten im Log.
    /// - Parameter logsRefusal: `false` bei Anstößen der App ohne Absender
    ///   (Statusmeldung, Minuten-Prüfung); dort stünde sonst jede Minute dasselbe.
    func antigravityInputVerdict(_ sessionID: UUID, logsRefusal: Bool = true) -> AntigravityInputVerdict {
        guard antigravityBridge.isTracking(sessionID),
              let line = antigravityBridge.lastLine(for: sessionID) else { return .notReady }
        // Zuerst, damit jede Prüfung die Uhren misst, auch wenn sie früher endet.
        let clock = antigravityBridge.clockState(for: sessionID)
        let lifecycle = lifecycleState(for: sessionID)
        guard Self.antigravityAcceptsInput(line: line, lifecycle: lifecycle) else {
            if case .awaitingInput? = lifecycle { return .awaitingDecision }
            return .notReady
        }
        guard !line.conversationIDInvalid else { return .notReady }
        // Lebenszeichen (Auflage D): Hat agy seit dem „ruht“ geschrieben
        // (neuer Schritt, etwa eine Freigabe), ist es nicht mehr sicher — auch
        // wenn die Statuszeile ausgefallen ist. Drei `lstat` (mit
        // nur gemerkter ID sechs), nur im Ereignis-Pfad.
        let conversation = antigravityBoundConversation(sessionID, line: line)
        let files = conversation.map {
            AntigravityStatusBridge.conversationFiles(conversationID: $0, home: antigravityHome,
                                                      fileTime: antigravityBridge.readFileTime)
        }
        let idleAt = antigravityBridge.lastEventDate(for: sessionID)
        let trace = antigravityWriteWatch.trace(for: sessionID)
        let now = antigravityBridge.now()
        switch AntigravityLifeSign.check(idleAt: idleAt, conversationBound: conversation != nil,
                                         database: files?.database, wal: files?.wal, trace: trace,
                                         walReadable: files?.walReadable ?? true,
                                         clockReliable: clock == .reliable, now: now) {
        case .ok: return .ready
        case .written(let evidence):
            if logsRefusal {
                noteAntigravityWrittenRefusal(sessionID, .init(
                    evidence: evidence, idleAt: idleAt, database: files?.database, wal: files?.wal, trace: trace))
            }
            return .writtenSinceReady
        case .clockUnsure:
            if logsRefusal {
                // Uhr sicher: Dann liegt eine der Zeiten in der Zukunft.
                let latest = [idleAt, files?.database, files?.wal, trace.lastWriteAt, trace.walUnlinkedAt]
                    .compactMap { $0 }.max()
                antigravityBridge.noteClockRefusal(sessionID, clock: clock,
                                                   ahead: latest.map { $0.timeIntervalSince(now) })
            }
            return .clockUnsure
        case .unreadable: return .conversationUnreadable
        case .awaitingStatus:
            return trace.blockedUntilStatusAfter == nil ? .awaitingStatus : .awaitingStatusAfterRestart
        }
    }

    /// Dieselbe Ablehnung je Chat höchstens einmal je Sekunde: Ein Senden
    /// prüft mehrfach, „Eingabe leeren“ vor jedem Stoß.
    private func noteAntigravityWrittenRefusal(_ sessionID: UUID, _ refusal: AntigravityLifeSign.Refusal) {
        if let last = antigravityLoggedRefusal[sessionID], last.refusal == refusal,
           last.at.duration(to: .now) < .seconds(1) { return }
        antigravityLoggedRefusal[sessionID] = (refusal, .now)
        logAntigravityWritten(sessionID, refusal.logLine)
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
    /// Ein Lesefehler heißt nicht „fehlt“: Die Prüfung endet dann bei „nicht lesbar“.
    func antigravityBoundConversation(_ sessionID: UUID, line: AntigravityStatusLine) -> String? {
        if let reported = line.conversationID { return reported }
        guard let stored = AntigravityConversationID.validated(
            store.loadWorkspace().sessions.first { $0.id == sessionID }?.externalSessionID)
        else { return nil }
        let files = AntigravityStatusBridge.conversationFiles(conversationID: stored, home: antigravityHome,
                                                              fileTime: antigravityBridge.readFileTime)
        return files.database != nil || !files.databaseReadable ? stored : nil
    }

    /// Text in einen agy-Tab (Diktat, Board-Chat, Cmd+V der App): `nil` = darf
    /// hinein (nur bei sicher „ruht“), sonst der Zustand, unter dem er in der
    /// Zwischenablage landet.
    func antigravityDictationBlock(_ sessionID: UUID) -> DictationChatState? {
        let verdict = antigravityInputVerdict(sessionID)
        // Seit dem Neustart still: Der Hinweis nennt den Ausweg im Chat.
        if verdict == .awaitingStatusAfterRestart { return .fieldNotFree(.awaitingStatusAfterRestart) }
        return Self.antigravityDictationBlock(
            acceptsInput: verdict == .ready,
            observation: antigravityBridge.isTracking(sessionID)
                ? antigravityBridge.lastLine(for: sessionID)?.observation : nil,
            lifecycle: lifecycleState(for: sessionID))
    }

    /// Pur: Text geht nur bei sicher „ruht“ hinein, auch ohne Enter. Eine
    /// offene Frage (agys `ask_question`) meldet die Statuszeile genau wie ein
    /// laufendes Werkzeug (`tool_use` ohne `tool_confirmation_pending`, gemessen
    /// mit 1.5.20), und `working` kann ihr gedrosselt vorausgehen. „Arbeitet“
    /// schließt einen Dialog also nie aus. Der Rest bestimmt nur den Hinweis.
    nonisolated static func antigravityDictationBlock(
        acceptsInput: Bool, observation: AntigravityStatusObservation?, lifecycle: AgentSessionLifecycleState?
    ) -> DictationChatState? {
        if acceptsInput { return nil }
        switch observation {
        case .waitingForPermission, .waitingForPlanReview: return .awaitingInput
        // Nach dem Sicherheitsnetz zeigt der Punkt kein „arbeitet“ mehr.
        case .busy where lifecycle == .working: return .stillWorking
        // Auch beim Start: agys Vertrauens-Dialog meldet `initializing`.
        case nil, .starting, .busy, .idle, .unknown: return .inputUncertain
        }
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
        antigravityLoggedRefusal[sessionID] = nil
    }

    /// Übernahme beim Neustart: die Spur der alten App fortsetzen. Ohne Spur
    /// (älteres Manifest, unsichere Uhr, selbst ohne Spur übernommen) gesperrt
    /// bis zu einer Statusmeldung nach der Übernahme, mit und ohne Konversation:
    /// Ein Enter der alten App ist dann nicht bekannt.
    func antigravityWriteTraceAdopted(sessionID: UUID, conversationID: String?, trace: AntigravityWriteTrace?) {
        if let sent = trace?.lastSentAt { antigravityWriteWatch.noteSent(sessionID: sessionID, at: sent) }
        if trace == nil {
            antigravityWriteWatch.markUnknown(sessionID: sessionID, now: antigravityAdoptionBlockTime(sessionID))
        }
        guard let conversationID = AntigravityConversationID.validated(conversationID) else { return }
        antigravityWriteWatch.watch(sessionID: sessionID, conversationID: conversationID, adopted: trace)
    }

    /// Ab wann eine Statusmeldung nach der Übernahme gilt: jetzt, mindestens
    /// aber die Zeit der Statusdatei, wie sie jetzt liegt. Die neue App liest
    /// diese Datei als ersten Stand; ging die Uhr zurück, läge ihre Zeit sonst
    /// nach „jetzt“ und höbe die Sperre auf, ohne dass agy etwas meldete.
    /// Freigeben kann die Sperre trotzdem jede spätere Meldung mit anderer
    /// Dateizeit (`AntigravityStatusBridge.statusIsNewSinceAdoption`).
    private func antigravityAdoptionBlockTime(_ sessionID: UUID) -> Date {
        let now = antigravityBridge.now()
        let statusFile = antigravityBridge.paths.statusFileURL(localSessionID: sessionID)
        guard let statusAt = AntigravityStatusBridge.statusFileModified(statusFile) else { return now }
        if statusAt > now {
            let aheadMs = Int((statusAt.timeIntervalSince(now) * 1000).rounded())
            Logger.agentStore.notice(
                "agy_adoption_lock_from_status_file session=\(sessionID.uuidString, privacy: .public) aheadMs=\(aheadMs, privacy: .public)")
        }
        return max(now, statusAt)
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
        var adoptionLockReleased = false
        if let statusAt = antigravityBridge.lastEventDate(for: sessionID) {
            adoptionLockReleased = antigravityWriteWatch.noteStatus(
                sessionID: sessionID, at: statusAt, now: antigravityBridge.now(),
                newSinceAdoption: antigravityBridge.statusIsNewSinceAdoption(sessionID))
            if let observation = line?.observation,
               [.busy, .waitingForPermission, .waitingForPlanReview].contains(observation) {
                antigravityLastWorkAt[sessionID] = statusAt
            }
        }
        // Ein beobachtetes Escape kurz vorher macht aus „ruht“ ein „abgebrochen“
        // (kein „fertig“); der Merker wird nur beim Wechsel nach „ruht“ verbraucht.
        let interrupted = line?.observation == .idle ? consumeInterruptMark(sessionID) : false
        if let signal = Self.antigravitySignal(for: line, interrupted: interrupted) {
            apply(signal, to: sessionID)
        }
        // Ruht agy jetzt sicher, Vorgemerktes zustellen. Sonst stieße nur ein
        // Turn-Ende an, und nach einer abgelehnten Freigabe, der Startfrist
        // oder dem Sicherheitsnetz käme keins. Fiel eben die Sperre der
        // Übernahme, auch sonst: Die Warteschlange räumt dann sofort die
        // Pille mit dem Ausweg oder nennt den neuen Grund.
        if adoptionLockReleased || antigravityInputVerdict(sessionID, logsRefusal: false) == .ready {
            deliverQueued(sessionID)
        }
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
        for session in tracked where antigravityInputVerdict(session.id, logsRefusal: false) == .ready {
            deliverQueued(session.id)
        }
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
