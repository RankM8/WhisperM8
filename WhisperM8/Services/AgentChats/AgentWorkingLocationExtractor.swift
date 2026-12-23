import Foundation

/// Belege aus dem bereits gelesenen Verlaufsende. Kein eigener Datei-Read.
struct AgentWorkingLocation: Equatable {
    var cwd: String
    var branch: String?
    var source: AgentWorkingCopy.Source = .shell
}

enum AgentWorkingLocationExtractor {
    private static func isAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0)
    }

    /// Rückwärts: Erst das Ergebnis, dann der zugehörige Aufruf. Bei parallelen
    /// Aufrufen zählt die Reihenfolge der Ergebnisse, nicht die der Aufrufe.
    static func location(in tail: String, provider: AgentProvider,
                         resolveWrite: (String) -> String = { $0 }) -> AgentWorkingLocation? {
        guard provider != .antigravity else { return nil }
        var shell: AgentWorkingLocation?
        var results: [String: Int] = [:]
        var latest: (order: Int, directory: String)?
        let lines = tail.split(omittingEmptySubsequences: true) { $0.isNewline }
        for line in lines.reversed() {
            let needsCWD = shell == nil && line.contains("\"cwd\"")
            let needsTool = provider == .claude && (line.contains("\"tool_result\"") ||
                (!results.isEmpty && line.contains("\"tool_use\"")))
            guard needsCWD || needsTool, let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = object["type"] as? String
            if provider == .codex {
                guard type == "turn_context" || type == "session_meta",
                      let payload = object["payload"] as? [String: Any],
                      let cwd = payload["cwd"] as? String, isAbsolute(cwd) else { continue }
                let git = payload["git"] as? [String: Any]
                return AgentWorkingLocation(cwd: cwd, branch: git?["branch"] as? String)
            }
            guard object["isSidechain"] as? Bool != true else { continue }
            if shell == nil, let cwd = object["cwd"] as? String, isAbsolute(cwd) {
                shell = AgentWorkingLocation(cwd: cwd, branch: object["gitBranch"] as? String)
            }
            guard needsTool, let message = object["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { continue }
            for block in blocks.reversed() {
                if type == "user", block["type"] as? String == "tool_result",
                   let id = block["tool_use_id"] as? String, !id.isEmpty, results[id] == nil,
                   block["error"] == nil, block["is_error"] == nil || block["is_error"] as? Bool == false {
                    results[id] = results.count
                } else if type == "assistant", block["type"] as? String == "tool_use",
                          let id = block["id"] as? String, let order = results[id], order < (latest?.order ?? Int.max),
                          let directory = writeDirectory(block, resolve: resolveWrite) {
                    if order == 0 { return AgentWorkingLocation(cwd: directory, branch: nil, source: .write) }
                    latest = (order, directory)
                }
            }
        }
        if let latest { return AgentWorkingLocation(cwd: latest.directory, branch: nil, source: .write) }
        return shell
    }

    private static func writeDirectory(_ block: [String: Any], resolve: (String) -> String) -> String? {
        let key: String
        switch block["name"] as? String {
        case "Edit", "Write": key = "file_path"
        case "NotebookEdit": key = "notebook_path"
        default: return nil
        }
        guard let input = block["input"] as? [String: Any], let path = input[key] as? String,
              isAbsolute(path), !path.hasSuffix("/"), !temporary(path) else { return nil }
        // Auch ein Symlink kann in den Scratch-Ordner zeigen.
        let target = resolve(path)
        guard !temporary(target) else { return nil }
        return (target as NSString).deletingLastPathComponent
    }

    private static func temporary(_ path: String) -> Bool {
        let path = AgentWorkingCopyClassifier.normalized(path).lowercased()
        return path.hasPrefix("/var/folders/") || path.contains("/tmp/") || path.contains("/.tmp/")
            || path.contains("/temp/") || path.contains("/scratchpad/") || path.contains("/.scratch/")
            || path.contains("/scratch/")
    }
}

/// Repo-Wurzel, Git-Verzeichnis und Branch eines Ordners.
struct GitLocation: Equatable {
    enum Checkout { case main, linked }

