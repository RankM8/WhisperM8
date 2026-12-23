import AVFoundation
import NaturalLanguage
import Foundation
import Observation

// MARK: - Gesprochene Ansagen (`whisperm8 speak`, Plan docs/plans/whisperm8-plugin.md §6)

/// Antwort auf eine Ansage — geht 1:1 als `status` an CLI und Mod.
enum SpeechCalloutOutcome: Equatable {
    /// Angenommen; `position` 1 = wird als Nächstes gesprochen.
    case queued(position: Int)
    /// Eine noch wartende Ansage derselben Session wurde ersetzt (neuere gewinnt).
    case replaced(position: Int)
    /// Stumm-Schalter an: angenommen, aber nicht gesprochen.
    case muted
    /// Dieselbe Session hat eben erst gesprochen.
    case debounced(retryAfterSeconds: Int)
    /// Nach dem Säubern blieb kein Text.
    case empty

    var status: String {
        switch self {
        case .queued: return "queued"
        case .replaced: return "replaced"
        case .muted: return "muted"
        case .debounced: return "debounced"
        case .empty: return "empty"
        }
    }

    var json: [String: Any] {
        var result: [String: Any] = ["status": status]
        switch self {
        case .queued(let position), .replaced(let position): result["position"] = position
        case .debounced(let seconds): result["retryAfterSeconds"] = seconds
        case .muted, .empty: break
        }
        return result
    }
}

/// Pure Textregeln: was gesprochen wird und wer spricht.
enum SpeechCalloutText {
    /// Höchstlänge nach dem Säubern. Der Skill verlangt höchstens zwei Sätze;
    /// das hier ist die Bremse, falls ein Modell es nicht tut.
    static let maxCharacters = 280
    static let questionLimit = 600

    static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let prefix = text.prefix(limit - 1)
        if let space = prefix.lastIndex(of: " "), prefix[..<space].count >= limit / 2 {
            return String(prefix[..<space]) + "…"
        }
        return prefix + "…"
    }

    /// Markdown-Zeichen raus, Zeilenumbrüche zu Leerzeichen, auf
    /// `maxCharacters` gekürzt: am letzten Satzende, sonst am letzten Wort.
    static func clean(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.filter { !"`*#>|".unicodeScalars.contains($0) }
        let collapsed = String(String.UnicodeScalarView(stripped))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard collapsed.count > maxCharacters else { return collapsed }
        let head = String(collapsed.prefix(maxCharacters))
        if let end = head.lastIndex(where: { ".!?".contains($0) }),
           head.distance(from: head.startIndex, to: end) >= maxCharacters / 2 {
            return String(head[...end])
        }
        if let space = head.lastIndex(of: " ") {
            return String(head[..<space]) + " …"
        }
        return head + " …"
    }

    /// Gesprochener Name des Chats: der Teil vor dem ersten Doppelpunkt
    /// („Jarvis: Supervisor ListM8“ → „Jarvis“), höchstens drei Wörter.
    static func spokenName(fromTitle title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var name = trimmed
        if let colon = trimmed.firstIndex(of: ":") {
            let before = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            if before.count >= 3 { name = before }
        }
        let words = name.split(separator: " ").prefix(3).joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    static func utterance(speaker: String?, text: String) -> String {
        guard let speaker, !speaker.isEmpty else { return text }
        return "\(speaker): \(text)"
    }
}

// MARK: - Stimme

/// Die eigentliche Sprachausgabe. `stop()` bricht still ab und ruft
/// `onFinish` NICHT — den Zustand führt das `SpeechCalloutCenter`.
@MainActor
protocol SpeechCalloutEngine: AnyObject {
    var onFinish: (() -> Void)? { get set }
    func speak(_ text: String)
    func stop()
}

