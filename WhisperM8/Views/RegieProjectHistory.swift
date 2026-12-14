import SwiftUI

/// Historie außerhalb des aktuellen Filters. Erst bei Aufruf die IDs auflösen und sortieren.
struct RegieProjectHistory: View {
    let project: AgentProject
    let ids: [UUID]
    let choose: (UUID) -> Void
    let menu: (AgentChatSession) -> AnyView
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var limit = 10
    @State private var ordered: [AgentChatSession] = []
    @FocusState private var searching: Bool

    static func matches(_ session: AgentChatSession, filter: String, tickets: [ChatTicket]) -> Bool {
        filter.isEmpty || session.title.localizedCaseInsensitiveContains(filter)
            || tickets.contains { $0.ticket.key.localizedCaseInsensitiveContains(filter)
                || $0.ticket.title.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits = term.isEmpty ? ordered : ordered.filter {
            Self.matches($0, filter: term, tickets: ChatTickets.shared.tickets(of: $0.id))
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("History").foregroundStyle(.secondary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .keyboardShortcut(.cancelAction).buttonStyle(.plain).help("Close")
            }
            TextField("Search chats", text: $query).textFieldStyle(.roundedBorder).focused($searching)
                .onSubmit { if let first = hits.first { open(first.id) } }
                .onChange(of: query) { limit = 10 }
            if hits.isEmpty {
                Text("No matching chats").foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(hits.prefix(limit)) { session in
                            Button { open(session.id) } label: {
                                HStack(spacing: 6) {
                                    Text(verbatim: session.title).lineLimit(1)
                                    Spacer(minLength: 2)
                                    RegieRowMarks(id: session.id)
                                    Text(verbatim: SidebarRelativeTime.short(session.lastActivityAt))
                                        .foregroundStyle(.secondary).font(.system(size: 11)).fixedSize()
                                }.padding(.horizontal, 5).frame(height: 28).contentShape(Rectangle())
                            }
                            .buttonStyle(PopoverRowButtonStyle()).help(session.title)
                            .contextMenu { menu(session) }
                        }
                    }
                }.frame(height: CGFloat(min(8, hits.count, limit)) * 29)
                if hits.count > 10 {
                    HStack {
                        if limit < hits.count {
                            let next = min(10, hits.count - limit)
                            Button("Show \(next) more") { limit += next }
                        }
                        Spacer()
                        if limit > 10 { Button("Show fewer") { limit = 10 } }
                    }.controlSize(.small)
                }
            }
        }
        .padding(12).frame(width: 320).font(.system(size: 12))
        .onAppear { searching = true }
        .task(id: ids) {
            let candidates = ids.compactMap { AgentWorkspaceUIModel.shared.session(id: $0) }
            let sorted = await Task.detached(priority: .userInitiated) {
                candidates.sorted { $0.lastActivityAt > $1.lastActivityAt }
            }.value
            guard !Task.isCancelled else { return }
            ordered = sorted
        }
    }

    private func open(_ id: UUID) {
        guard ids.contains(id), let chat = AgentWorkspaceUIModel.shared.session(id: id), chat.status != .archived else { return }
        dismiss()
        choose(id)
    }
}
