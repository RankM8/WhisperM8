import Combine
import Foundation

/// Ephemeraler Speicher für `AgentSessionRuntimeStatus` pro `sessionID`.
/// Wird zur Laufzeit vom `AgentSessionRuntimeWatcher` gepflegt und von der
/// Sidebar (`SessionListButton`) zur Visualisierung beobachtet.
///
/// Bewusst nicht persistiert: nach App-Restart sind alle Sessions aus
/// Watcher-Sicht wieder „unbekannt" — der `AgentChatStatus` (`.running`/
/// `.closed`) auf der persistierten `AgentChatSession` bleibt die einzige
/// dauerhafte Wahrheit.
@MainActor
final class AgentSessionRuntimeStatusStore: ObservableObject {
    @Published private(set) var statuses: [UUID: AgentSessionRuntimeStatus] = [:]
    // Ein erneuter Eingriff im selben Chat ist ein neuer Fall, auch nach kurzer Arbeit dazwischen.
    private(set) var attentionEvents: [UUID: UUID] = [:]

    func status(for sessionID: UUID) -> AgentSessionRuntimeStatus? {
        statuses[sessionID]
    }

    /// Per-Item-Publisher für die Sidebar-Rows: emittiert nur Änderungen
    /// DIESER Session (removeDuplicates filtert fremde Ticks). @Published
    /// liefert beim Subscriben synchron den aktuellen Wert.
    ///
    /// Bewusst Combine statt einer @Observable-Migration des Stores:
    /// Observation trackt nur property-genau — `statuses` ist EINE Property,
    /// jede Mutation würde weiterhin alle lesenden Rows invalidieren.
    func statusPublisher(for sessionID: UUID) -> AnyPublisher<AgentSessionRuntimeStatus?, Never> {
        $statuses
            .map { $0[sessionID] }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func setStatus(_ status: AgentSessionRuntimeStatus, for sessionID: UUID) {
        if statuses[sessionID] == status { return }
        // Signpost-EVENT (kein Intervall): zählt die tatsächlichen
        // @Published-Mutationen — also die Re-Render-Trigger der
        // Sidebar-Rows. Soll: ein Event pro echtem Statuswechsel, null
        // Events bei stabilem Status (in Instruments als Event-Dichte
        // ablesbar).
        PerfSignposts.sidebar.emitEvent("sidebar.statusChanged")
        attentionEvents[sessionID] = (status == .awaitingInput || status == .errored) ? UUID() : nil
        statuses[sessionID] = status
    }

    func clear(sessionID: UUID) {
        // Wie `setStatus`: ohne Eintrag kein Write — sonst feuert `@Published`
        // für einen No-op an alle Beobachter.
        guard statuses[sessionID] != nil else { return }
        attentionEvents[sessionID] = nil
        statuses.removeValue(forKey: sessionID)
    }

    func clearAll() {
        guard !statuses.isEmpty else { return }
        attentionEvents.removeAll()
        statuses.removeAll()
    }
}

/// Polled-File-Watcher, der für jede aktive Session deren Transcript-File tailt
/// und daraus den `AgentSessionRuntimeStatus` ableitet. Bei erkanntem Turn-End
/// triggert er den Auto-Naming-Pfad via `onTurnFinished`.
///
/// Bewusst kein FSEventStream: Pollen mit ~1.5 s Intervall reicht für die
/// P2: Event-getrieben mit Poll-Fallback. Pro aktiver Transcript-Datei hängt
/// eine vnode-`FileEventSource` (Write/Extend → sofortiger, debounced Poll;
/// Delete/Rename → Re-Arm beim nächsten Tick). Der 1,5-s-Timer bleibt mit
/// drei Restaufgaben: URL-Resolution für Sessions ohne Datei, zeitbasierte
/// Status-Eskalation (stat-first: 1 stat()-Syscall statt 64-KB-Read) und
/// mtime-Fallback für verpasste Kernel-Events.
///
/// Bewusst vnode-Sources statt FSEvents für den Status: FSEvents coalesced
/// und beobachtet Subtrees — für die punktgenaue Datei-Beobachtung hier wäre
/// beides schädlich (der Scan-Trigger `AgentDirectoryEventMonitor` will
/// genau das und nutzt FSEvents). Kill-Switch ohne Rebuild:
/// `defaults write com.whisperm8.app agentEventDrivenWatchEnabled -bool NO`.
@MainActor
final class AgentSessionRuntimeWatcher {
    /// Tail-Größe pro Poll. Eine Claude-Assistant-Message kann mehrere KB groß
    /// sein (Tool-Use-Blöcke!), daher großzügig dimensioniert.
    nonisolated static let tailReadBytes: Int = 64 * 1024
    nonisolated static let pollInterval: TimeInterval = 1.5
    /// Coalescing-Fenster für vnode-Events — JSONL-Appends kommen in Bursts,
    /// ein Read pro Burst reicht.
    nonisolated static let eventDebounce: Duration = .milliseconds(180)
    /// Codex-URL-Resolution ist ein rekursiver ~/.codex/sessions-Walk —
    /// bei fehlender Datei nur jeden 4. Tick erneut versuchen.
    nonisolated static let resolveCooldownTicks = 3