/// Nur Metadaten zwischenspeichern. Das Öffnen prüft die App bei jeder Nutzung.
actor CalloutVoiceCatalog {
    typealias Entry = (String, String, Int)
    static let shared = CalloutVoiceCatalog {
        AVSpeechSynthesisVoice.speechVoices().map { ($0.identifier, $0.language, $0.quality.rawValue) }
    }
    private let load: @Sendable () -> [Entry]
    private var cached: (date: Date, entries: [Entry])?

    init(load: @escaping @Sendable () -> [Entry]) { self.load = load }

    func voices(at now: Date = Date()) -> [Entry] {
        if let cached {
            let lifetime: TimeInterval = cached.entries.isEmpty ? 3 : 300
            if (0..<lifetime).contains(now.timeIntervalSince(cached.date)) { return cached.entries }
        }
        let entries = load()
        cached = (now, entries)
        return entries
    }

    private var retryPending = false

    // Einmalig nach einem Fehlschlag nachladen, ohne eine Schleife oder
    // eine zweite Ausgabe der bereits mit Standardstimme gelesenen Ansage.
    func refreshSoon() async {
        guard !retryPending, let failed = cached?.date else { return }
        retryPending = true
        defer { retryPending = false }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, cached?.date == failed else { return }
        cached = (Date(), load())
    }
}

/// Systemstimme (`AVSpeechSynthesizer`): lokal, kostenlos, sofort da.
@MainActor
final class SystemSpeechCalloutEngine: NSObject, SelectableCalloutVoice, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?
    var identifier: String?
    private let synthesizer = AVSpeechSynthesizer()
    private var playing: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        playing = utterance
        let selected = identifier
        Task { @MainActor [weak self] in
            guard let self, self.playing === utterance else { return }
            let voice = await Self.voice(identifier: selected, text: text)
            // Während der Katalog lädt, kann ein Diktat oder Stumm dazwischenkommen.
            guard self.playing === utterance else { return }
            if voice == nil {
                Logger.speechCallouts.info("callout_voice_fallback system_default")
                Task { await CalloutVoiceCatalog.shared.refreshSoon() }
            }
            Self.play(utterance, voice: voice) { self.synthesizer.speak($0) }
        }
    }

    static func play(_ utterance: AVSpeechUtterance, voice: AVSpeechSynthesisVoice?,
                     submit: (AVSpeechUtterance) -> Void) {
        // Ohne explizite Stimme entscheidet der Synthesizer selbst.
        if let voice { utterance.voice = voice }
        submit(utterance)
    }

    func stop() {
        playing = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Gewählte Stimme, sonst die beste installierte Stimme in der Sprache des
    /// Ansagetexts (LR-SH-017: eine deutsche Stimme las englische Ansagen
    /// schwer verständlich vor). Unklare Sprache → Systemsprache, Deutsch als
    /// letzter Rückfall.
    static func voice(identifier: String?, text: String = "") async -> AVSpeechSynthesisVoice? {
        if let identifier, let voice = loadVoice(identifier) { return voice }
        let candidates = await CalloutVoiceCatalog.shared.voices()
        var fallback = identifier?.isEmpty == false
        var loaded: AVSpeechSynthesisVoice?
        _ = bestVoiceIdentifier(language: languageCode(for: text), voices: candidates) { id in
            loaded = loadVoice(id)
            if loaded == nil { fallback = true }
            return loaded != nil
        }
        if fallback, let loaded {
            Logger.speechCallouts.info("callout_voice_fallback voice=\(loaded.identifier, privacy: .public)")
        }
        return loaded
    }

    // macOS kann Stimmen auflisten, die Drittprogramme nicht öffnen können.
    nonisolated static func loadVoice(_ id: String) -> AVSpeechSynthesisVoice? {
        guard !id.isEmpty, !id.contains(".eloquence."),
              let voice = AVSpeechSynthesisVoice(identifier: id), voice.identifier == id else { return nil }
        return voice
    }

    /// Sprache des Ansagetexts (zweibuchstabig), sonst die Systemsprache.
    static func languageCode(for text: String, preferred: [String] = Locale.preferredLanguages) -> String {
        let system = String((preferred.first ?? "de").prefix(2))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.6 else { return system }
        return String(language.rawValue.prefix(2))
    }

    /// Beste Stimme einer Sprache aus (Kennung, Sprache, Qualität); fällt auf
    /// Deutsch zurück, wenn für die Sprache keine installiert ist.
    static func bestVoiceIdentifier(language: String, voices: [(String, String, Int)],
                                    canLoad: (String) -> Bool = { _ in true }) -> String? {
        for prefix in language == "de" ? [language] : [language, "de"] {
            let matching = voices.filter { $0.1.hasPrefix(prefix) && !$0.0.contains(".eloquence.") }
            for voice in matching.sorted(by: { precedes(lhs: $1, rhs: $0) }) where canLoad(voice.0) {
                return voice.0
            }
        }
        return nil
    }

    /// Premium vor Erweitert vor Standard, keine Eloquence-Stimmen („Grandpa“,
    /// „Rocko“ … — auf frischen Macs die Mehrheit), de-DE vor AT/CH, Anna als
    /// Apples deutsche Standardstimme vorn, sonst stabil nach Kennung.
    static func rank(identifier: String, language: String, quality: Int) -> [Int] {
        [
            identifier.contains(".eloquence.") ? 0 : 1,
            quality,
            ["de-DE", "en-US"].contains(language) ? 1 : 0,
            identifier.hasSuffix(".Anna") ? 1 : 0,
        ]
    }

    /// `true`, wenn `lhs` schlechter ist als `rhs` (für `max`); bei Gleichstand
    /// gewinnt die alphabetisch erste Kennung.
    static func precedes(lhs: (String, String, Int), rhs: (String, String, Int)) -> Bool {
        let l = rank(identifier: lhs.0, language: lhs.1, quality: lhs.2)
        let r = rank(identifier: rhs.0, language: rhs.1, quality: rhs.2)
        if l != r { return l.lexicographicallyPrecedes(r) }
        return lhs.0 > rhs.0
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let playing = self.playing, ObjectIdentifier(playing) == finished else { return }
            self.playing = nil
            self.onFinish?()
        }
    }
}

