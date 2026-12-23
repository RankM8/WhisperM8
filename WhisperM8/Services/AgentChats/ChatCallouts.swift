import AppKit
import Foundation
import Observation

/// Der lokale Chat behält seine Wahl auch bei einem Wechsel der externen Sitzung.
enum ChatCalloutMode: String, CaseIterable, Codable {
    case always = "immer", questions = "fragen", important = "wichtig", smart, status, requested = "zuruf", off = "aus"

    var automatic: Bool { self != .requested && self != .off }

    func reads(_ reply: CalloutReply, longTurn: Bool) -> Bool {
        switch self {
        case .always: return true
        case .questions: return reply.question
        case .important, .smart, .status: return reply.question || reply.important || longTurn
        case .requested, .off: return false
        }
    }
}

/// Nur Referenzen und Modus, niemals den gesprochenen Inhalt speichern.
@MainActor @Observable
final class ChatCallouts {
    static let shared: ChatCallouts = {
        let calls = ChatCallouts(defaults: .standard, center: .shared) { id in
            guard let session = AgentWorkspaceUIModel.shared.session(id: id),
                  session.effectiveKind == .chat, session.status != .archived else { return nil }
            return SpeechCalloutText.spokenName(fromTitle: session.title) ?? String(localized: "Chat")
        }
        calls.supervisors = { id in
            AppPreferences.shared.isJarvisBoardEnabled ? JarvisNotesStore.shared.calloutOwners(for: id) : []
        }
        if AppInstance.isAppBundleProcess { Task { @MainActor in calls.monitorWorkspace() } }
        return calls
    }()

    @ObservationIgnored var supervisors: (UUID) -> [UUID] = { _ in [] }
    private struct Wait {
        let token = UUID()
        var announced = false
        var shortOnly = false
    }
    @ObservationIgnored private var waits: [UUID: Wait] = [:]
    @ObservationIgnored private var archived: Set<UUID> = []

    private struct Turn {
        var started: Date?
        var waiting = false
        // Bleibt auch beim tool_result bis zum nächsten Status erhalten.
        var firstQuestionID: String?
        var question: CalloutQuestion?
        var reply: CalloutReply?
        var complete = false
        var backgroundWork = false
        var manual = false
    }

    private static let key = "chatCallouts.modes.v1"
    private var modes: [String: String]
    private static let optionsKey = "chatCallouts.options.v1"
    private var options: [String: CalloutSettings]
    @ObservationIgnored private var cadence: [UUID: CalloutCadence] = [:]
    @ObservationIgnored private var turns: [UUID: Turn] = [:]
    @ObservationIgnored var didEnable: ((UUID) -> Void)?
    private let defaults: UserDefaults
    private let center: SpeechCalloutCenter
    private let name: (UUID) -> String?

    let dialogs: CalloutDialogs
    let wake: CalloutWake
    private var live: Bool { defaults === UserDefaults.standard && AppInstance.isAppBundleProcess }

    init(defaults: UserDefaults, center: SpeechCalloutCenter, source: CalloutDialogSource = .live,
         name: @escaping (UUID) -> String?) {
        wake = CalloutWake(defaults)
        dialogs = CalloutDialogs(source: source, center: center, defaults: defaults)
        self.defaults = defaults
        self.center = center
        self.name = name
        modes = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        options = defaults.data(forKey: Self.optionsKey).flatMap {
            try? JSONDecoder().decode([String: CalloutSettings].self, from: $0)
        } ?? [:]
    }

    func settings(_ id: UUID) -> CalloutSettings { options[id.uuidString] ?? CalloutSettings() }

    @discardableResult
    func configure(_ mode: ChatCalloutMode, for id: UUID, minutes: Int? = nil, wish: String? = nil) -> Bool {
        var value = settings(id)
        if let minutes {
            guard CalloutSettings.range.contains(minutes) else { return false }
            value.minutes = minutes
        }
        if let wish { value.wish = CalloutSettings.clean(wish) }
        let edited = value != settings(id)
        let sameMode = self.mode(id) == mode
        if edited {
            options[id.uuidString] = value
            defaults.set(try? JSONEncoder().encode(options), forKey: Self.optionsKey)
        }
        set(mode, for: id)
        if edited && sameMode && live { CalloutChange.publish(id) }
        return true
    }

