import Foundation
import os

/// Spur von agys Schreibungen in die Sitzungsdatei (Plan
/// docs/plans/antigravity-chat.md, Paket 3, Auflage D).
///
/// agy arbeitet im WAL-Modus: Jeder neue Schritt (auch eine Freigabe) schreibt
/// zuerst in `<id>.db-wal`. 29,7 s nach der letzten Schreibung schließt agy die
/// Datenbank, schreibt die `.db` (Checkpoint) und löscht die `-wal` im selben
/// Moment — auch während ein Dialog offen steht (Messungen D3 bis D5).
struct AntigravityWriteTrace: Equatable {
    /// Jüngste beobachtete Schreibung in die `-wal` (Änderungszeit).
    var lastWriteAt: Date?
    /// Löschzeit (`st_ctime` über den offenen Deskriptor) der zuletzt
    /// beobachteten `-wal`; gemessen gleich der Zeit des Checkpoints.
    var walUnlinkedAt: Date?
    /// Übernahme ohne Spur (ältere App, unsichere Uhr, selbst ohne Spur
    /// übernommen), auch ohne gebundene Konversation: `check` sperrt jede
    /// Meldung bis zu diesem Zeitpunkt. Aufgehoben wird die Sperre in
    /// `noteStatus`, mit Merkpunkt der Brücke durch eine Statusdatei mit
    /// anderer Zeit, sonst durch eine spätere Meldung.
    var blockedUntilStatusAfter: Date?
    /// Letztes Enter der App in diesen Tab: Bis agy danach eine Statusmeldung
    /// schreibt, gilt nichts als sicher — agys Schritt nach dem Enter fiele
    /// sonst ins Toleranzfenster, und ohne Konversation gäbe es gar keine Spur.
    var lastSentAt: Date?
}

/// Pur: Lässt agys Dateispur ein „ruht“ als sicher gelten?
enum AntigravityLifeSign {
    /// Toleranz zwischen Dateizeiten (Abschluss des Turns, Checkpoint 1 ms vor
    /// dem Löschen gemessen; mit Reserve).
    static let tolerance: TimeInterval = 3

    enum Result: Equatable {
        case ok
        /// agy hat seit dem „ruht“ in seine Sitzung geschrieben.
        case written(Evidence)
        /// Gebunden, aber die `.db` fehlt, oder die `-wal` ist nicht lesbar.
        case unreadable
        /// Den Zeiten ist nicht zu trauen: Die Uhr wurde zurückgestellt, oder
        /// eine Zeit liegt in der Zukunft.
        case clockUnsure
        /// Nach eigenem Enter oder einer Übernahme ohne Spur: erst agys
        /// nächste Statusmeldung abwarten.
        case awaitingStatus
    }

    static func allows(idleAt: Date?, conversationBound: Bool, database: Date?, wal: Date?,
                       trace: AntigravityWriteTrace) -> Bool {
        check(idleAt: idleAt, conversationBound: conversationBound, database: database, wal: wal,
              trace: trace, walReadable: true, clockReliable: true) == .ok
    }