// MARK: - Warteschlange

/// Eine Warteschlange für alle Sessions: nie zwei Ansagen gleichzeitig, nie
/// während einer Diktat-Aufnahme (das Mikrofon nähme sie auf), höchstens eine
/// Ansage je Session in `debounceInterval`, Stumm-Schalter.
@MainActor
@Observable
final class SpeechCalloutCenter {
    struct Item: Equatable {
        let sessionID: UUID?
        let utterance: String
        var automatic = false
        var question = false
        var expires: Date?
        var boardOwner: UUID?
        var dialog = false
        var priorityReply = false
        var speaker: String?
        var isSummary = false
        var coveredBySummary = false
        var isResult: Bool { automatic && !question }
        var ordinaryResult: Bool { isResult && !priorityReply }
        var rank: Int {
            if question { return priorityReply ? 0 : 1 }
            return priorityReply ? 2 : 3
        }
    }

    struct Dependencies {
        var isEnabled: () -> Bool
        var loadMuted: () -> Bool
        var storeMuted: (Bool) -> Void
        /// `true`, solange die Ansage warten muss (Aufnahme läuft).
        var isBlocked: @MainActor () -> Bool
        var now: () -> Date
        /// Erneuter Versuch nach einer Sperre.
        var schedule: (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Void
        /// Ruhe-Stufe der Sidebar („Ton aus"/„Alles aus") — wirkt wie Stumm,
        /// ohne den eigenen Stumm-Schalter der Menüleiste umzulegen.
        var isSilenced: () -> Bool = { false }

        static let live = Dependencies(
            isEnabled: { AppPreferences.shared.isSpeechCalloutsEnabled },
            loadMuted: { AppPreferences.shared.isSpeechCalloutsMuted },
            storeMuted: { AppPreferences.shared.isSpeechCalloutsMuted = $0 },
            // Beim Gerätewechsel kann der Start länger als die Schonfrist dauern.
            isBlocked: { AppState.shared.isStartingRecording || AppState.shared.isRecording || AppState.shared.isTranscribing },
            now: Date.init,
            schedule: { delay, action in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { action() } }
            },
            isSilenced: { AppPreferences.shared.agentAlertLevel.silencesSound }
        )
    }

    static let shared = SpeechCalloutCenter(engine: SaySpeechCalloutEngine(), dependencies: .live)
    private var shuttingDown = false

    func shutdown() {
        shuttingDown = true
        discardAll()
    }