    // Die Mod fragt nur bei laufender Arbeit. Der gemeinsame Zähler auf dem
    // MainActor entscheidet auch bei gleichzeitig fertigen Werkzeugen einmal.
    func configuration(_ id: UUID, at now: Date = Date(), active: Bool? = nil,
                       hold: Bool = false, claim: Bool = false, tool: Bool = false, limited: Bool = false) -> [String: Any] {
        let value = settings(id)
        var due = false
        let timed = mode(id) == .status
        if limited { wake.fail(id) }
        let paused = !center.canAnnounce || limited
        let blocked = paused || hold || center.isBlocked || dialogs.isOpen(id)
        if let active, timed {
            due = cadence[id, default: CalloutCadence()].claim(
                at: now, minutes: value.minutes, active: active,
                blocked: !claim || blocked || (!tool && wake.stopped(id)))
            if due && !tool { wake.reserve(id, now: now) }
        }
        let remaining = cadence[id]?.remaining(at: now, minutes: value.minutes) ?? value.minutes * 60
        var result: [String: Any] = ["mode": mode(id).rawValue, "minutes": value.minutes, "wish": value.wish,
                "due": due, "active": timed && (active ?? false) && !paused && (due || !wake.stopped(id)),
                "remaining": blocked ? max(60, remaining) : remaining, "muted": !center.canAnnounce,
                "last": due && !tool && wake.stopped(id)]
        if live { result["changeFile"] = CalloutChange.file(id).path }
        return result
    }

    static func signalSoundChange() {
        guard AppInstance.isAppBundleProcess else { return }
        for (key, mode) in shared.modes where mode == ChatCalloutMode.status.rawValue {
            if let id = UUID(uuidString: key) { CalloutChange.publish(id) }
        }
    }

    func mode(_ id: UUID) -> ChatCalloutMode {
        modes[id.uuidString].flatMap(ChatCalloutMode.init(rawValue:)) ?? .requested
    }

    func set(_ mode: ChatCalloutMode, for id: UUID, onlyIfUnset: Bool = false) {
        if onlyIfUnset && modes[id.uuidString] != nil { return }
        let previous = self.mode(id)
        let changed = previous != mode
        modes[id.uuidString] = mode.rawValue
        defaults.set(modes, forKey: Self.key)
        if changed {
            if live { CalloutChange.publish(id) }
            cadence[id] = mode == .status && turns[id]?.started != nil ? CalloutCadence(since: Date()) : nil
            if mode == .off {
                waits[id] = nil
                center.cancel(chat: id)
            }
            if !mode.automatic { turns[id] = nil; dialogs.close(id) }
            else if !previous.automatic { didEnable?(id) }
        }
    }