    /// Pfade aller aktuell live-gewatchten Transcripts — der FSEvents-
    /// Scan-Trigger filtert sie heraus (aktive In-App-Sessions schreiben
    /// sekündlich und würden sonst dauerhaft Scans auslösen).
    static private(set) var sharedWatchedTranscriptPaths: Set<String> = []

    /// Meldet jede Transcript-Entscheidung an den Koordinator — der Watcher
    /// schreibt selbst KEINEN Status mehr. `decision.turnFinished == true`
    /// signalisiert ein frisch erkanntes Turn-Ende (Auto-Naming/`lastTurnAt`).
    /// Kein Callback bei „keine Meinung" (fehlende Datei / kein Event) — der
    /// frühere `.working`-Default an dieser Stelle war der Kern des
    /// „neuer Chat pulsiert"-Bugs.
    var onDecision: ((UUID, AgentTranscriptStatusDecider.Decision) -> Void)?

    /// Nur für Chats mit automatischen Ansagen den vorhandenen Ausschnitt auswerten.
    var onCalloutReset: ((UUID) -> Void)?
    var wantsCallouts: (UUID) -> Bool = { _ in false }
    var onCallout: ((UUID, CalloutObservation) -> Void)?

    /// Meldet eine geänderte Standzeile aus demselben Ausschnitt wie die Statusentscheidung.
    /// `nil` = nichts Verwertbares mehr im Tail (oder Datei weg).
    var onActivity: ((UUID, AgentSessionActivity?) -> Void)?

    /// PID des Prozesses im PTY eines Chats (Coordinator setzt sie). Nur für
    /// Codex gelesen: Codex schreibt während einer Antwort nichts ins Rollout,
    /// ob er arbeitet, entscheidet bei offenem Turn der Prozess
    /// (`CodexProcessLiveness`).
    var processIDProvider: (UUID) -> Int32? = { _ in nil }

    /// Meldet einen GEÄNDERTEN Ort (Hauptordner/Arbeitskopie, Branch;
    /// WM8-60) — aus demselben Tail-Read wie die Statusentscheidung. Ein
    /// Sprung in einen Unterordner ändert den Ort nicht und meldet nichts.
    var onWorkingCopy: ((UUID, AgentWorkingCopy) -> Void)?

    /// Meldet, wenn ein Chat an das Nutzungslimit stößt oder davon weg ist
    /// (`nil`) — WM8-69. Aus demselben Tail-Read, nur bei Änderung.
    var onUsageLimit: ((UUID, AgentUsageLimit?) -> Void)?

    /// Meldet neue native Nachrichten anderer Claude-Sitzungen (WM8-85), aus
    /// demselben Tail-Read; jede Nachricht genau einmal.
    var onPeerMessages: ((UUID, [ClaudePeerMessage]) -> Void)?

    private var watched: [UUID: WatchedSession] = [:]
    private var pollingSessionIDs: Set<UUID> = []
    /// Trailing-Edge: kam während eines laufenden Polls ein vnode-Event,
    /// wird die Session nach Abschluss SOFORT erneut gepollt — Events dürfen
    /// nicht verworfen werden (das alte Set-Verhalten hätte sie gedroppt).
    private var pendingRepoll: Set<UUID> = []
    /// Wer auf einen frischen Poll wartet (`refresh`), mit Zeitpunkt der
    /// Anfrage: nur ein Poll, der danach begann, erfüllt ihn.
    private var refreshWaiters: [UUID: [(requestedAt: Date, done: () -> Void)]] = [:]
    /// Coalescing für geplante Event-Polls (ein Task pro Burst).
    private var scheduledEventPolls: Set<UUID> = []
    private var eventSources: [UUID: FileEventSource] = [:]
    /// Einmal pro Init gelesen — Kill-Switch wirkt nach App-Neustart.
    private let eventDrivenEnabled = AppPreferences.shared.isAgentEventDrivenWatchEnabled
    private var pollTimer: Timer?

    // Phase-3-Test-Seams: Datei-IO als @Sendable-Closures (laufen off-main in
    // Task.detached). Defaults = die echten static-Helfer → Verhalten 1:1.
    private let statProvider: @Sendable (URL) -> AgentTranscriptFileStat?
    private let tailProvider: @Sendable (URL, Int) -> String?
    private let urlResolver: @Sendable (WatchedSession) -> URL?
    private let resolveOnFirstPoll: Bool
    /// `kill(pid, 0)` + Startzeit per sysctl, off-main im Poll (Mikrosekunden).
    private let livenessProvider: @Sendable (Int32?) -> CodexProcessLiveness

