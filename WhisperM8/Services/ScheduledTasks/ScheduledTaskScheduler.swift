import Foundation

// MARK: - Planer der geplanten Aufgaben

/// Einziger Schreiber von `scheduled-tasks.json` und einziger Starter von
/// Läufen. Ein Actor, damit Termin, Nachholen und Handstart nie gleichzeitig
/// dieselbe Aufgabe anfassen.
///
/// Kein Lauf startet doppelt:
/// - Ein fälliger Termin wird in `lastSlot` gespeichert, BEVOR der Lauf startet
///   (höchstens einmal, auch wenn die App dazwischen abstürzt).
/// - Arbeitet der vorige Lauf derselben Aufgabe noch (auch über einen
///   App-Neustart hinweg, erkannt an PID und Startzeit), wird der Termin als
///   „übersprungen“ eingetragen statt ein zweiter Lauf gestartet.
/// - Nur eine App-Instanz plant (`scheduler.lock`, `flock`).
actor ScheduledTaskScheduler {
    struct Environment {
        var store: ScheduledTaskStore
        var now: () -> Date
        var calendar: () -> Calendar
        var isEnabled: () -> Bool
        var claudePath: () -> String?
        /// Umgebung für das Konto (`CLAUDE_CONFIG_DIR`), `nil` = Konto gibt es nicht.
        var accountEnvironment: (String) -> [String: String]?
        /// Grund-Umgebung jedes Laufs (Login-Shell-PATH, Plugin, Test-Instanz).
        var baseEnvironment: () -> [String: String]
        var authStatus: (_ claudePath: String, _ environment: [String: String], _ directory: String) async
            -> ScheduledTaskLauncher.AuthStatus?
        var supportsNativeName: () -> Bool
        var directoryExists: (String) -> Bool
        var spawn: (ScheduledTaskLauncher.SpawnPlan) throws -> Int32
        var processStartTime: (Int32) -> Date?
        var isProcessAlive: (Int32, Date?) -> Bool
        /// Meldet das Ende eines Prozesses (auch eines fremden Kindes nach Neustart).
        var watchExit: (Int32, @escaping @Sendable () -> Void) -> Void
        /// Ein Lauf ist fehlgeschlagen (Paket 3): Mitteilung.
        var notifyFailure: (ScheduledTaskFailureNotice) -> Void = { _ in }
        var router: ScheduledTaskRouter?
        var retryStarted: () -> Void = {}
        /// Legt Einstellungen, Skills, CLAUDE.md und MCP-Server des Laufs im
        /// Lauf-Ordner an (Paket 4, `ScheduledTaskRunConfigBuilder`). Ab Werk
        /// nur der Pfad der Einstellungen, ohne Dateien (Tests).
        var prepareRunConfig: (_ task: ScheduledTask, _ runDirectory: URL) throws -> ScheduledTaskRunConfig = { _, runDirectory in
            ScheduledTaskRunConfig(settingsFile: runDirectory
                .appendingPathComponent(ScheduledTaskRunConfigBuilder.folderName)
                .appendingPathComponent("settings.json").path)
        }
    }

    /// Fehler des Planers als Fälle (Prüfung WM8-110, K4): Die CLI bekommt
    /// über den Socket `errorDescription` (deutsch wie ihre übrigen Texte),
    /// die Ansicht übersetzt mit `ScheduledTaskTexts.schedulerError`.
    enum SchedulerError: LocalizedError, Equatable {
        case disabled
        case notLeader
        case notFound(String)
        case invalid(ScheduledTaskValidationProblem)
        /// Ein Lauf der Aufgabe arbeitet noch.
        case conflict(taskName: String)
        case storage(StorageProblem)

        enum StorageProblem: Equatable {
            /// Der Ordner für einen neuen Lauf ließ sich nicht anlegen.
            case runFolder
            case store(ScheduledTaskStore.StoreError)
            case other(String)
        }

        var errorDescription: String? {
            switch self {
            case .disabled:
                return "Geplante Aufgaben sind aus. Einschalten unter Einstellungen › Labs › Scheduled tasks."
            case .notLeader:
                return "Eine andere WhisperM8-Instanz plant die Aufgaben gerade; diese ändert nichts."
            case .notFound(let ref): return "Keine geplante Aufgabe \(ref)."
            case .invalid(let problem): return problem.cliText
            case .conflict(let name):
                return "Ein Lauf von „\(name)“ arbeitet noch. Zwei Läufe derselben Aufgabe gibt es nicht."
            case .storage(.runFolder): return "Der Lauf-Ordner ließ sich nicht anlegen."
            case .storage(.store(let error)): return error.errorDescription
            case .storage(.other(let message)): return message
            }
        }
    }

    private let env: Environment
    private var lockDescriptor: Int32 = -1
    private var isLeader = false
    /// Aufgaben, deren Start gerade läuft (Login-Prüfung), gegen Doppelstarts.
    private var launching: Set<UUID> = []
    /// Von uns gestartete Wrapper, die noch abgeholt werden müssen (`waitpid`).
    private var spawnedPIDs: Set<Int32> = []
    private var watchedRunIDs: Set<String> = []
    /// Ein neuer Start entwertet auch einen noch wartenden Exit-Callback desselben Zeitstempels.
    private var retryCandidates: [UUID: Retry] = [:]
    private var lastArchivePass: Date?

    init(environment: Environment) {
        env = environment
    }

    deinit {
        if lockDescriptor >= 0 { close(lockDescriptor) }
    }

    // MARK: Start

    /// Sperre nehmen und laufende Läufe aus der Zeit vor dem Neustart
    /// wiedererkennen. Gibt `false` zurück, wenn eine andere Instanz plant.
    @discardableResult
    func start() -> Bool {
        if !isLeader { isLeader = acquireLock() }
        guard isLeader else {
            Logger.scheduledTasks.info("scheduler_not_leader")
            return false
        }
        recognizeActiveRuns()
        return true
    }

    private func acquireLock() -> Bool {
        do { try ScheduledTaskStore.ensureDirectory(env.store.dataDirectory) } catch { return false }
        let fd = open(env.store.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        lockDescriptor = fd
        return true
    }

    /// Nach einem App-Neustart: Läufe, deren Wrapper noch lebt, beobachten.
    private func recognizeActiveRuns() {
        guard let file = try? env.store.load() else { return }
        for task in file.tasks {
            // Je Aufgabe arbeitet höchstens ein Lauf, und nur ein gestarteter;
            // Einträge „übersprungen“ oder „verpasst“ dahinter zählen nicht.
            if let run = env.store.latestStartedRun(for: task.id) {
                let outcome = ScheduledTaskRunEvaluator.outcome(of: run, now: env.now(), isProcessAlive: env.isProcessAlive)
                guard outcome == .running, let pid = run.record.pid else { continue }
                Logger.scheduledTasks.info("run_recognized task=\(task.shortID, privacy: .public) run=\(run.record.runID, privacy: .public) pid=\(pid)")
                watch(pid: pid, runDirectory: run.directory, runID: run.record.runID)
            }
        }
    }

    // MARK: Termine

    /// Fällige Termine starten, verpasste eintragen. Gibt den nächsten Termin
    /// zurück (für den Zeitgeber), `nil` = keiner oder Planer inaktiv.
    @discardableResult
    func evaluate(reason: String) async -> Date? {
        guard env.isEnabled() else { return nil }
        // Eine andere Instanz hielt die Sperre; vielleicht ist sie inzwischen beendet.
        guard isLeader || start() else { return nil }
        reapChildren()
        let now = env.now()
        let calendar = env.calendar()
        let claims: [Claim]
        do {
            claims = try claimDueSlots(now: now, calendar: calendar)
        } catch {
            Logger.scheduledTasks.error("evaluate_failed reason=\(reason, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Bereits vor der ersten asynchronen Prüfung alle Starts reservieren.
        // Sonst könnte ein Handstart die zweite fällige Aufgabe überholen.
        for claim in claims {
            if case .start = claim.action { launching.insert(claim.task.id) }
        }
        for claim in claims {
            switch claim.action {
            case .start(let trigger):
                _ = await launch(claim.task, trigger: trigger, slot: claim.slot)
            case .skip(let reason, let message):
                writeNotStarted(claim.task, trigger: .schedule, slot: claim.slot, reason: reason, message: message)
            }
        }
        guard let file = try? env.store.load() else { return nil }
        archiveOldRuns(of: file.tasks, now: env.now())
        return ScheduledTaskCalendar.nextWake(for: file.tasks, after: env.now(), calendar: calendar)
    }

    // MARK: Archiv (Paket 3)

    /// Höchstens einmal je Stunde: Lauf-Ordner, die älter sind als die Frist
    /// der Aufgabe, gehen nach `scheduled-tasks/archive/`. So bleibt die
    /// Liste, die Ansicht und Planer lesen, kurz, und nichts geht verloren.
    /// Ein arbeitender Lauf und die jüngsten drei bleiben stehen.
    private func archiveOldRuns(of tasks: [ScheduledTask], now: Date) {
        if let last = lastArchivePass, now.timeIntervalSince(last) < 3600, now >= last { return }
        lastArchivePass = now
        for task in tasks where task.runArchiveDays > 0 {
            let cutoff = now.addingTimeInterval(-Double(task.runArchiveDays) * 86_400)
            let moved = env.store.archiveRuns(of: task.id, olderThan: cutoff, keepNewest: 3) { files in
                ScheduledTaskRunEvaluator.outcome(of: files, now: now, isProcessAlive: env.isProcessAlive).isActive
            }
            if moved > 0 {
                Logger.scheduledTasks.info("runs_archived task=\(task.shortID, privacy: .public) count=\(moved)")
            }
        }
    }

    private struct Claim {
        enum Action {
            case start(ScheduledTaskRunRecord.Trigger)
            case skip(ScheduledTaskRunRecord.NotStarted, String)
        }
        var task: ScheduledTask
        var slot: Date
        var action: Action
    }

    /// Ein synchroner Abschnitt: entscheiden und `lastSlot` speichern, bevor
    /// irgendetwas startet. Danach sieht jeder weitere Aufruf den Termin als erledigt.
    private func claimDueSlots(now: Date, calendar: Calendar) throws -> [Claim] {
        var claims: [Claim] = []
        try mutate { file in
            for index in file.tasks.indices {
                let task = file.tasks[index]
                switch ScheduledTaskCalendar.decide(task, now: now, calendar: calendar) {
                case .run(let slot, let catchUp):
                    file.tasks[index].lastSlot = slot
                    if isActive(task.id, now: now) {
                        claims.append(Claim(task: task, slot: slot, action: .skip(
                            .stillRunning, "Termin \(self.slotText(slot)) übersprungen: Der vorige Lauf arbeitete noch.")))
                    } else {
                        claims.append(Claim(task: file.tasks[index], slot: slot, action: .start(catchUp ? .catchUp : .schedule)))
                    }
                case .missed(let slot):
                    file.tasks[index].lastSlot = slot
                    let why = task.catchUp
                        ? "Termin \(self.slotText(slot)) verpasst, mehr als 12 Stunden her (Mac schlief oder App war zu)."
                        : "Termin \(self.slotText(slot)) verpasst; Nachholen ist für diese Aufgabe aus."
                    claims.append(Claim(task: task, slot: slot, action: .skip(.missed, why)))
                case .paused, .wait:
                    continue
                }
            }
        }
        for claim in claims {
            Logger.scheduledTasks.info("slot_claimed task=\(claim.task.shortID, privacy: .public) slot=\(claim.slot.timeIntervalSince1970)")
        }
        return claims
    }

    // MARK: Ändern (über `whisperm8 schedule …`)

    func add(_ draft: ScheduledTaskDraft) throws -> ScheduledTask {
        try requireWritable()
        let now = env.now()
        guard let name = draft.name, let prompt = draft.prompt, let directory = draft.directory,
              let account = draft.account, let schedule = draft.schedule else {
            throw SchedulerError.invalid(.fieldsMissing)
        }
        var task = ScheduledTask(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            directory: ScheduledTaskValidation.normalizedDirectory(directory), account: account,
            schedule: schedule,
            permissions: ScheduledTaskPermissions(access: draft.access ?? .projectWrite, extraTools: draft.extraTools ?? []),
            catchUp: draft.catchUp ?? true, paused: draft.paused ?? false, createdAt: now,
            runArchiveDays: draft.runArchiveDays ?? ScheduledTask.defaultRunArchiveDays)
        task.lastSlot = nil
        try mutate { file in
            try self.validate(task, in: file)
            file.tasks.append(task)
        }
        Logger.scheduledTasks.info("task_added task=\(task.shortID, privacy: .public)")
        return task
    }

    func edit(id: UUID, draft: ScheduledTaskDraft) throws -> ScheduledTask {
        try requireWritable()
        let now = env.now()
        let calendar = env.calendar()
        return try mutate { file in
            guard let index = file.tasks.firstIndex(where: { $0.id == id }) else {
                throw SchedulerError.notFound(id.uuidString.lowercased())
            }
            let old = file.tasks[index]
            var task = old
            if let name = draft.name { task.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let prompt = draft.prompt { task.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let directory = draft.directory { task.directory = ScheduledTaskValidation.normalizedDirectory(directory) }
            if let account = draft.account { task.account = account }
            if let schedule = draft.schedule { task.schedule = schedule }
            if let access = draft.access { task.permissions.access = access }
            if let tools = draft.extraTools { task.permissions.extraTools = tools }
            if let catchUp = draft.catchUp { task.catchUp = catchUp }
            if let paused = draft.paused { task.paused = paused }
            if let days = draft.runArchiveDays { task.runArchiveDays = days }
            // Neuer Zeitplan oder fortgesetzt: Was schon vorbei ist, startet nicht sofort.
            if task.schedule != old.schedule || (old.paused && !task.paused) {
                task.lastSlot = ScheduledTaskCalendar.slotMarker(for: task, now: now, calendar: calendar)
            }
            task.updatedAt = now
            try self.validate(task, in: file)
            file.tasks[index] = task
            Logger.scheduledTasks.info("task_edited task=\(task.shortID, privacy: .public)")
            return task
        }
    }

    func setPaused(id: UUID, paused: Bool) throws -> ScheduledTask {
        try edit(id: id, draft: ScheduledTaskDraft(paused: paused))
    }

    /// Entfernt die Aufgabe. Die Chats ihrer Läufe bleiben; die Lauf-Ordner
    /// gehen mit, sofern gerade keiner arbeitet.
    func remove(id: UUID) throws -> ScheduledTask {
        try requireWritable()
        let now = env.now()
        let removed: ScheduledTask = try mutate { file in
            guard let index = file.tasks.firstIndex(where: { $0.id == id }) else {
                throw SchedulerError.notFound(id.uuidString.lowercased())
            }
            return file.tasks.remove(at: index)
        }
        if !isActive(id, now: now) {
            try? FileManager.default.removeItem(at: env.store.runsDirectory(for: id))
            try? FileManager.default.removeItem(at: env.store.archiveDirectory(for: id))
        }
        Logger.scheduledTasks.info("task_removed task=\(removed.shortID, privacy: .public)")
        return removed
    }

    /// Startet sofort, ohne den Zeitplan zu berühren. Verweigert, solange ein
    /// Lauf derselben Aufgabe arbeitet.
    func runNow(id: UUID) async throws -> ScheduledTaskRunRecord {
        try requireWritable()
        guard let task = try loadFile().tasks.first(where: { $0.id == id }) else {
            throw SchedulerError.notFound(id.uuidString.lowercased())
        }
        guard !isActive(id, now: env.now()) else {
            throw SchedulerError.conflict(taskName: task.name)
        }
        guard let record = await launch(task, trigger: .manual, slot: nil) else {
            throw SchedulerError.storage(.runFolder)
        }
        return record
    }

    // MARK: Lauf starten

    /// Nur solange die App den Erstversuch selbst beobachtet. Kein Token im
    /// Kontext, kein erneutes Anstoßen alter Fehler aus der Laufhistorie.
    private struct Retry {
        let task: ScheduledTask
        let runID: String
        let profile: String?
    }

    private func launch(_ task: ScheduledTask, trigger: ScheduledTaskRunRecord.Trigger, slot: Date?,
                        retry: Retry? = nil) async -> ScheduledTaskRunRecord? {
        retryCandidates[task.id] = nil
        launching.insert(task.id)
        defer { launching.remove(task.id) }
        let now = env.now()
        // Auch innerhalb derselben Sekunde hinter dem Erstversuch einsortieren.
        let runID = retry.map { $0.runID + "-retry" } ?? ScheduledTaskRunRecord.makeRunID(now: now)
        let runDirectory = env.store.runsDirectory(for: task.id).appendingPathComponent(runID, isDirectory: true)
        var record = ScheduledTaskRunRecord(
            runID: runID, taskID: task.id, taskName: task.name, sessionID: UUID(), account: task.account,
            directory: task.directory, trigger: trigger, slot: slot, createdAt: now)
        do {
            try env.store.writeRecord(record, in: runDirectory)
        } catch {
            Logger.scheduledTasks.error("run_record_failed task=\(task.shortID, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }

        func notStarted(_ reason: ScheduledTaskRunRecord.NotStarted, _ message: String) -> ScheduledTaskRunRecord {
            let message = ScheduledTaskRunEvaluator.safeText(message)
            record.notStarted = reason
            record.message = message
            record.sessionID = nil
            try? env.store.writeRecord(record, in: runDirectory)
            try? FileManager.default.removeItem(
                at: runDirectory.appendingPathComponent(ScheduledTaskRunConfigBuilder.folderName, isDirectory: true))
            Logger.scheduledTasks.info("run_not_started task=\(task.shortID, privacy: .public) reason=\(reason.rawValue, privacy: .public)")
            // Von Hand gestartet: Ansicht und CLI melden es sofort selbst.
            if trigger != .manual, let notice = ScheduledTaskFailureNotice(
                record: record, outcome: .notStarted(reason, message: message)) {
                notifyFailure(notice)
            }
            return record
        }

        guard env.directoryExists(task.directory) else {
            return notStarted(.folderMissing, "Projektordner fehlt: \(task.directory)")
        }
        guard let accountEnvironment = env.accountEnvironment(task.account) else {
            return notStarted(.accountMissing, "Das Claude-Konto „\(task.account)“ gibt es nicht mehr.")
        }
        guard let claudePath = env.claudePath() else {
            return notStarted(.claudeMissing, "Claude Code ist nicht installiert oder nicht im PATH.")
        }
        let direct = env.router?.builder.gptBackendEnabledResolver() == false
        var base = env.baseEnvironment()
        LoginShellEnvironment.removeInheritedRouter(&base, port: env.router?.builder.gptRouterPortResolver() ?? 18_766)
        var environment = base.filter {
            !ScheduledTaskRouter.owns($0.key) || (direct && ScheduledTaskRouter.directSetting($0.key))
        }
        environment.merge(accountEnvironment) { _, account in account }
        if let auth = await env.authStatus(claudePath, environment, task.directory) {
            let expired = auth.loginExpiresAt.map { $0 <= env.now() } ?? false
            if !auth.loggedIn || expired {
                return notStarted(.loginExpired,
                                  "Login von \(task.account) abgelaufen. Erneuern unter Einstellungen › Accounts.")
            }
        }

        let config: ScheduledTaskRunConfig
        do {
            config = try env.prepareRunConfig(task, runDirectory)
        } catch {
            return notStarted(.launchFailed, "Einstellungen für den Lauf ließen sich nicht anlegen: \(error.localizedDescription)")
        }
        let usesGPT = environment["ANTHROPIC_MODEL"].map(ScheduledTaskRouter.usesGPT) ?? config.usesGPT
        let router: ScheduledTaskRouter.Snapshot?
        do {
            router = direct ? nil : try await env.router?.prepare(usesGPT: usesGPT)
        } catch {
            return notStarted(.launchFailed, error.localizedDescription)
        }
        if router == nil, usesGPT {
            return notStarted(.launchFailed, ScheduledTaskRouter.Failure.disabled.localizedDescription)
        }
        // Während Login und Routerstart kann die Aufgabe pausiert, bearbeitet
        // oder gelöscht worden sein. Insbesondere alte Freigaben nicht verwenden.
        var current = try? env.store.load().tasks.first(where: { $0.id == task.id })
        // Ein während des Handstarts übersprungener Termin ist keine Nutzeränderung.
        if trigger == .manual { current?.lastSlot = task.lastSlot }
        guard env.isEnabled(), !task.paused, current == task,
              retry == nil || (router != nil && retry?.profile == router?.profile) else {
            return notStarted(.launchFailed, ScheduledTaskRouter.Failure.changed.localizedDescription)
        }
        if let router { environment.merge(router.environment) { _, trusted in trusted } }
        guard let sessionID = record.sessionID else { return record }
        for key in ScheduledTaskLauncher.inheritedChatEnvironmentKeys { environment.removeValue(forKey: key) }
        environment[ScheduledTaskLauncher.taskIDEnvironmentKey] = task.id.uuidString.lowercased()
        environment[ScheduledTaskLauncher.runIDEnvironmentKey] = runID
        let name = env.supportsNativeName() ? ScheduledTaskLauncher.sessionName(taskName: task.name, date: now) : nil
        let plan = ScheduledTaskLauncher.SpawnPlan(
            claudePath: claudePath,
            claudeArguments: ScheduledTaskLauncher.claudeArguments(
                prompt: task.prompt, sessionID: sessionID, name: name, permissions: task.permissions, config: config),
            environment: environment, workingDirectory: task.directory, runDirectory: runDirectory)
        let pid: Int32
        do {
            pid = try env.spawn(plan)
        } catch {
            return notStarted(.launchFailed, error.localizedDescription)
        }
        spawnedPIDs.insert(pid)
        record.pid = pid
        record.processStartedAt = env.processStartTime(pid)
        try? env.store.writeRecord(record, in: runDirectory)
        Logger.scheduledTasks.info("run_started task=\(task.shortID, privacy: .public) run=\(runID, privacy: .public) trigger=\(trigger.rawValue, privacy: .public) pid=\(pid)")
        if retry == nil, let router, trigger != .manual, ScheduledTaskRejection.permitsRetry(task) {
            retryCandidates[task.id] = Retry(task: task, runID: runID, profile: router.profile)
        }
        watch(pid: pid, runDirectory: runDirectory, runID: runID)
        return record
    }

    private func writeNotStarted(_ task: ScheduledTask, trigger: ScheduledTaskRunRecord.Trigger, slot: Date,
                                 reason: ScheduledTaskRunRecord.NotStarted, message: String) {
        let now = env.now()
        let runID = ScheduledTaskRunRecord.makeRunID(now: now)
        let record = ScheduledTaskRunRecord(
            runID: runID, taskID: task.id, taskName: task.name, sessionID: nil, account: task.account,
            directory: task.directory, trigger: trigger, slot: slot, createdAt: now,
            notStarted: reason, message: message)
        let directory = env.store.runsDirectory(for: task.id).appendingPathComponent(runID, isDirectory: true)
        try? env.store.writeRecord(record, in: directory)
        Logger.scheduledTasks.info("run_not_started task=\(task.shortID, privacy: .public) reason=\(reason.rawValue, privacy: .public)")
    }

    // MARK: Ende eines Laufs

    private func watch(pid: Int32, runDirectory: URL, runID: String) {
        guard watchedRunIDs.insert(runID).inserted else { return }
        env.watchExit(pid) { [weak self] in
            Task { await self?.runEnded(pid: pid, runDirectory: runDirectory, runID: runID) }
        }
    }

    private func runEnded(pid: Int32, runDirectory: URL, runID: String) async {
        guard watchedRunIDs.remove(runID) != nil else { return }
        reap(pid)
        guard let files = env.store.readRun(at: runDirectory) else { return }
        let retry = retryCandidates[files.record.taskID]
        if retry?.runID == runID { retryCandidates[files.record.taskID] = nil }
        let outcome = ScheduledTaskRunEvaluator.outcome(of: files, isProcessAlive: { _, _ in false })
        Logger.scheduledTasks.info("run_ended run=\(runID, privacy: .public) outcome=\(outcome.label, privacy: .public)")
        if let retry, retry.runID == runID, outcome.isFailure, let exit = files.exit, let session = files.record.sessionID,
           files.record.pid == pid, files.record.runID == runID, files.record.taskID == retry.task.id,
           ScheduledTaskRejection.canRetry(exitCode: exit.code, data: files.result, session: session),
           env.isEnabled(), !launching.contains(retry.task.id),
           let slot = files.record.slot, env.now().timeIntervalSince(slot) <= ScheduledTaskCalendar.catchUpWindow,
           (try? env.store.load().tasks.first(where: { $0.id == retry.task.id })) == retry.task,
           env.store.runDirectories(for: retry.task.id, limit: 1).first?.lastPathComponent == runID,
           await launch(retry.task, trigger: files.record.trigger, slot: slot, retry: retry) != nil {
            env.retryStarted()
            return
        }
        if let notice = ScheduledTaskFailureNotice(record: files.record, outcome: outcome) {
            notifyFailure(notice)
        }
    }

    private func notifyFailure(_ notice: ScheduledTaskFailureNotice) {
        var notice = notice
        let files = env.store.recentRuns(for: notice.taskID, limit: ScheduledTaskOverviewLoader.runLimit)
        let runs = files.map { file in
            ScheduledTaskRunSummary(files: file, outcome: ScheduledTaskRunEvaluator.outcome(
                of: file, now: env.now(), isProcessAlive: env.isProcessAlive))
        }
        notice.failureStreak = max(1, ScheduledTaskOverview.failureStreak(in: runs))
        env.notifyFailure(notice)
    }

    private func reap(_ pid: Int32) {
        guard spawnedPIDs.contains(pid) else { return }
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) != 0 { spawnedPIDs.remove(pid) }
    }

    /// Sicherheitsnetz, falls ein Ende-Ereignis fehlte: tote Kinder abholen.
    private func reapChildren() {
        for pid in spawnedPIDs { reap(pid) }
    }

    // MARK: Helfer

    /// Arbeitet gerade ein Lauf der Aufgabe (oder startet er)?
    private func isActive(_ taskID: UUID, now: Date) -> Bool {
        if launching.contains(taskID) { return true }
        // Der jüngste Ordner ist oft ein „übersprungen“ ohne Prozess; zählt
        // nur der jüngste gestartete Lauf.
        guard let latest = env.store.latestStartedRun(for: taskID) else { return false }
        return ScheduledTaskRunEvaluator.outcome(of: latest, now: now, isProcessAlive: env.isProcessAlive).isActive
    }

    private func requireWritable() throws {
        guard env.isEnabled() else { throw SchedulerError.disabled }
        guard isLeader || start() else { throw SchedulerError.notLeader }
    }

    private func loadFile() throws -> ScheduledTasksFile {
        do { return try env.store.load() } catch { throw SchedulerError.storage(Self.storageProblem(error)) }
    }

    /// Laden, ändern, speichern in einem synchronen Stück (kein `await`).
    private func mutate<T>(_ body: (inout ScheduledTasksFile) throws -> T) throws -> T {
        var file = try loadFile()
        let result = try body(&file)
        do { try env.store.save(file) } catch { throw SchedulerError.storage(Self.storageProblem(error)) }
        return result
    }

    private static func storageProblem(_ error: Error) -> SchedulerError.StorageProblem {
        (error as? ScheduledTaskStore.StoreError).map(SchedulerError.StorageProblem.store) ?? .other(error.localizedDescription)
    }

    private func validate(_ task: ScheduledTask, in file: ScheduledTasksFile) throws {
        if let problem = ScheduledTaskValidation.problem(
            in: task, others: file.tasks.filter { $0.id != task.id },
            directoryExists: env.directoryExists,
            accountExists: { self.env.accountEnvironment($0) != nil }) {
            throw SchedulerError.invalid(problem)
        }
    }

    private func slotText(_ date: Date) -> String {
        ScheduledTaskCalendar.shortText(date, calendar: env.calendar())
    }
}

// MARK: - Änderungswunsch (CLI → App)

/// Felder einer neuen oder geänderten Aufgabe. `nil` = unverändert (Ändern)
/// bzw. Standard (Anlegen). Geht als JSON über den Socket.
struct ScheduledTaskDraft: Codable, Equatable {
    var name: String?
    var prompt: String?
    var directory: String?
    var account: String?
    var schedule: ScheduledTaskSchedule?
    var access: ScheduledTaskPermissions.Access?
    /// Ersetzt die Liste der zusätzlich erlaubten Werkzeuge.
    var extraTools: [String]?
    var catchUp: Bool?
    var paused: Bool?
    /// Tage bis zum Archiv, 0 = nie.
    var runArchiveDays: Int?

    var isEmpty: Bool { self == ScheduledTaskDraft() }
}

// MARK: - Prüfung

enum ScheduledTaskValidation {
    static let maxNameLength = 80

    static func normalizedDirectory(_ raw: String) -> String {
        let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    /// Erster Fehler oder `nil`. Text: `cliText` (CLI) bzw.
    /// `ScheduledTaskTexts.problem` (Ansicht).
    static func problem(in task: ScheduledTask, others: [ScheduledTask],
                        directoryExists: (String) -> Bool, accountExists: (String) -> Bool) -> ScheduledTaskValidationProblem? {
        if task.name.isEmpty { return .nameMissing }
        if task.name.count > maxNameLength { return .nameTooLong(maxNameLength) }
        if task.name.contains(where: \.isNewline) { return .nameMultiline }
        if others.contains(where: { $0.name.caseInsensitiveCompare(task.name) == .orderedSame }) {
            return .nameTaken(task.name)
        }
        if task.prompt.isEmpty { return .promptMissing }
        if task.prompt.hasPrefix("-") { return .promptStartsWithDash }
        if !task.directory.hasPrefix("/") { return .directoryNotAbsolute }
        if !directoryExists(task.directory) { return .directoryMissing(task.directory) }
        if !accountExists(task.account) { return .accountMissing(task.account) }
        if let problem = task.schedule.validationProblem { return .schedule(problem) }
        if task.permissions.extraTools.contains(where: { $0.contains(where: \.isNewline) || $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return .toolEmptyOrMultiline
        }
        if task.permissions.extraTools.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("-") }) {
            return .toolStartsWithDash
        }
        if task.permissions.access == .custom, task.permissions.allowedTools.isEmpty {
            return .customListEmpty
        }
        if let problem = ScheduledTaskPermissions.ruleProblem(in: task.permissions.extraTools) { return problem }
        if !ScheduledTask.runArchiveDayChoices.contains(task.runArchiveDays) {
            return .invalidArchiveDays
        }
        return nil
    }
}

/// Warum eine Aufgabe so nicht gespeichert wird (Prüfung WM8-110, K4).
enum ScheduledTaskValidationProblem: Equatable {
    case fieldsMissing
    case nameMissing
    case nameTooLong(Int)
    case nameMultiline
    case nameTaken(String)
    case promptMissing
    case promptStartsWithDash
    case directoryNotAbsolute
    case directoryMissing(String)
    case accountMissing(String)
    case schedule(ScheduledTaskSchedule.Problem)
    case toolEmptyOrMultiline
    case toolStartsWithDash
    case customListEmpty
    case invalidArchiveDays
    /// `Read(/Users/…)`: ein `/` vorn hängt am Projektordner.
    case pathRuleAnchoredAtProject(String)
    /// `Write(…)` greift nie, Schreiben prüft Claude gegen Edit-Regeln.
    case writeRuleNeverMatches(String)

    /// Deutsch für die CLI, wie ihre übrigen Texte.
    var cliText: String {
        switch self {
        case .fieldsMissing: return "Zum Anlegen fehlen Angaben: Name, Auftrag, Ordner, Konto und Zeitplan sind Pflicht."
        case .nameMissing: return "Name fehlt."
        case .nameTooLong(let max): return "Name ist länger als \(max) Zeichen."
        case .nameMultiline: return "Name darf keinen Zeilenumbruch enthalten."
        case .nameTaken(let name): return "Es gibt schon eine Aufgabe „\(name)“."
        case .promptMissing: return "Auftrag fehlt."
        case .promptStartsWithDash: return "Der Auftrag darf nicht mit „-“ beginnen (Claude läse ihn als Option)."
        case .directoryNotAbsolute: return "Ordner muss ein absoluter Pfad sein."
        case .directoryMissing(let path): return "Ordner gibt es nicht: \(path)"
        case .accountMissing(let account): return "Claude-Konto „\(account)“ gibt es nicht."
        case .schedule(let problem): return problem.cliText
        case .toolEmptyOrMultiline: return "Ein erlaubtes Werkzeug ist leer oder enthält einen Zeilenumbruch."
        case .toolStartsWithDash: return "Ein erlaubtes Werkzeug darf nicht mit „-“ beginnen (Claude läse es als Option)."
        case .customListEmpty: return "Eigene Liste braucht mindestens ein Werkzeug (--allow)."
        case .invalidArchiveDays: return "Alte Läufe gehen nach 14 oder 7 Tagen ins Archiv oder nie (--archive-runs 14|7|never)."
        case .pathRuleAnchoredAtProject(let rule):
            return "„\(rule)“ meint einen Pfad im Projektordner: Ein „/“ vorn hängt am Startordner. Absolut: „//…“, im Home-Ordner: „~/…“."
        case .writeRuleNeverMatches(let rule):
            return "„\(rule)“ greift nie: Schreiben prüft Claude gegen Edit-Regeln. Edit(…) deckt auch Write."
        }
    }
}
