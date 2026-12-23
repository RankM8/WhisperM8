import Foundation
import XCTest
@testable import WhisperM8

/// Virtuelle Dateibäume: echte Testordner liegen im Temp-Verzeichnis und
/// sind gerade kein Beleg für einen dauerhaften Schreibort.
final class WorkingCopyEvidenceTests: XCTestCase {
    private let main = "/demo/shop"
    private let tree = "/demo/shop-thema"
    private let foreign = "/demo/lager-kopie"
    private let shell = #"{"type":"user","cwd":"/demo/shop","message":{"content":"Arbeite in ../shop-thema"}}"#

    private func git(_ path: String) -> GitLocation? {
        for (root, repo) in [(tree, main), (foreign, "/demo/lager"), (main + "/vendor/fremd", "/demo/lager")] {
            if path == root || path.hasPrefix(root + "/") {
                return GitLocation(root: root, gitDir: repo + "/.git/worktrees/slot", branch: "topic",
                                   commonDir: repo + "/.git")
            }
        }
        guard path == main || path.hasPrefix(main + "/") else { return nil }
        return GitLocation(root: main, gitDir: main + "/.git", branch: "feat/demo")
    }

    private func observe(_ lines: [String], project: String? = nil) throws -> AgentWorkingCopy {
        let entry = WatchedSession(id: UUID(), provider: .claude, cwd: project ?? main, externalSessionID: "demo",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        return try XCTUnwrap(AgentSessionRuntimeWatcher.workingCopy(in: lines.joined(separator: "\n"), entry: entry,
            gitLocation: git, resolve: { $0 }))
    }

    private func call(_ id: String, _ tool: String, _ path: String) -> String {
        let key = tool == "NotebookEdit" ? "notebook_path" : "file_path"
        return #"{"type":"assistant","cwd":"/demo/shop","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(tool)","input":{"\#(key)":"\#(path)"}}]}}"#
    }

    private func result(_ id: String, error: Bool = false) -> String {
        #"{"type":"user","cwd":"/demo/shop","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error),"content":"demo"}]}}"#
    }

    func testMatchedSuccessfulEditsWinOverShellAndExposeSource() throws {
        let baseline = try observe([shell])
        XCTAssertEqual(AgentWorkingCopyBadge.placeText(baseline), String(localized: "Main folder"))
        XCTAssertEqual(ChatsOutput.workingCopyJSON(baseline)["source"] as? String, "shell")
        for tool in ["Write", "Edit", "NotebookEdit"] {
            let copy = try observe([shell, call("a", tool, tree + "/src/test"), result("a"), shell])
            XCTAssertEqual(copy.kind, .worktree)
            XCTAssertEqual(copy.path, tree)
            XCTAssertEqual(copy.branch, "topic")
            XCTAssertEqual(ChatsOutput.workingCopyJSON(copy)["source"] as? String, "write")
            let samePlace = try observe([shell, call("b", tool, main + "/src/test"), result("b")])
            XCTAssertNotEqual(AgentWorkingCopyBadge.accessibilityText(samePlace), AgentWorkingCopyBadge.accessibilityText(baseline))
            XCTAssertEqual(try JSONDecoder().decode(AgentWorkingCopy.self, from: JSONEncoder().encode(copy)), copy)
        }
    }

    func testNewestSuccessfulResultWinsNotCallOrder() throws {
        let a = call("a", "Edit", tree + "/a")
        let b = call("b", "Write", foreign + "/b")
        XCTAssertEqual(try observe([a, b, result("b"), result("a")]).path, tree)
        XCTAssertEqual(try observe([a, b, result("a"), result("b")]).path, foreign)
        XCTAssertEqual(try observe([a, result("a"), b, result("b", error: true)]).path, tree)
        let noFlag = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":"ok"}]}}"#
        XCTAssertEqual(try observe([a, noFlag]).path, tree)
    }

    func testNoLocationFromToolTextUnmatchedErrorsReadsOrTemporaryFiles() throws {
        let edit = call("a", "Edit", tree + "/a")
        let baseline = try observe([shell])
        let attempts = [[edit], [edit, result("x")], [result("a"), edit], [edit, result("a", error: true)],
                        [call("a", "Read", tree + "/a"), result("a")], [call("a", "Bash", tree + "/a"), result("a")],
                        [#"{"type":"user","message":{"content":"Edit /demo/shop-thema/a"}}"#]]
        for lines in attempts { XCTAssertEqual(try observe([shell] + lines), baseline) }
        for path in ["../shop-thema/a", "/tmp/a", "/private/tmp/a", "/var/tmp/a", "/private/var/folders/a/T/file",
                     "/demo/shop-thema/scratchpad/a", "/demo/shop-thema/.scratch/a"] {
            let pair = [call("b", "Write", path), result("b")]
            XCTAssertEqual(try observe([shell] + pair), baseline, path)
            XCTAssertEqual(try observe([shell, edit, result("a")] + pair).path, tree, path)
        }
    }

    func testCommonDirectoryInBothDirectionsAndForeignWorktree() throws {
        XCTAssertEqual(try observe([shell], project: tree).kind, .mainFolder)
        XCTAssertEqual(try observe([shell], project: tree + "/src").kind, .mainFolder)
        for path in [foreign, main + "/vendor/fremd"] {
            let other = try observe([#"{"cwd":"\#(path)"}"#])
            XCTAssertEqual(other.kind, .otherFolder)
            XCTAssertEqual(other.name, (path as NSString).lastPathComponent)
        }
    }

    func testUnverifiedMainHiddenAndRepairedEvenOnSameBranch() throws {
        let project = AgentProject(name: "Demo", path: main)
        var old = AgentChatSession(provider: .claude, projectID: project.id, title: "Alt")
        old.workingCopy = try JSONDecoder().decode(AgentWorkingCopy.self, from: Data(
            #"{"kind":"mainFolder","path":"/demo/shop-thema","branch":"topic"}"#.utf8))
        XCTAssertNil(old.displayedWorkingCopy)
        let active = AgentChatSession(provider: .claude, projectID: project.id, title: "Neu")
        var workspace = AgentWorkspace(projects: [project], sessions: [old, active])
        let fresh = try observe([#"{"cwd":"/demo/shop-thema"}"#])
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(fresh, for: active.id, to: &workspace))
        var shared = fresh
        shared.source = .shared
        XCTAssertEqual(workspace.sessions[0].displayedWorkingCopy, shared)
        XCTAssertFalse(AgentSessionStore.applyWorkingCopy(fresh, for: active.id, to: &workspace))
    }

    func testNoBadgeForNonGitOrDeletedFolder() throws {
        var session = AgentChatSession(provider: .claude, projectID: UUID(), title: "Demo")
        for path in ["/demo/leer", "/demo/geloescht"] {
            session.workingCopy = try observe([#"{"cwd":"\#(path)"}"#], project: "/demo/leer")
            XCTAssertNil(session.displayedWorkingCopy)
            XCTAssertFalse(AgentWorkingCopyBadge.isConspicuous(try XCTUnwrap(session.workingCopy)))
        }
    }

    func testTailWithoutCompletePairFallsBackAndNeverAttributesAnothersWrite() throws {
        let first = try observe([shell, call("a", "Edit", tree + "/datei"), result("a")])
        var entry = WatchedSession(id: UUID(), provider: .claude, cwd: main, externalSessionID: "demo",
                                   transcriptURL: nil, lastTurnFinishedAt: nil)
        entry.cachedWorkingCopy = first
        let clipped = "...\n" + result("a")
        let fallback = AgentSessionRuntimeWatcher.workingCopy(in: clipped, entry: entry, gitLocation: git, resolve: { $0 })
        XCTAssertEqual(fallback, try observe([shell]))
        let project = AgentProject(name: "Demo", path: main)
        var reader = AgentChatSession(provider: .claude, projectID: project.id, title: "Lesen")
        reader.workingCopy = try observe([#"{"cwd":"/demo/shop-thema"}"#])
        let writer = AgentChatSession(provider: .claude, projectID: project.id, title: "Schreiben")
        var workspace = AgentWorkspace(projects: [project], sessions: [reader, writer])
        var changed = first
        changed.branch = "weiter"
        XCTAssertTrue(AgentSessionStore.applyWorkingCopy(changed, for: writer.id, to: &workspace))
        XCTAssertEqual(workspace.sessions[0].displayedWorkingCopy?.source, .shell)
        XCTAssertEqual(workspace.sessions[0].displayedWorkingCopy?.branch, "weiter")
        XCTAssertEqual(workspace.sessions[1].displayedWorkingCopy?.source, .write)
    }

    func testScratchAliasSidechainAndFailedResultDoNotDisplacePreviousWrite() throws {
        let earlier = [call("a", "Edit", tree + "/demo"), result("a")]
        let alias = call("b", "Write", "/demo/link/datei")
        let subagent = call("c", "Write", foreign + "/neu").replacingOccurrences(
            of: "{\"type\":\"assistant\"", with: "{\"isSidechain\":true,\"type\":\"assistant\"")
        let failed = result("d").replacingOccurrences(of: "\"is_error\":false", with: "\"error\":\"failed\"")
        let tail = earlier + [alias, result("b"), subagent, result("c"), call("d", "Edit", main + "/neu"), failed]
        let found = AgentWorkingLocationExtractor.location(in: tail.joined(separator: "\n"), provider: .claude) {
            $0 == "/demo/link/datei" ? "/private/tmp/demo/datei" : $0
        }
        XCTAssertEqual(found?.cwd, tree)
        XCTAssertEqual(found?.source, .write)
    }

    func testProjectInsideForeignCheckoutDoesNotClaimItsParent() throws {
        let copy = try observe([shell], project: main + "/vendor/fremd")
        XCTAssertEqual(copy.kind, .otherFolder)
        XCTAssertEqual(copy.path, main)
    }
}
