import Foundation
import XCTest
@testable import WhisperM8

/// Ortsanzeige aus realen Ordnern mit erfundenen Git- und Verlaufsdaten.
final class WorkingCopyLocationTests: XCTestCase {
    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.resolvingSymlinksInPath()
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func link(_ tree: URL, to repo: URL, id: String) throws -> URL {
        let admin = repo.appendingPathComponent(".git/worktrees/\(id)")
        try write("gitdir: \(admin.path)\n", to: tree.appendingPathComponent(".git"))
        try write("../..\n", to: admin.appendingPathComponent("commondir"))
        let head = admin.appendingPathComponent("HEAD")
        try write("ref: refs/heads/main\n", to: head)
        return head
    }

    private func observe(_ project: URL, _ cwd: URL, provider: AgentProvider = .claude) throws -> AgentWorkingCopy {
        let entry = WatchedSession(id: UUID(), provider: provider, cwd: project.path, externalSessionID: "demo",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        let tail = provider == .codex
            ? #"{"type":"turn_context","payload":{"cwd":"\#(cwd.path)"}}"#
            : #"{"type":"assistant","cwd":"\#(cwd.path)","gitBranch":"veraltet","message":{"content":"git -C shop status"}}"#
        return try XCTUnwrap(AgentSessionRuntimeWatcher.workingCopy(in: tail, entry: entry))
    }

    func testNonGitParentNeverChoosesAChildUntilCWDNamesIt() throws {
        let base = try fixture()
        let repo = base.appendingPathComponent("quelle")
        let parent = base.appendingPathComponent("sammlung")
        let tree = parent.appendingPathComponent("shop")
        let second = parent.appendingPathComponent("lager")
        try write("ref: refs/heads/feat/demo\n", to: repo.appendingPathComponent(".git/HEAD"))
        _ = try link(tree, to: repo, id: "shop2")
        let unknown = try observe(parent, parent)
        XCTAssertEqual(unknown.kind, .folder)
        XCTAssertNil(unknown.branch)
        XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(unknown))
        XCTAssertEqual(ChatsOutput.workingCopyShort(unknown), "folder")
        XCTAssertEqual(ChatsOutput.workingCopyJSON(unknown)["kind"] as? String, "folder")
        XCTAssertFalse(ChatsOutput.workingCopyLine(unknown).contains("Hauptordner"))

        let copy = try observe(parent, tree)
        XCTAssertEqual(copy.kind, .worktree)
        XCTAssertEqual(copy.path, AgentWorkingCopyClassifier.normalized(tree.path))
        XCTAssertEqual(copy.branch, "main")
        XCTAssertTrue(AgentWorkingCopyBadge.isConspicuous(copy))
        XCTAssertEqual(AgentWorkingCopyBadge.iconName(copy.kind), "square.on.square")
        XCTAssertEqual(ChatsOutput.workingCopyShort(copy), "wt:shop@main")
        XCTAssertEqual(ChatsOutput.workingCopyJSON(copy)["path"] as? String, copy.path)
        XCTAssertTrue(ChatsOutput.workingCopyLine(copy).contains("Arbeitskopie shop"))
        try write("ref: refs/heads/main\n", to: second.appendingPathComponent(".git/HEAD"))
        XCTAssertEqual(try observe(parent, parent), unknown)
        XCTAssertEqual(try observe(parent, tree, provider: .codex), copy)
        XCTAssertEqual(try observe(parent, second).kind, .repository)
        XCTAssertEqual(try observe(parent, second).name, "lager")
        XCTAssertEqual(try observe(parent, second).path, AgentWorkingCopyClassifier.normalized(second.path))
    }