    /// - Parameters:
    ///   - idleAt: Änderungszeit der Statusdatei mit dem letzten „ruht“.
    ///   - conversationBound: Eine Konversation ist gebunden (sonst gibt es
    ///     vor dem ersten Auftrag noch keine Datei).
    ///   - database, wal: Änderungszeiten jetzt; `nil` = Datei fehlt.
    ///   - walReadable: `false` = die `-wal` ließ sich nicht lesen. Das ist
    ///     nicht dasselbe wie „fehlt“.
    ///   - clockReliable: Seit der letzten Meldung kein Rücksprung der Uhr erkannt
    ///     (`AntigravityStatusBridge.clockIsReliable`).
    ///   - now: nach dem Lesen der Dateien genommen.
    static func check(idleAt: Date?, conversationBound: Bool, database: Date?, wal: Date?,
                      trace: AntigravityWriteTrace, walReadable: Bool, clockReliable: Bool,
                      now: Date = Date()) -> Result {
        guard let idleAt else { return .awaitingStatus }
        if let blocked = trace.blockedUntilStatusAfter, idleAt <= blocked { return .awaitingStatus }
        if let sent = trace.lastSentAt, idleAt <= sent { return .awaitingStatus }
        let clockSure = clockReliable && idleAt <= now
        guard conversationBound else { return clockSure ? .ok : .clockUnsure }
        // Gebunden ohne `.db`: nicht lesbar, nie bereit.
        guard let database, walReadable else { return .unreadable }
        if let evidence = writtenEvidence(idleAt: idleAt, database: database, wal: wal, trace: trace) {
            return .written(evidence)
        }
        let times = [database, wal, trace.lastWriteAt, trace.walUnlinkedAt].compactMap { $0 }
        return clockSure && times.allSatisfy { $0 <= now } ? .ok : .clockUnsure
    }

    /// Welche Regel „geschrieben“ ergab und welche zwei Zeiten sie verglich.
    struct Evidence: Equatable {
        enum Rule: String {
            /// Beobachtete Schreibung in die `-wal` nach dem „ruht“.
            case observedWrite
            /// Die `-wal` steht und ist jünger als das „ruht“.
            case walNewer
            /// Keine `-wal`, und die `.db` ist jünger als „ruht“ und Löschen.
            case databaseNewer
        }

        var rule: Rule
        var found: Date
        /// Ohne die Toleranz.
        var reference: Date
    }

    /// Was dagegen spricht, dass agy seit dem „ruht“ nichts geschrieben hat;
    /// `nil` = nichts.
    static func writtenEvidence(idleAt: Date, database: Date, wal: Date?, trace: AntigravityWriteTrace) -> Evidence? {
        func newer(_ rule: Evidence.Rule, _ found: Date, than reference: Date) -> Evidence? {
            found > reference.addingTimeInterval(tolerance) ? Evidence(rule: rule, found: found, reference: reference) : nil
        }
        // Seit dem „ruht“ geschrieben (auch wenn die `-wal` schon wieder weg ist).
        if let written = trace.lastWriteAt, let evidence = newer(.observedWrite, written, than: idleAt) { return evidence }
        // Steht eine `-wal`, zählt nur sie; die `.db` ändert sich dann nicht.
        if let wal { return newer(.walNewer, wal, than: idleAt) }
        // Keine `-wal`: Nach dem beobachteten Löschen darf sich die `.db` nicht
        // geändert haben, sonst lief ein ganzer Zyklus unbemerkt. Liegt das
        // „ruht“ später, zählt es: Ohne `-wal` steht jede Schreibung in der
        // `.db`. Ist die höchstens 3 s jünger als das „ruht“, gab es keine
        // Schreibung später als „ruht“ plus 3 s, auch wenn die App ein
        // späteres Löschen verpasst hat (Uhrsprünge ausgenommen, siehe
        // `check`). Nie ein Löschen gesehen (oder agy ohne WAL): nur das „ruht“.
        return newer(.databaseNewer, database, than: max(idleAt, trace.walUnlinkedAt ?? idleAt))
    }

    /// Eine Ablehnung wegen „geschrieben“ fürs Log. Verglichen wird diese
    /// Struktur; die Zeile entsteht erst, wenn sie wirklich geschrieben wird.
    struct Refusal: Equatable {
        var evidence: Evidence
        var idleAt: Date?
        var database: Date?
        var wal: Date?
        var trace: AntigravityWriteTrace