    static let debounceInterval: TimeInterval = 20
    static let maxPending = 4
    /// Nach einem Aufnahme-Start: so lange nichts sprechen, auch wenn
    /// `isRecording` noch nicht gesetzt ist (Engine-Start ~0,4 s).
    static let recordingGrace: TimeInterval = 1.5
    static let retryInterval: TimeInterval = 0.5

    private(set) var isMuted: Bool
    private(set) var current: Item?
    private(set) var pending: [Item] = []

    @ObservationIgnored private let engine: SpeechCalloutEngine
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var lastAccepted: [UUID?: Date] = [:]
    @ObservationIgnored private var heldUntil: Date?
    @ObservationIgnored private var retryScheduled = false
    @ObservationIgnored private var playback = 0
    static let resultLifetime: TimeInterval = 30

    init(engine: SpeechCalloutEngine, dependencies: Dependencies) {
        self.engine = engine
        self.dependencies = dependencies
        self.isMuted = dependencies.loadMuted()
        engine.onFinish = { [weak self] in self?.didFinish() }
    }

    var isEnabled: Bool { !shuttingDown && dependencies.isEnabled() }

    /// Nimmt eine Ansage an oder lehnt sie begründet ab. `speaker` stellt die
    /// App voran („Jarvis: …“), nie das Modell.
    func enqueue(sessionID: UUID?, speaker: String?, text: String, modelUpdate: Bool = false) -> SpeechCalloutOutcome {
        guard !SpeechCalloutText.clean(text).isEmpty else { return .empty }
        let cleaned = SpeechCalloutText.clean(CalloutObservation.safe(text))
        guard !isMuted, !dependencies.isSilenced() else {
            Logger.speechCallouts.info("callout_muted chars=\(cleaned.count, privacy: .public)")
            return .muted
        }
        let item = Item(sessionID: sessionID, utterance: SpeechCalloutText.utterance(speaker: speaker, text: cleaned))
        let now = dependencies.now()

        // Wartet von dieser Session noch eine Ansage, gewinnt die neuere.
        if let index = pending.firstIndex(where: { !$0.automatic && $0.sessionID == sessionID }) {
            pending[index] = item
            lastAccepted[sessionID] = now
            Logger.speechCallouts.info("callout_replaced chars=\(cleaned.count, privacy: .public)")
            return .replaced(position: index + 1 + (current == nil ? 0 : 1))
        }
        // Ein anderer Stand kann bereits das Endergebnis sein. Nur echte
        // Wiederholungen und die bisherigen Zurufe unterliegen der Zeitbremse.
        if !modelUpdate || current == item,
           let last = lastAccepted[sessionID], now.timeIntervalSince(last) < Self.debounceInterval {
            let wait = Int((Self.debounceInterval - now.timeIntervalSince(last)).rounded(.up))
            Logger.speechCallouts.info("callout_debounced retry_after=\(wait, privacy: .public)")
            return .debounced(retryAfterSeconds: wait)
        }

        lastAccepted[sessionID] = now
        pending.append(item)
        if pending.filter({ !$0.automatic }).count > Self.maxPending,
           let oldest = pending.firstIndex(where: { !$0.automatic }) { pending.remove(at: oldest) }
        let position = pending.count + (current == nil ? 0 : 1)
        Logger.speechCallouts.info("callout_queued chars=\(cleaned.count, privacy: .public) position=\(position, privacy: .public)")
        pump()
        return .queued(position: position)
    }

    // Identität und Gültigkeit prüft ChatCallouts. Verschiedene Fragen dürfen
    // weder einander ersetzen noch an der Zeitbremse manueller Ansagen scheitern.
    func enqueueAutomatic(chat: UUID, speaker: String, texts: [String], question: Bool,
                          dialog: Bool = false, priorityReply: Bool = false) {
        guard isEnabled, !isMuted, !dependencies.isSilenced(), !texts.isEmpty else { return }
        let name = SpeechCalloutText.clipped(CalloutObservation.safe(speaker), to: 38)
        let expires = question || priorityReply ? nil : dependencies.now().addingTimeInterval(Self.resultLifetime)
        let items = texts.suffix(question ? texts.count : 1).map { text in
            let body = SpeechCalloutText.clipped(text, to: question ? SpeechCalloutText.questionLimit : SpeechCalloutText.maxCharacters)
            return Item(sessionID: chat, utterance: SpeechCalloutText.utterance(speaker: name, text: body),
                        automatic: true, question: question, expires: expires, dialog: dialog,
                        priorityReply: priorityReply, speaker: name)
        }
        // Eine neue freie Frage ersetzt die ältere freie Runde. Die Teile
        // eines offenen Dialogs gehören dagegen bis zur Antwort zusammen.
        pending.removeAll { item in
            guard item.sessionID == chat, item.automatic, !item.dialog else { return false }
            return item.isResult || (question && !dialog && item.question)
        }
        if !question && !priorityReply { makeRoomForResult() }
        insert(items)
    }

