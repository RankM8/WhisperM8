import Foundation
@testable import WhisperM8

// Attrappen für den Ausführer der Controller-Steuerung, geteilt von
// `ControllerActionDispatcherTests` und `ControllerActionDispatcherIslandTests`.

@MainActor
final class ControllerTerminalSpy: ControllerTerminalControlling {
    var states: [UUID: ControllerTerminalState] = [:]
    private(set) var keys: [TerminalControlKey] = []
    /// Chat je Taste, in derselben Reihenfolge wie `keys`.
    private(set) var keyTargets: [UUID] = []
    private(set) var scrolledTargets: [UUID] = []
    private(set) var scrolled: [Int] = []
    private(set) var texts: [(text: String, submit: Bool)] = []

    func state(of sessionID: UUID) -> ControllerTerminalState? { states[sessionID] }
    func sendKey(_ key: TerminalControlKey, to sessionID: UUID) -> Bool {
        keys.append(key)
        keyTargets.append(sessionID)
        return true
    }
    func scroll(lines: Int, in sessionID: UUID) {
        scrolled.append(lines)
        scrolledTargets.append(sessionID)
    }
    private(set) var pages: [Int] = []
    private(set) var jumpsToBottom = 0
    func scrollPage(_ step: Int, in sessionID: UUID) { pages.append(step) }
    /// Wie die echte Ansicht: Danach ist der Chat nicht mehr hochgescrollt.
    func scrollToBottom(in sessionID: UUID) {
        jumpsToBottom += 1
        states[sessionID]?.scrolledBack = false
    }
    func isScrolledBack(_ sessionID: UUID) -> Bool { states[sessionID]?.scrolledBack ?? false }
    var clearResult = true
    private(set) var clearedSessions: [UUID] = []
    func clearInput(in sessionID: UUID) -> Bool {
        clearedSessions.append(sessionID)
        return clearResult
    }
    /// Lehnt Text ab wie der Live-Weg bei einem nicht ruhenden agy.
    var refusesText = false
    func sendText(_ text: String, submit: Bool, to sessionID: UUID) -> Bool {
        guard !refusesText else { return false }
        texts.append((text, submit))
        return true
    }
    /// Offene Ansicht je Chat, wie `composerFieldForSendCheck` sie meldet (WM8-123).
    var openViews: [UUID: String] = [:]
    /// Feld unter der Ansicht sichtbar leer (Agent-Liste); sonst kein Feld erkannt.
    var viewFieldEmpty: [UUID: Bool] = [:]
    func composerReadingForSending(in sessionID: UUID) -> ComposerFieldReading? {
        let field = viewFieldEmpty[sessionID].map {
            ControllerPromptField(rows: 1, cursorRow: 0, cursorAtStart: $0, isEmpty: $0)
        }
        return ComposerFieldReading(field: field, atBottom: true, openView: openViews[sessionID])
    }
    private(set) var questionTexts: [String] = []
    var questionTextSucceeds = true
    func sendQuestionText(_ text: String, to sessionID: UUID) -> Bool {
        questionTexts.append(text)
        return questionTextSucceeds
    }
    private(set) var choiceListsOpened: [UUID] = []
    func noteChoiceListOpened(in sessionID: UUID) { choiceListsOpened.append(sessionID) }
}

@MainActor
final class ControllerDictationSpy: ControllerDictationControlling {
    var phase: ControllerRecordingPhase?
    var isQuickActionRunning = false
    var targetSessionID: UUID?
    var targetNeverSubmits = false
    private(set) var started: [DictationDeliveryTarget] = []
    private(set) var stopped: [Bool] = []
    private(set) var cancelCount = 0
    private(set) var modeSteps: [Int] = []

    private(set) var labels: [String?] = []
    func start(target: DictationDeliveryTarget, label: String?) {
        started.append(target); labels.append(label); phase = .recording
        if case let .agentChat(id) = target { targetSessionID = id }
        if case let .boardChat(id) = target {
            targetSessionID = id
            targetNeverSubmits = true
        }
    }
    func stop(submit: Bool) { stopped.append(submit); phase = .transcribing; targetSessionID = nil }
    func cancel() { cancelCount += 1; phase = nil }
    func stepOutputMode(_ step: Int) { modeSteps.append(step) }
}