    func testOrdinaryChildReposOnSameBranchKeepTheirNamesAndRoots() throws {
        let parent = try fixture()
        for name in ["shop", "lager"] {
            let root = parent.appendingPathComponent(name)
            let sub = root.appendingPathComponent("src/lib")
            try write("ref: refs/heads/main\n", to: root.appendingPathComponent(".git/HEAD"))
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let copy = try observe(parent, sub)
            XCTAssertEqual(copy.kind, .repository)
            XCTAssertEqual(copy.name, name)
            XCTAssertEqual(copy.path, AgentWorkingCopyClassifier.normalized(root.path))
            XCTAssertEqual(try observe(parent, root, provider: .codex), copy)
            XCTAssertEqual(ChatsOutput.workingCopyJSON(copy)["kind"] as? String, "repo")
            XCTAssertEqual(ChatsOutput.workingCopyJSON(copy)["name"] as? String, name)
            XCTAssertEqual(ChatsOutput.workingCopyShort(copy), "repo:\(name)@main")
            XCTAssertEqual(ChatsOutput.workingCopyLine(copy), "Shell: Repository \(name) · Branch main  (\(copy.path))")
            XCTAssertTrue(AgentWorkingCopyBadge.isConspicuous(copy))
            XCTAssertEqual(AgentWorkingCopyBadge.iconName(copy.kind), "folder")
            XCTAssertTrue(AgentWorkingCopyBadge.accessibilityText(copy).contains(name))
            let direct = try observe(root, sub)
            XCTAssertEqual(direct.kind, .mainFolder)
            XCTAssertEqual(direct.path, copy.path)
            XCTAssertNil(direct.name)
            XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(direct))
        }
    }

    func testNonGitSubfolderSwitchDoesNotTriggerAStoreWrite() throws {
        let base = try fixture()
        let parent = base.appendingPathComponent("sammlung")
        let first = parent.appendingPathComponent("entwurf/text")
        let second = parent.appendingPathComponent("bilder")
        let outside = base.appendingPathComponent("sammlung-alt")
        for dir in [first, second, outside] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let project = AgentProject(name: "Demo", path: parent.path)
        let session = AgentChatSession(provider: .claude, projectID: project.id, title: "Demo")
        var workspace = AgentWorkspace(projects: [project], sessions: [session])
        let initial = try observe(parent, first)
        XCTAssertEqual(initial.kind, .folder)
        XCTAssertEqual(initial.path, AgentWorkingCopyClassifier.normalized(parent.path))
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(initial, for: session.id, to: &workspace))
        for dir in [second, parent, first] {
            let next = try observe(parent, dir)
            XCTAssertEqual(next, initial)
            XCTAssertFalse(AgentSessionStore.applyWorkingCopy(next, for: session.id, to: &workspace))
        }
        XCTAssertEqual(try observe(parent, outside).kind, .otherFolder)
        try write("ref: refs/heads/neu", to: second.appendingPathComponent(".git/HEAD"))
        let confirmed = try observe(parent, second)
        XCTAssertEqual(confirmed.kind, .repository)
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(confirmed, for: session.id, to: &workspace))
    }

    func testDirectStartSubfolderSymlinkAndBranchChangeAreIndependentOfGrouping() throws {
        let base = try fixture()
        let repo = base.appendingPathComponent("quelle")
        try write("ref: refs/heads/feat/demo\n", to: repo.appendingPathComponent(".git/HEAD"))
        let main = try observe(repo, repo)
        XCTAssertEqual(main.kind, .mainFolder)
        XCTAssertEqual(main.branch, "feat/demo")
        for (index, name) in ["quelle-nebenan", "frei", "quelle/.claude/worktrees/entwurf"].enumerated() {
            let tree = base.appendingPathComponent(name)
            let head = try link(tree, to: repo, id: "slot\(index)")
            let sub = tree.appendingPathComponent("src")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let alias = base.appendingPathComponent("alias\(index)")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: tree)
            let first = try observe(repo, tree)
            XCTAssertEqual(first.kind, .worktree)
            XCTAssertEqual(first.name, tree.lastPathComponent)
            XCTAssertEqual(try observe(tree, sub), first)
            XCTAssertEqual(try observe(alias, alias.appendingPathComponent("src")), first)
            XCTAssertEqual(try observe(sub, sub), first)
            try write("ref: refs/heads/fix/demo\n", to: head)
            var changed = first
            changed.branch = "fix/demo"
            XCTAssertEqual(try observe(tree, tree), changed)
            try write(String(repeating: "a", count: 40), to: head)
            XCTAssertEqual(try observe(repo, sub).detachedHead, true)
            XCTAssertEqual(try observe(repo, sub).kind, .worktree)
            XCTAssertEqual(try observe(repo, repo), main)
        }
    }

    func testMalformedLinkAndSubmoduleAreNotWorktrees() throws {
        let base = try fixture()
        let child = base.appendingPathComponent("teil")
        let admin = base.appendingPathComponent(".git/modules/teil")
        try write("ref: refs/heads/demo\n", to: admin.appendingPathComponent("HEAD"))
        try write("gitdir: \(admin.path)", to: child.appendingPathComponent(".git"))
        XCTAssertNotEqual(try observe(base, child).kind, .worktree)
        let head = try link(child, to: base, id: "teil")
        try write("../falsch", to: head.deletingLastPathComponent().appendingPathComponent("commondir"))
        XCTAssertEqual(try observe(base, child).kind, .folder)
        XCTAssertNil(try observe(base, child).branch)
    }

    func testLegacyMixedObservationStaysStoredButIsNotDisplayedOrUpdated() throws {
        let project = AgentProject(name: "Demo", path: "/demo")
        var old = AgentChatSession(provider: .claude, projectID: project.id, title: "Alt")
        let mixed = AgentWorkingCopy(kind: .mainFolder, path: project.path, name: nil,
                                     branch: "fremd", branchFromNestedRepo: true)
        old.workingCopy = mixed
        let fresh = AgentChatSession(provider: .claude, projectID: project.id, title: "Neu")
        var workspace = AgentWorkspace(projects: [project], sessions: [old, fresh])
        let head = AgentWorkingCopy(kind: .mainFolder, path: project.path, name: nil, branch: "neu", source: .shell)
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(head, for: fresh.id, to: &workspace))
        XCTAssertNil(workspace.sessions[0].displayedWorkingCopy)
        XCTAssertEqual(workspace.sessions[0].workingCopy, mixed)
        XCTAssertEqual(workspace.sessions[1].displayedWorkingCopy, head)
        let entry = ChatsSessionEntry(session: old, projectName: project.name, projectPath: project.path)
        let runtime = ChatsRuntimeInfo(status: nil, source: "transcriptEstimate", since: nil, revision: nil,
                                       transcriptPath: nil, transcriptSizeBytes: nil, availability: .missingTranscript)
        XCTAssertTrue(ChatsOutput.sessionJSON(entry: entry, runtime: runtime, selfID: nil, live: false)["workingCopy"] is NSNull)
    }

    @MainActor
    func testBranchSwitchBackFromAnotherChatAndResume() async throws {
        let base = try fixture()
        let tree = base.appendingPathComponent("shop")
        let head = try link(tree, to: base.appendingPathComponent("quelle"), id: "slot")
        let project = AgentProject(name: "Demo", path: base.path)
        let a = AgentChatSession(provider: .claude, projectID: project.id, title: "Erster")
        let b = AgentChatSession(provider: .claude, projectID: project.id, title: "Zweiter")
        var workspace = AgentWorkspace(projects: [project], sessions: [a, b])
        let line = #"{"type":"user","cwd":"\#(tree.path)"}"#
        let watcher = AgentSessionRuntimeWatcher(
            statProvider: { _ in AgentTranscriptFileStat(mtime: Date(), size: 42) },
            tailProvider: { url, _ in url.lastPathComponent == "neu" ? #"{"type":"mode"}"# : line },
            urlResolver: { base.appendingPathComponent($0.externalSessionID ?? "fehlt") })
        defer { watcher.unwatch(sessionID: a.id); watcher.unwatch(sessionID: b.id) }
        var reports: [UUID] = []
        watcher.onWorkingCopy = { [weak watcher] id, copy in
            reports.append(id)
            var shared: [UUID: AgentWorkingCopy] = [:]
            _ = AgentSessionStore.applyWorkingCopy(copy, for: id, to: &workspace) { shared[$0] = $1 }
            watcher?.updateSharedWorkingCopies(shared)
        }
        func watch(_ id: UUID, _ external: String) async {
            watcher.watch(sessionID: id, provider: .claude, externalSessionID: external,
                          cwd: base.path, priorTurnFinishedAt: nil)
            await withCheckedContinuation { continuation in
                watcher.refresh(sessionID: id) { continuation.resume() }
            }
        }
        await watch(a.id, "a")
        await watch(b.id, "b")
        try write("ref: refs/heads/wechsel", to: head)
        await watch(a.id, "a")
        XCTAssertEqual(workspace.sessions[1].workingCopy?.branch, "wechsel")
        try write("ref: refs/heads/main", to: head)
        await watch(b.id, "b")
        XCTAssertEqual(workspace.sessions[0].workingCopy?.branch, "main")
        await watch(b.id, "neu")
        await watch(b.id, "b")
        XCTAssertEqual(reports, [a.id, b.id, a.id, b.id, b.id])
        XCTAssertTrue(workspace.sessions.allSatisfy { $0.projectID == project.id })
    }

    func testResumeReadsFreshHeadAndDoesNotUseCommandsAsLocation() throws {
        let base = try fixture()
        let repo = base.appendingPathComponent("quelle")
        let tree = base.appendingPathComponent("shop")
        let head = try link(tree, to: repo, id: "slot")
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: base.path, externalSessionID: "neu",
                                   transcriptURL: base.appendingPathComponent("neu.jsonl"), lastTurnFinishedAt: nil)
        func poll(_ tail: String) -> AgentWorkingCopy? {
            AgentSessionRuntimeWatcher.pollSnapshot(
                for: entry, now: Date(), statProvider: { _ in AgentTranscriptFileStat(mtime: Date(), size: 123) },
                tailProvider: { _, _ in tail }, urlResolver: { _ in nil }).workingCopy
        }
        let line = #"{"type":"user","cwd":"\#(tree.path)","gitBranch":"main"}"#
        XCTAssertEqual(poll(line)?.branch, "main")
        try write("ref: refs/heads/neu", to: head)
        XCTAssertEqual(poll(line)?.branch, "neu")
        let command = #"{"type":"assistant","message":{"content":"git -C shop status"}}"#
        XCTAssertNil(poll(command))
        XCTAssertEqual(poll(line + "\n" + command)?.kind, .worktree)
        XCTAssertEqual(poll(line + "\n" + #"{"cwd":"\#(base.path)","gitBranch":"neu"}"#)?.kind, .folder)
    }

    func testSiblingAssignmentIsNotAShellChange() throws {
        let base = try fixture()
        let repo = base.appendingPathComponent("demo")
        let tree = base.appendingPathComponent("demo-thema")
        try write("ref: refs/heads/feat/demo", to: repo.appendingPathComponent(".git/HEAD"))
        _ = try link(tree, to: repo, id: "slot")
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: repo.path, externalSessionID: "demo",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        let tail = #"""
        {"type":"user","cwd":"\#(repo.path)","message":{"content":"Arbeite nur in ../demo-thema"}}
        {"type":"assistant","cwd":"\#(repo.path)","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"git -C ../demo-thema status"}}]}}
        {"type":"assistant","cwd":"\#(repo.path)","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"\#(tree.path)/demo.txt"}}]}}
        """#
        var lookups: [String] = []
        let copy = try XCTUnwrap(AgentSessionRuntimeWatcher.workingCopy(in: tail, entry: entry, gitLocation: {
            lookups.append($0)
            return GitHeadReader.location(at: $0)
        }))
        XCTAssertEqual(lookups, [AgentSessionRuntimeWatcher.realPath(repo.path)])
        XCTAssertEqual(copy.kind, .mainFolder)
        XCTAssertEqual(copy.branch, "feat/demo")
        XCTAssertTrue(AgentWorkingCopyBadge.accessibilityText(copy).contains("Shell"))
        XCTAssertTrue(ChatsOutput.workingCopyLine(copy).hasPrefix("Shell: Hauptordner"))
        let changed = tail + "\n" + #"{"type":"user","cwd":"\#(tree.path)"}"#
        XCTAssertEqual(AgentSessionRuntimeWatcher.workingCopy(in: changed, entry: entry)?.kind, .worktree)
    }

    func testOnlySameRootSharesHeadEvenAcrossDifferentProjectContexts() throws {
        let parent = try fixture()
        let repo = parent.appendingPathComponent("shop")
        let tree = parent.appendingPathComponent("kopie/shop")
        let head = repo.appendingPathComponent(".git/HEAD")
        try write("ref: refs/heads/main", to: head)
        _ = try link(tree, to: repo, id: "shop2")
        let group = AgentProject(name: "Sammlung", path: parent.path)
        let direct = AgentProject(name: "Shop", path: repo.path)
        var child = AgentChatSession(provider: .claude, projectID: group.id, title: "Kind")
        var main = AgentChatSession(provider: .codex, projectID: direct.id, title: "Direkt")
        var linked = AgentChatSession(provider: .claude, projectID: group.id, title: "Kopie")
        child.workingCopy = try observe(parent, repo)
        main.workingCopy = try observe(repo, repo, provider: .codex)
        linked.workingCopy = try observe(parent, tree)
        var workspace = AgentWorkspace(projects: [group, direct], sessions: [child, main, linked])
        try write("ref: refs/heads/neu", to: head)
        let fresh = try observe(parent, repo)
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(fresh, for: child.id, to: &workspace))
        XCTAssertEqual(workspace.sessions.map { $0.displayedWorkingCopy?.kind }, [.repository, .mainFolder, .worktree])
        XCTAssertEqual(workspace.sessions.map { $0.displayedWorkingCopy?.branch }, ["neu", "neu", "main"])
        XCTAssertEqual(workspace.sessions.map(\.projectID), [group.id, direct.id, group.id])
        XCTAssertEqual(workspace.sessions[2].workingCopy, linked.workingCopy)
    }

    func testPresentationDoesNotResolvePathsOrReadGit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("WhisperM8")
        for file in ["Views/SidebarChatLine.swift", "Views/AgentChatsSidebarViews.swift",
                     "Views/AgentWorkingCopyBadge.swift", "Models/AgentWorkingCopy.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for lookup in ["GitHeadReader.", "AgentProjectPath.", "FileManager.", "realpath(",
                           "resolvingSymlinksInPath(", "contentsOf:", "Process("] {
                XCTAssertFalse(source.contains(lookup), "\(file): \(lookup)")
            }
        }
    }

    func testOnlyAbsoluteSessionPathsCanTriggerLookup() throws {
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: "/demo", externalSessionID: "demo",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        for line in [#"{"cwd":"../demo-thema"}"#, #"{"cwd":"/demo\u0000/falsch"}"#,
                     #"{"type":"assistant","message":{"content":[{"input":{"cwd":"/demo-thema"}}]}}"#] {
            let copy = AgentSessionRuntimeWatcher.workingCopy(in: line, entry: entry, gitLocation: { _ in
                XCTFail("Kein Git-Zugriff ohne gültigen Sitzungsordner")
                return nil
            }, resolve: { path in XCTFail("Keine Pfadauflösung"); return path })
            XCTAssertNil(copy)
        }
    }

    func testAWorktreeLikeNameDoesNotProveACheckout() throws {
        let root = try fixture()
        let tree = root.appendingPathComponent(".claude/worktrees/demo")
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        XCTAssertEqual(try observe(root, tree).kind, .folder)
        let admin = root.appendingPathComponent(".git/worktrees/demo")
        try write("gitdir: \(admin.path)", to: tree.appendingPathComponent(".git"))
        try write("ref: refs/heads/demo", to: admin.appendingPathComponent("HEAD"))
        XCTAssertEqual(try observe(root, tree).kind, .folder)
        try write("../..", to: admin.appendingPathComponent("commondir"))
        XCTAssertEqual(try observe(root, tree).kind, .worktree)
        try write("kein HEAD", to: admin.appendingPathComponent("HEAD"))
        XCTAssertEqual(try observe(root, tree).kind, .folder)
    }
}
