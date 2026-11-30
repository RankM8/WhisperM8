import XCTest
@testable import WhisperM8

/// Abgleich von Chat-Titel und Verknüpfung (WM8-145): pure Regel und die
/// Abweichungen, die `tickets board` zeigt.
final class TicketTitleCheckTests: XCTestCase {
    private let ole = UUID(uuidString: "B0096DCA-0000-4000-8000-000000000001")!
    private let ida = UUID(uuidString: "B0096DCA-0000-4000-8000-000000000002")!
    private let project = "/Users/g/repos/whisperm8"

    private func issue(_ title: String, linked: [String] = [], _ lookup: TicketLookup) -> TicketTitleIssue? {
        TicketTitleCheck.issue(title: title, chatID: ole, linked: linked, knownTeams: ["WM8"], lookup: { _ in lookup })
    }

    private func chat(_ id: UUID, _ title: String, running: Bool = true, path: String? = nil) -> TicketChat {
        TicketChat(id: id, title: title, projectName: "whisperm8", projectPath: path ?? project, state: .idle, isRunning: running)
    }

    private func find(_ tickets: [Ticket], _ chats: [TicketChat]) -> [TicketLinkIssue.Problem] {
        TicketLinkIssue.find(snapshot: TicketFixtures.snapshot(tickets), chats: chats, projectPath: project).map(\.problem)
    }

    // MARK: Nummer im Titel

    func testOnlyALeadingKeyOfAKnownTeamCounts() {
        func key(_ title: String) -> String? { TicketTitleCheck.leadingKey(in: title, knownTeams: ["WM8", "AB2"]) }
        XCTAssertEqual(key("WM8-12 Ole · Export"), "WM8-12")
        XCTAssertEqual(key("wm8-12: Export"), "WM8-12")
        XCTAssertEqual(key("AB2-7"), "AB2-7")
        XCTAssertNil(key("UTF-8 im Export"))
        XCTAssertNil(key("GPT-6 testen"))
        XCTAssertNil(key("Ole · WM8-12 prüfen"), "nur am Anfang")
        XCTAssertNil(key("WM8-12a Ole"))
        XCTAssertNil(key("WM8-12-alt"))
        XCTAssertNil(key("WM8 12"))
        XCTAssertNil(key(""))
    }

    // MARK: Regel

    func testMatchingLinkIsFineEvenWhenEndedOrWithMoreTickets() {
        let running = TicketFixtures.ticket(12, links: [TicketFixtures.link(ole)])
        XCTAssertNil(issue("WM8-12 Ole", linked: ["WM8-12", "WM8-40"], .open(running)))
        let handedOver = TicketFixtures.ticket(12, status: "Merge-bereit", links: [TicketFixtures.link(ole, active: false)])
        XCTAssertNil(issue("WM8-12 Ole", .open(handedOver)), "abgegeben, wartet auf den Merge")
        XCTAssertNil(issue("WM8-12 Ole", linked: ["WM8-40"], .open(handedOver)))
    }

    func testMissingAndOtherLink() {
        let foreign = TicketFixtures.ticket(12, links: [TicketFixtures.link(ida)])
        XCTAssertEqual(issue("WM8-12 Ole", .open(foreign)), .notLinked(key: "WM8-12"))
        XCTAssertEqual(issue("WM8-12 Ole", linked: ["WM8-40", "WM8-9"], .open(foreign)),
                       .otherLinked(key: "WM8-12", linked: ["WM8-9", "WM8-40"]))
    }

    func testClosedTicketInTheTitle() {
        XCTAssertEqual(issue("WM8-12 Ole", .closed(TicketFixtures.ticket(12, status: "Done"))),
                       .closed(key: "WM8-12", status: "Done"))
    }