    /// Ordner, in dem `.git` liegt.
    var root: String
    /// Das echte Git-Verzeichnis (bei Arbeitskopien das Ziel von `gitdir:`).
    var gitDir: String
    /// `nil` bei losgelöstem HEAD.
    var branch: String?
    /// Standard-Branch des Repos (`origin/HEAD`), `nil` wenn unbekannt.
    var defaultBranch: String? = nil
    /// HEAD zeigt auf einen Commit, nicht auf einen Branch.
    var isDetached = false
    /// `commondir` wird für origin/HEAD ohnehin gelesen.
    var commonDir: String? = nil

    /// Eine .git-Datei allein reicht nicht (Submodule, ausgelagerte Git-Verzeichnisse).
    /// Widersprechen sich Verwaltungspfad und commondir, bleibt der Ort offen.
    var checkout: Checkout? {
        let parent = (gitDir as NSString).deletingLastPathComponent
        let worktreeAdmin = gitDir != root + "/.git" && (parent as NSString).lastPathComponent == "worktrees"
        guard let commonDir else { return worktreeAdmin ? nil : .main }
        return worktreeAdmin && (parent as NSString).deletingLastPathComponent == commonDir ? .linked : nil
    }
}

/// Liest `.git/HEAD`, ohne `git`-Subprozess. Folgt bei Arbeitskopien der
/// `gitdir:`-Datei. Wenige `stat` und ein, zwei kleine Lesezugriffe.
enum GitHeadReader {
    static func location(at directory: String, fileManager: FileManager = .default) -> GitLocation? {
        // Gelöschter Ordner (Arbeitskopie entfernt): nicht nach oben bis zum
        // Repo des Hauptordners laufen, sonst stünde dessen Branch da.
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        var url = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        for _ in 0..<40 {
            let dotGit = url.appendingPathComponent(".git")
            var dotGitIsDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &dotGitIsDirectory) {
                let gitDir: URL
                if dotGitIsDirectory.boolValue {
                    gitDir = dotGit
                } else {
                    guard let text = readSmallFile(dotGit),
                          let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
                    let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    gitDir = (path.hasPrefix("/") ? URL(fileURLWithPath: path)
                        : url.appendingPathComponent(path)).standardizedFileURL
                }
                let head = readSmallFile(gitDir.appendingPathComponent("HEAD"))
                let common = commonDirectory(gitDir: gitDir)
                return GitLocation(root: url.path, gitDir: gitDir.path, branch: head.flatMap(branch(fromHead:)),
                                   defaultBranch: originHead(in: common ?? gitDir),
                                   isDetached: head.map(isDetached(head:)) ?? false, commonDir: common?.path)
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
        return nil
    }

    /// Standard-Branch aus `refs/remotes/origin/HEAD` im gemeinsamen
    /// Git-Verzeichnis (bei Arbeitskopien über `commondir`). Ein kleiner
    /// Lesezugriff; fehlt die Datei, `nil`.
    static func defaultBranch(gitDir: URL) -> String? {
        originHead(in: commonDirectory(gitDir: gitDir) ?? gitDir)
    }

    private static func commonDirectory(gitDir: URL) -> URL? {
        guard let text = readSmallFile(gitDir.appendingPathComponent("commondir")) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : gitDir.appendingPathComponent(path))
            .standardizedFileURL
    }

    private static func originHead(in common: URL) -> String? {
        guard let text = readSmallFile(common.appendingPathComponent("refs/remotes/origin/HEAD")) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/remotes/origin/"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let branch = String(trimmed.dropFirst(prefix.count))
        return branch.isEmpty ? nil : branch
    }

    /// Was in `.git` steht, bestimmt das Repo, und das kann fremd sein
    /// (geklont, entpackt). Gelesen werden deshalb nur reguläre Dateien bis
    /// `maxBytes` — eine riesige Datei oder eine Pipe an dieser Stelle darf
    /// den Poll weder aufblähen noch hängen lassen (Vic, WM8-60).
    static func readSmallFile(_ url: URL, maxBytes: Int = 4096) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Pur: `ref: refs/heads/<branch>` → Branch; losgelöster HEAD → `nil`.
    /// HEAD mit Commit-Hash statt `ref:` (losgelöst, etwa mitten im Rebase).
    static func isDetached(head: String) -> Bool {
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 40 && trimmed.allSatisfy(\.isHexDigit)
    }

    static func branch(fromHead head: String) -> String? {
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let branch = String(trimmed.dropFirst(prefix.count))
        return branch.isEmpty ? nil : branch
    }
}
