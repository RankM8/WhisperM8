import Foundation
import Observation

/// Nur für Folgeseiten. Kein Zählen von Tasten, kein Vorlesen von Bildschirmtext.
enum CalloutPage: Equatable {
    case visible(Int), silent, unknown(answered: Int), unavailable

    static func detect(_ lines: [String]?, question: CalloutQuestion) -> Self {
        guard let lines else { return .unavailable }
        let rows = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let footer = rows.suffix(2).joined(separator: " ").lowercased()
        if footer.contains("enter to submit") || footer.contains("enter submit") || footer.contains("tab to amend") {
            return .silent
        }
        let markers = "☐☒☑"
        let header = rows.lastIndex(where: { row in row.contains { markers.contains($0) } })
        let dialog = Array(rows[(header ?? 0)...])
        let body = dialog.dropFirst()
        let options = body.indices.filter { ControllerScreenReading.isOptionLine(body[$0]) }
        // Der Fragetext darf selbst eine nummerierte Liste und Wörter einer
        // Freigabe enthalten. Zuerst die vollständige bekannte Frage suchen.
        // Die strengeren Sperren für Diktat und Enter bleiben davon unberührt.
        if let header, !options.isEmpty, footer.contains("navigate"), footer.contains("select") {
            let checks = rows[header].filter { markers.contains($0) }
            var matches = [Int]()
            for option in options {
                let prompt = body[..<option].joined(separator: " ")
                guard !prompt.isEmpty else { continue }
                let key = CalloutQuestion.promptKey(prompt)
                matches += question.promptKeys.indices.filter { question.promptKeys[$0] == key }
            }
            if matches.count == 1, let page = matches.first, checks.count == question.parts.count {
                // Tab allein kann eine unbeantwortete Seite überspringen.
                guard !checks.prefix(page).contains("☐") else { return .silent }
                return .visible(page)
            }
        }
        if dialog.contains(where: { row in
            let line = row.lowercased()
            return line.hasPrefix("review your answers") || line.contains("1. submit answers")
                || line.hasPrefix("ready to submit") || line.hasPrefix("submit your answers")
                || ControllerScreenReading.dialogQuestions.contains(where: { line.hasPrefix($0) })
        }) { return .silent }
        // Nur ein erkennbarer Fragedialog rechtfertigt einen Ersatzhinweis.
        if ControllerScreenReading.isQuestionDialog(dialog) {
            let checks = dialog.first?.filter { markers.contains($0) } ?? ""
            guard checks.count == question.parts.count else { return .unavailable }
            return .unknown(answered: checks.prefix { $0 != "☐" }.count)
        }
        if footer.contains("navigate") && footer.contains("select") { return .unavailable }
        return .silent
    }
}

struct CalloutDialogSource {
    var read: @MainActor (UUID, CalloutQuestion) -> CalloutPage
    var later: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    static let live = Self(read: { id, question in
        var page = CalloutPage.unavailable
        _ = AgentTerminalRegistry.shared.controller(for: id)?.controllerScreenSnapshot { lines in
            page = .detect(lines, question: question)
        }
        return page
    }, later: { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
    })
}

/// Ein offener Werkzeugaufruf je Chat. Die erste Frage kennt die App bereits
/// aus dem Aufruf. Das Ende einer Ansage blättert niemals weiter.
@MainActor @Observable
final class CalloutDialogs {
    struct Target: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    private final class Round {
        let question: CalloutQuestion
        let target: Target
        let priority: Bool
        var highest: Int
        var hinted = false
        var revision = 0

        init(question: CalloutQuestion, target: Target, priority: Bool, highest: Int) {
            self.question = question
            self.target = target
            self.priority = priority
            self.highest = highest
        }
    }

    private let source: CalloutDialogSource
    private let center: SpeechCalloutCenter
    private let defaults: UserDefaults
    @ObservationIgnored private var rounds: [UUID: Round] = [:]
    private(set) var targets: [Target] = []

    init(source: CalloutDialogSource, center: SpeechCalloutCenter, defaults: UserDefaults) {
        self.source = source
        self.center = center
        self.defaults = defaults
    }

    func open(_ question: CalloutQuestion, chat: UUID, speaker: String, priority: Bool) {
        guard rounds[chat]?.question.id != question.id, let first = question.parts.first else { return }
        close(chat)
        let key = "chatCallouts.question.\(chat)"
        let restored = defaults.string(forKey: key) == question.id
        // Ältere Versionen haben bereits alle Teile auf einmal angesagt.
        let highest = restored ? (defaults.object(forKey: "chatCallouts.page.\(chat)") as? Int ?? question.parts.count - 1) : 0
        let target = Target(id: chat, name: SpeechCalloutText.clipped(CalloutObservation.safe(speaker), to: 38))
        let round = Round(question: question, target: target, priority: priority, highest: max(0, highest))
        rounds[chat] = round
        targets.append(target)
        guard !restored else { return }
        defaults.set(0, forKey: "chatCallouts.page.\(chat)")
        defaults.set(question.id, forKey: key)
        speak(first, in: round)
    }

    private func speak(_ text: String, in round: Round) {
        center.enqueueAutomatic(chat: round.target.id, speaker: round.target.name, texts: [text],
                                question: true, dialog: true, priorityReply: round.priority)
    }

    func close(_ chat: UUID) {
        guard rounds.removeValue(forKey: chat) != nil else { return }
        targets.removeAll { $0.id == chat }
    }

    func isOpen(_ chat: UUID) -> Bool { rounds[chat] != nil }

    func input(_ chat: UUID, navigationOnly: Bool = false) {
        guard let round = rounds[chat], center.canAnnounce else { return }
        if navigationOnly && round.question.parts.count == 1 { return }
        round.revision &+= 1
        schedule(round, revision: round.revision, silence: center.silenceGeneration, retry: true)
    }

    // Schnelle Tastenfolgen zusammenfassen. Ein Nachversuch, falls die CLI
    // gerade neu zeichnet. Keine Ablesung im Leerlauf oder während Stumm.
    private func schedule(_ round: Round, revision: Int, silence: Int, retry: Bool) {
        source.later(retry ? 0.12 : 0.3) { [weak self, weak round] in
            guard let self, let round, round.revision == revision,
                  self.center.canAnnounce, silence == self.center.silenceGeneration else { return }
            let id = round.target.id
            let page = self.source.read(id, round.question)
            // Das Leeren des Terminalpuffers kann den Dialog beenden.
            guard self.rounds[id] === round, round.revision == revision,
                  self.center.canAnnounce, silence == self.center.silenceGeneration else { return }
            if case .visible(let index) = page, index > round.highest, round.question.parts.indices.contains(index) {
                round.highest = index
                round.hinted = false
                self.defaults.set(index, forKey: "chatCallouts.page.\(id)")
                self.center.cancelDialog(chat: id)
                self.speak(round.question.parts[index], in: round)
                return
            }
            if retry {
                self.schedule(round, revision: revision, silence: silence, retry: false)
                return
            }
            switch page {
            case .visible(let index) where index < round.highest:
                self.center.cancelDialog(chat: id)
            case .silent:
                self.center.cancelDialog(chat: id)
            case .unknown(let answered) where !round.hinted && answered > round.highest
                && answered < round.question.parts.count:
                round.hinted = true
                self.center.cancelDialog(chat: id)
                self.speak(String(localized: "Next question in chat."), in: round)
            default: break
            }
        }
    }
}