    private func makeRoomForResult() {
        if pending.filter(\.ordinaryResult).count >= Self.maxPending,
           let oldest = pending.firstIndex(where: \.ordinaryResult) { pending.remove(at: oldest) }
    }

    @ObservationIgnored private(set) var silenceGeneration = 0
    var canAnnounce: Bool { isEnabled && !isMuted && !dependencies.isSilenced() }

    // Etwas Zeit für das strukturierte Fragetool und die genaue Warteart lassen.
    func afterWaitDetail(_ action: @escaping @MainActor () -> Void) {
        guard isEnabled, !isMuted, !dependencies.isSilenced() else { return }
        let generation = silenceGeneration
        dependencies.schedule(1.5) { [weak self] in
            guard let self, generation == self.silenceGeneration else { return }
            action()
        }
    }

    func enqueueWait(chat: UUID, owner: UUID, name: String) {
        guard isEnabled, !isMuted, !dependencies.isSilenced() else { return }
        let speaker = SpeechCalloutText.clipped(CalloutObservation.safe(name), to: 38)
        insert([Item(sessionID: chat, utterance: "\(speaker) wartet auf dich.",
                     automatic: true, question: true, boardOwner: owner, dialog: true,
                     priorityReply: chat == owner, speaker: speaker)])
    }

    private func insert(_ items: [Item], resuming: Bool = false) {
        guard let first = items.first else { return }
        let index = pending.firstIndex { resuming ? $0.rank >= first.rank : $0.rank > first.rank }
        pending.insert(contentsOf: items, at: index ?? pending.endIndex)
        pump()
    }

    func cancelWait(chat: UUID, pendingOnly: Bool = false) {
        remove(pendingOnly: pendingOnly) { $0.sessionID == chat && $0.boardOwner != nil }
    }

    func cancelDialog(chat: UUID) {
        remove { $0.sessionID == chat && $0.dialog }
    }

    func cancel(chat: UUID, includingBoard: Bool = true) {
        remove { $0.sessionID == chat || (includingBoard && $0.boardOwner == chat) }
    }

    private func remove(pendingOnly: Bool = false, _ matches: (Item) -> Bool) {
        if let precedingDialog, matches(precedingDialog) { self.precedingDialog = nil }
        pending.removeAll(where: matches)
        if !pendingOnly, let item = current, matches(item) {
            engine.stop()
            current = nil
            pump()
        }
    }

    func forget(chat: UUID) {
        lastAccepted[chat] = nil
        pending.removeAll { $0.sessionID == chat || $0.boardOwner == chat }
        cancelDialog(chat: chat)
    }

    func skipCurrent() {
        guard current != nil else { return }
        engine.stop()
        didFinish()
    }

    /// Stumm schalten bricht die laufende Ansage ab und verwirft die wartenden.
    func setMuted(_ muted: Bool) {
        isMuted = muted
        dependencies.storeMuted(muted)
        ChatCallouts.signalSoundChange()
        guard muted else { return }
        discardAll()
    }

    /// Vom Sidebar-Schalter, sobald er Ton stumm schaltet: wie Stumm schalten,
    /// nur ohne den gespeicherten Stumm-Zustand anzufassen.
    func discardAll() {
        silenceGeneration &+= 1
        announcedCrowd = false
        precedingDialog = nil
        pending.removeAll()
        if current != nil {
            engine.stop()
            current = nil
        }
    }