    init(
        onDecision: ((UUID, AgentTranscriptStatusDecider.Decision) -> Void)? = nil,
        resolveOnFirstPoll: Bool = false,
        statProvider: @escaping @Sendable (URL) -> AgentTranscriptFileStat? = { AgentSessionRuntimeWatcher.fileStat(at: $0) },
        tailProvider: @escaping @Sendable (URL, Int) -> String? = { AgentSessionRuntimeWatcher.readTail(at: $0, bytes: $1) },
        urlResolver: @escaping @Sendable (WatchedSession) -> URL? = { AgentSessionRuntimeWatcher.resolveTranscriptURL(for: $0) },
        livenessProvider: @escaping @Sendable (Int32?) -> CodexProcessLiveness = { CodexProcessLiveness.of(pid: $0) }
    ) {
        self.onDecision = onDecision
        self.resolveOnFirstPoll = resolveOnFirstPoll
        self.statProvider = statProvider
        self.tailProvider = tailProvider
        self.urlResolver = urlResolver
        self.livenessProvider = livenessProvider
    }

    deinit {
        pollTimer?.invalidate()
    }

    /// Beginnt das Tracking einer Session. Wenn `transcriptURL` zum Zeitpunkt
    /// des Aufrufs `nil` ist (Claude/Codex haben das File noch nicht angelegt
    /// oder die `externalSessionID` ist noch nicht gebunden), wird beim
    /// nächsten Poll erneut versucht zu lokalisieren.
    func watch(
        sessionID: UUID,
        provider: AgentProvider,
        externalSessionID: String?,
        cwd: String,
        priorTurnFinishedAt: Date?,
        usageLimit: AgentUsageLimit? = nil,
        confirmedProfile: String? = nil
    ) {
        var entry = watched[sessionID] ?? {
            var fresh = WatchedSession(
                id: sessionID,
                provider: provider,
                cwd: cwd,
                externalSessionID: externalSessionID,
                transcriptURL: nil,
                lastTurnFinishedAt: priorTurnFinishedAt
            )
            // Gespeichertes Limit vorbelegen: steht es nicht mehr im Verlauf,
            // meldet der erste Poll das Ende (sonst bliebe es stehen; Review M3).
            fresh.cachedUsageLimit = usageLimit
            return fresh
        }()
        entry.provider = provider
        entry.cwd = cwd
        // Umbindung (/clear, /resume): neue ID → altes Transcript samt Caches
        // und Event-Source verwerfen, sonst liest der Watcher weiter die alte
        // Datei (LR-AK-019).
        let rebound = watched[sessionID] != nil
            && externalSessionID != nil
            && (externalSessionID != entry.externalSessionID || confirmedProfile != entry.confirmedProfile)
        entry.confirmedProfile = confirmedProfile
        if let externalSessionID {
            entry.externalSessionID = externalSessionID
        }
        if rebound {
            onCalloutReset?(sessionID)
            entry.transcriptURL = nil
            entry.lastStat = nil
            entry.cachedLastEvent = nil
            entry.cachedActivity = nil
            entry.cachedWorkingCopy = nil
            entry.cachedQueuedOwnPrompts = 0
            entry.seenPeerMessageIDs = nil
            // Der laufende Poll gehört noch zur alten Generation. Direkt
            // nach ihm die neue Datei lesen, auch ohne weiteres Dateiereignis.
            if pollingSessionIDs.contains(sessionID) { pendingRepoll.insert(sessionID) }
            watched[sessionID] = entry
            detachEventSource(sessionID: sessionID)
        }
        if resolveOnFirstPoll && provider == .claude && pollingSessionIDs.contains(sessionID) { pendingRepoll.insert(sessionID) }
        if entry.transcriptURL == nil, !resolveOnFirstPoll || provider != .claude {
            entry.transcriptURL = resolveTranscriptURL(for: entry)
        }
        entry.generation += 1
        watched[sessionID] = entry
        attachEventSourceIfPossible(sessionID: sessionID)
        ensureTimer()

        // Sofortiger Tick, damit der Status nicht erst nach `pollInterval`
        // aufschlägt — wichtig fürs Erlebnis beim Wechseln zwischen Sessions.
        pollOne(sessionID: sessionID)
    }

    /// Der Store teilt einen Branchwechsel mit anderen Chats am selben Ort.
    /// Deren Vergleichswert muss mitziehen, sonst verschluckt ein anderer
    /// Chat den Rückwechsel zu seinem alten Branch. Kein zweiter Session-Scan.
    func updateSharedWorkingCopies(_ copies: [UUID: AgentWorkingCopy]) {
        for (id, copy) in copies where watched[id]?.cachedWorkingCopy?.path == copy.path {
            watched[id]?.cachedWorkingCopy = copy
        }
    }

