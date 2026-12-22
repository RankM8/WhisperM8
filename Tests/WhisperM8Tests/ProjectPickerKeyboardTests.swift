import Foundation
import XCTest
@testable import WhisperM8

/// Tastatur-Navigation der „Neuer Chat"-Ordnersuche: geklemmte Pfeiltasten
/// (kein Wrap) + Highlight-Normalisierung nach Filterwechsel. Reine Logik.
final class ProjectPickerKeyboardTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()
    private var order: [UUID] { [a, b, c] }

    // MARK: Suche und Auswahl unter „Neuer Chat“

    private func project(_ name: String, folder: String? = nil, branch: String? = "main") -> AgentProject {
        AgentProject(name: name, path: "/demo/repos/\(folder ?? name)", lastBranch: branch, createdManually: true)
    }

    func testRepoMatchesNameButNotCommonParentOrUnrelatedFolderName() {
        let repos = project("repos")
        let all = [project("Druck"), project("Karte", folder: "repo-karten", branch: nil), repos]
        XCTAssertEqual(ProjectPickerResults(projects: all, query: "  RePo\n").projects, [repos])
        XCTAssertEqual(ProjectPickerResults(projects: all, query: "  \n").projects, all)
        XCTAssertEqual(ProjectPickerResults(projects: all, query: "/repos/").projects, all)
    }

    func testExplicitHomePathFindsOnlyTheMatchingFolder() {
        let folded = AgentProject(name: "Druck", path: "~/repos/atelier", createdManually: true)
        let expanded = AgentProject(name: "Karte", path: ("~/repos/atelier-zwei" as NSString).expandingTildeInPath,
                                    createdManually: true)
        let all = [project("Papier"), folded, expanded]
        XCTAssertTrue(ProjectPickerResults(projects: all, query: "atelier").projects.isEmpty)
        XCTAssertEqual(ProjectPickerResults(projects: all, query: "~/repos/atelier").projects, [folded, expanded])
    }

    func testRemovedTargetCannotSilentlyRedirectReturn() {
        let first = project("Karte"), other = project("Papier")
        var keyboard = ProjectPickerKeyboard()
        keyboard.preferredID = other.id
        XCTAssertNil(keyboard.selection(in: [first]))
        keyboard.step(1, in: [first])
        XCTAssertEqual(keyboard.selection(in: [first]), first)
    }

    func testNameQualityOutranksBranchAndKeepsPickerOrderWithinRank() {
        let exact = project("Repo", branch: "repo")
        let prefix = project("repos"), another = project("Repo-A")
        let part = project("Karten-Repo", branch: "feature/repo")
        let branch = project("Druck", branch: "feat/Repo-Export")
        let all = [branch, part, prefix, another, exact]
        XCTAssertEqual(ProjectPickerResults(projects: all, query: "repo").projects,
                       [exact, prefix, another, part, branch])
    }

    func testSlashRetainsBranchSearchAndShowsPathForPathOnlyHit() {
        let path = project("Karte", folder: "feat/druck")
        let branch = project("Werkstatt", branch: "feat/Druck")
        let results = ProjectPickerResults(projects: [path, branch], query: "feat/druck")
        XCTAssertEqual(results.projects, [branch, path])
        XCTAssertEqual(results.subtitle(for: branch), branch.lastBranch)
        XCTAssertEqual(results.subtitle(for: path), path.path)
        XCTAssertEqual(ProjectPickerResults(projects: [path, branch], query: path.path).projects, [path])
        XCTAssertEqual(ProjectPickerResults(projects: [path, branch], query: "Druck").projects, [branch])
    }

    func testTypingResetsControllerAndArrowSelectionEvenWhenPreviousMatchRemains() {
        let weak = project("Druck", branch: "fix/repos"), best = project("repos")
        let all = [weak, best]
        var keyboard = ProjectPickerKeyboard()
        keyboard.preferredID = ProjectPickerKeyboard.normalize(weak.id, in: all.map(\.id))
        XCTAssertEqual(keyboard.selection(in: all), weak)
        keyboard.query = "repo"
        let hits = ProjectPickerResults(projects: all, query: keyboard.query).projects
        XCTAssertEqual(keyboard.selection(in: hits), best)
        keyboard.step(1, in: hits)
        XCTAssertEqual(keyboard.selection(in: hits), weak)
        keyboard.query = "repos"
        let refined = ProjectPickerResults(projects: all, query: keyboard.query).projects
        XCTAssertEqual(keyboard.selection(in: refined), best)
        keyboard.step(1, in: refined)
        keyboard.step(-1, in: refined)
        XCTAssertEqual(keyboard.selection(in: refined), best)
        keyboard.query = "kein Treffer"
        let empty = ProjectPickerResults(projects: all, query: keyboard.query).projects
        keyboard.step(1, in: empty)
        XCTAssertNil(keyboard.selection(in: empty))
    }

    func testWorktreeKeepsItsTargetEvenWhenParentIsNotAMatch() throws {
        let main = project("Nordgrat")
        var child = project("Nordgrat-Layout", branch: "feat/Seitenrand")
        child.parentProjectID = main.id
        let parents = AgentProjectDisplay.parentByProjectID(projects: [child, main])
        let order = AgentProjectDisplay.pickerOrder(mainProjects: [main], allProjects: [child, main], parents: parents)
        XCTAssertEqual(ProjectPickerResults(projects: order, query: "").projects, [main, child])
        var keyboard = ProjectPickerKeyboard()
        for term in ["Layout", "Seitenrand", "feat/Seitenrand", "/repos/Nordgrat-Layout"] {
            keyboard.query = term
            let hits = ProjectPickerResults(projects: order, query: keyboard.query).projects
            XCTAssertEqual(hits, [child])
            let target = try XCTUnwrap(keyboard.selection(in: hits))
            XCTAssertEqual(target.id, child.id)
            XCTAssertEqual(target.path, child.path)
            XCTAssertEqual(AgentProjectDisplay.displayProjectID(target.id, parents: parents), main.id)
        }
    }

    // MARK: move

    func testMoveDownAdvancesByOne() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: a, in: order, direction: 1), b)
    }

    func testMoveUpGoesBackByOne() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: b, in: order, direction: -1), a)
    }

    func testMoveDownClampsAtBottom() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: c, in: order, direction: 1), c)
    }

    func testMoveUpClampsAtTop() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: a, in: order, direction: -1), a)
    }

    func testMoveFromNilDownReturnsFirst() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: nil, in: order, direction: 1), a)
    }

    func testMoveFromNilUpReturnsLast() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: nil, in: order, direction: -1), c)
    }

    func testMoveOnEmptyReturnsNil() {
        XCTAssertNil(ProjectPickerKeyboard.move(from: a, in: [], direction: 1))
    }

    func testMoveWithUnknownCurrentDownReturnsFirst() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: UUID(), in: order, direction: 1), a)
    }

    func testMoveWithUnknownCurrentUpReturnsLast() {
        XCTAssertEqual(ProjectPickerKeyboard.move(from: UUID(), in: order, direction: -1), c)
    }

    // MARK: normalize

    func testNormalizeKeepsValidSelection() {
        XCTAssertEqual(ProjectPickerKeyboard.normalize(b, in: order), b)
    }

    func testNormalizeResetsToFirstWhenSelectionRemoved() {
        XCTAssertEqual(ProjectPickerKeyboard.normalize(UUID(), in: order), a)
    }

    func testNormalizeResetsToFirstWhenNil() {
        XCTAssertEqual(ProjectPickerKeyboard.normalize(nil, in: order), a)
    }

    func testNormalizeOnEmptyReturnsNil() {
        XCTAssertNil(ProjectPickerKeyboard.normalize(a, in: []))
    }
}
