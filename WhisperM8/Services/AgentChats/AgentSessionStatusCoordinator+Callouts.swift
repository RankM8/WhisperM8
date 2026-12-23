import Foundation

extension AgentSessionStatusCoordinator {
    /// Bei einer zusätzlichen Eingabe oder Arbeit auch den zurückgehaltenen
    /// Beginn ans Board geben. Sonst gilt das spätere „fertig“ als Duplikat.
    func promoteCallout(_ id: UUID) {
        guard let wake = callouts?.wake else { return }
        let started = wake.running[id]
        wake.cancel(id)
        if let started, states[id] == .working { publishCalloutStart(id, started: started) }
    }

    private func publishCalloutStart(_ id: UUID, started: Date) {
        publishTransition(.init(state: .working), from: .ready, signal: .userPromptSubmitted,
                          sessionID: id, replayingStart: started)
    }

    /// Nur ein im frischen Verlauf bestätigter reiner Stand darf die
    /// Abschlussaktionen überspringen. Die Queue gehört auch diesem Turn-Ende.
    func finishCallout(_ id: UUID, started: Date, signal: AgentSessionSignal,
                       transition: AgentSessionStateMachine.Transition) {
        afterFreshTranscript(id) { [weak self] in
            guard let self, self.states[id] == transition.state else { return }
            let pure = self.statusReplyConfirmed?(id, started) ?? self.watcher.confirmsStatusReply(id, since: started)
            if pure {
                if self.hasQueuedPrompts(id), self.store.loadWorkspace().sessions.first(where: { $0.id == id })?.activeUsageLimit() == nil {
                    self.deliverQueued(id)
                }
            } else {
                self.publishCalloutStart(id, started: started)
                self.publishTransition(transition, from: .working, signal: signal, sessionID: id)
            }
        }
    }

    /// Kurzname des Signals fürs Journal — stabil und ohne assoziierte Werte,
    /// damit Zeilen über Versionen hinweg vergleichbar bleiben. `nonisolated`,
    /// weil pur: kein Zustand, keine Uhr, kein Actor nötig.
    nonisolated static func journalLabel(for signal: AgentSessionSignal) -> String {
        switch signal {
        case .processLaunched: return "processLaunched"
        case .launchGraceExpired: return "launchGraceExpired"
        case .sessionStarted: return "sessionStarted"
        case .userPromptSubmitted: return "userPromptSubmitted"
        case .toolWillRun: return "toolWillRun"
        case .toolDidRun: return "toolDidRun"
        case .permissionRequested: return "permissionRequested"
        case .turnStopped: return "turnStopped"
        case .sessionEnded: return "sessionEnded"
        case .transcriptActivity: return "transcriptActivity"
        case .transcriptIdle: return "transcriptIdle"
        case .turnAborted: return "turnAborted"
        case .processTerminated: return "processTerminated"
        case .registryStatus: return "registryStatus"
        }
    }

}