@MainActor
final class ControllerEnvironmentSpy: ControllerAppEnvironment {
    var isAppActive = true
    var hasOtherKeyWindow = false
    var isModalOpen = false
    var isClipboardPanelOpen = false
    private(set) var clipboardToggles = 0
    private(set) var clipboardCommands: [ControllerClipboardCommand] = []
    private(set) var broughtToFront = 0
    private(set) var bridgeKeys: [ControllerBridgeKey] = []
    private(set) var openedSettings = 0
    var clipboardState = ControllerClipboardState()

    func toggleClipboardPanel() { clipboardToggles += 1 }
    func clipboard(_ command: ControllerClipboardCommand) { clipboardCommands.append(command) }
    func bringAgentChatsToFront() { broughtToFront += 1 }
    func postBridgeKey(_ key: ControllerBridgeKey) { bridgeKeys.append(key) }
    func openControllerSettings() { openedSettings += 1 }

    // Insel-Paket: App-Raute
    var appToggles = ControllerAppToggles()
    private(set) var alertCycles = 0
    var stayAwakeResult: ControllerStayAwakeResult = .changed(.whileWorking)
    /// Hält die Antwort zurück wie die stille Prüfung der Freigabe;
    /// `answerStayAwake()` liefert sie nach.
    var deferStayAwake = false
    private var pendingStayAwake: [@MainActor (ControllerStayAwakeResult) -> Void] = []
    func cycleAlertLevel() -> ControllerAlertStage {
        alertCycles += 1
        let order: [ControllerAlertStage] = [.all, .soundOff, .off]
        appToggles.alert = order[(order.firstIndex(of: appToggles.alert)! + 1) % 3]
        appToggles.nextAlert = order[(order.firstIndex(of: appToggles.alert)! + 1) % 3]
        return appToggles.alert
    }
    func cycleStayAwake(_ completion: @escaping @MainActor (ControllerStayAwakeResult) -> Void) {
        guard !deferStayAwake else { return pendingStayAwake.append(completion) }
        if case let .changed(stage) = stayAwakeResult { appToggles.awake = stage }
        completion(stayAwakeResult)
    }

    func answerStayAwake() {
        let pending = pendingStayAwake
        pendingStayAwake = []
        deferStayAwake = false
        for completion in pending { cycleStayAwake(completion) }
    }
}

/// Fenster-Attrappe am Befehls-Katalog.
@MainActor
final class ControllerWindowFake {
    let id = UUID()
    var selected: UUID? = UUID()
    var isGridActive = false
    var isSwitcherOpen = false
    var hasSheet = false
    var isSidebarVisible = true
    var hasMultiSelection = false
    var isNewChatPickerOpen = false
    var chatInfo: ControllerChatActionInfo? = ControllerChatActionInfo(title: "Chat")
    /// Eigene Angaben je Chat; sonst gilt `chatInfo` für alle.
    var chatInfoByID: [UUID: ControllerChatActionInfo] = [:]
    var rows: [AgentChatsListRow] = []
    var workspaces: [ControllerWorkspaceChoice] = []
    var backTarget: ControllerBackTarget?
    /// Wird mit `lastChat` zum neuen Ziel (wie der Ort, den man verlässt).
    var backTargetAfterJump: ControllerBackTarget?
    /// Ticket-Modus (WM8-91): das gezeigte Board; `nil` zeigt die Chats.
    var tickets: ControllerTicketsPlace?
    /// Reiter „Tickets“ der Insel; `nil`: Ticket-Ansicht aus.
    var ticketBoards: ControllerTicketBoards?
    /// Board des Projekts eines Chats (Options-Menü).
    var ticketBoardTarget: ControllerTicketBoardTarget?
    /// Befehle an das Board (WM8-91, Paket 2) und ihr Ergebnis.
    private(set) var ticketCommands: [ControllerTicketCommand] = []
    var ticketOutcome: ControllerTicketOutcome = .done
    /// Wirkung eines Board-Befehls auf das Fenster (etwa „Zum Chat“).
    var onTicketCommand: ((ControllerTicketCommand) -> Void)?
    /// Wie ein `@State`, der erst im nächsten Durchgang stimmt: Eine neue
    /// Auswahl (selectSession) meldet der Schnappschuss erst nach
    /// `applyPendingSelection()`.
    var defersSelection = false
    private var pendingSelection: UUID?
    func applyPendingSelection() {
        if let pendingSelection { selected = pendingSelection }
        pendingSelection = nil
    }
    var ticketMenu: ControllerTicketMenuInfo?
    /// Befehle, die „ging nicht“ melden sollen.
    var failing: Set<String> = []
    private(set) var commands: [AgentChatsCommand] = []

