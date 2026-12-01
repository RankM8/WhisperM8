import SwiftUI
@testable import WhisperM8

/// Fixtures für Reiter „Tickets“ und Ticket-Marken (WM8-145). Alle Tickets,
/// Chats und Namen sind erfunden.
extension UISnapshotGallery {
    @MainActor
    static func chatTicketFixtures() -> [Fixture] {
        let chatID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        let stand = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10, minute: 42))!
        func ticket(_ n: Int, _ title: String, _ status: TicketStatus, priority: Int = 3, text: String = "") -> Ticket {
            Ticket(id: "id-\(n)", key: "ABC-\(n)", title: title, description: text, priority: priority, status: status,
                   project: nil, milestone: nil, assignee: TicketPerson(id: "u1", name: "Alex Beispiel"),
                   labels: n == 12 ? ["Feature", "Export"] : [], links: [], isBlocked: false,
                   url: "https://linear.app/demo/issue/ABC-\(n)", updatedAt: nil)
        }
        let started = TicketStatus(id: "s2", name: "In Progress", kind: .started, position: 2)
        let todo = TicketStatus(id: "s1", name: "Todo", kind: .unstarted, position: 1)
        let done = TicketStatus(id: "s4", name: "Done", kind: .completed, position: 4)
        let text = "## Ziel\n\nAls Nutzer will ich Listen jeder Größe exportieren, ohne dass die App hängt.\n\n## Fertig, wenn\n\n- [x] ein Export mit 10.000 Zeilen läuft durch\n- [ ] der Fortschritt ist sichtbar\n- [ ] nach einem Abbruch bleibt keine halbe Datei zurück"
        let export = ChatTicket(ticket: ticket(12, "Export großer Listen reparieren", started, priority: 2, text: text), relation: .working)
        let progress = ChatTicket(ticket: ticket(31, "Fortschritt beim Export zeigen", started), relation: .working)
        let folder = ChatTicket(ticket: ticket(40, "Letzten Export-Ordner merken", todo, priority: 4), relation: .viewing)
        let contacts = ChatTicket(ticket: ticket(52, "Kontakte aus Datei importieren", todo), relation: .viewing)

        func ready(_ tickets: [ChatTicket]) -> ChatTicketsContent {
            ChatTicketsContent(phase: .ready, tickets: tickets, currentID: tickets.first?.id, standAt: stand,
                               refreshTargets: ["demo"])
        }
        func column(_ name: String, _ content: ChatTicketsContent, width: CGFloat = 292, height: CGFloat = 640,
                    title: String = "ABC-12 Ole · Export", comments: TicketCommentsLoad? = nil,
                    commentsProblem: TicketSourceError? = nil, commentsWait: Bool = false,
                    earlier: ChatEarlierTickets? = nil) -> Fixture {
            Fixture(name: "chat-tickets-\(name)", size: CGSize(width: width, height: height)) {
                let index = TicketLinkIndex(environment: .init(
                    isEnabled: { false }, scopes: { [] }, source: { _ in TicketSourceStub() }, gate: { _ in LinearRateGate() }))
                let environment = ChatTicketsEnvironment(
                    resolve: { _ in .notMapped }, source: { _ in TicketSourceStub() },
                    gate: { _ in LinearRateGate() }, documents: .immediate)
                let model = ChatTicketsPanelModel.fixed(
                    chat: ChatTicketsChat(id: chatID, title: title, projectPath: "/Users/demo/beispiel", projectName: "beispiel"),
                    content: content, comments: comments, commentsLoadedAt: comments == nil ? nil : stand,
                    commentsProblem: commentsProblem, commentsWait: commentsWait, earlier: earlier, environment: environment,
                    tickets: ChatTickets(index: index))
                return AnyView(
                    VStack(spacing: 0) {
                        ChatSideTabBar(tab: .tickets, count: content.tickets.count) { _ in }
                        Divider().overlay(AgentTheme.border)
                        ChatTicketsPanelContent(model: model, openURL: { _ in }, openSettings: {})
                    }
                    .background(AgentTheme.background)
                )
            }
        }

        var mismatch = ready([progress])
        mismatch.issue = .otherLinked(key: "ABC-12", linked: ["ABC-31"])
        var offline = ready([export])
        offline.problem = .network("-1009")
        offline.isIncomplete = true
        offline.refresh = .queued
        var paused = ready([export])
        paused.problem = .rateLimited
        paused.refresh = .paused(until: stand.addingTimeInterval(15 * 60))
        var failed = ChatTicketsContent(phase: .failed(.network("-1009")))
        failed.refreshTargets = ["demo"]
        var notLoaded = ChatTicketsContent()
        notLoaded.refreshTargets = ["demo"]
        notLoaded.refresh = .queued
        var supervisor = ready([])
        supervisor.isSupervisor = true
        let comment = TicketCommentsLoad.loaded(TicketComments(items: [], hasMore: false))

        return [
            column("eins", ready([export])),
            column("eins-260", ready([export]), width: 260),
            column("mehrere", ready([export, progress]), comments: comment,
                   earlier: .loaded([ticket(7, "Export-Menü aufräumen", done)], at: stand, problem: nil)),
            column("verlauf-fehler", ready([export]), width: 260, comments: comment, commentsProblem: .network("-1009")),
            column("noch-nicht-geladen", notLoaded, width: 260, height: 420),
            column("gesperrt", ready([export]), width: 260, comments: comment, commentsWait: true,
                   earlier: .loaded([], at: stand, problem: .network("-1009"), canAsk: false)),
            column("fruehere-gesperrt", ready([export]), width: 260, comments: comment, earlier: .notLoaded(canAsk: false)),
            column("beide-arten", ready([export, folder, contacts]), width: 400),
            column("abweichung", mismatch),
            column("ohne-netz", offline, width: 260),
            column("pause", paused),
            column("kein-ticket", ready([]), height: 420, title: "Frage zum Import"),
            column("supervisor", supervisor, height: 420, title: "Jarvis: Supervisor"),
            column("laedt", ChatTicketsContent(), height: 420),
            column("fehler", failed, height: 420),
            column("kein-key", ChatTicketsContent(phase: .noKey(workspace: "demo")), width: 260, height: 420),
            column("kein-team", ChatTicketsContent(phase: .notMapped), width: 260, height: 420),
            chatTicketMarkFixture(),
        ]
    }

    /// Marke im Chat-Kopf, in einer breiten und in einer schmalen Kachel. Der
    /// Kopf ist nachgebaut, Marke und Breitenmessung sind die echten.
    @MainActor
    private static func chatTicketMarkFixture() -> Fixture {
        let marks: [ChatTicketMark] = [
            ChatTicketMark(working: ["ABC-12"], viewing: 0),
            ChatTicketMark(working: ["ABC-12", "ABC-31", "ABC-40"], viewing: 0),
            ChatTicketMark(working: ["ABC-12"], viewing: 2),
            ChatTicketMark(working: [], viewing: 3),
            ChatTicketMark(working: ["ABC-40"], viewing: 0, issue: .otherLinked(key: "ABC-12", linked: ["ABC-40"])),
        ]
        func head(_ mark: ChatTicketMark, height: CGFloat) -> some View {
            HStack(spacing: 8) {
                Circle().fill(AgentTheme.textTertiary).frame(width: 7, height: 7)
                Text(verbatim: "ABC-12 Ole · Export: Fehler beheben")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AgentTheme.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)
                ChatTicketMarkButton(mark: mark, show: {})
                Spacer(minLength: 6)
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(AgentTheme.textSecondary)
            }
            .padding(.horizontal, 10)
            .frame(height: height)
        }
        return Fixture(name: "chat-ticket-marken", size: CGSize(width: 720, height: 920)) {
            AnyView(
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                        head(mark, height: 30).background(AgentTheme.header)
                    }
                    Divider()
                    ForEach([CGFloat(400), 320, 260], id: \.self) { width in
                        ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                            head(mark, height: AgentChatsView.gridPaneHeaderHeight)
                                .modifier(TicketTileWidthReader())
                                .background(AgentTheme.header)
                                .frame(width: width)
                        }
                        Divider()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AgentTheme.background)
            )
        }
    }
}