        /// Nur Regel und Zeiten, keine Inhalte und keine Konversations-ID.
        var logLine: String {
            func text(_ date: Date?) -> String {
                guard let date else { return "none" }
                return date.formatted(.iso8601.year().month().day().timeZone(separator: .omitted)
                    .time(includingFractionalSeconds: true))
            }
            let late = Int((evidence.found.timeIntervalSince(evidence.reference) * 1000).rounded())
            return "rule=\(evidence.rule.rawValue) found=\(text(evidence.found)) reference=\(text(evidence.reference))"
                + " lateMs=\(late) toleranceMs=\(Int(AntigravityLifeSign.tolerance * 1000))"
                + " idle=\(text(idleAt)) db=\(text(database)) wal=\(text(wal))"
                + " lastWrite=\(text(trace.lastWriteAt)) unlinked=\(text(trace.walUnlinkedAt))"
        }
    }
}

/// Beobachtet je Antigravity-Chat die `-wal` der gebundenen Konversation
/// (Datei-Ereignisse, kein Takt) und den Ordner `conversations/` nur, um eine
/// neu angelegte `-wal` aufzugreifen. Nur `open(O_EVTONLY)` und `fstat`/`stat`;
/// agys Dateien werden nie gelesen oder geändert.
@MainActor
final class AntigravityWriteWatch {
    private let home: () -> URL
    private let queue = DispatchQueue(label: "com.whisperm8.agy-wal", qos: .utility)
    private var watched: [UUID: Watched] = [:]
    /// Eigene Enter je Chat, auch ohne gebundene Konversation.
    private var sentAt: [UUID: Date] = [:]
    /// Übernahme ohne Spur je Chat. Wie `sentAt` getrennt von `watched`: Eine
    /// andere gemeldete Konversation beginnt eine neue Spur, hebt diese Sperre
    /// aber nicht auf; ohne Konversation gibt es gar keine Spur.
    private var blockedAt: [UUID: Date] = [:]
    private var directorySource: DispatchSourceFileSystemObject?

    private struct Watched {
        var conversationID: String
        var trace = AntigravityWriteTrace()
        var walSource: DispatchSourceFileSystemObject?
    }

    init(home: @escaping () -> URL) {
        self.home = home
    }

    private var directory: URL {
        home().appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
    }

    func walURL(_ conversationID: String) -> URL {
        directory.appendingPathComponent("\(conversationID).db-wal")
    }

    func trace(for sessionID: UUID) -> AntigravityWriteTrace {
        var trace = watched[sessionID]?.trace ?? AntigravityWriteTrace()
        trace.lastSentAt = sentAt[sessionID]
        trace.blockedUntilStatusAfter = blockedAt[sessionID]
        return trace
    }

    func conversationID(for sessionID: UUID) -> String? { watched[sessionID]?.conversationID }

    /// Wird gerade eine `-wal` per Deskriptor beobachtet? (Diagnose, Tests)
    func isWatchingWAL(_ sessionID: UUID) -> Bool { watched[sessionID]?.walSource != nil }

    /// Beobachtet die Konversation dieses Chats. Eine neue ID (`/clear`)
    /// beginnt eine neue Spur; dieselbe ID behält sie und setzt nur fehlende
    /// Beobachter neu an (den Ordner gab es beim ersten Mal vielleicht nicht).
    func watch(sessionID: UUID, conversationID rawID: String, adopted trace: AntigravityWriteTrace? = nil) {
        guard let conversationID = AntigravityConversationID.validated(rawID) else { return }
        if watched[sessionID]?.conversationID != conversationID {
            watched.removeValue(forKey: sessionID)?.walSource?.cancel()
            watched[sessionID] = Watched(conversationID: conversationID)
        }
        if var trace {
            if let sent = trace.lastSentAt { noteSent(sessionID: sessionID, at: sent) }
            if let blocked = trace.blockedUntilStatusAfter { markUnknown(sessionID: sessionID, now: blocked) }
            trace.lastSentAt = nil
            trace.blockedUntilStatusAfter = nil
            watched[sessionID]?.trace = trace
        }
        ensureDirectorySource()
        openWAL(sessionID: sessionID)
    }