    var handler: AgentChatsCommandCenter.Handler {
        AgentChatsCommandCenter.Handler(
            perform: { [unowned self] command in
                commands.append(command)
                switch command {
                case .switcherCancel: isSwitcherOpen = false
                case .setSidebarVisible(let visible): isSidebarVisible = visible
                case .clearMultiSelection: hasMultiSelection = false
                case .selectSession(let id):
                    if defersSelection { pendingSelection = id } else { selected = id }
                case .selectWorkspaceChat(let id, _): selected = id
                case .showNewChatPicker: isNewChatPickerOpen = true
                case .switchToProject: break
                case .lastChat:
                    // Wie `goBack`: ein voriger Chat wird ausgewählt, ein
                    // voriges Board gezeigt, ein Chat verlässt die Tickets.
                    if let target = backTarget, target.kind == .chat, let id = target.id {
                        selected = id
                        tickets = nil
                    }
                    if let target = backTarget, target.kind == .tickets {
                        tickets = ControllerTicketsPlace(projectID: target.id, team: target.title)
                    }
                    backTarget = backTargetAfterJump
                case .showTickets(let projectID):
                    tickets = ControllerTicketsPlace(projectID: projectID, team: "WM8")
                case .showChats:
                    tickets = nil
                default: break
                }
                return !failing.contains(String(describing: command))
            },
            snapshot: { [unowned self] in
                let snapshot = AgentChatsWindowSnapshot(
                    windowID: id, isKeyWindow: true, selectedSessionID: selected,
                    isGridActive: isGridActive, canReturnToWorkspace: false,
                    isSwitcherOpen: isSwitcherOpen, hasSheet: hasSheet,
                    isSidebarVisible: isSidebarVisible, hasMultiSelection: hasMultiSelection,
                    isArchiveMode: false, isNewChatPickerOpen: isNewChatPickerOpen, screenDisplayID: 7,
                    backTarget: backTarget, tickets: tickets)
                // Wie das echte Fenster: Tickets verdecken den Chat.
                return tickets == nil ? snapshot : snapshot.withChatsHidden()
            },
            listRows: { [unowned self] in rows },
            chatActionInfo: { [unowned self] id in chatInfoByID[id] ?? chatInfo },
            workspaceChoices: { [unowned self] in workspaces },
            ticketBoards: { [unowned self] in ticketBoards },
            ticketBoardTarget: { [unowned self] _ in ticketBoardTarget },
            ticketCommand: { [unowned self] command in
                ticketCommands.append(command)
                onTicketCommand?(command)
                return ticketOutcome
            },
            ticketMenuInfo: { [unowned self] in tickets == nil ? nil : ticketMenu }
        )
    }
}

/// Anzeige der Insel: merkt sich, was gezeigt wurde.
@MainActor
final class ControllerIslandSpy: ControllerIslandPresenting {
    private(set) var shown: [ControllerIslandModel] = []
    private(set) var screens: [UInt32?] = []
    private(set) var hideCount = 0
    var isVisible = false
    /// Spalten, die das Fenster meldet (2: große Form an der Kamera-Insel).
    var columnCount = 1

    func columns(onDisplay screenDisplayID: UInt32?) -> Int { columnCount }

    func show(_ model: ControllerIslandModel, screenDisplayID: UInt32?) {
        shown.append(model)
        screens.append(screenDisplayID)
        isVisible = true
    }

    func hide() {
        hideCount += 1
        isVisible = false
    }

    var last: ControllerIslandModel? { isVisible ? shown.last : nil }
}
