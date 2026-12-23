import Foundation
import XCTest
@testable import WhisperM8

/// WM8-60: je Chat anzeigen, ob er im Hauptordner oder in einer Arbeitskopie
/// arbeitet und auf welchem Branch.
final class AgentWorkingCopyTests: XCTestCase {
    private let project = "/Users/demo/repos/whisperm8"

    // MARK: - Einordnung

    func testMainFolderAndItsSubfolders() {
        var copies = Set<AgentWorkingCopy>()
        for cwd in [project, project + "/", project + "/WhisperM8/Views"] {
            let git = GitLocation(root: project, gitDir: project + "/.git", branch: "main")
            let copy = AgentWorkingCopyClassifier.classify(cwd: cwd, projectPath: project, git: git)
            XCTAssertEqual(copy.kind, .mainFolder, cwd)
            XCTAssertNil(copy.name)
            XCTAssertEqual(copy.branch, "main")
            copies.insert(copy)
        }
        // Ein Sprung in einen Unterordner ändert den Ort nicht (kein Schreiben).
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(copies.first?.path, project)
    }

    func testClaudeWorktreeAndItsSubfolders() {
        let base = project + "/.claude/worktrees/bindung-fremdes-transcript"
        for cwd in [base, base + "/Tests/WhisperM8Tests"] {
            let git = GitLocation(root: base, gitDir: project + "/.git/worktrees/w", branch: "feat/x",
                                  commonDir: project + "/.git")
            let copy = AgentWorkingCopyClassifier.classify(cwd: cwd, projectPath: project, git: git)
            XCTAssertEqual(copy.kind, .worktree, cwd)
            XCTAssertEqual(copy.name, "bindung-fremdes-transcript")
            XCTAssertEqual(copy.path, base)
            XCTAssertEqual(copy.branch, "feat/x")
        }
    }

    func testOtherFolder() {
        let copy = AgentWorkingCopyClassifier.classify(cwd: "/tmp/skizze", projectPath: project, git: nil)
        XCTAssertEqual(copy.kind, .otherFolder)
        XCTAssertEqual(copy.name, "skizze")
        // Ein Nachbarordner mit gleichem Präfix ist kein Unterordner.
        XCTAssertEqual(AgentWorkingCopyClassifier.classify(
            cwd: project + "-feature", projectPath: project, git: nil).kind, .otherFolder)
        // Die Arbeitskopie eines FREMDEN Projekts ist nicht die eigene.
        XCTAssertEqual(AgentWorkingCopyClassifier.classify(
            cwd: "/Users/demo/repos/andere/.claude/worktrees/x", projectPath: project, git: nil).kind, .otherFolder)
    }

    func testSiblingWorktreeOfTheSameRepoIsAWorktree() {
        // ListM8-Dev-Slot: Ordner neben dem Projekt, .git zeigt auf <Projekt>/.git/worktrees/<n>.
        let git = GitLocation(root: "/Users/demo/repos/whisperm8-abc190",
                              gitDir: project + "/.git/worktrees/whisperm8-abc190", branch: "feat/abc",
                              commonDir: project + "/.git")
        let copy = AgentWorkingCopyClassifier.classify(
            cwd: "/Users/demo/repos/whisperm8-abc190/api", projectPath: project, git: git)
        XCTAssertEqual(copy, AgentWorkingCopy(kind: .worktree, path: "/Users/demo/repos/whisperm8-abc190",
                                              name: "whisperm8-abc190", branch: "feat/abc", source: .shell))
    }

    func testHeadBranchWinsOverAStaleTranscriptBranch() {
        // Review WM8-60: Claude schreibt nach dem Wechsel in die Arbeitskopie
        // noch minutenlang gitBranch=main.
        let cwd = project + "/.claude/worktrees/wt"
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: project, externalSessionID: "x",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        let tail = #"{"cwd":"\#(cwd)","gitBranch":"main"}"#
        var git = GitLocation(root: cwd, gitDir: project + "/.git/worktrees/wt", branch: "feat/demo",
                              commonDir: project + "/.git")
        func observed() -> AgentWorkingCopy? {
            AgentSessionRuntimeWatcher.workingCopy(in: tail, entry: entry, gitLocation: { _ in git }, resolve: { $0 })
        }
        XCTAssertEqual(observed()?.branch, "feat/demo")
        git.branch = nil
        git.isDetached = true
        XCTAssertEqual(observed()?.detachedHead, true)
        XCTAssertNil(observed()?.branch)
    }