    func testNothingIsClaimedWhenUnsure() {
        XCTAssertNil(issue("WM8-12 Ole", linked: ["WM8-40"], .unknown))
        XCTAssertNil(issue("Ole · Export", linked: ["WM8-40"], .open(TicketFixtures.ticket(40))), "ohne Nummer kein Hinweis")
        let links = (0..<TicketTitleCheck.loadedLinksLimit).map { TicketFixtures.link(UUID(), id: "att-\($0)") }
        XCTAssertNil(issue("WM8-12 Ole", .open(TicketFixtures.ticket(12, links: links))),
                     "genau acht geladene Verknüpfungen: Die gesuchte kann fehlen")
        XCTAssertEqual(issue("WM8-12 Ole", .open(TicketFixtures.ticket(12, links: Array(links.dropLast())))),
                       .notLinked(key: "WM8-12"))
    }

    func testForeignAttachmentsAlsoFillTheLimit() {
        var ticket = TicketFixtures.ticket(12, links: [TicketFixtures.link(ida)])
        ticket.mayMissLinks = true
        XCTAssertNil(issue("WM8-12 Ole", .open(ticket)), "acht geladen, einer davon nicht von uns")
    }

    func testTheLimitMatchesWhatTheBoardLoads() {
        XCTAssertTrue(LinearTicketSource.boardFields.contains("attachments(first: \(TicketTitleCheck.loadedLinksLimit),"))
    }

    // MARK: Abweichungen fürs Board

    func testFindsEveryKindForRunningChats() {
        let kai = UUID(), uma = UUID()
        let problems = find([
            TicketFixtures.ticket(1),
            TicketFixtures.ticket(2, links: [TicketFixtures.link(ida)]),
            TicketFixtures.ticket(3, status: "Done", links: [TicketFixtures.link(kai, active: false)]),
            TicketFixtures.ticket(4, status: "Done", links: [TicketFixtures.link(uma)]),
        ], [
            chat(ole, "WM8-1 Ole · nicht verknüpft"),
            chat(ida, "WM8-1 Ida · anderes Ticket"),
            chat(kai, "WM8-3 Kai · erledigt"),
            chat(uma, "Uma · hängt noch dran"),
        ])
        XCTAssertEqual(problems, [
            .closedStillLinked(key: "WM8-4", status: "Done"),
            .title(.otherLinked(key: "WM8-1", linked: ["WM8-2"])),
            .title(.notLinked(key: "WM8-1")),
            .title(.closed(key: "WM8-3", status: "Done")),
        ])
    }

    func testStoppedForeignAndUnknownAreLeftAlone() {
        XCTAssertEqual(find([TicketFixtures.ticket(1)], [
            chat(ole, "WM8-1 Ole", running: false),
            chat(ida, "WM8-1 Ida", path: "/Users/g/repos/anderes"),
        ]), [])
        XCTAssertEqual(find([], [chat(ole, "WM8-99 Ole")]), [], "nicht im Abzug: kann erledigt sein")
    }

    func testACutOffSnapshotOnlyClaimsWhatIsClosed() {
        let chats = [chat(ole, "WM8-1 Ole"), chat(ida, "WM8-2 Ida")]
        var snapshot = TicketFixtures.snapshot([
            TicketFixtures.ticket(1), TicketFixtures.ticket(2, status: "Done", links: [TicketFixtures.link(ida)]),
        ])
        snapshot.isComplete = false
        XCTAssertEqual(TicketLinkIssue.find(snapshot: snapshot, chats: chats, projectPath: project).map(\.problem), [
            .title(.closed(key: "WM8-2", status: "Done")),
            .closedStillLinked(key: "WM8-2", status: "Done"),
        ])
    }

    func testTwoChatsOnOneTicketAreNoIssue() {
        XCTAssertEqual(find([TicketFixtures.ticket(1, links: [TicketFixtures.link(ole), TicketFixtures.link(ida, id: "b")])],
                            [chat(ole, "WM8-1 Ole · Bau"), chat(ida, "WM8-1 Ida · Prüfung")]), [])
    }
}
