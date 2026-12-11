import AppKit
import SwiftUI

enum WindowRequest: String, Equatable {
    case settings
    /// Öffnet das Settings-Fenster direkt in der Output-Sektion (Overview mit
    /// Default Output, Codex-Status und History-Einstieg).
    case settingsOutput = "settings-output"
    /// Öffnet die Einstellungen auf der Seite „Accounts“ (Claude-Konten).
    case settingsClaudeAccounts = "settings-claude-accounts"
    case onboarding
    case agentChats = "agent-chats"

    static let agentChatWindowGroupID = "agent-chat-window"

    var targetWindowID: String {
        switch self {
        case .settings, .settingsOutput, .settingsClaudeAccounts:
            return "settings"
        case .agentChats:
            // Primaerfenster ist eine Single-`Window`-Scene (nicht die
            // UUID-WindowGroup) — die kann sich beim Launch/Reopen nicht
            // duplizieren. Die WindowGroup-ID ist nur fuer Sekundaerfenster.
            return rawValue
        case .onboarding:
            return rawValue
        }
    }

    var settingsSectionID: String? {
        switch self {
        case .settings:
            // Generischer Einstieg: erste Sidebar-Seite der neuen Struktur.
            // Explizite Alt-Routen (api, outputOverview, …) bleiben als
            // Aliasse in SettingsPage.page(routeID:) erhalten.
            return "recording"
        case .settingsOutput:
            return "outputOverview"
        case .settingsClaudeAccounts:
            return "claude-accounts"
        case .agentChats, .onboarding:
            return nil
        }
    }
}

/// Fokus-Wunsch auf einen konkreten Agent-Chat (z. B. Klick auf eine
/// macOS-Notification). `requestID` macht wiederholte Wünsche auf dieselbe
/// Session unterscheidbar (Publisher-Dedup).
struct AgentSessionFocusRequest: Equatable {
    let requestID: UUID
    let sessionID: UUID
    /// Ziel-Fenster (bereits aufgelöst): Fenster mit offenem Tab, sonst Primär.
    let windowID: UUID
    let isPrimaryWindow: Bool
    /// App nach vorn holen? Nein bei maschinell ausgelösten Befehlen
    /// (`chats resume`): sonst landeten die nächsten Tastendrücke des Users
    /// im Terminal eines Chats, etwa als Freigabe (LR-CLI-004).
    var activate = true
}

/// Holen Steuerbefehle die App nach vorn? Nur ein ausdrückliches Öffnen tut
/// das; Fortsetzen/Starten im Hintergrund nie (LR-CLI-004).
enum ControlActivationPolicy {
    static func shouldActivate(method: String, wantsOpen: Bool) -> Bool {
        switch method {
        case "session.open", "gridWorkspace.open": return true
        case "workspace.unarchive": return wantsOpen
        default: return false
        }
    }
}

/// Reiner FENSTER-Fokus-Wunsch (Single-Owner-Konflikt-Routing: „Workspace
/// läuft dort drüben") — bringt das Fenster nach vorn, OHNE dessen
/// Selektion/Ansicht zu mutieren (Entscheidung A; der frühere Umweg über
/// eine Session navigierte im Besitzerfenster und scheiterte bei leeren
/// Fenstern ganz — Review-Finding).
struct AgentWindowFocusRequest: Equatable {
    let requestID: UUID
    let windowID: UUID
    let isPrimaryWindow: Bool
}

@MainActor
final class WindowRequestCenter: ObservableObject {
    static let shared = WindowRequestCenter()

    /// Distributed-Notification-Name: über `DistributedNotificationCenter`
    /// können wir einer bereits laufenden Instanz „mach Hauptfenster auf"
    /// mitteilen. Der Name ist historisch (`openSettings`); inhaltlich öffnen
    /// wir mittlerweile Agent-Chats. Wir behalten den String, damit ältere
    /// installierte Builds, die noch parallel laufen könnten, kompatibel
    /// bleiben.
    // Die Test-Instanz hängt ihr Kürzel an, damit sie nie die Produktiv-App weckt.
    static let distributedNotificationName = Notification.Name("com.whisperm8.app.openSettings" + AppInstance.socketDirectorySuffix)
    static let localNotificationName = Notification.Name("WindowRequestCenter.request")