    /// Aktuell beobachtete Transcript-URL (Tests, Diagnose).
    func confirmsStatusReply(_ id: UUID, since start: Date) -> Bool {
        guard let entry = watched[id], entry.cachedStatusReply, let stat = entry.lastStat else { return false }
        return stat.mtime >= start.addingTimeInterval(-1)
    }

    func transcriptURL(for sessionID: UUID) -> URL? {
        watched[sessionID]?.transcriptURL
    }

    func rereadQuestion(_ id: UUID) {
        guard watched[id] != nil else { return }
        watched[id]?.lastStat = nil
        if pollingSessionIDs.contains(id) {
            watched[id]?.generation += 1
            pendingRepoll.insert(id)
        } else { pollOne(sessionID: id) }
    }

    func unwatch(sessionID: UUID) {
        onCalloutReset?(sessionID)
        detachEventSource(sessionID: sessionID)
        watched.removeValue(forKey: sessionID)
        if watched.isEmpty {
            stopTimer()
        }
    }

    func setExternalSessionID(_ externalSessionID: String, for sessionID: UUID) {
        guard var entry = watched[sessionID] else { return }
        if entry.externalSessionID != externalSessionID { entry.cachedWorkingCopy = nil }
        if let previous = entry.externalSessionID, previous != externalSessionID { onCalloutReset?(sessionID) }
        entry.externalSessionID = externalSessionID
        entry.transcriptURL = resolveTranscriptURL(for: entry)
        entry.lastStat = nil
        entry.cachedLastEvent = nil
        entry.cachedActivity = nil
        entry.generation += 1
        watched[sessionID] = entry
        detachEventSource(sessionID: sessionID)
        attachEventSourceIfPossible(sessionID: sessionID)
        pollOne(sessionID: sessionID)
    }

    /// Letzte bekannte Transcript-mtime einer beobachteten Session (aus dem
    /// Tick-Cache — kein zusätzliches I/O). Der Coordinator nutzt sie als
    /// „lebt der Turn noch?"-Beleg bei einem Abort-Verdacht: wächst die
    /// Datei zwischen Verdacht und Verifikation, streamt der Turn weiter.
    func cachedTranscriptMTime(sessionID: UUID) -> Date? {
        watched[sessionID]?.lastStat?.mtime
    }

    /// Eigene Prompts in Claudes Warteschlange, Stand des letzten Polls (kein I/O).
    func queuedOwnPrompts(sessionID: UUID) -> Int {
        watched[sessionID]?.cachedQueuedOwnPrompts ?? 0
    }

    /// Aufgelöste Transcript-Datei einer beobachteten Session (kein I/O).
    func cachedTranscriptURL(sessionID: UUID) -> URL? {
        watched[sessionID]?.transcriptURL
    }

    /// Beendet das Tracking nach Prozessende. Den finalen Status
    /// (`stopped`/`errored`) setzt der `AgentSessionStatusCoordinator` über
    /// die State-Machine — hier passiert nur noch Ressourcen-Cleanup.
    func markTerminated(sessionID: UUID) {
        detachEventSource(sessionID: sessionID)
        watched.removeValue(forKey: sessionID)
        if watched.isEmpty {
            stopTimer()
        }
    }

    // MARK: - vnode-Event-Sources (P2)

    private func attachEventSourceIfPossible(sessionID: UUID) {
        guard eventDrivenEnabled,
              eventSources[sessionID] == nil,
              let url = watched[sessionID]?.transcriptURL else { return }

        let source = FileEventSource(url: url)
        source.onChange = { [weak self] in
            self?.scheduleEventPoll(sessionID: sessionID)
        }
        source.onFileGone = { [weak self] in
            // Delete/Rename (z. B. Atomic-Rewrite): Source ist weg, Cache
            // nullen — der nächste Timer-Tick re-resolved und re-attacht.
            guard let self, var entry = self.watched[sessionID] else { return }
            entry.transcriptURL = nil
            entry.lastStat = nil
            entry.cachedLastEvent = nil
            entry.cachedActivity = nil
            entry.generation += 1
            self.watched[sessionID] = entry
            self.detachEventSource(sessionID: sessionID)
        }

        if source.start() {
            eventSources[sessionID] = source
            Self.sharedWatchedTranscriptPaths.insert(url.path)
        }
        // Schlägt start() fehl (FD-Limit o. ä.), bleibt die Session ohne
        // Source auf dem klassischen Timer-Poll — der Fallback lebt immer.
    }

