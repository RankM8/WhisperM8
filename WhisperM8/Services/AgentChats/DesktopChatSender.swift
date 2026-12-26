import Foundation
import Security

// MARK: - Chats der Claude-Desktop-App als Absender

/// Ein Chat der Claude-Desktop-App, der `whisperm8 chats` unter eigenem Namen benutzt
/// statt als „extern“. Das geschieht von selbst beim ersten Aufruf, ohne Rückfrage an
/// den User (Entscheidung vom 26.12.2026). Belegt ist, dass der Aufruf aus der signierten
/// Desktop-App kommt; den Namen wählt der Chat selbst. Rechte eines App-Chats (Board,
/// `@self`, Vorschau) gibt es dadurch nicht.
struct DesktopChatSender: Equatable, Identifiable, Sendable {
    /// Claudes Sitzungs-ID, klein geschrieben.
    var sessionID: String
    /// Beim ersten Aufruf aus dem Titel, oder mit `chats introduce` gewählt.
    var name: String
    var folder: String?
    /// Der erkannte Prozess. Claudes Registry-Datei kann jeder Prozess des
    /// Users umschreiben; Prozess-ID und Startzeit kommen vom Kernel.
    var pid: Int32
    var processStart: Date

    var id: String { sessionID }

    /// Je Anmeldung neu. Ein vorgemerkter Auftrag gehört zu genau dieser, nicht zu
    /// einer späteren unter demselben Namen.
    var grant = UUID()

    static let labelPrefix = "Desktop-App: "

    /// So steht der Absender in Markerzeile, Warteschlange und Audit-Log. In der
    /// Markerzeile steht davor kein „von“, das alle anderen Absender tragen.
    var label: String { Self.labelPrefix + name }

    init(sessionID: String, name: String, folder: String?, pid: Int32, processStart: Date) {
        self.sessionID = sessionID.lowercased()
        self.name = Self.displayName(from: name)
        self.folder = folder
        self.pid = pid
        self.processStart = processStart
    }

    /// Rufname aus Titel oder gewünschtem Namen: der Teil vor dem Doppelpunkt
    /// („Friday: Ebene über …“ → „Friday“). Feste Zeichenmenge: Unsichtbare oder
    /// fremde, gleich aussehende Zeichen ergäben sonst ein zweites „Friday“.
    static func displayName(from title: String?) -> String {
        let head = (title ?? "").precomposedStringWithCanonicalMapping.unicodeScalars.prefix { $0 != ":" }
        let allowed = String(String.UnicodeScalarView(head.map { nameScalars.contains($0) ? $0 : " " }))
        let words = allowed.split(separator: " ").joined(separator: " ")
        let name = String(words.prefix(40)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Desktop-Chat" : name
    }

    private static let nameScalars = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_äöüÄÖÜß".unicodeScalars)
}

// MARK: - Ablage

/// Die erkannten Desktop-Chats. Nur im Speicher: Nach einem Neustart erkennt die App
/// sie beim nächsten Aufruf von selbst wieder.
final class DesktopChatSenderStore: @unchecked Sendable {
    static let shared = DesktopChatSenderStore()

    private let lock = NSLock()
    private var senders: [DesktopChatSender] = []
    private let processStart: @Sendable (Int32) -> Date?

    init(processStart: @escaping @Sendable (Int32) -> Date? = { ClaudeSessionRegistry.processStartTime(pid: $0) }) {
        self.processStart = processStart
    }

    /// Chats, deren Prozess noch lebt.
    func all() -> [DesktopChatSender] {
        lock.lock()
        defer { lock.unlock() }
        senders.removeAll { processStart($0.pid) != $0.processStart }
        return senders
    }

    /// Genau dieser Prozess mit genau dieser Sitzung.
    func sender(for record: ClaudeSessionRecord) -> DesktopChatSender? {
        all().first { $0.pid == record.pid && $0.sessionID == record.sessionID.lowercased() }
    }

    /// Der Eintrag zu diesem belegten Prozess, beim ersten Mal neu mit dem Namen aus
    /// seinem Titel. `nil`, wenn er inzwischen endete.
    func recognize(_ record: ClaudeSessionRecord) -> DesktopChatSender? {
        if let known = sender(for: record) { return known }
        guard let started = processStart(record.pid) else { return nil }
        let sender = DesktopChatSender(sessionID: record.sessionID, name: DesktopChatSender.displayName(from: record.name),
                                       folder: record.cwd, pid: record.pid, processStart: started)
        lock.lock()
        defer { lock.unlock() }
        // Je Prozess eine Unterhaltung: Die neue löst die alte ab.
        senders.removeAll { $0.pid == sender.pid || $0.sessionID == sender.sessionID }
        senders.append(sender)
        return sender
    }

