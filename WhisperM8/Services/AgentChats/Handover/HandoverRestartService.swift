import AppKit
import Darwin
import Foundation

// MARK: - Neustart, Chats laufen weiter

/// Einstieg für `whisperm8 app handover` (`make dev`, Test-Instanz
/// `restart --keep-chats`) und später den Menüpunkt „Neu starten, Chats laufen
/// weiter“. Entscheidet, gibt ab und beendet die App nach geglückter Abgabe
/// selbst. Bei „heutiger Weg“ oder gescheiterter Abgabe beendet sie sich nicht:
/// Der Aufrufer macht weiter wie bisher (das Makefile mit SIGTERM).
@MainActor
final class HandoverRestartService {
    static let shared = HandoverRestartService()

    /// Ergebnis, wie es an die CLI zurückgeht.
    struct Result: Equatable {
        enum Kind: String, Equatable {
            /// Abgegeben (oder nichts abzugeben); die App beendet sich gleich.
            case handedOver
            /// Keine Übergabe, die App läuft weiter (heutiger Weg folgt).
            case classic
            /// Abgabe gescheitert, alle Chats laufen weiter in der App.
            case failed
        }

        var kind: Kind
        var reason: String?
        var runID: String?
        var keeperPID: Int32?
        var handedOver: [UUID] = []
        var notHandedOver: [UUID] = []
    }

    /// Gesetzt, sobald die Abgabe durch ist: `applicationShouldTerminate`
    /// zeigt dann keinen Dialog, schickt den übergebenen Chats kein Ctrl+C und
    /// lässt den Marker „übergeben“ stehen.
    private(set) var isTerminatingAfterHandover = false
    private var isRunning = false

    var isEnabled: () -> Bool = { AppPreferences.shared.isRestartKeepsChatsEnabled }
    /// Läuft der GPT-Router in diesem App-Lauf als eigener Dienst?
    var routerRunsAsService: () -> Bool = { ClaudeGPTRouterMode.current == .service }
    var paths = HandoverPaths.default
    var registry: AgentTerminalRegistry { .shared }