    private func detachEventSource(sessionID: UUID) {
        guard let source = eventSources.removeValue(forKey: sessionID) else { return }
        if let url = watched[sessionID]?.transcriptURL {
            Self.sharedWatchedTranscriptPaths.remove(url.path)
        }
        source.stop()
        // Pfad-Set defensiv neu aufbauen, falls die URL oben schon genullt war.
        Self.sharedWatchedTranscriptPaths = Set(
            eventSources.keys.compactMap { watched[$0]?.transcriptURL?.path }
        )
    }

    /// Debounced Poll nach vnode-Event: ein Read pro Burst; läuft ein Poll
    /// bereits, wird via `pendingRepoll` nachgefasst statt gedroppt.
    private func scheduleEventPoll(sessionID: UUID) {
        if pollingSessionIDs.contains(sessionID) {
            pendingRepoll.insert(sessionID)
            return
        }
        guard !scheduledEventPolls.contains(sessionID) else { return }
        scheduledEventPolls.insert(sessionID)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.eventDebounce)
            guard let self else { return }
            self.scheduledEventPolls.remove(sessionID)
            self.pollOne(sessionID: sessionID)
        }
    }

    // MARK: - Polling

    private func ensureTimer() {
        guard pollTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollAll()
            }
        }
        timer.tolerance = Self.pollInterval * 0.25
        pollTimer = timer
    }

    private func stopTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func pollAll() {
        for sessionID in watched.keys {
            pollOne(sessionID: sessionID)
        }
    }

    /// Frischer Poll, danach `completion` (MainActor). Läuft gerade einer,
    /// folgt ein weiterer; ohne Beobachtung sofort.
    func refresh(sessionID: UUID, completion: @escaping () -> Void) {
        guard watched[sessionID] != nil else { completion(); return }
        refreshWaiters[sessionID, default: []].append((Date(), completion))
        if pollingSessionIDs.contains(sessionID) {
            pendingRepoll.insert(sessionID)
        } else {
            pollOne(sessionID: sessionID)
        }
    }

    private func finishRefreshWaiters(sessionID: UUID, pollStartedAt: Date) {
        guard let waiters = refreshWaiters[sessionID] else { return }
        let due = waiters.filter { $0.requestedAt <= pollStartedAt }
        let rest = waiters.filter { $0.requestedAt > pollStartedAt }
        refreshWaiters[sessionID] = rest.isEmpty ? nil : rest
        due.forEach { $0.done() }
    }

    private func pollOne(sessionID: UUID) {
        guard var entry = watched[sessionID],
              !pollingSessionIDs.contains(sessionID) else { return }

        // Codex-URL-Resolution drosseln: der rekursive ~/.codex-Walk muss
        // bei fehlender Datei nicht alle 1,5 s laufen.
        if entry.transcriptURL == nil, entry.provider == .codex {
            if entry.resolveCooldown > 0 {
                entry.resolveCooldown -= 1
                watched[sessionID] = entry
                return
            }
        }

        pollingSessionIDs.insert(sessionID)
        // Manuelles Token statt withInterval: Begin und End laufen über die
        // Task-Grenze. Das End steht VOR dem `guard let self` — das Intervall
        // muss auch dann schließen, wenn der Watcher inzwischen weg ist.
        //
        // Dies misst die LATENZ (inkl. Einplanung und Rückkehr auf den
        // MainActor), nicht die Arbeit. Die Arbeit misst `sidebarStatusPoll`
        // unten im Hintergrund-Task — Begründung an beiden Budgets.
        let latencyToken = PerfBudgets.sidebarStatusPollLatency.begin()
        let pollStartedAt = Date()
        let readCallouts = entry.provider == .claude && wantsCallouts(sessionID)
        let snapshotEntry = entry
        let snapshotGeneration = entry.generation
        let statProvider = self.statProvider
        let tailProvider = self.tailProvider
        let urlResolver = self.urlResolver
        let livenessProvider = self.livenessProvider
        let codexProcessID = entry.provider == .codex ? processIDProvider(sessionID) : nil

        Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                // Hier — und nur hier — steckt die eigentliche Arbeit: stat
                // und gegebenenfalls das Lesen des Transcript-Endes.
                PerfBudgets.sidebarStatusPoll.withInterval {
                    Self.pollSnapshot(
                        for: snapshotEntry, readCallouts: readCallouts,
                        now: Date(),
                        statProvider: statProvider,
                        tailProvider: tailProvider,
                        urlResolver: urlResolver,
                        codexProcess: snapshotEntry.provider == .codex ? livenessProvider(codexProcessID) : .unknown
                    )
                }
            }.value

            PerfBudgets.sidebarStatusPollLatency.end(latencyToken)
            guard let self else { return }
            self.pollingSessionIDs.remove(sessionID)
            defer {
                self.finishRefreshWaiters(sessionID: sessionID, pollStartedAt: pollStartedAt)
                // Trailing-Edge: kam während des Polls ein vnode-Event,
                // sofort nachfassen.
                if self.pendingRepoll.remove(sessionID) != nil {
                    self.pollOne(sessionID: sessionID)
                }
            }
            guard var current = self.watched[sessionID] else { return }

            // Generation-Guard: hat sich der Eintrag während des Polls
            // geändert (neue externalSessionID, File-Gone-Reset), darf der
            // veraltete Snapshot keinen Cache zurückschreiben.
            guard current.generation == snapshotGeneration, current.externalSessionID == snapshotEntry.externalSessionID else { return }

            current.transcriptURL = snapshot.transcriptURL
            current.lastStat = snapshot.stat
            current.cachedLastEvent = snapshot.lastEvent
            current.cachedStatusReply = snapshot.statusReply
            let activityChanged = current.cachedActivity != snapshot.activity
            current.cachedActivity = snapshot.activity
            current.cachedQueuedOwnPrompts = snapshot.queuedOwnPrompts
            // Ein laufender Stat-first-Poll darf einen inzwischen geteilten
            // Branch nicht mit seinem alten Cache zurücksetzen.
            let copyChanged = snapshot.workingCopy != nil && snapshot.workingCopy != snapshotEntry.cachedWorkingCopy
                && snapshot.workingCopy != current.cachedWorkingCopy
            if copyChanged { current.cachedWorkingCopy = snapshot.workingCopy }
            let limitChanged = snapshot.stat != nil && current.cachedUsageLimit != snapshot.usageLimit
            current.cachedUsageLimit = snapshot.stat != nil ? snapshot.usageLimit : current.cachedUsageLimit
            if snapshot.transcriptURL == nil, current.provider == .codex {
                current.resolveCooldown = Self.resolveCooldownTicks
            }
            // Vor der Decision-Weiche: auch „keine Meinung" zum Status kann
            // eine neue (oder verschwundene) Stand-Zeile bedeuten.
            if activityChanged {
                self.watched[sessionID] = current
                self.onActivity?(sessionID, snapshot.activity)
            }
            if copyChanged, let copy = snapshot.workingCopy {
                self.watched[sessionID] = current
                self.onWorkingCopy?(sessionID, copy)
            }
            if limitChanged {
                self.watched[sessionID] = current
                self.onUsageLimit?(sessionID, snapshot.usageLimit)
            }
            if let messages = snapshot.peerMessages {
                let (fresh, seen) = ClaudePeerMessageScan.newMessages(messages, seen: current.seenPeerMessageIDs)
                current.seenPeerMessageIDs = seen
                self.watched[sessionID] = current
                if !fresh.isEmpty { self.onPeerMessages?(sessionID, fresh) }
            }

            if let observation = snapshot.callout { self.onCallout?(sessionID, observation) }
            guard let decision = snapshot.decision else {
                // Keine Meinung (Datei fehlt / kein parsebares Event) → KEIN
                // Status-Write. Früher wurde hier `.working` geraten — dadurch
                // pulsierte jeder frisch geöffnete Chat ohne Prompt dauerhaft
                // als „arbeitet".
                self.watched[sessionID] = current
                return
            }

            if decision.turnFinished {
                current.lastTurnFinishedAt = Date()
            }
            self.watched[sessionID] = current
            self.onDecision?(sessionID, decision)

            // URL erstmals aufgelöst → Event-Source nachrüsten.
            if snapshot.transcriptURL != nil {
                self.attachEventSourceIfPossible(sessionID: sessionID)
            }
        }
    }

    private func resolveTranscriptURL(for entry: WatchedSession) -> URL? {
        urlResolver(entry)
    }

    nonisolated private static func resolveTranscriptURL(for entry: WatchedSession) -> URL? {
        guard let externalSessionID = entry.externalSessionID, !externalSessionID.isEmpty else {
            return nil
        }
        if entry.provider == .claude, let profile = entry.confirmedProfile {
            return AgentTranscriptLocator.locateClaude(externalSessionID: externalSessionID, cwd: entry.cwd, profile: profile)
        }
        // globFallback aus: der Watcher loest im 1.5s-Takt (teils MainActor)
        // auf — LIVE geschriebene Transcripts liegen immer am deterministischen
        // Pfad; der Glob-Fallback ist Sache von Resume/Reader, nicht des
        // Status-Trackings.
        return AgentTranscriptLocator.locate(
            provider: entry.provider,
            externalSessionID: externalSessionID,
            cwd: entry.cwd,
            globFallback: false
        )
    }

    // MARK: - File helpers

    nonisolated static func pollSnapshot(
        for entry: WatchedSession,
        readCallouts: Bool = false,
        now: Date,
        statProvider: @Sendable (URL) -> AgentTranscriptFileStat?,
        tailProvider: @Sendable (URL, Int) -> String?,
        urlResolver: @Sendable (WatchedSession) -> URL?,
        codexProcess: CodexProcessLiveness = .unknown
    ) -> AgentSessionRuntimePollSnapshot {
        let transcriptURL = entry.transcriptURL ?? urlResolver(entry)
        guard let url = transcriptURL,
              let stat = statProvider(url) else {
            return AgentSessionRuntimePollSnapshot(transcriptURL: transcriptURL, decision: nil, stat: nil, lastEvent: nil, activity: nil)
        }

        // Stat-first (P2 S1): Datei unverändert → KEIN 64-KB-Read; die
        // zeitbasierten Eskalationen (8 s/30 s im Decider) werden mit dem
        // gecachten letzten Event re-evaluiert. I/O pro Tick = 1 stat().
        if let lastStat = entry.lastStat, lastStat == stat {
            var decision = AgentTranscriptStatusDecider.decide(
                lastEvent: entry.cachedLastEvent,
                fileMTime: stat.mtime,
                now: now,
                priorTurnFinishedAt: entry.lastTurnFinishedAt,
                codexProcess: codexProcess
            )
            if entry.cachedStatusReply { decision?.turnFinished = false }
            return AgentSessionRuntimePollSnapshot(
                transcriptURL: url,
                decision: decision,
                stat: stat,
                lastEvent: entry.cachedLastEvent,
                // Stat-first: Datei unverändert → Stand-Zeile auch.
                activity: entry.cachedActivity,
                statusReply: entry.cachedStatusReply,
                queuedOwnPrompts: entry.cachedQueuedOwnPrompts,
                workingCopy: entry.cachedWorkingCopy,
                usageLimit: entry.cachedUsageLimit
            )
        }

        guard let tail = tailProvider(url, tailReadBytes) else {
            return AgentSessionRuntimePollSnapshot(transcriptURL: url, decision: nil, stat: nil, lastEvent: nil, activity: nil)
        }

        let lastEvent = AgentTranscriptParser.lastEvent(in: tail, provider: entry.provider)
        // Stand-Zeile aus demselben Tail (Tab-Switcher). Kosten nur über
        // Zähler, kein eigenes Signpost-Intervall — sie liegen ohnehin im
        // umschließenden `sidebarStatusPoll`-Intervall.
        let activity = Self.extractActivity(in: tail, provider: entry.provider)
        var decision = AgentTranscriptStatusDecider.decide(
            lastEvent: lastEvent,
            fileMTime: stat.mtime,
            now: now,
            priorTurnFinishedAt: entry.lastTurnFinishedAt,
            codexProcess: codexProcess
        )
        let statusReply = decision?.turnFinished == true && entry.provider == .claude && CalloutWake.isStatusReply(tail)
        if decision?.turnFinished == true {
            if statusReply {
                decision?.turnFinished = false
            } else {
                decision?.finishedReplyID = RegieReply.finishedID(in: tail, provider: entry.provider)
            }
        }
        return AgentSessionRuntimePollSnapshot(
            transcriptURL: url,
            decision: decision,
            stat: stat,
            lastEvent: lastEvent,
            activity: activity,
            statusReply: statusReply,
            callout: readCallouts ? CalloutObservation.changed(tail, event: lastEvent, replyID: decision?.finishedReplyID) : nil,
            // Nur Zeilen mit dem Marker werden geparst (Runde 5, R1).
            queuedOwnPrompts: entry.provider == .claude ? ClaudeQueueScan.pendingOwnPrompts(inTail: tail) : 0,
            workingCopy: workingCopy(in: tail, entry: entry),
            // Liegt die Limit-Zeile außerhalb des Tails (kein Ereignis), bleibt
            // der letzte Stand; ein neueres Ereignis hebt das Limit auf.
            usageLimit: AgentUsageLimit.after(event: lastEvent, tail: tail, cached: entry.cachedUsageLimit),
            // Nur Zeilen mit dem Marker werden geparst.
            peerMessages: entry.provider == .claude ? ClaudePeerMessageScan.messages(inTail: tail) : nil
        )
    }

    /// Nur im Hintergrund nach einem Tail-Read. Eine erfolgreiche Änderung
    /// zählt vor dem Shell-Ordner. Keine Suche nach Kindprojekten.
    nonisolated static func workingCopy(
        in tail: String, entry: WatchedSession,
        gitLocation: (String) -> GitLocation? = { GitHeadReader.location(at: $0) },
        resolve: (String) -> String = AgentSessionRuntimeWatcher.realPath
    ) -> AgentWorkingCopy? {
        guard let location = AgentWorkingLocationExtractor.location(
            in: tail, provider: entry.provider, resolveWrite: resolve
        ) else { return entry.cachedWorkingCopy }
        let project = resolve(entry.cwd)
        let cwd = location.source == .write ? location.cwd : resolve(location.cwd)
        return AgentWorkingCopyClassifier.classify(
            cwd: cwd, projectPath: project, git: gitLocation(cwd), source: location.source,
            projectGit: { gitLocation(project) })
    }

    /// `realpath(3)`; fehlt der Ordner (gelöschte Arbeitskopie), der Eingabepfad.
    nonisolated static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Extractor-Aufruf mit Kostenzähler. Die Uhr wird nur bei
    /// eingeschalteter Detail-Stufe gelesen — im Normalbetrieb bleibt es beim
    /// Bool-Vergleich in `PerformanceCounters`.
    nonisolated static func extractActivity(in tail: String, provider: AgentProvider) -> AgentSessionActivity? {
        guard PerfDetailGate.isEnabled else {
            return AgentTranscriptActivityExtractor.activity(in: tail, provider: provider)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let activity = AgentTranscriptActivityExtractor.activity(in: tail, provider: provider)
        let micros = Int((DispatchTime.now().uptimeNanoseconds &- start) / 1_000)
        PerformanceCounters.shared.count(.activityExtracted, bytes: micros)
        return activity
    }

    nonisolated private static func fileStat(at url: URL) -> AgentTranscriptFileStat? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        return AgentTranscriptFileStat(mtime: mtime, size: (attrs[.size] as? Int) ?? 0)
    }

    /// Liest die letzten `bytes` Bytes der Datei als UTF-8-String. Truncation
    /// am Anfang wird durch das Zeilen-Splitting im Parser absorbiert (erste
    /// halbe Zeile ist nicht parsebar → wird übersprungen).
    nonisolated private static func readTail(at url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            let offset = UInt64(max(0, Int64(size) - Int64(bytes)))
            try handle.seek(toOffset: offset)
            let data = handle.readData(ofLength: bytes)
            return String(data: data, encoding: .utf8)
                ?? String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}