    func rename(_ sender: DesktopChatSender, to name: String) -> DesktopChatSender {
        lock.lock()
        defer { lock.unlock() }
        var renamed = DesktopChatSender(sessionID: sender.sessionID, name: name, folder: sender.folder,
                                        pid: sender.pid, processStart: sender.processStart)
        // Schon Vorgemerktes gehört weiter zu ihm.
        renamed.grant = sender.grant
        senders.removeAll { $0.sessionID == sender.sessionID }
        senders.append(renamed)
        return renamed
    }

    /// Absender eines vorgemerkten Auftrags, sofern seine Anmeldung noch gilt.
    func sender(forGrant grant: UUID?) -> DesktopChatSender? {
        guard let grant else { return nil }
        return all().first { $0.grant == grant }
    }

    /// Ein vorgemerkter Auftrag trägt den Namen nur, solange genau die Anmeldung
    /// gilt, unter der er kam. Der Nachweis steht nie in der Datei: Die kann
    /// jeder Prozess des Users ändern und auf den nächsten App-Start warten.
    func withCurrentProof(_ prompt: QueuedPrompt) -> QueuedPrompt {
        guard prompt.enqueuedBy.hasPrefix(DesktopChatSender.labelPrefix) || prompt.desktopGrant != nil,
              sender(forGrant: prompt.desktopGrant) == nil else { return prompt }
        var unproven = prompt
        unproven.enqueuedBy = "extern"
        unproven.enqueuedVerified = false
        unproven.desktopGrant = nil
        return unproven
    }
}

// MARK: - Erkennung

/// Kommt ein Aufruf aus einem Desktop-Chat? Belegt wird das nicht
/// durch Angaben des Aufrufers, sondern durch seine Prozesskette ab der
/// Prozess-ID des Socket-Partners:
///
/// 1. Der nächste Claude-Prozess darüber ist Anthropics signiertes Claude Code.
/// 2. Über ihm steht die signierte Claude-Desktop-App, ohne weiteres Claude dazwischen.
/// 3. Claudes Registry nennt für ihn eine Sitzung der Desktop-App.
///
/// Subagents laufen im selben Prozess und treten deshalb unter demselben Namen auf.
enum DesktopChatSenderCheck {
    struct Probes {
        var record: (Int32) -> ClaudeSessionRecord?
        var isClaudeCode: (Int32) -> Bool
        var isDesktopApp: (Int32) -> Bool

        static func live() -> Probes {
            // Konten-Ordner einmal je Prüfung lesen, nicht je Vorfahr.
            let roots = ClaudeSessionRegistry.roots()
            return Probes(
                record: { AgentCallerIdentityCheck.registryRecord(pid: $0, roots: roots) },
                isClaudeCode: { isSigned($0, by: claudeCodeRequirement) },
                isDesktopApp: { isSigned($0, by: desktopAppRequirement) })
        }
    }

    /// Eintrag des Desktop-Chats hinter `chain` (Aufrufer zuerst), sonst `nil`.
    /// Bis zur Desktop-App darf kein zweiter Claude-Prozess dazwischenstehen: Sonst
    /// könnte ein anderer Desktop-Chat diese Sitzung per
    /// `claude --resume` in einem Unterprozess fortsetzen und ihren Namen tragen.
    static func desktopRecord(chain: [Int32], probes: Probes) -> ClaudeSessionRecord? {
        guard let index = chain.firstIndex(where: { probes.isClaudeCode($0) }),
              let record = probes.record(chain[index]), record.pid == chain[index],
              record.entrypoint == "claude-desktop", !record.isBackground else { return nil }
        let above = chain[(index + 1)...]
        guard let app = above.firstIndex(where: { probes.isDesktopApp($0) }),
              !above[..<app].contains(where: { probes.isClaudeCode($0) }) else { return nil }
        return record
    }

    // MARK: Signatur

    private static let claudeCodeRequirement = anthropicRequirement(identifier: "com.anthropic.claude-code")
    private static let desktopAppRequirement = anthropicRequirement(identifier: "com.anthropic.claudefordesktop")

    private static func anthropicRequirement(identifier: String) -> SecRequirement? {
        let text = "identifier \"\(identifier)\" and anchor apple generic "
            + "and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func isSigned(_ pid: Int32, by requirement: SecRequirement?) -> Bool {
        guard let requirement else { return false }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(
            nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code
        ) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
