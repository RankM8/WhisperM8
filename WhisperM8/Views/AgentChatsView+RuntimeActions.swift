import SwiftUI

/// Ein Auftrag gehört zur aktuellen Auswahl eines Fensters. Nicht persistieren:
/// Ein geschlossener oder verschobener Tab darf ihn nicht später erneut ausführen.
struct PendingSessionAction: Equatable {
    let request: AgentSessionActionRequest
    let runningControllerID: UUID?
}

extension AgentWindowStore {
    /// Navigation und Auftrag auf dem Main Actor, auch wenn das Zielfenster noch
    /// nicht aufgebaut ist. Erst danach das Fenster nach vorn holen.
    @discardableResult
    func routeRuntimeAction(_ request: AgentSessionActionRequest, from source: UUID,
                            runningControllerID: UUID?, focus: (UUID) -> Void) -> Bool {
        guard hasWindow(source), (request.kind == .restart) == (runningControllerID != nil) else { return false }
        let id = request.sessionID
        let target = windowID(containingTab: id) ?? source
        guard hasWindow(target) else { return false }
        if selectedSession(in: target) != id || hidesChatContent(in: target) || windowID(containingTab: id) == nil {
            navigateToSession(id, in: target)
            setMultiSelection([], in: target)
        }
        guard selectedSession(in: target) == id, windowID(containingTab: id) == target,
              !hidesChatContent(in: target) else { return false }
        pendingRuntimeActions[target] = PendingSessionAction(request: request, runningControllerID: runningControllerID)
        if target != source { focus(target) }
        return true
    }

    func discardStaleRuntimeActions() {
        guard !pendingRuntimeActions.isEmpty else { return }
        for (window, pending) in pendingRuntimeActions {
            let id = pending.request.sessionID
            if !hasWindow(window) || selectedSession(in: window) != id || windowID(containingTab: id) != window {
                pendingRuntimeActions[window] = nil
            }
        }
    }

    /// Erst entfernen, dann ausführen. Ein zweiter Mount oder ein alter Callback
    /// darf weder denselben Auftrag noch den neueren des Fensters übernehmen.
    func takeRuntimeAction(_ pending: PendingSessionAction, in window: UUID, session: UUID,
                           runningControllerID: UUID?) -> AgentSessionActionRequest? {
        guard pending.request.sessionID == session, pendingRuntimeActions[window] == pending else { return nil }
        pendingRuntimeActions[window] = nil
        guard hasWindow(window), selectedSession(in: window) == session,
              windowID(containingTab: session) == window, !hidesChatContent(in: window),
              pending.runningControllerID == runningControllerID else { return nil }
        return pending.request
    }
}

extension AgentChatsView {
    /// Dieselbe Zustellung für das Menü und den Controller. Die Rückfrage für
    /// einen laufenden Turn oder Eingabeentwurf bleibt in der Detailansicht.
    @discardableResult
    func routeRuntimeAction(_ id: UUID, kind: AgentSessionActionRequest.Kind) -> Bool {
        guard !terminalRegistry.refusesNewStarts, let session = workspaceModel.session(id: id),
              session.status != .archived, !session.isSubagentJob || jobRuntimeModel.isTakenOver(id) else { return false }
        let running = terminalRegistry.controller(for: id).flatMap { $0.isRunning ? $0.id : nil }
        return windowStore.routeRuntimeAction(AgentSessionActionRequest(sessionID: id, kind: kind),
            from: windowID, runningControllerID: running) { WindowRequestCenter.shared.requestWindowFocus(windowID: $0) }
    }
}

/// Die Detailansicht ist das Bereitschaftssignal. `initial` deckt einen erst
/// später montierten Tab ab, normale Änderungen einen schon sichtbaren Tab.
struct SessionActionReceiver: ViewModifier {
    let store: AgentWindowStore
    let windowID: UUID
    let sessionID: UUID
    let runningControllerID: () -> UUID?
    let perform: (AgentSessionActionRequest) -> Void

    func body(content: Content) -> some View {
        let pending = store.pendingRuntimeActions[windowID]
        return content.onChange(of: pending?.request.sessionID == sessionID ? pending : nil, initial: true) { _, fresh in
            guard let fresh, let request = store.takeRuntimeAction(fresh, in: windowID, session: sessionID,
                runningControllerID: runningControllerID()) else { return }
            perform(request)
        }
    }
}