    func requestRestart(trigger: HandoverQuitTrigger, terminate: Bool = true) -> Result {
        // Socket zum Aufbewahrer nur auf dem Main Thread (siehe Abgabe).
        guard Thread.isMainThread else { return Result(kind: .failed, reason: "notMainThread") }
        guard !isRunning, !isTerminatingAfterHandover, !HandoverTakeService.isTaking else {
            return Result(kind: .failed, reason: "busy")
        }
        isRunning = true
        defer { isRunning = false }

        let running = registry.runningControllers
        // Kein Plattenzugriff (WM8-98): `loadWorkspace()` kopiert den Stand des
        // Stores im Speicher unter dessen kurzem Lock. Von der Platte liest der
        // Store nur beim allerersten Zugriff nach dem Start, geschrieben wird
        // außerhalb dieses Locks.
        let sessions = Dictionary(
            AgentSessionStore().loadWorkspace().sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let candidates = running.map { controller -> HandoverQuitCandidate in
            let kind = sessions[controller.sessionID].flatMap {
                HandoverChatKind.of(kind: $0.effectiveKind, provider: $0.provider, command: controller.command)
            }
            return HandoverQuitCandidate(sessionID: controller.sessionID, kind: kind,
                                         hasLiveProcess: controller.processID != nil)
        }
        let plan = HandoverPlanning.quitPlan(
            featureEnabled: isEnabled(), trigger: trigger,
            keeper: Self.keeperPresence(paths: paths), candidates: candidates,
            routerRunsAsService: routerRunsAsService())

        switch plan {
        case .classic(let reason):
            Logger.agentStore.notice("handover_restart_classic reason=\(reason.rawValue, privacy: .public)")
            // Mit Schalter: Ein Neustart war gewollt, nur eben ohne Übergabe.
            // Das folgende SIGTERM merkt die Chats zum Fortsetzen vor, wie der
            // Plan es für „heutiger Weg“ vorsieht.
            if reason != .featureDisabled, reason != .notARestart { noteResumeOnSignalQuit() }
            return Result(kind: .classic, reason: reason.rawValue)
        case .restart(let handOver, _):
            let byID = Dictionary(running.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
            // Ein Zeitpunkt für alle Chats dieser Abgabe (Statistik zählt ab da).
            let handoverTime = Date()
            let items = handOver.compactMap { id -> HandoverDepositCoordinator.Item? in
                guard let controller = byID[id], let session = sessions[id] else { return nil }
                return HandoverDepositCoordinator.Item(source: controller) { detached in
                    HandoverManifestFactory.manifest(for: controller, session: session, detached: detached,
                                                     handoverTime: handoverTime)
                }
            }
            let result: Result
            if items.isEmpty {
                AgentCrashRecoveryMarker.shared.endRunCleanly()
                result = Result(kind: .handedOver, reason: "noChats")
            } else {
                switch makeCoordinator().deposit(items) {
                case .nothingToHandOver:
                    AgentCrashRecoveryMarker.shared.endRunCleanly()
                    result = Result(kind: .handedOver, reason: "noChats")
                case .failed(let reason):
                    // Gescheiterte Abgabe heißt „heutiger Weg plus Fortsetzen“:
                    // Kein Chat geht verloren. Das Makefile beendet die App gleich
                    // per SIGTERM; dabei werden die Chats vorgemerkt.
                    noteResumeOnSignalQuit()
                    return Result(kind: .failed, reason: reason)
                case let .handedOver(runID, keeperPID, keeperStartTime, chats, notHandedOver):
                    AgentCrashRecoveryMarker.shared.markHandedOver(
                        .init(keeperPID: keeperPID, keeperStartTime: keeperStartTime, runID: runID,
                              chats: chats.map { .init(sessionID: $0.sessionID, pid: $0.pid,
                                                       pidStartTime: $0.pidStartTime) }),
                        alsoResume: Set(notHandedOver))
                    result = Result(kind: .handedOver, runID: runID, keeperPID: keeperPID,
                                    handedOver: chats.map(\.sessionID), notHandedOver: notHandedOver)
                }
            }
            // Router-Dienst und Proxys laufen weiter (Paket 3).
            ClaudeGPTBackendHandover.setRequested(true)
            isTerminatingAfterHandover = true
            registry.refuseNewStarts()
            if terminate {
                SpeechCalloutCenter.shared.shutdown()
                // Erst die Antwort an die CLI rausgehen lassen, dann beenden.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            }
            return result
        }
    }

    /// Bis wann ein SIGTERM die laufenden Chats zum Fortsetzen vormerkt statt
    /// sie sauber zu beenden. Nur kurz nach einer Neustart-Anfrage ohne
    /// Übergabe, damit ein späteres, unabhängiges Beenden nichts erbt.
    private(set) var resumeOnSignalQuitUntil: Date?
    var now: () -> Date = Date.init

    func noteResumeOnSignalQuit() {
        resumeOnSignalQuitUntil = now().addingTimeInterval(60)
    }

    /// Für `applicationShouldTerminate` bei SIGTERM.
    func resumesOnSignalQuit() -> Bool {
        guard let until = resumeOnSignalQuitUntil else { return false }
        return now() <= until
    }

    private func makeCoordinator() -> HandoverDepositCoordinator {
        let executable = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "/Applications/WhisperM8.app/Contents/MacOS/WhisperM8")
        return HandoverDepositCoordinator(dependencies: .init(
            paths: paths,
            keeperExecutable: executable,
            appBinaries: [executable.path],
            secretStore: HandoverSecretStores.live(paths: paths),
            holdSeconds: HandoverTestKnobs.holdSeconds()))
    }

    /// Lebt schon ein Aufbewahrer mit Chats, die keiner übernommen hat?
    static func keeperPresence(paths: HandoverPaths) -> HandoverKeeperPresence {
        do {
            let client = try HandoverClient.connect(paths: paths, timeout: 0.3)
            defer { client.close() }
            client.timeout = 1
            let status = try client.status()
            return status.chats.isEmpty ? .none : .holdingUntakenChats
        } catch HandoverWireError.io(let code) where code == ENOENT || code == ECONNREFUSED {
            return .none
        } catch {
            return .unknown
        }
    }
}

// MARK: - Manifest aus dem laufenden Chat

@MainActor
enum HandoverManifestFactory {
    /// Status für das Manifest (WM8-97). Der Startzustand zeigt „ruht“ an,
    /// ist aber noch ohne Beleg (etwa ein übernommener Chat, der bei einem
    /// zweiten Neustart noch nichts gemeldet hat): dann `nil` = unbekannt,
    /// damit die nächste App die lange Notfrist nimmt.
    static func handedOverRuntimeStatus(
        lifecycle: AgentSessionLifecycleState?, runtime: AgentSessionRuntimeStatus?
    ) -> String? {
        if case .launching = lifecycle { return nil }
        return runtime?.rawValue
    }

    /// Pur: Spur fürs Manifest. `nil` sperrt in der neuen App bis zu einer
    /// Statusmeldung nach der Übernahme, mit und ohne gebundene Konversation.
    nonisolated static func handedOverTrace(_ trace: AntigravityWriteTrace, clockReliable: Bool) -> AntigravityWriteTrace? {
        trace.blockedUntilStatusAfter == nil && clockReliable ? trace : nil
    }

    static func manifest(
        for controller: AgentTerminalController,
        session: AgentChatSession,
        detached: HandoverDetachedChat,
        handoverTime: Date = Date()
    ) -> HandoverManifest {
        let kind = HandoverChatKind.of(kind: session.effectiveKind, provider: session.provider,
                                       command: controller.command) ?? .terminal
        var manifest = HandoverManifest(
            chatID: session.id.uuidString,
            kind: kind.rawValue,
            pid: detached.handle.pid,
            pidStartTime: ProcessStartTime.of(pid: detached.handle.pid)?.timeIntervalSince1970,
            cols: detached.cols,
            rows: detached.rows,
            sendsInterruptOnStop: controller.command.sendsInterruptOnStop)
        manifest.launchCommand = try? HandoverJSONValue(encoding: HandoverLaunchCommandSnapshot(controller.command))
        manifest.controlToken = controller.issuedControlToken
        manifest.title = session.title
        manifest.hookCursor = AgentSessionStatusCoordinator.shared.hookCursor(sessionID: session.id)
        manifest.hasComposerDraft = controller.composerDraft.fieldMayHaveText
            || (kind == .claude && controller.composerDraft.remainingInputGrace(now: handoverTime) > 0)
        manifest.composerInsertedText = controller.composerDraft.mayHoldInsertedText
        manifest.composerLastInputAt = controller.composerDraft.lastInputAt?.timeIntervalSince1970
        if let withheld = controller.composerDraft.submittableWithheldDelivery {
            manifest.composerWithheldDelivery = true
            manifest.composerWithheldQueueID = withheld.queuedPromptID?.uuidString
            manifest.composerWithheldText = withheld.text
        }
        // „Arbeitet seit“ läuft über den Neustart weiter: Arbeitet der Chat,
        // zählt die neue App ab der Abgabe weiter; bis dahin zählt die alte App.
        let coordinator = AgentSessionStatusCoordinator.shared
        let runtime = coordinator.statusStore.status(for: session.id)
        if runtime == .working {
            manifest.workingSince = handoverTime.timeIntervalSince1970
        }
        manifest.runtimeStatus = Self.handedOverRuntimeStatus(
            lifecycle: coordinator.lifecycleState(for: session.id), runtime: runtime)
        if let pending = AccountSwitchCoordinator.shared.pending[session.id] {
            manifest.pendingAccountSwitch = try? HandoverJSONValue(encoding: HandoverPendingAccountSwitch(pending))
        }
        manifest.accountProfile = session.claudeProfileName
        manifest.gptProfile = session.gptProfileName
        manifest.externalSessionID = session.externalSessionID
        let binding = AgentSessionStatusCoordinator.shared.pendingBinding(for: session.id)
        manifest.pendingExternalSessionID = binding.pendingExternalID
        manifest.forkExternalSessionIDs = binding.forkExternalIDs.isEmpty ? nil : binding.forkExternalIDs
        manifest.terminalColors = detached.colors
        manifest.chatTicketsView = ChatTickets.shared.handoverState(chatID: session.id)
        // Eine unklare Spur (selbst übernommen ohne Spur) oder eine nach einem
        // Uhrsprung (auch: Uhren gerade nicht zusammen ablesbar) gibt es nicht
        // weiter, auch kein eigenes Enter: Die neue App sperrt dann bis zu einer
        // Statusmeldung nach der Übernahme, auch ohne gebundene Konversation.
        // Sie läse sonst die alte Statusdatei wie neu.
        if session.provider == .antigravity {
            if controller.antigravityMarks.insertUnseen { manifest.antigravityInsertUnseen = true }
            let watch = AgentSessionStatusCoordinator.shared.antigravityWriteWatch
            let clockReliable = AgentSessionStatusCoordinator.shared.antigravityBridge.clockIsReliable(for: session.id)
            if let trace = handedOverTrace(watch.trace(for: session.id), clockReliable: clockReliable) {
                manifest.antigravityWriteTrace = HandoverAntigravityWriteTrace(
                    trace, conversationID: watch.conversationID(for: session.id))
            }
        }
        return manifest
    }
}
