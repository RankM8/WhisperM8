import Foundation
import os

/// Beobachtet die Statusdateien der Antigravity-Chats (Plan
/// docs/plans/antigravity-chat.md, Paket 2).
///
/// Jeder Chat bekommt beim Start eine eigene Settings-Datei
/// (`--settings`), deren Statuszeilen-Befehl agys Zustand in
/// `agy-status/<chat-id>.json` schreibt. Weil das Skript im Prozess dieses
/// Tabs läuft, gehört jede Datei genau zu ihrem Chat; eine fremde agy-Sitzung
/// kann so nie gegriffen werden. Ereignisgesteuert über eine
/// `DispatchSource` auf dem Ordner, kein Polling.
///
/// Datenschutz: Die Datei kann trotz geleerter Adresse Daten des Kontos
/// tragen (Kontingent, Tarif). Ordner 0700, Dateien 0600; gelesen werden nur
/// die Felder von `AntigravityStatusLine`, nie geloggt, nie im Workspace.
@MainActor
final class AntigravityStatusBridge {
    static let shared = AntigravityStatusBridge()

    /// Neuer Zustand eines Chats; `nil` = Datei da, aber nicht lesbar.
    var onUpdate: ((UUID, AntigravityStatusLine?) -> Void)?

    let paths: AntigravityStatusPaths
    private let readQueue = DispatchQueue(label: "com.whisperm8.agy-status", qos: .utility)
    private var tracked: [UUID: Entry] = [:]
    private var directorySource: DispatchSourceFileSystemObject?
    private var scanPending = false
    private var rescanRequested = false

    private struct Entry {
        var lastModified: Date?
        var lastEventAt: Date?
        var line: AntigravityStatusLine?
        /// Uhren seit der letzten Meldung.
        var clock: AntigravityClockWatch?
        /// Zuletzt geloggte Ablehnung wegen der Uhr, je Art.
        var clockRefusalLogged: [String: ContinuousClock.Instant] = [:]
        /// Übernahme: Zeit der Statusdatei beim Start der Beobachtung, vor dem
        /// ersten Lesen. `nil` bei einem frischen Start.
        var adoptedStatus: FileTime?
    }

    /// Wanduhr, stetige Uhr und Dateizeiten (Tests setzen eigene).
    var now: () -> Date = { Date() }
    var steady: () -> TimeInterval = { AntigravityClockReading.steadySeconds() }
    var readFileTime: (String) -> FileTime = { AntigravityStatusBridge.fileTime($0) }
    private var clockObserver: NSObjectProtocol?

    init(paths: AntigravityStatusPaths = AntigravityStatusPaths()) {
        self.paths = paths
    }

    // MARK: Start