struct AgentTranscriptFileStat: Equatable {
    var mtime: Date
    var size: Int
}

struct WatchedSession {
    let id: UUID
    var provider: AgentProvider
    var cwd: String
    var externalSessionID: String?
    var transcriptURL: URL?
    var lastTurnFinishedAt: Date?
    var confirmedProfile: String? = nil
    /// Stat-first-Cache (P2): mtime+size des letzten Reads + das geparste
    /// letzte Event. Unveränderter Stat → kein erneuter Tail-Read.
    var lastStat: AgentTranscriptFileStat?
    var cachedLastEvent: AgentTranscriptEvent?
    var cachedStatusReply = false
    /// Stand-Zeile aus demselben Read — bleibt im Stat-first-Pfad stehen.
    var cachedActivity: AgentSessionActivity? = nil
    /// Eigene Prompts in Claudes Warteschlange (`ClaudeQueueScan`).
    var cachedQueuedOwnPrompts: Int = 0
    /// Zuletzt erkannter Ort (WM8-60).
    var cachedWorkingCopy: AgentWorkingCopy? = nil
    /// Limit laut letztem Tail-Read (WM8-69).
    var cachedUsageLimit: AgentUsageLimit? = nil
    /// Schon gesehene native Nachrichten (`msg_id`); `nil` = noch nie gelesen.
    var seenPeerMessageIDs: Set<String>? = nil
    /// Drosselt die Codex-URL-Resolution (rekursiver Verzeichnis-Walk).
    var resolveCooldown: Int = 0
    /// Write-back-Guard: Snapshots, die gegen eine ältere Generation
    /// gestartet wurden, dürfen den Cache nicht überschreiben.
    var generation: Int = 0
}

struct AgentSessionRuntimePollSnapshot {
    var transcriptURL: URL?
    var decision: AgentTranscriptStatusDecider.Decision?
    /// Stat + geparstes Event zum Zurückschreiben in den WatchedSession-Cache.
    var stat: AgentTranscriptFileStat?
    var lastEvent: AgentTranscriptEvent?
    /// Stand-Zeile (Tab-Switcher) aus dem Tail; im Stat-first-Pfad der
    /// gecachte Wert.
    var activity: AgentSessionActivity?
    var statusReply = false
    var callout: CalloutObservation? = nil
    /// Eigene Prompts in Claudes Warteschlange; im Stat-first-Pfad gecacht.
    var queuedOwnPrompts: Int = 0
    /// Ort des Chats (WM8-60); im Stat-first-Pfad gecacht.
    var workingCopy: AgentWorkingCopy? = nil
    /// Nutzungslimit (WM8-69); im Stat-first-Pfad gecacht.
    var usageLimit: AgentUsageLimit? = nil
    /// Native Nachrichten im Tail (WM8-85); `nil` = nicht gelesen (Stat-first).
    var peerMessages: [ClaudePeerMessage]? = nil
}