    func testPrivateTmpCountsAsTmpWithoutAssumingMain() {
        let copy = AgentWorkingCopyClassifier.classify(cwd: "/private/tmp/p/sub", projectPath: "/tmp/p", git: nil)
        XCTAssertEqual(copy.kind, .folder)
        XCTAssertEqual(copy.path, "/tmp/p")
        XCTAssertNil(copy.branch)
    }

    // MARK: - Ableitung aus dem Verlauf

    func testClaudeUsesTheLastLineWithAFolder() {
        let tail = [
            #"{"type":"user","cwd":"\#(project)","gitBranch":"main","message":{"content":"a"}}"#,
            #"{"type":"assistant","cwd":"\#(project)/.claude/worktrees/wt","gitBranch":"feat/y","message":{}}"#,
            // Zeilen ohne Ordner (Claudes Meta-Zeilen) zählen nicht.
            #"{"type":"mode","mode":"default"}"#,
            #"{"type":"atis-latch","sessionId":"s"}"#,
        ].joined(separator: "\n")
        XCTAssertEqual(AgentWorkingLocationExtractor.location(in: tail, provider: .claude),
                       AgentWorkingLocation(cwd: project + "/.claude/worktrees/wt", branch: "feat/y"))
    }

    func testClaudeIgnoresAFolderMentionedInsideText() {
        // Ein Tool-Ergebnis, das von „cwd“ spricht, ist escaped und kein Feld.
        let tail = [
            #"{"type":"user","cwd":"/a","gitBranch":"main"}"#,
            #"{"type":"user","message":{"content":"{\"cwd\":\"/falsch\"}"}}"#,
        ].joined(separator: "\n")
        XCTAssertEqual(AgentWorkingLocationExtractor.location(in: tail, provider: .claude)?.cwd, "/a")
    }

    func testCodexUsesTurnContextAndSessionMeta() {
        let meta = #"{"type":"session_meta","payload":{"cwd":"/r","git":{"branch":"main","commit_hash":"abc"}}}"#
        let turn = #"{"type":"turn_context","payload":{"turn_id":"t","cwd":"/r/.claude/worktrees/w"}}"#
        let item = #"{"type":"response_item","payload":{"type":"reasoning","id":"rs"}}"#
        XCTAssertEqual(AgentWorkingLocationExtractor.location(in: [meta, turn, item].joined(separator: "\n"), provider: .codex),
                       AgentWorkingLocation(cwd: "/r/.claude/worktrees/w", branch: nil))
        XCTAssertEqual(AgentWorkingLocationExtractor.location(in: [meta, item].joined(separator: "\n"), provider: .codex),
                       AgentWorkingLocation(cwd: "/r", branch: "main"))
        XCTAssertNil(AgentWorkingLocationExtractor.location(in: item, provider: .codex))
    }

