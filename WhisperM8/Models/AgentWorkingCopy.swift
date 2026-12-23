import Foundation

/// Zuletzt beobachteter Arbeitsort. Die Projektbindung ist kein Beleg
/// für den Git-Ort, gerade beim Start oberhalb mehrerer Repos.
struct AgentWorkingCopy: Codable, Equatable, Hashable {
    enum Source: String, Codable { case shell, write, shared }

    enum Kind: String, Codable {
        case folder // cwd bekannt, Git-Ort nicht bestätigt
        case mainFolder
        case repository // eigene Git-Wurzel unterhalb des Projektordners
        case worktree
        case otherFolder
    }

    var kind: Kind
    /// Git-Wurzel, ohne Git der Projektordner oder der fremde Ordner.
    /// Unterordner desselben Orts lösen keine Schreibvorgänge aus.
    var path: String
    /// Name des Git-Kindprojekts, der Arbeitskopie oder des fremden Ordners.
    var name: String?
    /// `nil`, wenn unbekannt (kein Git, losgelöster HEAD).
    var branch: String?
    /// Standard-Branch des Repos (`origin/HEAD`), `nil` wenn unbekannt. Nur
    /// noch Auskunft für `chats show --json`: Die Marke urteilt seit WM8-73
    /// nicht mehr über den Branch.
    var defaultBranch: String? = nil
    /// HEAD zeigt auf einen Commit statt auf einen Branch (WM8-73).
    var detachedHead: Bool? = nil
    /// Altbestand: Der Branch stammte nicht aus dem gespeicherten Pfad.
    /// Solche Einträge dürfen weder Branches liefern noch empfangen.
    var branchFromNestedRepo: Bool? = nil

    /// Fehlend im Altbestand. Allein der alte Wert „Hauptordner“ belegt kein Git.
    var source: Source? = nil

    var hasConfirmedHead: Bool {
        kind != .folder && branchFromNestedRepo != true && (branch != nil || detachedHead == true)
    }

    /// Der Pfad für Anzeige und Terminal: nur druckbare Zeichen (WM8-73).
    /// Vergleiche nutzen `path`.
    var displayPath: String {
        let printable = path.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        }
        return String(String(String.UnicodeScalarView(printable)).prefix(1024))
    }

    /// Steht der Ort auf dem Standard-Branch? Ohne bekannten Standard
    /// gelten `main` und `master` als Standard. Ohne Branch: ja (nichts
    /// Auffälliges zu zeigen).
    var isOnDefaultBranch: Bool {
        guard let branch else { return true }
        if let defaultBranch { return branch == defaultBranch }
        return branch == "main" || branch == "master"
    }

    /// Nennt der Name der Arbeitskopie den Branch schon (oder umgekehrt)?
    /// Dann zeigt die Marke beides nur einmal.
    var nameRepeatsBranch: Bool {
        guard let name, let branch else { return false }
        let flat = branch.replacingOccurrences(of: "/", with: "-")
        return name == branch || name == flat || name.contains(flat) || (name.count >= 4 && flat.hasSuffix(name))
    }
}

extension AgentChatSession {
    /// Ohne erneuten Zugriff auf Git: Alte Hauptordner wurden auch ohne
    /// Repository geraten. Vermischte Pfade sind nicht rekonstruierbar.
    var reportedWorkingCopy: AgentWorkingCopy? {
        guard let copy = workingCopy, copy.branchFromNestedRepo != true,
              copy.kind != .mainFolder || copy.source != nil else { return nil }
        return copy
    }

    var displayedWorkingCopy: AgentWorkingCopy? {
        guard let copy = reportedWorkingCopy, copy.hasConfirmedHead else { return nil }
        return copy
    }
}

enum AgentWorkingCopyClassifier {
    static func classify(cwd: String, projectPath: String, git: GitLocation?,
                         source: AgentWorkingCopy.Source = .shell,
                         projectGit: () -> GitLocation? = { nil }) -> AgentWorkingCopy {
        let cwd = normalized(cwd)
        let project = normalized(projectPath)
        let prefix = project == "/" ? "/" : project + "/"
        let insideProject = cwd == project || cwd.hasPrefix(prefix)
        guard let git, git.branch != nil || git.isDetached, let checkout = git.checkout else {
            if insideProject {
                return AgentWorkingCopy(kind: .folder, path: project, name: nil, branch: nil, source: source)
            }
            return AgentWorkingCopy(kind: .otherFolder, path: cwd,
                                    name: displayName((cwd as NSString).lastPathComponent), branch: nil, source: source)
        }

        // Pfad und HEAD kommen immer aus demselben Checkout. Die Regel für
        // Gruppennamen in der Seitenleiste ist hierfür unerheblich.
        let root = normalized(git.root)
        let kind: AgentWorkingCopy.Kind
        let common = normalized(git.commonDir ?? git.gitDir)
        // Am eigenen Stamm oder bei einem direkten Verweis auf dessen .git
        // ist kein zweiter Lookup nötig. Sonst kann auch das Projekt selbst
        // eine Arbeitskopie sein. Nur gemeinsame Verwaltung belegt Verwandtschaft.
        let atProject = root == project || (insideProject && project.hasPrefix(root + "/"))
            || common == project + "/.git"
        if checkout == .linked {
            if atProject {
                kind = .worktree
            } else if let origin = projectGit() {
                kind = origin.checkout != nil && normalized(origin.commonDir ?? origin.gitDir) == common
                    ? .worktree : .otherFolder
            } else {
                kind = insideProject ? .worktree : .otherFolder
            }
        } else if root != project && root.hasPrefix(prefix) {
            kind = .repository
        } else if atProject || insideProject {
            kind = .mainFolder
        } else if let origin = projectGit(), origin.checkout != nil,
                  normalized(origin.commonDir ?? origin.gitDir) == common {
            kind = .mainFolder
        } else {
            kind = .otherFolder
        }
        return AgentWorkingCopy(kind: kind, path: root,
                                name: kind == .mainFolder ? nil : displayName((root as NSString).lastPathComponent),
                                branch: git.branch.flatMap(displayName),
                                defaultBranch: git.defaultBranch.flatMap(displayName),
                                detachedHead: git.isDetached ? true : nil, source: source)
    }

    /// Branch- und Ordnernamen kommen aus fremden Dateien und landen im
    /// Workspace, im Kachelkopf und per CLI im Terminal: nur druckbare
    /// Zeichen, höchstens 255. Leer → `nil`.
    static func displayName(_ raw: String) -> String? {
        let printable = raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        }
        let text = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(255))
    }

    /// Ohne abschließenden Schrägstrich, `/private/tmp` wie `/tmp`.
    static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        for prefix in ["/private/tmp/", "/private/var/"] where path.hasPrefix(prefix) {
            path.removeFirst("/private".count)
        }
        return path
    }
}