    @Published private(set) var latestRequest: WindowRequest?
    /// Letzter Session-Fokus-Wunsch (Notification-Klick). Der
    /// `WindowRequestHandler` öffnet/fokussiert daraufhin das Ziel-Fenster;
    /// Tab + Selektion sind zu diesem Zeitpunkt bereits im `AgentWindowStore`
    /// gesetzt (SSoT — die Views folgen von selbst).
    @Published private(set) var sessionFocusRequest: AgentSessionFocusRequest?
    /// Letzter reiner Fenster-Fokus-Wunsch (kein State-Mutieren).
    @Published private(set) var windowFocusRequest: AgentWindowFocusRequest?

    /// Ob das Agent-Chats-Primärfenster angezeigt werden darf. In den Menüleisten-Profilen
    /// (`AppUsageProfile` ohne Agent Chats) wird der automatische Launch-Open unterdrückt;
    /// ein expliziter `.agentChats`-Request (Menüleiste, Onboarding-„Done", Profilwechsel)
    /// hebt das auf. Voll-Profil startet mit `true`.
    @Published var allowsAgentChatsPrimaryWindow: Bool = AppPreferences.shared.usageProfile.wantsAgentChats

    private var distributedObserver: NSObjectProtocol?

    private init() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.distributedNotificationName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                // Agent-Chats ist das neue Default-Hauptfenster; Settings wurde
                // beim Übergang zur Dock-App auf manuell zurückgestuft.
                Self.shared.request(.agentChats)
            }
        }
    }

    deinit {
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
        }
    }

    /// Ziel-Seite des letzten Settings-Requests statt des festen Einstiegs
    /// (`WindowRequest.settingsSectionID`). Gesetzt nur vom Debug-Steuerkanal
    /// (`whisperm8 debug open settings/<seite>`), gelöscht von jedem normalen
    /// `request(_:)`. Bewusst NICHT „einmal verbrauchen": die SettingsView
    /// wertet die Route beim Öffnen zweimal aus (`onAppear` + Erstwert des
    /// Publishers) — der zweite Lauf spränge sonst auf die Startseite zurück.
    private(set) var pendingSettingsRouteID: String?

    func requestSettings(routeID: String) {
        // Vor dem Request setzen: `latestRequest` benachrichtigt synchron.
        pendingSettingsRouteID = routeID
        publish(.settings)
    }

    /// Route für die SettingsView: vorgemerkte Seite, sonst der Einstieg.
    func settingsRouteID(for request: WindowRequest?) -> String? {
        guard let request else { return nil }
        if request == .settings, let pendingSettingsRouteID { return pendingSettingsRouteID }
        return request.settingsSectionID
    }

    func request(_ request: WindowRequest) {
        pendingSettingsRouteID = nil
        publish(request)
    }

    private func publish(_ request: WindowRequest) {
        // Ein expliziter Agent-Chats-Wunsch gibt das Primärfenster frei (auch in
        // Menüleisten-Profilen, z. B. via Menüleisten-Eintrag oder Profilwechsel).
        if request == .agentChats {
            allowsAgentChatsPrimaryWindow = true
        }
        latestRequest = request
        NotificationCenter.default.post(name: Self.localNotificationName, object: request.rawValue)
    }

    /// Bringt den Chat `sessionID` in den Vordergrund: Ziel ist das Fenster,
    /// das ihn bereits als Tab zeigt, sonst das Primärfenster (Tab wird dort
    /// geöffnet + selektiert). Einstieg für den Notification-Klick.
    ///
    /// `fromControlChannel`: Die Anfrage kommt von `whisperm8 chats …`, nicht
    /// vom Nutzer am Fenster. Zeigt das Zielfenster gerade Tickets, bleibt es
    /// dabei, außer der Chat muss erst starten (`shouldLaunchOnOpen`): Er
    /// startet nur, wenn seine Ansicht im Fenster steht.
    func requestSessionFocus(sessionID: UUID, activate: Bool = true, fromControlChannel: Bool = false) {
        let windowStore = AgentWindowStore.shared
        // Stale-Guard (Review-Finding): eine veraltete Notification auf eine
        // inzwischen archivierte/gelöschte Session darf den UI-State nicht
        // mutieren (Ghost-Tab, verlassenes Grid) — kommentarlos ignorieren.
        let workspace = AgentSessionStore().loadWorkspace()
        guard let session = workspace.sessions.first(where: { $0.id == sessionID }),
              session.status != .archived else {
            Logger.debug("session_focus_request ignoriert — Session fehlt/archiviert")
            return
        }
        let targetWindowID = windowStore.windowID(containingTab: sessionID)
            ?? windowStore.primaryWindowID
        let isPrimary = targetWindowID == windowStore.primaryWindowID
        if isPrimary {
            allowsAgentChatsPrimaryWindow = true
        }
        // Tab + Selektion im SSoT setzen — idempotent, die Fenster folgen.
        // Über die zentrale Klickregel: im sichtbaren Grid wird die Pane
        // fokussiert, sonst öffnet die Einzelansicht (nie an der Grid-
        // Invariante vorbei einen Nicht-Slot selektieren).
        if fromControlChannel, session.shouldLaunchOnOpen != true {
            windowStore.keepingTicketsMode { windowStore.navigateToSession(sessionID, in: targetWindowID) }
        } else {
            windowStore.navigateToSession(sessionID, in: targetWindowID)
        }
        // Sidebar-Reveal: Selektion allein macht die Row nicht sichtbar —
        // Projekt-Gruppe aufklappen und bei Subagent-Kindern die Parent-
        // Gruppe explizit öffnen (die implizite Offenhaltung über die
        // Selektion endet mit dem nächsten Tab-Wechsel).
        windowStore.expandProject(session.projectID)
        if session.isSubagentJob,
           let parentExternalID = session.subagentParentSessionID,
           let parent = workspace.sessions.first(where: {
               !$0.isSubagentJob && $0.externalSessionID == parentExternalID
           }) {
            windowStore.expandSubagentChildren(parent.id)
        }
        sessionFocusRequest = AgentSessionFocusRequest(
            requestID: UUID(),
            sessionID: sessionID,
            windowID: targetWindowID,
            isPrimaryWindow: isPrimary,
            activate: activate
        )
    }

    /// Bringt ein konkretes Agent-Chats-Fenster nach vorn, ohne dessen
    /// Selektion/Ansicht anzufassen (Single-Owner-Konflikt-Routing —
    /// funktioniert auch für Fenster ohne Tabs).
    func requestWindowFocus(windowID: UUID) {
        let windowStore = AgentWindowStore.shared
        guard windowStore.hasWindow(windowID) else { return }
        let isPrimary = windowID == windowStore.primaryWindowID
        if isPrimary {
            allowsAgentChatsPrimaryWindow = true
        }
        windowFocusRequest = AgentWindowFocusRequest(
            requestID: UUID(),
            windowID: windowID,
            isPrimaryWindow: isPrimary
        )
    }

    func resetForTesting() {
        latestRequest = nil
    }

    /// Triggert in einer bereits laufenden Instanz das Öffnen des
    /// Agent-Chats-Fensters. Wird beim Single-Instance-Check vom
    /// frisch gestarteten (zweiten) Process aufgerufen, bevor er sich selbst
    /// terminiert.
    static func notifyRunningInstanceToOpenAgentChats() {
        DistributedNotificationCenter.default().postNotificationName(
            distributedNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

struct WindowRequestHandler: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var requestCenter = WindowRequestCenter.shared
    @State private var didRestoreAgentChatWindows = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                restoreAgentChatWindowsIfNeeded()
            }
            .onReceive(requestCenter.$latestRequest.compactMap { $0 }) { request in
                // Alle Ziele sind Single-`Window`-Scenes (inkl. Agent-Chats
                // Primaerfenster) → ohne value oeffnen/fokussieren.
                openWindow(id: request.targetWindowID)
                WindowActivationService.activateApp()
                // `openWindow` allein holt ein bereits offenes Fenster nicht
                // verlässlich nach vorn (der Handler hängt am Menüleisten-
                // Symbol, die App ist beim Klick in der Seitenleiste schon
                // aktiv): Einstellungen blieben hinter Agent Chats liegen.
                WindowActivationService.bringToFront(sceneID: request.targetWindowID)
            }
            .onReceive(requestCenter.$sessionFocusRequest.compactMap { $0 }.removeDuplicates()) { request in
                // Notification-Klick: Ziel-Fenster öffnen bzw. fokussieren —
                // Tab/Selektion stehen bereits im AgentWindowStore.
                // Ohne Aktivierung nur öffnen, falls das Fenster fehlt — ein
                // offenes Fenster folgt dem Store von selbst.
                let windowOpen = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("agent-chat") == true }
                if request.activate || !windowOpen {
                    if request.isPrimaryWindow {
                        openWindow(id: WindowRequest.agentChats.targetWindowID)
                    } else {
                        openWindow(id: WindowRequest.agentChatWindowGroupID, value: request.windowID)
                    }
                }
                if request.activate {
                    WindowActivationService.activateApp()
                }
            }
            .onReceive(requestCenter.$windowFocusRequest.compactMap { $0 }.removeDuplicates()) { request in
                // Reiner Fenster-Fokus (Single-Owner-Routing): nach vorn,
                // KEINE State-Mutation.
                if request.isPrimaryWindow {
                    openWindow(id: WindowRequest.agentChats.targetWindowID)
                } else {
                    openWindow(id: WindowRequest.agentChatWindowGroupID, value: request.windowID)
                }
                WindowActivationService.activateApp()
            }
    }

    /// Stellt persistierte Sekundaerfenster (abgeloeste Tabs) beim Launch
    /// wieder her. Das Primaerfenster oeffnet SwiftUI als erste Scene selbst —
    /// hier werden NUR die Nicht-Primaerfenster der WindowGroup geoeffnet.
    private func restoreAgentChatWindowsIfNeeded() {
        guard !didRestoreAgentChatWindows else { return }
        didRestoreAgentChatWindows = true
        // In Menüleisten-Profilen (Dictation-only / Enrichment) werden keine
        // Agent-Chats-Fenster wiederhergestellt — genau wie das Primärfenster
        // unterdrückt wird. Erst ein expliziter Aufruf öffnet Agent Chats.
        guard AppPreferences.shared.usageProfile.wantsAgentChats else { return }
        // Sekundaerfenster live aus dem Store (Single Source of Truth) — das
        // Primaerfenster oeffnet SwiftUI als erste Scene selbst.
        for windowID in AgentWindowStore.shared.secondaryWindowIDs {
            openWindow(id: WindowRequest.agentChatWindowGroupID, value: windowID)
        }
    }
}