    /// Übernahme ohne Spur: gesperrt bis zu einer Statusmeldung nach der
    /// Übernahme (siehe `noteStatus`), mit und ohne gebundene Konversation.
    /// `now` ist die Sperrzeit für `check`.
    func markUnknown(sessionID: UUID, now: Date = Date()) {
        blockedAt[sessionID] = max(blockedAt[sessionID] ?? .distantPast, now)
    }

    /// Die App hat ein Enter in diesen Tab geschickt.
    func noteSent(sessionID: UUID, at date: Date = Date()) {
        sentAt[sessionID] = max(sentAt[sessionID] ?? .distantPast, date)
    }

    /// agy hat eine Statusmeldung mit dieser Dateizeit geschrieben: Sperren
    /// bis dahin erledigen sich (auch für die Übergabe beim nächsten Neustart).
    /// Eine Löschzeit in der Zukunft (die Uhr ging beim Löschen vor) fällt weg:
    /// Als späterer Zeitpunkt verdeckte sie sonst einen verpassten Zyklus.
    /// - Parameter newSinceAdoption: Die Statusdatei ist nach der Übernahme
    ///   geschrieben (Merkpunkt der Brücke, ohne Uhr). Nur ohne Merkpunkt
    ///   (`nil`) entscheidet für die Übernahme-Sperre die Zeit.
    /// - Returns: `true`, wenn die Sperre der Übernahme damit aufgehoben ist.
    @discardableResult
    func noteStatus(sessionID: UUID, at date: Date, now: Date = Date(), newSinceAdoption: Bool? = nil) -> Bool {
        if let unlinked = watched[sessionID]?.trace.walUnlinkedAt, unlinked > now {
            watched[sessionID]?.trace.walUnlinkedAt = nil
        }
        if let sent = sentAt[sessionID], date > sent { sentAt[sessionID] = nil }
        guard let blocked = blockedAt[sessionID], newSinceAdoption ?? (date > blocked) else { return false }
        blockedAt[sessionID] = nil
        return true
    }

    func stop(sessionID: UUID) {
        sentAt.removeValue(forKey: sessionID)
        blockedAt.removeValue(forKey: sessionID)
        watched.removeValue(forKey: sessionID)?.walSource?.cancel()
        if watched.isEmpty {
            directorySource?.cancel()
            directorySource = nil
        }
    }

    // MARK: Ereignisse (im Test direkt)

    /// Eine Schreibung mit dieser Änderungszeit wurde beobachtet.
    func noteWrite(sessionID: UUID, conversationID: String, modified: Date) {
        guard watched[sessionID]?.conversationID == conversationID else { return }
        let previous = watched[sessionID]?.trace.lastWriteAt ?? .distantPast
        watched[sessionID]?.trace.lastWriteAt = max(previous, modified)
    }

    /// Die beobachtete `-wal` wurde gelöscht (Löschzeit aus `st_ctime`).
    /// - Parameter source: Quelle, die das meldet; eine veraltete Meldung
    ///   (Quelle schon ersetzt) zählt nur als Schreibung.
    func noteUnlink(sessionID: UUID, conversationID: String, modified: Date, unlinkedAt: Date,
                    source: ObjectIdentifier?) {
        guard watched[sessionID]?.conversationID == conversationID else { return }
        noteWrite(sessionID: sessionID, conversationID: conversationID, modified: modified)
        let current = watched[sessionID]?.walSource.map { ObjectIdentifier($0 as AnyObject) }
        guard source == nil || source == current else { return }
        watched[sessionID]?.trace.walUnlinkedAt = unlinkedAt
        watched[sessionID]?.walSource?.cancel()
        watched[sessionID]?.walSource = nil
    }

    /// Eine `-wal` wurde geöffnet. `false` = schon gelöscht (`links == 0`),
    /// als Löschen verbucht; die Quelle wird nicht behalten.
    func noteOpened(sessionID: UUID, conversationID: String, modified: Date, changed: Date, links: UInt16) -> Bool {
        guard links > 0 else {
            noteUnlink(sessionID: sessionID, conversationID: conversationID, modified: modified,
                       unlinkedAt: changed, source: nil)
            return false
        }
        noteWrite(sessionID: sessionID, conversationID: conversationID, modified: modified)
        return true
    }