    // Nur die wenigen Chats mit gespeicherter Wahl im vorhandenen Index prüfen.
    // Änderungen an einem Workspace werden gebündelt, nicht pro Status ausgewertet.
    private func monitorWorkspace() {
        let model = AgentWorkspaceUIModel.shared
        withObservationTracking {
            _ = model.workspace
            _ = modes
        } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                self?.monitorWorkspace()
            }
        }
        prune(workspaceEmpty: model.sessionIndexByID.isEmpty) { model.session(id: $0)?.status }
    }

    func prune(workspaceEmpty: Bool? = nil, status: (UUID) -> AgentChatStatus?) {
        // Beim Laden ist ein leerer Index kein Beleg für gelöschte Chats.
        if workspaceEmpty ?? !modes.keys.compactMap(UUID.init(uuidString:)).contains(where: { status($0) != nil }) { return }
        var changed = false
        for key in modes.keys {
            guard let id = UUID(uuidString: key) else { continue }
            let state = status(id)
            if state != nil && state != .archived { archived.remove(id); continue }
            if state == .archived && !archived.insert(id).inserted { continue }
            turns[id] = nil
            waits[id] = nil
            dialogs.close(id)
            center.forget(chat: id)
            defaults.removeObject(forKey: "chatCallouts.page.\(id)")
            defaults.removeObject(forKey: "chatCallouts.question.\(id)")
            defaults.removeObject(forKey: "chatCallouts.reply.\(id)")
            // Beim Entarchivieren bleibt insbesondere eine ausdrückliche Abschaltung gültig.
            cadence[id] = nil
            wake.cancel(id)
            if state == nil {
                wake.resume(id)
                if live { CalloutChange.publish(id, removed: true) }
                modes[key] = nil
                options[key] = nil
                archived.remove(id)
                changed = true
            }
        }
        if changed {
            defaults.set(modes, forKey: Self.key)
            defaults.set(try? JSONEncoder().encode(options), forKey: Self.optionsKey)
        }
    }

    private func waitingSpeaker(_ id: UUID, kind: AwaitingInputKind) -> UUID? {
        guard mode(id) != .off else { return nil }
        let owners = supervisors(id)
        if owners.isEmpty, kind != .question, mode(id).automatic { return id }
        return owners.first { mode($0).automatic }
    }

    private func beginWait(_ id: UUID, kind: AwaitingInputKind) {
        guard waits[id] == nil, let owner = waitingSpeaker(id, kind: kind) else { return }
        let wait = Wait()
        waits[id] = wait
        center.afterWaitDetail { [weak self] in
            guard let self, self.waits[id]?.token == wait.token, self.waits[id]?.announced == false,
                  self.waitingSpeaker(id, kind: kind) == owner, let speaker = self.name(id) else { return }
            self.waits[id]?.announced = true
            self.waits[id]?.shortOnly = true
            self.center.enqueueWait(chat: id, owner: owner, name: speaker)
        }
    }

    func reset(_ id: UUID) {
        wake.cancel(id)
        cadence[id] = nil
        waits[id] = nil
        turns[id] = nil
        closeDialog(id)
    }

    private func closeDialog(_ id: UUID) {
        dialogs.close(id)
        center.cancelDialog(chat: id)
    }

    // Auch Escape kann nur das Textfeld schließen. Die CLI bestätigt das
    // Ende der Runde über Werkzeugergebnis oder Status, nicht über die Taste.
    func dialogKey(_ id: UUID, escape: Bool) {
        dialogs.input(id, navigationOnly: !escape)
    }

    /// Diktierter oder eingefügter Freitext beantwortet die sichtbare Frage.
    /// Ohne das begänne sie nach dem Diktat noch einmal von vorn.
    func dialogText(_ id: UUID) {
        if dialogs.isOpen(id) { center.cancelDialog(chat: id) }
        userInput(id)
    }

    // Ausschließlich direkte Eingabewege, nie sendPrompt, Queue oder Registry.
    func userInput(_ id: UUID) {
        wake.resume(id)
        waits[id]?.announced = true
        if dialogs.isOpen(id) {
            dialogs.input(id)
            return
        }
        if turns[id]?.complete == true { turns[id] = nil }
        if center.current?.sessionID == id || center.pending.contains(where: { $0.sessionID == id }) {
            center.cancel(chat: id, includingBoard: false)
        }
    }

    static func isTyping(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        if modifiers.contains(.command) || modifiers.contains(.control) { return false }
        if [36, 76, 51, 117].contains(keyCode) { return true }
        guard !modifiers.contains(.function), let characters else { return false }
        return characters.unicodeScalars.contains { !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }
    }

    func toolContinued(_ id: UUID) {
        guard [.smart, .status].contains(mode(id)) else { return }
        turns[id]?.manual = false
    }

    func manual(_ id: UUID) {
        turns[id]?.manual = true
        if mode(id) == .status { cadence[id] = CalloutCadence(since: Date()) }
    }

    // Status und Verlauf treffen in beliebiger Reihenfolge ein. Erst zusammen
    // belegen sie eine offene Frage bzw. eine fertige, neue Textantwort.
    func transition(_ id: UUID, from old: AgentSessionLifecycleState, to state: AgentSessionLifecycleState,
                    at now: Date, backgroundWork: Bool, replayingStart: Bool = false) {
        guard old != state else { return }
        if case .awaitingInput(let kind) = state {
            beginWait(id, kind: kind)
        } else if waits.removeValue(forKey: id) != nil {
            center.cancelWait(chat: id)
        }
        guard mode(id).automatic else {
            if old == .awaitingInput(.question) { closeDialog(id) }
            return
        }
        var turn = turns[id] ?? Turn()
        switch state {
        case .working:
            if mode(id) == .status, cadence[id]?.since == nil { cadence[id] = CalloutCadence(since: now) }
            if old == .awaitingInput(.permission) || old == .awaitingInput(.planApproval) {
                // Eine Freigabe setzt denselben Arbeitsgang fort.
                turn.started = turn.started ?? now
                break
            }
            // Der Verlauf kann bereits die nächste Frage enthalten, während die
            // Registry erst das Ende der vorherigen Frage meldet.
            let followUp = turn.waiting && turn.question != nil && turn.question?.id != turn.firstQuestionID
            if turn.waiting && !followUp { closeDialog(id) }
            let keepQuestion = !turn.waiting || followUp
            // Beim nachgeholten Beginn kann der Watcher die zugehörige
            // Antwort bereits geliefert haben. Ihre Zeit prüft deliver.
            turn = Turn(started: now, question: keepQuestion ? turn.question : nil,
                        reply: replayingStart ? turn.reply : nil)
        case .awaitingInput(.question):
            turn.waiting = true
            turn.firstQuestionID = turn.question?.id
        case .turnDone:
            if turn.question != nil { closeDialog(id) }
            turn.waiting = false
            turn.question = nil
            turn.complete = old == .working && turn.started != nil
            turn.backgroundWork = backgroundWork
        case .awaitingInput:
            if turn.question != nil { closeDialog(id) }
            turn.waiting = false
            turn.question = nil
        default:
            closeDialog(id)
            turns[id] = nil
            return
        }
        turns[id] = turn
        deliver(id, now: now)
    }

    func observe(_ event: CalloutObservation, in id: UUID, now: Date) {
        guard mode(id).automatic else { return }
        var turn = turns[id] ?? Turn()
        switch event {
        case .question(let question):
            // Auch bei einem übersprungenen busy-Signal ersetzt ein neuer
            // Aufruf nur die inzwischen erledigte Frage desselben Chats.
            if let old = turn.question, old.id != question.id { closeDialog(id) }
            if turn.waiting && turn.firstQuestionID == nil { turn.firstQuestionID = question.id }
            turn.question = question
            turn.reply = nil
        case .reply(let reply):
            turn.question = nil
            turn.reply = reply
        case .clear:
            turn.question = nil
            turn.reply = nil
        }
        if turn.question == nil, turns[id]?.question != nil {
            closeDialog(id)
        }
        turns[id] = turn
        deliver(id, now: now)
    }

    private func deliver(_ id: UUID, now: Date) {
        guard let turn = turns[id] else { return }
        if turn.waiting, let question = turn.question, let speaker = name(id) {
            waits[id]?.announced = true
            guard !dialogs.isOpen(id) else { return }
            if waits[id]?.shortOnly == true {
                waits[id]?.shortOnly = false
                // Eine bereits gestartete Kurzmeldung darf ausreden. Die Frage
                // selbst ist auch danach noch neu und wird genau einmal gelesen.
                center.cancelWait(chat: id, pendingOnly: true)
            }
            dialogs.open(question, chat: id, speaker: speaker, priority: supervisors(id).contains(id))
        } else if turn.complete, let reply = turn.reply, let start = turn.started,
                  reply.date >= start.addingTimeInterval(-1), let speaker = name(id) {
            turns[id] = nil
            let key = "chatCallouts.reply.\(id)"
            guard defaults.string(forKey: key) != reply.id else { return }
            defaults.set(reply.id, forKey: key)
            let owner = supervisors(id).contains(id)
            // Auch eine Blockade wartet nicht, bis ein Hintergrundbefehl endet.
            guard reply.question || (!turn.manual && (!turn.backgroundWork || owner || reply.important)),
                  mode(id).reads(reply, longTurn: now.timeIntervalSince(start) >= 120) else { return }
            center.enqueueAutomatic(chat: id, speaker: speaker, texts: reply.parts, question: reply.question,
                                    priorityReply: owner)
        }
    }
}
