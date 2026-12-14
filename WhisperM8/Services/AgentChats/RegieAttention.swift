import Combine
import Foundation

/// Der Merker enthält nur die Referenz. Keine Kopie des Gesprächs oder der Dateifreigabe.
struct RegieReply: Codable, Hashable, Identifiable {
    let chat: UUID
    let message: UUID
    var id: Self { self }

    static func text(_ message: AgentChatMessage) -> String? {
        guard message.role == .assistant else { return nil }
        let body = message.blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }; return nil
        }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    static func resolve(in messages: [AgentChatMessage], exact: UUID?) -> AgentChatMessage? {
        if let exact { return messages.first { $0.id == exact && text($0) != nil } }
        guard let last = messages.last(where: { $0.role != .system }), text(last) != nil else { return nil }
        return last
    }

    /// Nur am erkannten Turn-Ende, auf der Hintergrundwarteschlange des Watchers.
    /// Kein zweiter Dateizugriff: Der nächste Prompt kann schon geschrieben sein.
    static func finishedID(in tail: String, provider: AgentProvider) -> UUID? {
        for line in tail.split(separator: "\n").reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let message: AgentChatMessage?
            switch provider {
            case .claude: message = ClaudeTranscriptReader.parseEntry(row)
            case .codex: message = CodexTranscriptReader.parseEntry(row)
            case .antigravity: return nil
            }
            guard let message else { continue }
            guard text(message) != nil else { return nil }
            var generator = TranscriptStableIDGenerator()
            return generator.assign(message).id
        }
        return nil
    }

    static func load(session: AgentChatSession, path: String, exact: UUID? = nil) async -> AgentChatMessage? {
        guard let external = session.externalSessionID, !external.isEmpty, (session.effectiveKind == .chat || session.isBackgroundChat) else { return nil }
        let sizes = exact == nil ? [524288] : [524288, 2097152, 8388608]
        for bytes in sizes {
            let key = AgentTranscriptCache.Key(provider: session.provider, externalSessionID: external, cwd: path, tailBytes: bytes)
            guard !Task.isCancelled, let transcript = await AgentTranscriptCache.shared.transcript(for: key) else { return nil }
            if let match = resolve(in: transcript.messages, exact: exact) { return match }
            if !transcript.hasTruncatedHead { break }
        }
        return nil
    }
}

struct RegieReadState: Codable, Equatable {
    var last: [UUID: UUID] = [:]
    var unread: [UUID: UUID] = [:]
    var saved: [RegieReply] = []

    mutating func finished(_ item: RegieReply) {
        guard last[item.chat] != item.message else { return }
        last[item.chat] = item.message
        unread[item.chat] = item.message
    }
    mutating func read(_ item: RegieReply) {
        if unread[item.chat] == item.message { unread.removeValue(forKey: item.chat) }
    }
    mutating func toggle(_ item: RegieReply) {
        if let index = saved.firstIndex(of: item) { saved.remove(at: index) }
        else { saved.insert(item, at: 0) }
    }
}

@MainActor final class RegieAttention: ObservableObject {
    static let shared = RegieAttention()
    @Published private(set) var state: RegieReadState {
        didSet {
            if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
        }
    }
    private let defaults = UserDefaults.standard
    private let key = "regie.readState.v1"
    private var updates: [UUID: Task<Void, Never>] = [:]
    private init() {
        state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(RegieReadState.self, from: $0) } ?? RegieReadState()
    }
    func finished(_ session: AgentChatSession, path: String, messageID: UUID? = nil) {
        guard session.status != .archived, (session.effectiveKind == .chat || session.isBackgroundChat) else { return }
        updates.removeValue(forKey: session.id)?.cancel()
        if let messageID {
            guard session.externalSessionID?.isEmpty == false, state.last[session.id] != messageID else { return }
            state.finished(RegieReply(chat: session.id, message: messageID))
            return
        }
        updates[session.id] = Task { [weak self] in
            let reply = await RegieReply.load(session: session, path: path)
            guard let self, !Task.isCancelled else { return }
            self.updates[session.id] = nil
            guard let reply, self.state.last[session.id] != reply.id else { return }
            self.state.finished(RegieReply(chat: session.id, message: reply.id))
        }
    }
    func read(_ item: RegieReply) {
        guard state.unread[item.chat] == item.message else { return }
        state.read(item)
    }
    func toggle(_ item: RegieReply) { state.toggle(item) }
    func unread(_ chat: UUID) -> AnyPublisher<Bool, Never> {
        $state.map { $0.unread[chat] != nil }.removeDuplicates().eraseToAnyPublisher()
    }
}

struct RegieCase: Hashable, Identifiable {
    enum Kind: Int, CaseIterable { case question, failure, reply }
    let id: UUID
    let kind: Kind
    var message: UUID?
    var event: UUID?

    static func cases(ids: [UUID], status: [UUID: AgentSessionRuntimeStatus], unread: [UUID: UUID], events: [UUID: UUID] = [:]) -> [Self] {
        var seen = Set<UUID>()
        var buckets = [[Self]](repeating: [], count: Kind.allCases.count)
        for id in ids where seen.insert(id).inserted {
            let kind: Kind
            switch status[id] {
            case .awaitingInput: kind = .question
            case .errored: kind = .failure
            default: guard unread[id] != nil else { continue }; kind = .reply
            }
            buckets[kind.rawValue].append(Self(id: id, kind: kind, message: kind == .reply ? unread[id] : nil, event: events[id]))
        }
        return buckets.flatMap { $0 }
    }
}

struct RegieRound {
    var entries: [RegieCase] = []
    var cursor: UUID?
    func remaining(_ live: [RegieCase]) -> [RegieCase] {
        let open = Set(live)
        return entries.filter(open.contains)
    }
    func incoming(_ live: [RegieCase]) -> [RegieCase] {
        let known = Set(entries)
        return live.filter { !known.contains($0) }
    }
    func next(_ live: [RegieCase]) -> RegieCase? {
        let open = Set(live)
        let after = entries.firstIndex { $0.id == cursor }.map { $0 + 1 } ?? 0
        return (entries.dropFirst(after) + entries.prefix(after)).first { $0.id != cursor && open.contains($0) }
    }
}

extension RegieRound {
    /// Nur die tatsächlich sichtbaren Neuzugänge übernehmen. Beim gleichen Chat
    /// ersetzt eine neue Meldung den alten Stand, nicht einen anderen Platz.
    mutating func include(_ arrivals: [RegieCase]) {
        let replacements = Set(arrivals.map(\.id))
        entries.removeAll { replacements.contains($0.id) }
        let existing = entries
        entries = RegieCase.Kind.allCases.flatMap { kind in
            existing.filter { $0.kind == kind } + arrivals.filter { $0.kind == kind }
        }
    }
}
