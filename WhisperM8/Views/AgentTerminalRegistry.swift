import AppKit
import Darwin

@MainActor
final class AgentTerminalRegistry: ObservableObject {
    /// Geteilte Instanz, damit View-Bäume außerhalb von `AgentChatsView`
    /// (insbesondere der MenuBarExtra) dieselben laufenden Vordergrund-PTYs
    /// erreichen — Voraussetzung für ein globales "Stop all".
    static let shared = AgentTerminalRegistry(termination: .live)

    @Published private var controllers: [UUID: AgentTerminalController] = [:]

    /// Wartezeit zwischen den Ctrl+C-Wellen (Mikrosekunden). Injizierbar, damit
    /// Tests die Anzahl der Pausen zählen können, statt sie abzusitzen.
    private let sleep: (useconds_t) -> Void
    /// Was beim Ende eines Chat-Prozesses passiert (Store, Statuskoordinator).
    /// Lebt hier statt in der Ansicht, damit es auch für Chats ohne Ansicht
    /// gilt. Pflicht-Parameter ohne Standardwert (Review 13.11.2026): Eine
    /// Registry, die das Ende still verschluckt, ließe Tabs auf „läuft“
    /// stehen. Die App nimmt `.live`, Tests ausdrücklich `.inert`.
    private let termination: AgentChatTermination

    init(
        sleep: @escaping (useconds_t) -> Void = { usleep($0) },
        termination: AgentChatTermination
    ) {
        self.sleep = sleep
        self.termination = termination
    }

    /// Nach einer geglückten Abgabe (Neustart ohne Chatverlust): Die App endet
    /// gleich und startet keinen Chat mehr.
    private(set) var refusesNewStarts = false

    func refuseNewStarts() {
        refusesNewStarts = true
    }

    /// Meldet jede Änderung des Satzes laufender PTYs — Quelle des
    /// Absturz-Markers (`AgentCrashRecoveryMarker`).
    var onRunningSetChanged: ((Set<UUID>) -> Void)?

    var activeSessionIDs: Set<UUID> {
        Set(controllers.values.filter(\.isRunning).map(\.sessionID))
    }

    var runningControllers: [AgentTerminalController] {
        controllers.values
            .filter(\.isRunning)
            .sorted { $0.sessionID.uuidString < $1.sessionID.uuidString }
    }

    func controller(for sessionID: UUID) -> AgentTerminalController? {
        controllers[sessionID]
    }

    @discardableResult
    func startController(
        sessionID: UUID,
        command: AgentLaunchCommand,
        onLaunched: @escaping () -> Void,
        onTerminated: @escaping (AgentChatTermination.Outcome) -> Void
    ) -> AgentTerminalController {
        if let controller = controllers[sessionID], controller.isRunning {
            return controller
        }
        // Nach einer geglückten Abgabe hält der Aufbewahrer die Chats. Ein
        // Start in den letzten Augenblicken der alten App gäbe einen zweiten
        // Prozess auf derselben Sitzung (Review Paket 4, Befund 2). Der
        // Controller wird deshalb weder gestartet noch eingetragen.
        guard !refusesNewStarts else {
            Logger.agentStore.notice(
                "handover_start_refused_after_commit session=\(sessionID.uuidString, privacy: .public)")
            return AgentTerminalController(sessionID: sessionID, command: command,
                                           onLaunched: {}, onTerminated: { _ in })
        }

        let controller = AgentTerminalController(
            sessionID: sessionID,
            command: command,
            onLaunched: onLaunched,
            onTerminated: { [weak self] exitCode in
                guard let self else { return }
                // Erst Store und Status, dann die Ansicht (falls es eine gibt).
                // Steht der Controller noch hier, endete der Prozess von selbst.
                let outcome = self.termination.handle(
                    sessionID: sessionID, exitCode: exitCode,
                    endedController: self.controllers[sessionID])
                onTerminated(outcome)
                self.notifyRunningSetChanged()
            }
        )
        controllers[sessionID] = controller
        controller.start()
        notifyRunningSetChanged()
        return controller
    }

    /// Übernommener Chat (Neustart ohne Chatverlust): Controller ohne
    /// `forkpty` und ohne Ansicht. `setUp` spielt das Bild ein und übernimmt
    /// die Leitung. Das Ende meldet dieselbe Ende-Meldung wie bei gestarteten
    /// Chats (Store, Status). Eine Ansicht, die den Chat später zeigt, hängt
    /// ihren Teil über `viewTerminationHandler` an (Review Ende-Meldung).
    /// `nil`, wenn schon ein laufender Controller da ist oder `setUp` scheitert.
    @discardableResult
    func adoptController(
        sessionID: UUID,
        command: AgentLaunchCommand,
        setUp: (AgentTerminalController) -> Bool
    ) -> AgentTerminalController? {
        guard !refusesNewStarts, controllers[sessionID]?.isRunning != true else { return nil }
        let box = ControllerBox()
        let controller = AgentTerminalController(
            sessionID: sessionID,
            command: command,
            onLaunched: {},
            onTerminated: { [weak self] exitCode in
                guard let self else { return }
                let outcome = self.termination.handle(
                    sessionID: sessionID, exitCode: exitCode,
                    endedController: self.controllers[sessionID])
                box.controller?.viewTerminationHandler?(outcome)
                self.notifyRunningSetChanged()
            }
        )
        box.controller = controller
        guard setUp(controller) else { return nil }
        controllers[sessionID] = controller
        notifyRunningSetChanged()
        return controller
    }