struct AppWindowRequestHost: View {
    var body: some View {
        WindowRequestHandler()
    }
}

enum WindowActivationService {
    @MainActor
    static func activateApp() {
        AppActivation.activate()
    }

    /// Gehört das AppKit-Fenster zur SwiftUI-Szene `sceneID`? Eine
    /// `Window`-Szene trägt ihre ID unverändert, SwiftUI hängt je nach
    /// Version `-AppWindow-<n>` an. Exakt statt per Präfix: `agent-chats`
    /// darf nicht für `agent-chat-window` gelten.
    static func windowIdentifier(_ identifier: String?, belongsTo sceneID: String) -> Bool {
        guard let identifier else { return false }
        return identifier == sceneID || identifier.hasPrefix(sceneID + "-AppWindow")
    }

    /// Holt das Fenster der Szene nach vorn und macht es zum Tastaturfenster.
    /// Ein neu geöffnetes Fenster legt SwiftUI erst im nächsten Durchlauf an,
    /// deshalb zwei weitere Versuche.
    @MainActor
    static func bringToFront(sceneID: String, attempt: Int = 0) {
        // Die Test-Instanz parkt ihre Fenster und nimmt nie den Fokus.
        guard !AppInstance.isTestInstance else { return }
        if let window = NSApp.windows.first(where: { windowIdentifier($0.identifier?.rawValue, belongsTo: sceneID) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            // SwiftUI ordnet nach `openWindow` im selben Durchlauf noch einmal:
            // einmal nachfassen, falls ein anderes Fenster wieder vorn liegt.
            guard attempt == 0 else { return }
        }
        guard attempt < 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.05 : 0.25)) {
            bringToFront(sceneID: sceneID, attempt: attempt + 1)
        }
    }
}
