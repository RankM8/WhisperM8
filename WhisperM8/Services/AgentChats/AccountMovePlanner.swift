import Foundation

/// Planung eines Konto-Umzugs (ein Chat oder eine Auswahl) — pur und ohne
/// I/O, damit der Vertrag „was wird bewegt, was nicht und warum" testbar ist.
/// Der Aufrufer sammelt die Fakten (laeuft die Session? liegt im Ziel schon
/// eine Datei?) und bekommt hier die Entscheidung.
///
/// Hintergrund: ein Umzug bewegt das Transcript zwischen den `projects/`-Roots
/// zweier Config-Dirs. Nur dort sucht `claude --resume` — der Ablageort
/// entscheidet also, unter welchem Konto ein Chat weiterlaeuft.
/// Siehe docs/plans/claude-account-routing.md, Slice 6.
enum AccountMovePlanner {
    /// Ein Umzugskandidat, angereichert um alles, was die Entscheidung
    /// braucht. `currentProfile`/`targetProfile`: `nil` = Haupt-Account.
    struct Candidate: Equatable, Identifiable {
        var sessionID: UUID
        var title: String
        var currentProfile: String?
        var provider: AgentProvider
        var kind: AgentSessionKind
        var isRunning: Bool
        /// Im Ziel-Root liegt bereits eine Datei mit dieser Session-ID (oder
        /// ein gleichnamiger Subagent-Ordner). Der Umzug wuerde abbrechen.
        var hasTargetConflict: Bool
        var externalWriter = false
        var backgroundWriter = false
        var scheduleUnavailable = false
        var sharingReason: String? = nil

        var id: UUID { sessionID }
    }

    enum SkipReason: String, Equatable {
        /// Laeuft gerade: der Prozess haelt seine Registry im alten Config-Dir
        /// und schreibt weiter in die alte JSONL.
        case running
        case externalWriter
        case backgroundWriter
        case scheduleUnavailable
        /// Background-Agent: Supervisor, `~/.claude/jobs/` und die
        /// Lifecycle-Aufrufe sind fest auf den Haupt-Account verdrahtet.
        case backgroundAgent
        /// Terminal / Agent View — kein Claude-Transcript, nichts zu bewegen.
        case notAChat
        case alreadyInTarget
        case targetConflict
        case sharedConversation
        case targetNotLoggedIn

        var label: String {
            switch self {
            case .scheduleUnavailable: return String(localized: "The schedule could not be read. Check it before moving chats.")
            case .backgroundWriter: return String(localized: "A background agent is using this chat.")
            case .externalWriter: return String(localized: "Another process or a scheduled task is using this chat.")
            case .running: return String(localized: "running right now")
            case .backgroundAgent: return String(localized: "background agent")
            case .notAChat: return String(localized: "not a Claude chat")
            case .alreadyInTarget: return String(localized: "already in this account")
            case .sharedConversation: return String(localized: "This conversation is shared by multiple chats or processes. It cannot be moved to another account.")
            case .targetConflict: return String(localized: "target already has a transcript with this ID")
            case .targetNotLoggedIn: return String(localized: "target account is not logged in")
            }
        }
    }

    struct Skip: Equatable {
        var candidate: Candidate
        var reason: SkipReason
        var label: String { reason == .sharedConversation ? candidate.sharingReason ?? reason.label : reason.label }
    }

    struct Plan: Equatable {
        var targetProfile: String?
        var movable: [Candidate]
        var skipped: [Skip]

        var isEmpty: Bool { movable.isEmpty }
        var targetLabel: String { targetProfile ?? ClaudeAccountProfiles.mainProfileName }

        /// Vor der Stoppentscheidung prüfen, auch wenn nur einer der Chats ausgewählt wurde.
        func protecting(_ shared: [UUID: String]) -> Plan {
            guard !shared.isEmpty else { return self }
            var result = self
            func blocked(_ candidate: Candidate) -> Skip {
                var chat = candidate
                chat.sharingReason = shared[chat.id]
                return Skip(candidate: chat, reason: .sharedConversation)
            }
            result.movable.removeAll { shared[$0.id] != nil }
            result.skipped = skipped.map { item in
                item.reason == .running && shared[item.candidate.id] != nil ? blocked(item.candidate) : item
            }
            result.skipped += movable.filter { shared[$0.id] != nil }.map(blocked)
            return result
        }

        /// Uebersprungene, nach Grund gruppiert — Reihenfolge stabil fuer die
        /// Anzeige im Bestaetigungsdialog.
        func skippedByReason() -> [(reason: SkipReason, candidates: [Candidate])] {
            let order: [SkipReason] = [
                .targetNotLoggedIn, .notAChat, .backgroundAgent,
                .sharedConversation, .scheduleUnavailable, .backgroundWriter, .externalWriter,
                .running, .alreadyInTarget, .targetConflict,
            ]
            return order.compactMap { reason in
                let matches = skipped.filter { $0.reason == reason }.map(\.candidate)
                return matches.isEmpty ? nil : (reason, matches)
            }
        }
    }

    /// - Parameter targetIsLoggedIn: `main` gilt immer als eingeloggt; fuer
    ///   Zusatzprofile prueft der Aufrufer `ClaudeAccountProfile.isLoggedIn`.
    ///   Ein Umzug in ein ausgeloggtes Konto ist technisch erfolgreich und
    ///   praktisch eine Sackgasse — deshalb hier eine harte Sperre.
    static func plan(
        candidates: [Candidate],
        targetProfile: String?,
        targetIsLoggedIn: Bool
    ) -> Plan {
        let normalizedTarget = normalize(targetProfile)
        guard targetIsLoggedIn else {
            return Plan(
                targetProfile: normalizedTarget,
                movable: [],
                skipped: candidates.map { Skip(candidate: $0, reason: .targetNotLoggedIn) }
            )
        }

        var movable: [Candidate] = []
        var skipped: [Skip] = []
        for candidate in candidates {
            if let reason = skipReason(for: candidate, target: normalizedTarget) {
                skipped.append(Skip(candidate: candidate, reason: reason))
            } else {
                movable.append(candidate)
            }
        }
        return Plan(targetProfile: normalizedTarget, movable: movable, skipped: skipped)
    }

    /// Reihenfolge der Pruefungen ist bewusst: der strukturelle Ausschluss
    /// (falscher Provider/Art) kommt vor dem zeitlichen (laeuft gerade), damit
    /// die Begruendung im Dialog die stabilere ist.
    private static func skipReason(for candidate: Candidate, target: String?) -> SkipReason? {
        guard candidate.provider == .claude else { return .notAChat }
        switch candidate.kind {
        case .backgroundChat:
            return .backgroundAgent
        case .terminal, .agentView, .subagentJob:
            return .notAChat
        case .chat:
            break
        }
        if normalize(candidate.currentProfile) == target { return .alreadyInTarget }
        if candidate.sharingReason != nil { return .sharedConversation }
        if candidate.scheduleUnavailable { return .scheduleUnavailable }
        if candidate.backgroundWriter { return .backgroundWriter }
        if candidate.externalWriter { return .externalWriter }
        if candidate.isRunning { return .running }
        if candidate.hasTargetConflict { return .targetConflict }
        return nil
    }

    /// „main" und `nil` sind derselbe Account — beide Schreibweisen kommen im
    /// Bestand vor (Menue liefert den Namen, der Stempel `nil`).
    static func normalize(_ profile: String?) -> String? {
        guard let profile, !profile.isEmpty, profile != ClaudeAccountProfiles.mainProfileName else {
            return nil
        }
        return profile
    }
}