    /// Ereignis, dessen `fstat` scheiterte: Schreibung und Löschen jetzt.
    func noteEventWithoutStatus(sessionID: UUID, conversationID: String, source: ObjectIdentifier?, now: Date = Date()) {
        noteUnlink(sessionID: sessionID, conversationID: conversationID, modified: now, unlinkedAt: now, source: source)
        openWAL(sessionID: sessionID)
    }

    // MARK: Deskriptoren

    private func ensureDirectorySource() {
        guard directorySource == nil else { return }
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY)
        // Ordner fehlt (agy lief noch nie): beim nächsten `watch` erneut.
        guard descriptor >= 0 else {
            Logger.agentStore.debug("agy_wal_directory_missing errno=\(errno)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            // Ordner gelöscht oder ersetzt: neu ansetzen (wie die Statusbrücke).
            let replaced = source.map { !$0.data.intersection([.delete, .rename]).isEmpty } ?? false
            Task { @MainActor in
                guard let self else { return }
                if replaced {
                    self.directorySource?.cancel()
                    self.directorySource = nil
                    self.ensureDirectorySource()
                }
                self.reopenMissingWALs()
            }
        }
        source.setCancelHandler { close(descriptor) }
        directorySource = source
        source.resume()
    }

    /// Ordner-Ereignis (auch von fremden agy-Sitzungen): nur für Chats ohne
    /// offene `-wal` ein `open`-Versuch.
    private func reopenMissingWALs() {
        for (sessionID, item) in watched where item.walSource == nil {
            openWAL(sessionID: sessionID)
        }
    }

    private func openWAL(sessionID: UUID) {
        guard let item = watched[sessionID], item.walSource == nil else { return }
        let conversationID = item.conversationID
        let descriptor = open(walURL(conversationID).path, O_EVTONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else { return }
        // Was beim Öffnen schon in der Datei steht, zählt als Schreibung. Ist
        // sie schon gelöscht (zwischen open und hier), gleich als Löschen
        // verbuchen und nicht an einem toten Inode hängen bleiben.
        guard let status = Self.fileStatus(descriptor),
              noteOpened(sessionID: sessionID, conversationID: conversationID, modified: status.modified,
                         changed: status.changed, links: status.links) else {
            close(descriptor)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue)
        let token = ObjectIdentifier(source as AnyObject)
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let events = source.data
            // fstat über den offenen Deskriptor: geht auch nach dem Löschen.
            guard let status = Self.fileStatus(descriptor) else {
                // Unklar, was passiert ist: als Schreibung und Löschen jetzt
                // verbuchen (eher Sperre als Senden) und neu ansetzen.
                Task { @MainActor in
                    self?.noteEventWithoutStatus(sessionID: sessionID, conversationID: conversationID, source: token)
                }
                return
            }
            let gone = !events.intersection([.delete, .rename]).isEmpty || status.links == 0
            Task { @MainActor in
                guard let self else { return }
                if gone {
                    self.noteUnlink(sessionID: sessionID, conversationID: conversationID,
                                    modified: status.modified, unlinkedAt: status.changed, source: token)
                    // Eine neue `-wal` kann schon da sein.
                    self.openWAL(sessionID: sessionID)
                } else {
                    self.noteWrite(sessionID: sessionID, conversationID: conversationID, modified: status.modified)
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        watched[sessionID]?.walSource = source
        source.resume()
    }

    nonisolated private static func fileStatus(_ descriptor: Int32) -> (modified: Date, changed: Date, links: UInt16)? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        func date(_ spec: timespec) -> Date {
            Date(timeIntervalSince1970: TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000)
        }
        return (date(info.st_mtimespec), date(info.st_ctimespec), info.st_nlink)
    }
}