    /// Legt die Ordner (0700) und die Settings-Datei (0600) an und räumt
    /// einen alten Zustand weg. Rückgabe: Pfad für `--settings`, `nil` bei
    /// einem Schreibfehler (der Chat startet dann ohne Status).
    func prepareLaunch(localSessionID: UUID) -> String? {
        do {
            try Self.ensurePrivateDirectory(paths.settingsDirectory)
            try Self.ensurePrivateDirectory(paths.statusDirectory)
            removeAbandonedFiles(keeping: localSessionID)
            let statusFile = paths.statusFileURL(localSessionID: localSessionID)
            try? FileManager.default.removeItem(at: statusFile)
            let settingsFile = paths.settingsFileURL(localSessionID: localSessionID)
            try AntigravitySettingsBuilder.settingsData(statusFile: statusFile)
                .write(to: settingsFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsFile.path)
            // Beobachtet wird erst ab `startTracking`: Scheitert der Start
            // (etwa an der Doppelstart-Sperre), bleibt nichts hängen.
            return settingsFile.path
        } catch {
            Logger.agentStore.error(
                "agy_status_prepare_failed session=\(localSessionID.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Beobachten

    /// Beginnt (oder setzt nach einer Übernahme fort) das Lesen der
    /// Statusdatei und liest den aktuellen Stand sofort.
    /// - Parameter fresh: neuer Prozess — ein gemerkter Stand eines früheren
    ///   Laufs wird verworfen; bei einer Übernahme (`false`) bleibt er.
    func startTracking(localSessionID: UUID, fresh: Bool = false) {
        if fresh || tracked[localSessionID] == nil {
            var entry = Entry()
            // Übernahme: Merkpunkt, bevor der erste Durchgang die Datei liest.
            if !fresh { entry.adoptedStatus = Self.statusFileTime(paths.statusFileURL(localSessionID: localSessionID)) }
            tracked[localSessionID] = entry
        }
        ensureSource()
        ensureClockObserver()
        requestScan()
    }

    /// Beendet das Lesen. `removeFiles` räumt Status- und Settings-Datei weg
    /// (Prozess beendet); bei einer Übergabe bleiben sie liegen.
    func stopTracking(localSessionID: UUID, removeFiles: Bool) {
        tracked.removeValue(forKey: localSessionID)
        if removeFiles { Self.removeFiles(localSessionID: localSessionID, paths: paths) }
        if tracked.isEmpty {
            directorySource?.cancel()
            directorySource = nil
            clockObserver.map(NotificationCenter.default.removeObserver)
            clockObserver = nil
        }
    }

    func isTracking(_ localSessionID: UUID) -> Bool { tracked[localSessionID] != nil }

    /// Status- und Settings-Datei eines Chats löschen (auch ohne Beobachtung).
    nonisolated static func removeFiles(localSessionID: UUID, paths: AntigravityStatusPaths) {
        for url in [paths.statusFileURL(localSessionID: localSessionID),
                    paths.settingsFileURL(localSessionID: localSessionID)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Wie lange Dateien eines nicht beobachteten Chats liegen bleiben dürfen
    /// (nach einem Absturz). Eine Übergabe beim Neustart braucht Sekunden.
    static let abandonedFileSeconds: TimeInterval = 3600

    /// Aufräumen nach dem App-Start: alles, was dann nicht beobachtet wird
    /// und nicht gerade erst geschrieben wurde. Läuft eine Minute nach dem
    /// Start, wenn übernommene Chats wieder beobachtet werden. Fängt auch eine
    /// Statusdatei, die agy beim Beenden der App nach dem Löschen noch einmal
    /// schrieb (gedrosselter Aufruf nach dem Abbruch des Turns).
    func removeUntrackedFiles(now: Date = Date()) {
        removeFiles(olderThan: 10, keeping: nil, now: now)
    }

    /// Räumt Dateien von Chats weg, die nicht beobachtet werden und seit
    /// `abandonedFileSeconds` unverändert sind.
    private func removeAbandonedFiles(keeping keep: UUID, now: Date = Date()) {
        removeFiles(olderThan: Self.abandonedFileSeconds, keeping: keep, now: now)
    }

    private func removeFiles(olderThan seconds: TimeInterval, keeping keep: UUID?, now: Date) {
        let fileManager = FileManager.default
        for directory in [paths.statusDirectory, paths.settingsDirectory] {
            let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names {
                let id = UUID(uuidString: String(name.split(separator: ".").first ?? ""))
                if let keep, id == keep { continue }
                if let id, tracked[id] != nil { continue }
                let url = directory.appendingPathComponent(name)
                guard let modified = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) > seconds else { continue }
                try? fileManager.removeItem(at: url)
            }
        }
    }

    /// Zuletzt gesehener Zustand (für Diagnose und Tests).
    func lastLine(for localSessionID: UUID) -> AntigravityStatusLine? { tracked[localSessionID]?.line }

    /// Änderungszeit der zuletzt gelesenen Statusdatei.
    func lastEventDate(for localSessionID: UUID) -> Date? { tracked[localSessionID]?.lastEventAt }

    /// Liegt die zuletzt gelesene Statusdatei erst seit der Übernahme da?
    /// Verglichen wird nur, ob ihre Zeit vom Merkpunkt abweicht, nicht mit der
    /// Uhr: Ging die Uhr beim Schreiben der alten Datei vor, wäre eine echte
    /// neue Meldung sonst eine Weile „älter“. Das Skript schreibt in eine
    /// Zwischendatei und benennt sie um; ihr Inhalt kann deshalb Millisekunden
    /// vor dem Merkpunkt entstanden sein, stammt dann aber aus der Lücke der
    /// Übergabe. `nil` = kein verlässlicher Merkpunkt (frischer Start, oder
    /// die Datei war damals nicht lesbar).
    func statusIsNewSinceAdoption(_ localSessionID: UUID) -> Bool? {
        guard let entry = tracked[localSessionID], let mark = entry.adoptedStatus else { return nil }
        guard let modified = entry.lastModified else { return false }
        switch mark {
        case .missing: return true
        case .modified(let date): return modified != date
        case .unreadable: return nil
        }
    }

    private func ensureSource() {
        guard directorySource == nil else { return }
        try? Self.ensurePrivateDirectory(paths.statusDirectory)
        let descriptor = open(paths.statusDirectory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            Logger.agentStore.error("agy_status_watch_failed errno=\(errno)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .extend], queue: readQueue)
        source.setEventHandler { [weak self, weak source] in
            // Ordner gelöscht oder ersetzt: neu ansetzen, sonst hinge die
            // Beobachtung am alten Ordner.
            let replaced = source.map { !$0.data.intersection([.delete, .rename]).isEmpty } ?? false
            Task { @MainActor in
                guard let self else { return }
                if replaced {
                    self.directorySource?.cancel()
                    self.directorySource = nil
                    self.ensureSource()
                }
                self.requestScan()
            }
        }
        source.setCancelHandler { close(descriptor) }
        directorySource = source
        source.resume()
    }

    /// Liest geänderte Dateien abseits des Main Threads; mehrere Ereignisse
    /// kurz hintereinander werden zu einem Durchgang.
    func requestScan() {
        guard !tracked.isEmpty else { return }
        // Kam während eines Durchgangs ein Ereignis, gleich danach noch einmal.
        guard !scanPending else { rescanRequested = true; return }
        scanPending = true
        let known = tracked.mapValues(\.lastModified)
        let paths = self.paths
        readQueue.async { [weak self] in
            let results = Self.read(known: known, paths: paths)
            Task { @MainActor in
                guard let self else { return }
                self.scanPending = false
                self.apply(results)
                if self.rescanRequested {
                    self.rescanRequested = false
                    self.requestScan()
                }
            }
        }
    }

    struct ReadResult: Equatable {
        var localSessionID: UUID
        var modified: Date
        var line: AntigravityStatusLine?
    }

    /// Pur bis auf das Lesen der Dateien: nur Chats, deren Datei sich seit
    /// dem letzten Mal geändert hat.
    nonisolated static func read(known: [UUID: Date?], paths: AntigravityStatusPaths) -> [ReadResult] {
        known.compactMap { id, lastModified in
            let url = paths.statusFileURL(localSessionID: id)
            guard let modified = statusFileModified(url),
                  modified != lastModified,
                  let data = try? Data(contentsOf: url) else { return nil }
            return ReadResult(localSessionID: id, modified: modified, line: AntigravityStatusLine.parse(data))
        }
    }

    /// Änderungszeit einer Statusdatei. Wer sie mit einer gelesenen Meldung
    /// vergleicht, liest sie hierüber: Eine andere Umrechnung (etwa `lstat`)
    /// kann um Bruchteile einer Mikrosekunde abweichen.
    nonisolated static func statusFileModified(_ url: URL) -> Date? {
        guard case .modified(let date) = statusFileTime(url) else { return nil }
        return date
    }

    nonisolated static func statusFileTime(_ url: URL) -> FileTime {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let date = attributes[.modificationDate] as? Date else { return .unreadable }
            return .modified(date)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
    }

    /// Ergebnisse übernehmen und melden (aus `requestScan`, im Test direkt).
    func apply(_ results: [ReadResult]) {
        for result in results where tracked[result.localSessionID] != nil {
            tracked[result.localSessionID]?.lastModified = result.modified
            // Die Änderungszeit der Datei, nicht die Lesezeit: Nach einer
            // Übernahme wäre ein alter Stand sonst „neuer“ als agys Sitzungsdatei.
            // Nie in der Zukunft (Uhr zurückgestellt): das verlängerte das „frisch“.
            tracked[result.localSessionID]?.lastEventAt = min(result.modified, now())
            let reading = AntigravityClockReading.take(now: now, steady: steady)
            let clock = AntigravityClockWatch(reading: reading, statusAt: result.modified)
            tracked[result.localSessionID]?.clock = clock
            if clock.isUnsure {
                let reason = reading == nil ? "unmeasurable" : "statusFromFuture"
                Logger.agentStore.notice(
                    "agy_clock_unsure session=\(result.localSessionID.uuidString, privacy: .public) reason=\(reason, privacy: .public)")
            }
            tracked[result.localSessionID]?.line = result.line
            onUpdate?(result.localSessionID, result.line)
        }
    }

    enum ClockState: Equatable {
        case reliable
        /// Die Uhren ließen sich jetzt nicht zusammen ablesen.
        case unmeasurable
        /// Seit der letzten Meldung gemerkt (Rücksprung, Meldung aus der
        /// Zukunft oder bei der Meldung nicht messbar).
        case unsureSinceStatus
    }

    /// Misst die Uhren und merkt sich einen Rücksprung bis zur nächsten
    /// Meldung (`AntigravityClockWatch`). Gemessen wird bei jeder Prüfung,
    /// etwa einmal je Minute und bei jeder gemeldeten Uhränderung.
    func clockIsReliable(for localSessionID: UUID) -> Bool {
        clockState(for: localSessionID) == .reliable
    }

    func clockState(for localSessionID: UUID) -> ClockState {
        guard var clock = tracked[localSessionID]?.clock else { return .reliable }
        // Nicht messbar: jetzt nicht senden, aber keinen Sprung merken.
        guard let reading = AntigravityClockReading.take(now: now, steady: steady) else { return .unmeasurable }
        if let before = clock.note(reading) {
            let backMs = Int(((before.offset - reading.offset) * 1000).rounded())
            let seconds = Int(reading.steady - before.steady)
            Logger.agentStore.notice(
                "agy_clock_unsure session=\(localSessionID.uuidString, privacy: .public) reason=setBack backMs=\(backMs, privacy: .public) sinceSeconds=\(seconds, privacy: .public)")
        }
        tracked[localSessionID]?.clock = clock
        return clock.isUnsure ? .unsureSinceStatus : .reliable
    }

    /// Stetige Uhr der Log-Drosselung (Test-Naht).
    var instant: () -> ContinuousClock.Instant = { .now }

    /// Ablehnung wegen der Uhr fürs Log (Test-Naht).
    var logClockRefusal: (UUID, String) -> Void = { id, line in
        Logger.agentStore.notice(
            "agy_clock_refused session=\(id.uuidString, privacy: .public) \(line, privacy: .public)")
    }

    /// Eine Prüfung mit Absender lehnte wegen der Uhr ab: Art und, bei einer
    /// Zeit in der Zukunft, ihr Vorlauf in ms. Je Chat und Art höchstens
    /// einmal je Sekunde (der Vorlauf ändert sich mit jeder Prüfung), auch
    /// wenn sich Arten abwechseln.
    /// - Parameter ahead: Vorlauf der spätesten Zeit der Prüfung vor „jetzt“.
    func noteClockRefusal(_ localSessionID: UUID, clock: ClockState, ahead: TimeInterval?) {
        guard tracked[localSessionID] != nil else { return }
        let line: String
        switch clock {
        case .unmeasurable: line = "kind=unmeasurable"
        case .unsureSinceStatus: line = "kind=sinceStatus"
        case .reliable: line = "kind=future aheadMs=\(Int(((ahead ?? 0) * 1000).rounded()))"
        }
        let kind = String(line.prefix { $0 != " " })
        let moment = instant()
        if let last = tracked[localSessionID]?.clockRefusalLogged[kind], last.duration(to: moment) < .seconds(1) {
            return
        }
        tracked[localSessionID]?.clockRefusalLogged[kind] = moment
        logClockRefusal(localSessionID, line)
    }

    func noteClockChange() {
        for id in tracked.keys { _ = clockIsReliable(for: id) }
    }

    private func ensureClockObserver() {
        guard clockObserver == nil else { return }
        clockObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.noteClockChange() }
        }
    }

    /// Ordner nur für den Nutzer (0700), auch wenn es ihn schon gab.
    nonisolated static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    // MARK: Sicherheitsnetz

    /// Wie lange „arbeitet“ ohne jedes Lebenszeichen gilt. agy meldet nur
    /// Wechsel; schaltet es die Statuszeile ab (30 Fehler in Folge) oder hängt
    /// es, bliebe der Punkt sonst grün.
    static let staleWorkingSeconds: TimeInterval = 600

    /// Pur: Weder die Statuszeile noch die Sitzungsdatei von agy haben sich
    /// seit `staleWorkingSeconds` gerührt.
    nonisolated static func isStale(lastEventAt: Date?, conversationActivity: Date?, now: Date) -> Bool {
        let newest = [lastEventAt, conversationActivity].compactMap { $0 }.max()
        guard let newest else { return true }
        return now.timeIntervalSince(newest) > staleWorkingSeconds
    }

    enum FileTime: Equatable {
        case modified(Date)
        case missing
        /// Jeder andere Fehler (Rechte, Datenträger): nicht „fehlt“.
        case unreadable
    }

    struct ConversationFiles: Equatable {
        var database: Date?
        var databaseReadable = true
        var wal: Date?
        var walReadable = true
    }

    /// Änderungszeiten von `<id>.db` und `<id>.db-wal` (nur `lstat`). Erst die
    /// `-wal`: Fehlt sie da, steckt jeder Checkpoint davor schon in der
    /// `.db`-Zeit. Andersherum verglichen wir eine alte `.db`, wenn der
    /// Checkpoint zwischen beiden liegt. Danach noch einmal die `-wal`: Legt
    /// agy sie erst nach der ersten Lesung an, zählt sie trotzdem.
    nonisolated static func conversationFiles(
        conversationID rawID: String, home: URL = AntigravityConversationID.agyHome,
        fileTime: (String) -> FileTime = AntigravityStatusBridge.fileTime
    ) -> ConversationFiles {
        guard let conversationID = AntigravityConversationID.validated(rawID) else { return ConversationFiles() }
        let database = home.appendingPathComponent(
            ".gemini/antigravity-cli/conversations/\(conversationID).db").path
        let walBefore = fileTime(database + "-wal")
        let databaseTime = fileTime(database)
        let walAfter = fileTime(database + "-wal")
        // Erst da, dann weg: Der Checkpoint lag zwischen den Lesungen, die
        // `.db`-Zeit kann davor oder danach stammen. Diese eine Prüfung gilt
        // als nicht lesbar; die nächste liest neu.
        var walVanished = false
        if case .modified = walBefore, walAfter == .missing { walVanished = true }
        var files = ConversationFiles(databaseReadable: databaseTime != .unreadable,
                                      walReadable: walBefore != .unreadable && walAfter != .unreadable
                                          && !walVanished)
        if case .modified(let date) = databaseTime { files.database = date }
        for case .modified(let date) in [walBefore, walAfter] { files.wal = max(files.wal ?? date, date) }
        return files
    }

    nonisolated static func fileTime(_ path: String) -> FileTime {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .missing : .unreadable }
        return .modified(Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000))
    }

    /// Letzte Änderung der Sitzungsdatei von agy (nur gelesen, nie geschrieben).
    nonisolated static func conversationActivity(conversationID rawID: String,
                                                 home: URL = AntigravityConversationID.agyHome) -> Date? {
        guard let conversationID = AntigravityConversationID.validated(rawID) else { return nil }
        let directory = home.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
        return ["\(conversationID).db", "\(conversationID).db-wal"].compactMap { name in
            (try? FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(name).path))?[.modificationDate] as? Date
        }.max()
    }
}