    func testWatcherKeepsTheLastKnownPlaceWhenTheTailHasNone() {
        var entry = WatchedSession(id: UUID(), provider: .claude, cwd: "/a", externalSessionID: "x",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        entry.cachedWorkingCopy = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "main")
        XCTAssertEqual(AgentSessionRuntimeWatcher.workingCopy(
            in: #"{"type":"mode"}"#, entry: entry, gitLocation: { _ in nil }), entry.cachedWorkingCopy)
    }

    func testPollSnapshotCarriesTheLocation() {
        let url = URL(fileURLWithPath: "/tmp/whisperm8-wm8-60.jsonl")
        let tail = #"{"type":"user","cwd":"/a/.claude/worktrees/w","gitBranch":"feat/z"}"#
        var entry = WatchedSession(id: UUID(), provider: .claude, cwd: "/a", externalSessionID: "x",
                                   transcriptURL: url, lastTurnFinishedAt: nil)
        let stat = AgentTranscriptFileStat(mtime: Date(), size: 10)
        let read = AgentSessionRuntimeWatcher.pollSnapshot(
            for: entry, now: Date(), statProvider: { _ in stat }, tailProvider: { _, _ in tail }, urlResolver: { _ in url })
        // Der Name allein belegt weder eine Arbeitskopie noch deren Branch.
        XCTAssertEqual(read.workingCopy, AgentWorkingCopy(kind: .folder, path: "/a",
                                                          name: nil, branch: nil, source: .shell))
        // Stat-first: unveränderte Datei → gecachter Ort, kein Tail-Read.
        entry.lastStat = stat
        entry.cachedWorkingCopy = read.workingCopy
        let cached = AgentSessionRuntimeWatcher.pollSnapshot(
            for: entry, now: Date(), statProvider: { _ in stat },
            tailProvider: { _, _ in XCTFail("kein Tail-Read"); return nil }, urlResolver: { _ in url })
        XCTAssertEqual(cached.workingCopy, read.workingCopy)
    }

    // MARK: - Branch aus .git/HEAD (Codex)

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wm8-60-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testGitHeadOfAMainCheckoutAndItsSubfolder() throws {
        let repo = try tempDir()
        let git = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/WM8-60\n".write(to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        let sub = repo.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        XCTAssertEqual(GitHeadReader.location(at: repo.path)?.branch, "feat/WM8-60")
        let fromSub = try XCTUnwrap(GitHeadReader.location(at: sub.path))
        XCTAssertEqual(fromSub.branch, "feat/WM8-60")
        XCTAssertEqual(AgentWorkingCopyClassifier.normalized(fromSub.root),
                       AgentWorkingCopyClassifier.normalized(repo.standardizedFileURL.path))
    }

    func testGitHeadOfAWorktreeFollowsTheGitdirFile() throws {
        let root = try tempDir()
        let gitDir = root.appendingPathComponent("main/.git/worktrees/wt")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/fix/x\n".write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: gitDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        let worktree = root.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: ../main/.git/worktrees/wt\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let relative = try XCTUnwrap(GitHeadReader.location(at: worktree.path))
        XCTAssertEqual(relative.branch, "fix/x")
        XCTAssertTrue(relative.gitDir.hasSuffix("/main/.git/worktrees/wt"), relative.gitDir)
        // Absolute gitdir-Angabe.
        try "gitdir: \(gitDir.path)\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        XCTAssertEqual(GitHeadReader.location(at: worktree.path)?.branch, "fix/x")
        // Die Einordnung erkennt sie als Arbeitskopie des Projekts „main“.
        let copy = AgentWorkingCopyClassifier.classify(
            cwd: worktree.path, projectPath: root.appendingPathComponent("main").path,
            git: GitHeadReader.location(at: worktree.path))
        XCTAssertEqual(copy.kind, .worktree)
        XCTAssertEqual(copy.name, "wt")
    }

    func testDetachedHeadAndNoRepository() throws {
        XCTAssertNil(GitHeadReader.branch(fromHead: "3f2a9c0d1e\n"))
        XCTAssertEqual(GitHeadReader.branch(fromHead: "ref: refs/heads/main"), "main")
        XCTAssertNil(GitHeadReader.location(at: try tempDir().path))
    }

    func testDeletedFolderDoesNotBorrowTheMainRepository() throws {
        let repo = try tempDir()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        // Entfernte Arbeitskopie: der Ordner fehlt, darüber liegt das Repo.
        XCTAssertNil(GitHeadReader.location(at: repo.appendingPathComponent(".claude/worktrees/weg").path))
    }

    // MARK: - Standard-Branch und doppelte Nennung

    func testDefaultBranchRule() {
        var copy = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "main")
        XCTAssertTrue(copy.isOnDefaultBranch, "ohne bekannten Standard gilt main")
        copy.branch = "master"
        XCTAssertTrue(copy.isOnDefaultBranch)
        copy.branch = "feat/x"
        XCTAssertFalse(copy.isOnDefaultBranch)
        copy.defaultBranch = "develop"
        copy.branch = "main"
        XCTAssertFalse(copy.isOnDefaultBranch, "bekannter Standard schlägt die Annahme")
        copy.branch = "develop"
        XCTAssertTrue(copy.isOnDefaultBranch)
        copy.branch = nil
        XCTAssertTrue(copy.isOnDefaultBranch, "ohne Branch nichts Auffälliges")
    }

    func testNameRepeatsBranch() {
        func copy(_ name: String, _ branch: String) -> AgentWorkingCopy {
            AgentWorkingCopy(kind: .worktree, path: "/w/" + name, name: name, branch: branch)
        }
        XCTAssertTrue(copy("feat-x", "feat/x").nameRepeatsBranch)
        XCTAssertTrue(copy("WM8-37-ticket-board", "feat/WM8-37-ticket-board").nameRepeatsBranch)
        XCTAssertTrue(copy("neustart", "neustart").nameRepeatsBranch)
        XCTAssertFalse(copy("neustart", "neustart/integration").nameRepeatsBranch)
        XCTAssertFalse(copy("bindung-fremdes-transcript", "feat/WM8-60-arbeitsordner-anzeige").nameRepeatsBranch)
        XCTAssertFalse(copy("x", "feat/x").nameRepeatsBranch, "zu kurze Namen nicht als Treffer werten")
    }

    func testDefaultBranchFromOriginHeadAlsoForWorktrees() throws {
        let root = try tempDir()
        let common = root.appendingPathComponent("main/.git")
        try FileManager.default.createDirectory(at: common.appendingPathComponent("refs/remotes/origin"),
                                                withIntermediateDirectories: true)
        try "ref: refs/remotes/origin/develop\n".write(
            to: common.appendingPathComponent("refs/remotes/origin/HEAD"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/develop\n".write(to: common.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        XCTAssertEqual(GitHeadReader.location(at: root.appendingPathComponent("main").path)?.defaultBranch, "develop")

        let wtGit = common.appendingPathComponent("worktrees/wt")
        try FileManager.default.createDirectory(at: wtGit, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/y\n".write(to: wtGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: wtGit.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        let worktree = root.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: \(wtGit.path)\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let location = try XCTUnwrap(GitHeadReader.location(at: worktree.path))
        XCTAssertEqual(location.branch, "feat/y")
        XCTAssertEqual(location.defaultBranch, "develop")
        // Ohne origin/HEAD: nil (die Regel fällt auf main/master zurück).
        XCTAssertNil(GitHeadReader.defaultBranch(gitDir: try tempDir()))
    }

    // MARK: - Fremde Repos (Vic, WM8-60)

    func testBranchAndNamesAreLimitedToPrintableCharacters() {
        let escape = "feat/\u{1B}[31mrot\u{07}"
        XCTAssertEqual(AgentWorkingCopyClassifier.displayName(escape), "feat/[31mrot")
        XCTAssertEqual(AgentWorkingCopyClassifier.displayName(String(repeating: "x", count: 5000))?.count, 255)
        XCTAssertNil(AgentWorkingCopyClassifier.displayName("\u{1B}\u{07}  "))
        let git = GitLocation(root: project, gitDir: project + "/.git", branch: escape,
                              defaultBranch: "main\u{0}")
        let copy = AgentWorkingCopyClassifier.classify(cwd: project, projectPath: project, git: git)
        XCTAssertEqual(copy.branch, "feat/[31mrot")
        XCTAssertEqual(copy.defaultBranch, "main")
    }

    func testOnlySmallRegularFilesAreRead() throws {
        let dir = try tempDir()
        let small = dir.appendingPathComponent("small")
        try "ref: refs/heads/main\n".write(to: small, atomically: true, encoding: .utf8)
        XCTAssertEqual(GitHeadReader.readSmallFile(small), "ref: refs/heads/main\n")
        let big = dir.appendingPathComponent("big")
        try Data(count: 5000).write(to: big)
        XCTAssertNil(GitHeadReader.readSmallFile(big), "zu groß")
        XCTAssertNil(GitHeadReader.readSmallFile(dir), "Ordner")
        let fifo = dir.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertNil(GitHeadReader.readSmallFile(fifo), "Pipe darf nicht blockieren")
    }

    func testHeadAsPipeDoesNotHangTheReader() throws {
        let repo = try tempDir()
        let git = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(git.appendingPathComponent("HEAD").path, 0o600), 0)
        let location = try XCTUnwrap(GitHeadReader.location(at: repo.path))
        XCTAssertNil(location.branch)
    }

    func testProjectBehindASymlinkIsTheMainFolder() throws {
        let root = try tempDir()
        let real = root.appendingPathComponent("echt")
        try FileManager.default.createDirectory(at: real.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: real.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        // Projekt über den Symlink angelegt, Claude nennt den echten Pfad.
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: link.path, externalSessionID: "x",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        let tail = #"{"type":"user","cwd":"\#(real.path)/sub","gitBranch":"main"}"#
        let copy = try XCTUnwrap(AgentSessionRuntimeWatcher.workingCopy(in: tail, entry: entry))
        XCTAssertEqual(copy.kind, .mainFolder)
    }

    func testMainFolderIsAlsoRecognizedByTheProjectsGitDirectory() {
        // Pfade weichen ab (etwa eine Schreibweise, die realpath nicht angleicht),
        // das Git-Verzeichnis ist aber das des Projekts.
        let git = GitLocation(root: "/Volumes/x/whisperm8", gitDir: project + "/.git", branch: "main")
        XCTAssertEqual(AgentWorkingCopyClassifier.classify(
            cwd: "/Volumes/x/whisperm8/sub", projectPath: project, git: git).kind, .mainFolder)
    }

    // MARK: - Speichern

    func testStoreWritesOnlyOnChangeAndKeepsTheActivityTime() throws {
        let dir = try tempDir()
        let store = AgentSessionStore(fileURL: dir.appendingPathComponent("ws.json"),
                                      uiStateFileURL: dir.appendingPathComponent("ui.json"))
        let created = try store.createSession(provider: .claude, projectPath: dir.path, title: "t",
                                              model: "m", reasoningEffort: "medium")
        let before = try XCTUnwrap(store.loadWorkspace().sessions.first { $0.id == created.id })
        let copy = AgentWorkingCopy(kind: .worktree, path: dir.path + "/.claude/worktrees/w", name: "w", branch: "b")
        try store.setWorkingCopy(copy, for: created.id)
        let after = try XCTUnwrap(store.loadWorkspace().sessions.first { $0.id == created.id })
        XCTAssertEqual(after.workingCopy, copy)
        XCTAssertEqual(after.lastActivityAt, before.lastActivityAt, "Ortswechsel darf die Sortierung nicht verschieben")
    }

    func testDecodingIsLenientAndRoundTrips() throws {
        var session = AgentChatSession(provider: .codex, projectID: UUID(), title: "t")
        session.workingCopy = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "main")
        let data = try JSONEncoder().encode(session)
        XCTAssertEqual(try JSONDecoder().decode(AgentChatSession.self, from: data).workingCopy, session.workingCopy)

        // Unbekannte Art einer neueren Version: Feld fällt weg, Chat bleibt.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["workingCopy"] = ["kind": "kuenftig", "path": "/a"]
        let decoded = try JSONDecoder().decode(
            AgentChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.workingCopy)
        XCTAssertEqual(decoded.title, "t")
    }

    // MARK: - CLI

    func testCLIShortFormsAndJSON() {
        let main = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "main")
        let tree = AgentWorkingCopy(kind: .worktree, path: "/a/.claude/worktrees/w", name: "w", branch: "feat/x")
        let other = AgentWorkingCopy(kind: .otherFolder, path: "/tmp/s", name: "s", branch: nil)
        XCTAssertEqual(ChatsOutput.workingCopyShort(nil), "-")
        XCTAssertEqual(ChatsOutput.workingCopyShort(main), "main@main", "Branch im Hauptordner immer nennen (WM8-73)")
        XCTAssertEqual(ChatsOutput.workingCopyShort(AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: nil)), "main")
        var feature = main
        feature.branch = "feat/insel"
        XCTAssertEqual(ChatsOutput.workingCopyShort(feature), "main@feat/insel")
        XCTAssertEqual(ChatsOutput.workingCopyLine(feature),
                       "Hauptordner · Branch feat/insel  (/a)")
        XCTAssertEqual(ChatsOutput.workingCopyShort(tree), "wt:w@feat/x")
        let repeated = AgentWorkingCopy(kind: .worktree, path: "/a/.claude/worktrees/WM8-37-board", name: "WM8-37-board",
                                        branch: "feat/WM8-37-board")
        XCTAssertEqual(ChatsOutput.workingCopyShort(repeated), "wt:WM8-37-board")
        XCTAssertEqual(ChatsOutput.workingCopyShort(other), "other:s")
        XCTAssertEqual(ChatsOutput.workingCopyLine(other), "Ordner außerhalb des Projekts: s  (/tmp/s)")
        XCTAssertEqual(ChatsOutput.workingCopyLine(tree), "Arbeitskopie w · Branch feat/x  (/a/.claude/worktrees/w)")
        let json = ChatsOutput.workingCopyJSON(other)
        XCTAssertEqual(json["kind"] as? String, "other")
        XCTAssertTrue(json["isDefaultBranch"] is NSNull)
        XCTAssertEqual(ChatsOutput.workingCopyJSON(main)["kind"] as? String, "main")
        XCTAssertEqual(ChatsOutput.workingCopyJSON(main)["isDefaultBranch"] as? Bool, true)
        XCTAssertEqual(ChatsOutput.workingCopyJSON(tree)["kind"] as? String, "worktree")
        XCTAssertEqual(json["name"] as? String, "s")
        XCTAssertTrue(json["branch"] is NSNull)
    }

    func testSessionJSONAlwaysHasTheField() {
        var session = AgentChatSession(provider: .claude, projectID: UUID(), title: "t")
        let entry = ChatsSessionEntry(session: session, projectName: "p", projectPath: "/a")
        let runtime = ChatsRuntimeInfo(status: nil, source: "transcriptEstimate", since: nil, revision: nil,
                                       transcriptPath: nil, transcriptSizeBytes: nil, availability: .missingTranscript)
        XCTAssertTrue(ChatsOutput.sessionJSON(entry: entry, runtime: runtime, selfID: nil, live: false)["workingCopy"] is NSNull)
        session.workingCopy = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "main")
        session.workingCopy?.source = .shell
        let withCopy = ChatsSessionEntry(session: session, projectName: "p", projectPath: "/a")
        let dict = ChatsOutput.sessionJSON(entry: withCopy, runtime: runtime, selfID: nil, live: false)["workingCopy"]
        XCTAssertEqual((dict as? [String: Any])?["kind"] as? String, "main")
    }