    /// Vom Aufnahme-Start: laufende Ansage sofort abbrechen und danach von
    /// vorn sprechen, bis zum Ende der Aufnahme nichts Neues.
    func holdForRecording() {
        heldUntil = dependencies.now().addingTimeInterval(Self.recordingGrace)
        if let interrupted = current {
            engine.stop()
            current = nil
            let superseded = interrupted.isResult && pending.contains { $0.sessionID == interrupted.sessionID && $0.isResult }
            if interrupted.isSummary {
                announcedCrowd = false
                for index in pending.indices { pending[index].coveredBySummary = false }
            } else if !superseded {
                if interrupted.ordinaryResult { makeRoomForResult() }
                insert([interrupted], resuming: true)
            }
            Logger.speechCallouts.info("callout_interrupted_by_recording")
        }
        scheduleRetry()
    }

    // MARK: Ablauf

    var isBlocked: Bool {
        if dependencies.isBlocked() { return true }
        if let heldUntil, dependencies.now() < heldUntil { return true }
        return false
    }

    @ObservationIgnored private var announcedCrowd = false
    // Ein eben vorgelesener Dialog kann noch offen sein. Bis zur nächsten
    // Sprechpause zählt er mit, auch wenn kein zweiter Teil mehr ansteht.
    @ObservationIgnored private var precedingDialog: Item?

    /// Erst unmittelbar vor der Wiedergabe zählen. So fehlen inzwischen
    /// beantwortete Fragen in der Übersicht und jeder Chat zählt nur einmal.
    private func nextItem() -> Item {
        guard !announcedCrowd, pending.count >= 3 else {
            precedingDialog = nil
            return pending.removeFirst()
        }
        var seen = Set<UUID>()
        var names = [String]()
        if let previous = precedingDialog, let id = previous.sessionID, let speaker = previous.speaker {
            seen.insert(id)
            names.append(speaker)
        }
        for item in pending where item.question {
            guard let id = item.sessionID, let speaker = item.speaker, seen.insert(id).inserted else { continue }
            names.append(speaker)
        }
        if names.count > 3, let owner = pending.firstIndex(where: { $0.priorityReply }) {
            // Die laufende Runde erst nach Jarvis zusammenfassen.
            return pending.remove(at: owner)
        }
        guard names.count > 3 else {
            precedingDialog = nil
            return pending.removeFirst()
        }
        announcedCrowd = true
        // Bis zum Ende der Übersicht bleiben Hinweise widerrufbar. Nach
        // einer Diktatpause zählen wir die verbliebenen Chats neu.
        for index in pending.indices where pending[index].boardOwner != nil {
            pending[index].coveredBySummary = true
        }
        let list = SpeechCalloutText.clipped(names.joined(separator: ", "), to: 540)
        let summary = String(localized: "\(names.count) chats are waiting for you: \(list).")
        return Item(sessionID: nil, utterance: summary, automatic: true, question: true, isSummary: true)
    }

    private func pump() {
        guard current == nil else { return }
        if !pending.contains(where: \.question) {
            announcedCrowd = false
            precedingDialog = nil
        }
        guard !pending.isEmpty else { return }
        guard isEnabled, !isMuted, !dependencies.isSilenced() else { discardAll(); return }
        guard !isBlocked else {
            scheduleRetry()
            return
        }
        let now = dependencies.now()
        pending.removeAll { item in item.expires.map { $0 <= now } ?? false }
        guard !pending.isEmpty else { return }
        let next = nextItem()
        current = next
        playback &+= 1
        let token = playback
        // Ein fehlendes didFinish darf die anderen Chats nicht dauerhaft blockieren.
        let timeout = min(105, 15 + Double(next.utterance.count) / 7)
        dependencies.schedule(timeout) { [weak self] in
            guard let self, self.playback == token, self.current != nil else { return }
            self.engine.stop()
            self.didFinish()
        }
        engine.speak(next.utterance)
    }

    private func didFinish() {
        if current?.isSummary == true {
            pending.removeAll(where: \.coveredBySummary)
            precedingDialog = nil
        }
        if let current, current.dialog, !current.priorityReply, pending.contains(where: \.question) {
            precedingDialog = current
        }
        current = nil
        pump()
    }

    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        dependencies.schedule(Self.retryInterval) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            self.pump()
        }
    }
}
