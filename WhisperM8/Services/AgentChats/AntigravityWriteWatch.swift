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
    /// Übernahme ohne Spur (ältere App, Felder fehlen): gesperrt, bis eine
    /// Statusmeldung nach diesem Zeitpunkt kommt.
    var blockedUntilStatusAfter: Date?
}

/// Pur: Lässt agys Dateispur ein „ruht“ als sicher gelten?
enum AntigravityLifeSign {
    /// Toleranz zwischen Dateizeiten (Abschluss des Turns, Checkpoint 1 ms vor
    /// dem Löschen gemessen; mit Reserve).
    static let tolerance: TimeInterval = 3

    /// - Parameters:
    ///   - idleAt: Änderungszeit der Statusdatei mit dem letzten „ruht“.
    ///   - conversationBound: Eine Konversation ist gebunden (sonst gibt es
    ///     vor dem ersten Auftrag noch keine Datei).
    ///   - database, wal: Änderungszeiten jetzt; `nil` = Datei fehlt.
    static func allows(idleAt: Date?, conversationBound: Bool, database: Date?, wal: Date?,
                       trace: AntigravityWriteTrace) -> Bool {
        guard let idleAt else { return false }
        if let blocked = trace.blockedUntilStatusAfter, idleAt <= blocked { return false }
        guard conversationBound else { return true }
        // Gebunden ohne `.db`: nicht lesbar, nie bereit.
        guard let database else { return false }
        // Seit dem „ruht“ geschrieben (auch wenn die `-wal` schon wieder weg ist).
        if let written = trace.lastWriteAt, written > idleAt.addingTimeInterval(tolerance) { return false }
        // Steht eine `-wal`, zählt nur sie; die `.db` ändert sich dann nicht.
        if let wal { return wal <= idleAt.addingTimeInterval(tolerance) }
        // Keine `-wal`: Seit ihrem beobachteten Löschen darf sich die `.db`
        // nicht mehr geändert haben (sonst lief ein ganzer Zyklus unbemerkt).
        if let unlinked = trace.walUnlinkedAt { return database <= unlinked.addingTimeInterval(tolerance) }
        // Nie ein Löschen gesehen (oder agy ohne WAL): die `.db` selbst.
        return database <= idleAt.addingTimeInterval(tolerance)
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
        watched[sessionID]?.trace ?? AntigravityWriteTrace()
    }

    func conversationID(for sessionID: UUID) -> String? { watched[sessionID]?.conversationID }

    /// Beobachtet die Konversation dieses Chats. Eine neue ID (`/clear`)
    /// beginnt eine neue Spur; dieselbe ID lässt alles, wie es ist.
    func watch(sessionID: UUID, conversationID rawID: String, adopted trace: AntigravityWriteTrace? = nil) {
        guard let conversationID = AntigravityConversationID.validated(rawID) else { return }
        if let current = watched[sessionID], current.conversationID == conversationID {
            if let trace { watched[sessionID]?.trace = trace }
            return
        }
        stop(sessionID: sessionID)
        watched[sessionID] = Watched(conversationID: conversationID, trace: trace ?? AntigravityWriteTrace())
        ensureDirectorySource()
        openWAL(sessionID: sessionID)
    }

    /// Übernahme ohne Spur: gesperrt bis zur nächsten Statusmeldung.
    func markUnknown(sessionID: UUID, now: Date = Date()) {
        guard watched[sessionID] != nil else { return }
        watched[sessionID]?.trace.blockedUntilStatusAfter = now
    }

    func stop(sessionID: UUID) {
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
    func noteUnlink(sessionID: UUID, conversationID: String, modified: Date, unlinkedAt: Date) {
        guard watched[sessionID]?.conversationID == conversationID else { return }
        noteWrite(sessionID: sessionID, conversationID: conversationID, modified: modified)
        watched[sessionID]?.trace.walUnlinkedAt = unlinkedAt
        watched[sessionID]?.walSource?.cancel()
        watched[sessionID]?.walSource = nil
    }

    // MARK: Deskriptoren

    private func ensureDirectorySource() {
        guard directorySource == nil else { return }
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        // Ordner fehlt (agy lief noch nie): beim nächsten `watch` erneut.
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.reopenMissingWALs() }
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
        let descriptor = open(walURL(conversationID).path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        // Was beim Öffnen schon in der Datei steht, zählt als Schreibung.
        if let status = Self.fileStatus(descriptor) {
            noteWrite(sessionID: sessionID, conversationID: conversationID, modified: status.modified)
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let events = source.data
            // fstat über den offenen Deskriptor: geht auch nach dem Löschen.
            guard let status = Self.fileStatus(descriptor) else { return }
            let gone = !events.intersection([.delete, .rename]).isEmpty || status.links == 0
            Task { @MainActor in
                guard let self else { return }
                if gone {
                    self.noteUnlink(sessionID: sessionID, conversationID: conversationID,
                                    modified: status.modified, unlinkedAt: status.changed)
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