    // MARK: - WM8-73: Marke nach Ordner, losgelöst, gemeinsamer Stand, Pfad

    func testOnlyOtherFoldersAreConspicuous() {
        var main = AgentWorkingCopy(kind: .mainFolder, path: "/a", name: nil, branch: "feat/x", defaultBranch: "main")
        XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(main), "Hauptordner auf fremdem Branch bleibt grau")
        main.branch = "main"
        main.defaultBranch = "arbeitsstand-april-2026"
        XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(main), "buchhaltung: GitHub-Standard spielt keine Rolle")
        XCTAssertTrue(AgentWorkingCopyBadge.isConspicuous(
            AgentWorkingCopy(kind: .worktree, path: "/a/.claude/worktrees/w", name: "w", branch: "main")))
        XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(
            AgentWorkingCopy(kind: .otherFolder, path: "/x", name: "x", branch: nil)))
    }

    func testDetachedHeadIsRecognizedAndShown() throws {
        XCTAssertTrue(GitHeadReader.isDetached(head: String(repeating: "a1", count: 20) + "\n"))
        XCTAssertFalse(GitHeadReader.isDetached(head: "ref: refs/heads/main\n"))
        let root = try tempDir()
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try (String(repeating: "f", count: 40) + "\n").write(
            to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        let git = try XCTUnwrap(GitHeadReader.location(at: root.path))
        XCTAssertTrue(git.isDetached)
        XCTAssertNil(git.branch)
        let copy = AgentWorkingCopyClassifier.classify(cwd: root.path, projectPath: root.path, git: git)
        XCTAssertEqual(copy.detachedHead, true)
        XCTAssertEqual(ChatsOutput.workingCopyShort(copy), "main@detached")
        XCTAssertTrue(ChatsOutput.workingCopyLine(copy).contains("losgelöst"))
        XCTAssertEqual(ChatsOutput.workingCopyJSON(copy)["detached"] as? Bool, true)
    }

    func testPathIsSanitizedForTerminal() {
        let copy = AgentWorkingCopy(kind: .otherFolder, path: "/tmp/a\u{1B}[31mb\u{07}", name: "b", branch: nil)
        XCTAssertEqual(copy.displayPath, "/tmp/a[31mb")
        XCTAssertFalse(ChatsOutput.workingCopyLine(copy).contains("\u{1B}"))
    }

    func testChatsInSameFolderShareBranch() {
        let project = AgentProject(name: "p", path: "/p")
        var a = AgentChatSession(provider: .claude, projectID: project.id, title: "a")
        var b = AgentChatSession(provider: .claude, projectID: project.id, title: "b")
        var c = AgentChatSession(provider: .claude, projectID: project.id, title: "c")
        a.workingCopy = AgentWorkingCopy(kind: .mainFolder, path: "/p", name: nil, branch: "main")
        b.workingCopy = AgentWorkingCopy(kind: .mainFolder, path: "/p", name: nil, branch: "main")
        c.workingCopy = AgentWorkingCopy(kind: .worktree, path: "/p/.claude/worktrees/w", name: "w", branch: "w")
        var workspace = AgentWorkspace(projects: [project], sessions: [a, b, c])

        let fresh = AgentWorkingCopy(kind: .mainFolder, path: "/p", name: nil, branch: "feat/x", source: .shell)
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(fresh, for: a.id, to: &workspace))
        XCTAssertEqual(workspace.sessions[0].workingCopy?.branch, "feat/x")
        XCTAssertEqual(workspace.sessions[1].workingCopy?.branch, "feat/x", "ruhender Chat im selben Ordner zieht mit")
        XCTAssertEqual(workspace.sessions[2].workingCopy?.branch, "w", "anderer Ordner bleibt")
        XCTAssertFalse(AgentSessionStore.applyWorkingCopy(fresh, for: a.id, to: &workspace), "nichts Neues")
    }

    func testBranchOfNestedRepoIsNotSharedWithFolder() {
        let nested = GitLocation(root: "/p/.build/checkouts/SwiftTerm", gitDir: "/p/.build/checkouts/SwiftTerm/.git",
                                 branch: nil, isDetached: true)
        let copy = AgentWorkingCopyClassifier.classify(cwd: "/p/.build/checkouts/SwiftTerm", projectPath: "/p", git: nested)
        XCTAssertEqual(copy.kind, .repository)
        XCTAssertEqual(copy.name, "SwiftTerm")
        XCTAssertEqual(copy.path, nested.root)
        XCTAssertNil(copy.branchFromNestedRepo)
        let atRoot = AgentWorkingCopyClassifier.classify(
            cwd: "/p/src", projectPath: "/p", git: GitLocation(root: "/p", gitDir: "/p/.git", branch: "main"))
        XCTAssertNil(atRoot.branchFromNestedRepo)

        let project = AgentProject(name: "p", path: "/p")
        var a = AgentChatSession(provider: .claude, projectID: project.id, title: "a")
        var b = AgentChatSession(provider: .claude, projectID: project.id, title: "b")
        a.workingCopy = atRoot
        b.workingCopy = atRoot
        var workspace = AgentWorkspace(projects: [project], sessions: [a, b])
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(copy, for: a.id, to: &workspace))
        XCTAssertEqual(workspace.sessions[0].workingCopy?.detachedHead, true, "eigener Chat merkt sich das")
        XCTAssertEqual(workspace.sessions[1].workingCopy?.branch, "main", "ruhender Chat bleibt beim Branch der Wurzel")
        XCTAssertNil(workspace.sessions[1].workingCopy?.detachedHead)
    }
}
