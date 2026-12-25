import SwiftUI

enum RegieMailGroup: Int, CaseIterable, Identifiable {
    case question, failure, reply, working, paused, ready
    var id: Int { rawValue }
    static let secondary: Set<Self> = [.working, .paused, .ready]
    init(_ kind: RegieCase.Kind) {
        switch kind {
        case .question: self = .question
        case .failure: self = .failure
        case .reply: self = .reply
        }
    }
    var label: String {
        switch self {
        case .question: return String(localized: "Waiting for you")
        case .failure: return String(localized: "Errors")
        case .reply: return String(localized: "New replies")
        case .working: return String(localized: "Working")
        case .paused: return String(localized: "Paused")
        case .ready: return String(localized: "Ready")
        }
    }
    var icon: String {
        switch self {
        case .question: return "diamond.fill"
        case .failure: return "exclamationmark.circle.fill"
        case .reply: return "circle.fill"
        case .working: return "circle.dotted"
        case .paused: return "clock"
        case .ready: return "checkmark.circle"
        }
    }
    var tint: Color {
        switch self {
        case .question: return AgentTheme.statusAwaiting
        case .failure: return AgentTheme.statusError
        case .reply: return .blue
        case .working: return AgentTheme.statusWorking
        default: return AgentTheme.textSecondary
        }
    }
}

/// Die Liste, „Weiter“ und der Controller erhalten dieselbe Auswahl und Reihenfolge.
struct RegieMailProjection {
    var round: RegieRound
    var pending: [RegieCase]
    var rows: [RegieMailGroup: [AgentChatSession]] = [:]
    var marks: [RegieReply]
    var byID: [UUID: AgentChatSession]
    var projects: [UUID: AgentProject]
    var remaining: [RegieCase]
    var groups: [RegieMailGroup] {
        RegieMailGroup.allCases.filter { !RegieMailGroup.secondary.contains($0) || rows[$0]?.isEmpty == false }
    }
    func next(collapsed: Set<RegieMailGroup>) -> RegieCase? {
        round.next(remaining.filter { !collapsed.contains(RegieMailGroup($0.kind)) })
    }
    func visibleChats(collapsed: Set<RegieMailGroup>) -> [AgentChatSession] {
        groups.filter { !collapsed.contains($0) }.flatMap { rows[$0] ?? [] }
    }
    @MainActor static func make(statuses: [UUID: AgentSessionRuntimeStatus], state: RegieReadState,
                                projects: [AgentProject], spaces: [AgentGridWorkspace], scope: UUID?, query: String,
                                round: RegieRound?, selected: UUID?, events: [UUID: UUID],
                                lookup: @MainActor (UUID) -> AgentChatSession? = { AgentWorkspaceUIModel.shared.session(id: $0) }) -> Self {
        let projectMap = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = Set(statuses.keys).union(state.unread.keys).union(state.saved.map(\.chat))
        let chats = candidates.compactMap { lookup($0) }.filter(RegieCount.eligible)
            .sorted { $0.lastActivityAt == $1.lastActivityAt ? $0.id.uuidString < $1.id.uuidString : $0.lastActivityAt > $1.lastActivityAt }
        let all = RegieCase.cases(ids: chats.map(\.id), status: statuses, unread: state.unread,
                                  events: events)
        let current = round ?? RegieRound(entries: all, cursor: selected)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = spaces.first { $0.id == scope }.map { Set($0.occupiedSessionIDs) }
        let visible: [AgentChatSession] = chats.filter { (chat: AgentChatSession) -> Bool in
            if let members, !members.contains(chat.id) { return false }
            if term.isEmpty { return true }
            let projectName: String = projectMap[chat.projectID]?.name ?? ""
            let spaceNames: [String] = spaces.filter { $0.occupiedSessionIDs.contains(chat.id) }.map(\.name)
            let ticketNames: [String] = ChatTickets.shared.tickets(of: chat.id).map { $0.ticket.key + " " + $0.ticket.title }
            let fields: [String] = [chat.title, projectName] + spaceNames + ticketNames
            return fields.contains { $0.localizedCaseInsensitiveContains(term) }
        }
        let byID: [UUID: AgentChatSession] = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        let pending = current.incoming(all).filter { byID[$0.id] != nil }
        let remaining = current.remaining(all).filter { byID[$0.id] != nil }
        var result = Self(round: current, pending: pending, marks: state.saved.filter { byID[$0.chat] != nil },
                          byID: byID, projects: projectMap, remaining: remaining)
        for item in remaining {
            if let chat = byID[item.id] { result.rows[RegieMailGroup(item.kind), default: []].append(chat) }
        }
        let busy = Set(all.map(\.id))
        for chat in visible where !busy.contains(chat.id) {
            let group: RegieMailGroup
            if chat.activeUsageLimit() != nil { group = .paused }
            else if statuses[chat.id] == .working { group = .working }
            else if statuses[chat.id] == .idle { group = .ready }
            else { continue }
            result.rows[group, default: []].append(chat)
        }
        return result
    }
}

struct RegieMailHeading: View {
    let kind: RegieMailGroup
    let count: Int
    let collapsed: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                    .foregroundStyle(AgentTheme.textSecondary)
                Image(systemName: kind.icon)
                    .font(.system(size: kind == .reply ? 9 : 12, weight: .medium))
                    .foregroundStyle(kind.tint).frame(width: 14)
                Text(verbatim: kind.label).font(.system(size: 12, weight: .semibold))
                Text(verbatim: String(count)).font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(AgentTheme.textSecondary)
                Spacer(minLength: 4)
            }
            .foregroundStyle(count == 0 ? AgentTheme.textTertiary : AgentTheme.textPrimary)
            .padding(.horizontal, 11).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: kind.label))
        .accessibilityValue(Text(verbatim: String(count)))
        .help(collapsed ? String(localized: "Show chats") : String(localized: "Hide chats"))
    }
}
