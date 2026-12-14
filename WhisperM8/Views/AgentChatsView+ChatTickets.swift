import SwiftUI

/// Tickets am Chat (WM8-145): Reiter in der rechten Spalte, Marke im Kopf und
/// in den Kacheln, Takt des Verzeichnisses.
extension AgentChatsView {
    /// Chat für den Reiter „Tickets“. Er folgt dem gewählten Chat und dessen
    /// Projekt, nicht dem gewählten Projekt. Kein Reiter bei Terminal-Tabs,
    /// im Ticket-Modus und beim Detail einer geplanten Aufgabe.
    var chatForTickets: ChatTicketsChat? {
        guard !hidesChatContent, let session = selectedSession else { return nil }
        return ChatTicketsChat.make(session: session, projects: workspace.projects, parents: projectParents)
    }

    /// Titel und Ticket-Marke in einem Stapel ohne Abstand: Die Marke bringt
    /// ihren Abstand selbst mit, nur wenn sie zu sehen ist. So sieht der Kopf
    /// ohne Marke genau aus wie vorher.
    func withTicketMark<Title: View>(_ session: AgentChatSession?, @ViewBuilder title: () -> Title) -> some View {
        HStack(spacing: 0) {
            title()
            if let session, !session.isTerminal {
                ChatTicketMarkView(chatID: session.id, title: session.title) { showChatTickets(session.id) }
                    .equatable()
            }
        }
    }

    /// Klick auf eine Marke: Chat wählen (im Raster seine Kachel) und die
    /// Spalte in diesem Fenster mit „Tickets“ zeigen.
    func showChatTickets(_ sessionID: UUID) {
        if let owner = windowStore.windowID(containingTab: sessionID), owner != windowID {
            WindowRequestCenter.shared.requestSessionFocus(sessionID: sessionID)
            NotificationCenter.default.post(name: .regieShowTicket, object: sessionID)
            return
        }
        if selectedSessionID != sessionID || hidesChatContent { selectedSessionID = sessionID }
        guard selectedSessionID == sessionID else { return }
        ChatTickets.shared.choose(.tickets, chatID: sessionID)
        setInspectorVisible(true)
    }

    /// Der Nutzer öffnet oder schließt die Spalte. Gilt für dieses Fenster und
    /// als Startwert für neue; andere offene Fenster bleiben, wie sie sind.
    func setInspectorVisible(_ visible: Bool) {
        isInspectorVisible = visible
        AppPreferences.shared.isChatSidePanelOpen = visible
    }
}

extension ChatTicketsChat {
    /// Arbeitsordner neben dem Projekt zählen zum Haupt-Projekt. Pur.
    static func make(session: AgentChatSession, projects: [AgentProject], parents: [UUID: UUID]) -> ChatTicketsChat? {
        guard !session.isTerminal else { return nil }
        let projectID = AgentProjectDisplay.displayProjectID(session.projectID, parents: parents)
        let project = projects.first { $0.id == projectID }
        return ChatTicketsChat(id: session.id, title: session.title, projectPath: project?.path,
                               projectName: project?.name ?? "")
    }
}

/// Meldet dem Verzeichnis, ob dieses Fenster zu sehen ist und ob die
/// Ticket-Ansicht an ist. Nur dann läuft der Takt. Hängt an der Verdeckung
/// des Fensters, nicht am Fokus: Der wechselt zu oft.
struct TicketLinkIndexWindow: View {
    let windowID: UUID
    var index: TicketLinkIndex = .shared
    @AppStorage(PreferenceKeys.ticketBoardEnabled) private var enabled = false
    @State private var isVisible = false

    var body: some View {
        TicketBoardWindowVisibility(isVisible: $isVisible, activations: .constant(0))
            .onChange(of: isVisible) { _, visible in index.setVisible(visible, window: windowID) }
            .onChange(of: enabled) { index.enabledChanged() }
            // Behielt die Ansicht ihren Zustand, gibt es keinen Wechsel zu melden.
            .onAppear { index.setVisible(isVisible, window: windowID) }
            .onDisappear { index.setVisible(false, window: windowID) }
    }
}

extension Notification.Name {
    static let regieShowTicket = Notification.Name("regie.showTicket")
}
