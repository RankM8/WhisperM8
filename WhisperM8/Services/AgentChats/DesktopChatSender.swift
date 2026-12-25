import Foundation
import Security

// MARK: - Freigegebene Chats der Claude-Desktop-App

/// Ein Chat der Claude-Desktop-App, der `whisperm8 chats` unter eigenem Namen
/// benutzen darf statt als „extern“. Die Freigabe erteilt nur der User mit
/// Touch ID oder Mac-Passwort (`DesktopIntroductionDesk`). Rechte eines
/// App-Chats (Board, `@self`, Vorschau) gibt es dadurch nicht. Supervisor
/// dürfen Entscheidungen, die er weitergibt, aber als die des Users nehmen
/// (Skill `jarvis`), deshalb muss der Name belastbar sein.
struct DesktopChatSender: Equatable, Identifiable, Sendable {
    /// Claudes Sitzungs-ID, klein geschrieben.
    var sessionID: String
    /// Bei der Freigabe festgehalten. Ein späteres Umbenennen des Chats ändert
    /// den Absender nicht, sonst könnte er sich selbst einen Namen geben.
    var name: String
    var folder: String?
    /// Der freigegebene Prozess. Claudes Registry-Datei kann jeder Prozess des
    /// Users umschreiben; Prozess-ID und Startzeit kommen vom Kernel.
    var pid: Int32
    var processStart: Date

    var id: String { sessionID }

    /// Je Freigabe neu. Ein vorgemerkter Auftrag gehört zu genau dieser
    /// Freigabe, nicht zu einer späteren unter demselben Namen.
    let grant = UUID()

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

/// Die Freigaben des Users. **Nur im Speicher:** Eine Datei könnte jeder Prozess
/// des Users ändern und sich so freigeben. Dafür endet eine Freigabe mit der App
/// oder dem Prozess des Desktop-Chats; er meldet sich dann neu an.
final class DesktopChatSenderStore: @unchecked Sendable {
    static let shared = DesktopChatSenderStore()

    private let lock = NSLock()
    private var senders: [DesktopChatSender] = []
    private let processStart: @Sendable (Int32) -> Date?

    init(processStart: @escaping @Sendable (Int32) -> Date? = { ClaudeSessionRegistry.processStartTime(pid: $0) }) {
        self.processStart = processStart
    }

    /// Freigaben, deren Prozess noch lebt.
    func all() -> [DesktopChatSender] {
        lock.lock()
        defer { lock.unlock() }
        senders.removeAll { processStart($0.pid) != $0.processStart }
        return senders
    }

    /// Freigabe genau dieses Prozesses mit genau dieser Sitzung.
    func sender(for record: ClaudeSessionRecord) -> DesktopChatSender? {
        all().first { $0.pid == record.pid && $0.sessionID == record.sessionID.lowercased() }
    }

    /// Wer den Namen gerade trägt; Groß- und Kleinschreibung zählt nicht.
    func holder(ofName name: String) -> DesktopChatSender? {
        all().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Je Name und je Sitzung gibt es nur eine Freigabe: Die neue löst ab.
    func allow(_ sender: DesktopChatSender) {
        lock.lock()
        defer { lock.unlock() }
        senders.removeAll {
            $0.sessionID == sender.sessionID || $0.name.caseInsensitiveCompare(sender.name) == .orderedSame
        }
        senders.append(sender)
    }

    func revoke(sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        senders.removeAll { $0.sessionID == sessionID.lowercased() }
    }

    /// Freigabe, unter der ein Auftrag vorgemerkt wurde, sofern sie noch gilt.
    func sender(forGrant grant: UUID?) -> DesktopChatSender? {
        guard let grant else { return nil }
        return all().first { $0.grant == grant }
    }

    /// Ein vorgemerkter Auftrag trägt den Namen nur, solange genau die Freigabe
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

/// Kommt ein Aufruf aus einem freigegebenen Desktop-Chat? Belegt wird das nicht
/// durch Angaben des Aufrufers, sondern durch seine Prozesskette ab der
/// Prozess-ID des Socket-Partners:
///
/// 1. Der nächste Claude-Prozess darüber ist Anthropics signiertes Claude Code.
/// 2. Über ihm steht die signierte Claude-Desktop-App, ohne weiteres Claude dazwischen.
/// 3. Genau diesen Prozess mit dieser Sitzung hat der User freigegeben.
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
    /// könnte ein anderer Desktop-Chat die freigegebene Sitzung per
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

    /// Laufende Desktop-Chats für die Einstellungsseite. Liest Dateien und
    /// prüft Signaturen: nicht auf dem Main Thread aufrufen.
    static func runningChats() -> [ClaudeSessionRecord] {
        let probes = Probes.live()
        return ClaudeSessionRegistry.scan(roots: ClaudeSessionRegistry.roots()).filter { record in
            desktopRecord(chain: AgentCallerIdentityCheck.processChain(startingAt: record.pid), probes: probes) == record
        }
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