    private final class ControllerBox {
        weak var controller: AgentTerminalController?
    }

    func terminate(sessionID: UUID) {
        let controller = controllers[sessionID]
        controller?.terminate()
        controllers[sessionID] = nil
        if let controller { noteAntigravityStopped(controller) }
        notifyRunningSetChanged()
    }

    /// SwiftTerm meldet ein Ende, das die App selbst auslöst, nicht zurück
    /// (`processTerminated` bleibt aus): Statuszeilen-Brücke eines agy-Chats
    /// hier abbauen, damit Statusdatei, Beobachtung und Takt nicht liegen bleiben.
    private func noteAntigravityStopped(_ controller: AgentTerminalController) {
        guard controller.command.keyboardProfile == .antigravityChat else { return }
        AgentSessionStatusCoordinator.shared.antigravityStoppedByApp(sessionID: controller.sessionID)
    }

    /// Mehrere Chats gemeinsam graceful anhalten (Kontowechsel „Alle Chats
    /// hierher"): 2× Ctrl+C an alle, EINE gemeinsame Wartezeit, dann
    /// terminieren — der Main Thread steht ~260 ms statt 260 ms pro Chat.
    func terminate(sessionIDs: [UUID]) {
        let targets = sessionIDs.compactMap { id in controllers[id].map { (id, $0) } }
        guard !targets.isEmpty else { return }
        if targets.count == 1 {
            terminate(sessionID: targets[0].0)
            return
        }
        for (_, controller) in targets { controller.sendInterruptForAppQuit() }
        sleep(80_000)
        for (_, controller) in targets { controller.sendInterruptForAppQuit() }
        sleep(180_000)
        for (id, controller) in targets {
            controller.terminateAfterInterrupt()
            controllers[id] = nil
            noteAntigravityStopped(controller)
        }
        notifyRunningSetChanged()
    }

    private func notifyRunningSetChanged() {
        onRunningSetChanged?(activeSessionIDs)
    }

    /// Terminiert alle laufenden Vordergrund-PTYs (je Controller graceful:
    /// 2× Ctrl+C → Kill) und gibt die betroffenen Session-IDs zurück. Iteriert
    /// über einen Snapshot der IDs, damit das Mutieren von `controllers`
    /// während des Loops sicher ist.
    @discardableResult
    func terminateAll() -> [UUID] {
        let ids = runningControllers.map(\.sessionID)
        // Gemeinsamer Mehrfach-Pfad: 2× Ctrl+C an alle, EINE Wartezeit — vorher
        // stand der Main Thread 260 ms pro Chat (LR-TRM-001).
        terminate(sessionIDs: ids)
        return ids
    }

    /// App-Quit: Terminal-Staende ALLER noch laufenden PTYs sichern, bevor
    /// AppKit die Fenster abbaut und die Kind-Prozesse mit dem App-Prozess
    /// sterben. Ohne diesen Pfad haetten genau die beim Quit (Cmd+Q,
    /// `make dev`/SIGTERM) noch offenen Chats keinen Snapshot —
    /// terminate()/processTerminated feuern hier nie. Graceful wie im
    /// Einzel-terminate() (2x Ctrl+C, damit die TUI Resume-Hinweis und
    /// JSONL-Flush schafft), aber mit einer GEMEINSAMEN Wartezeit fuer alle
    /// Chats: der Quit kostet konstant ~260 ms statt 260 ms pro Chat.
    func captureAllSnapshotsForAppQuit() {
        let running = runningControllers
        guard !running.isEmpty else { return }
        let antigravityIDs = running.filter { $0.command.keyboardProfile == .antigravityChat }.map(\.sessionID)
        Self.appQuitSequence(
            sendsInterrupt: running.contains(where: \.command.sendsInterruptOnStop),
            interruptAll: { for controller in running { controller.sendInterruptForAppQuit() } },
            wait: { sleep($0) },
            captureAll: { for controller in running { controller.captureSnapshotForAppQuit() } },
            removeAntigravityFiles: {
                for id in antigravityIDs {
                    AntigravityStatusBridge.removeFiles(localSessionID: id, paths: AntigravityStatusPaths())
                }
            })
    }

    /// Reihenfolge beim App-Ende ohne Übergabe (pur, im Test geprüft).
    /// Angedockte Hintergrund-Tabs (`claude attach`) bekommen kein Ctrl+C:
    /// ihr Agent soll den Neustart überleben. Die Dateien der agy-Chats gehen
    /// erst NACH der Wartezeit weg: Das Ctrl+C bricht einen laufenden Turn ab,
    /// agy meldet „ruht“, und der Statuszeilen-Befehl schriebe eine vorher
    /// gelöschte Datei (mit Kontingent und Tarif) neu. Übergebene Chats laufen
    /// nicht mehr (`completeHandover`) und behalten ihre Dateien.
    nonisolated static func appQuitSequence(
        sendsInterrupt: Bool,
        interruptAll: () -> Void,
        wait: (UInt32) -> Void,
        captureAll: () -> Void,
        removeAntigravityFiles: () -> Void
    ) {
        if sendsInterrupt {
            interruptAll()
            wait(80_000)
            interruptAll()
            wait(180_000)
        }
        captureAll()
        removeAntigravityFiles()
    }
}
