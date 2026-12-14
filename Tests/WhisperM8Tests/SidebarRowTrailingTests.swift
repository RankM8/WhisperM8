import AppKit
import SwiftUI
import XCTest
@testable import WhisperM8

/// Rechts in der Chat-Zeile der Seitenleiste stehen Zeit oder Nutzungsgrenze.
/// Ein langer Titel darf sie nicht überdecken, und sie dürfen weder das Symbol
/// verschieben noch aus der Zeile ragen. Geprüft am gezeichneten Bild.
@MainActor
final class SidebarRowTrailingTests: XCTestCase {
    private static let longTitle = "Buchhaltung: Belege prüfen, abgleichen und für den Abschluss vorbereiten"
    private static let widths: [CGFloat] = [SidebarWidthResolver.minWidth, 354]

    private enum Row: CaseIterable { case project, subagent, pinned, workspace }
    /// Subagents am Chip der Zeile.
    private var children = (total: 0, running: 0, errored: 0, unread: 0)
    /// Platz im Workspace an der angehefteten Zeile.
    private var slotBadge: String? = "S2"

    private func session(_ title: String, limit: AgentUsageLimit? = nil) -> AgentChatSession {
        var session = AgentChatSession(provider: .claude, projectID: UUID(), title: title)
        session.createdManually = true
        session.status = .closed
        session.lastActivityAt = Date().addingTimeInterval(-3 * 24 * 3600 - 60)
        session.usageLimit = limit
        return session
    }

    /// Überfahren oder ausgewählt: Dann steht rechts der Schließen-Knopf.
    private enum Pointer { case none, hover, selected }

    @ViewBuilder
    private func view(_ row: Row, _ session: AgentChatSession, pointer: Pointer = .none) -> some View {
        let store = AgentSessionRuntimeStatusStore()
        switch row {
        case .project, .subagent:
            SessionListButton(session: session, isSelected: pointer == .selected, isOpenTab: false, accentColorHex: nil,
                              statusStore: store, isAutoRenaming: false, indentAsSubagent: row == .subagent,
                              runningChildCount: children.running, erroredChildCount: children.errored,
                              unreadChildCount: children.unread, childCount: children.total,
                              onSelect: {}, onClose: {}, isHovered: pointer == .hover)
        case .pinned, .workspace:
            PinnedSessionRow(session: session, project: nil, isSelected: pointer == .selected, statusStore: store,
                             slotBadge: row == .pinned ? slotBadge : nil, inWorkspace: row == .workspace,
                             runningChildCount: children.running, erroredChildCount: children.errored,
                             unreadChildCount: children.unread, childCount: children.total, onSelect: {}, onClose: {},
                             isHovered: pointer == .hover)
        }
    }

    private func bitmap(_ row: Row, _ session: AgentChatSession, width: CGFloat,
                        pointer: Pointer = .none) throws -> NSBitmapImageRep {
        let data = try ViewSnapshotRenderer.pngData(
            view(row, session, pointer: pointer), size: CGSize(width: width, height: 26), appearance: .light,
            scale: 2, settle: 0.02)
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }

    /// Wie viele Pixel sich im Streifen `points` (in pt) unterscheiden.
    private func differences(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, points: Range<CGFloat>) -> Int {
        var count = 0
        for x in Int(points.lowerBound * 2)..<Int(points.upperBound * 2) {
            for y in 0..<a.pixelsHigh where a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) { count += 1 }
        }
        return count
    }

    /// Breite des rechten Bereichs, am Bild mit kurzem Titel abgelesen: von
    /// rechts bis zur ersten Lücke von 6 pt. Welche Fassung der Text hat,
    /// hängt von Region und Uhrzeit ab; Wortabstände sind schmaler.
    private func trailingWidth(_ image: NSBitmapImageRep, end: CGFloat) -> CGFloat {
        let background = image.colorAt(x: 0, y: 0)
        func isEmpty(_ x: Int) -> Bool {
            !(0..<image.pixelsHigh).contains { image.colorAt(x: x, y: $0) != background }
        }
        var first = Int(end * 2), gap = 0, x = first - 1, found = false
        while x >= 0, gap < 12 || !found {
            if isEmpty(x) { gap += 1 } else { (first, gap, found) = (x, 0, true) }
            x -= 1
        }
        return found ? end - CGFloat(first) / 2 : 0
    }

    private func assertTrailingStaysClear(_ row: Row, limit: AgentUsageLimit?, width: CGFloat,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let name = "\(row), \(Int(width)) pt"
        let short = try bitmap(row, session("Ole", limit: limit), width: width)
        let long = try bitmap(row, session(Self.longTitle, limit: limit), width: width)
        let end = width - 16
        let trailing = trailingWidth(short, end: end)
        XCTAssertGreaterThan(trailing, 20, "\(name): Rechts steht Text", file: file, line: line)
        XCTAssertLessThan(trailing, width / 2 + 40, "\(name): Nur der rechte Bereich", file: file, line: line)
        XCTAssertEqual(differences(short, long, points: (end - trailing)..<end), 0,
                       "\(name): Der Titel überdeckt den rechten Bereich", file: file, line: line)
        let icon: CGFloat = row == .subagent ? 62 : (row == .pinned ? 32 : 46)
        XCTAssertEqual(differences(short, long, points: 0..<icon), 0,
                       "\(name): Das Symbol verrutscht", file: file, line: line)
        // Rechter Rand der Zeile: nur Hintergrund, es ragt nichts hinaus.
        let background = long.colorAt(x: 0, y: 0)
        for x in Int((width - 12) * 2)..<long.pixelsWide {
            for y in 0..<long.pixelsHigh where long.colorAt(x: x, y: y) != background {
                return XCTFail("\(name): Der rechte Bereich ragt aus der Zeile", file: file, line: line)
            }
        }
    }

    private func assertAllRowsStayClear(limit: AgentUsageLimit?, file: StaticString = #filePath, line: UInt = #line) throws {
        for width in Self.widths {
            for row in Row.allCases {
                try assertTrailingStaysClear(row, limit: limit, width: width, file: file, line: line)
            }
        }
    }

    func testWorkspaceAndProjectAlignSelectionAndTitle() throws {
        let chat = session("Bergtour")
        for width in Self.widths {
            let project = try bitmap(.project, chat, width: width, pointer: .selected)
            let workspace = try bitmap(.workspace, chat, width: width, pointer: .selected)
            XCTAssertEqual(differences(project, workspace, points: 0..<33), 0, "Auswahlmarke und Einzug")
            XCTAssertEqual(differences(project, workspace, points: 49..<125), 0, "Gleicher Titelanfang")
        }
    }

    func testALongTitleLeavesTheTimeAlone() throws {
        try assertAllRowsStayClear(limit: nil)
    }

    func testALongTitleLeavesTheUsageLimitAlone() throws {
        for continues in [false, true] {
            try assertAllRowsStayClear(limit: AgentUsageLimit(
                resetsAt: Date().addingTimeInterval(3600), kind: "five_hour", since: nil, autoContinues: continues))
        }
    }

    /// An einem anderen Tag steht das Datum dabei; in der schmalsten Leiste
    /// wäre der ganze Text breiter als der Platz neben dem Titel.
    func testALimitWithADateStaysInTheRow() throws {
        try assertAllRowsStayClear(limit: AgentUsageLimit(
            resetsAt: Date().addingTimeInterval(5 * 24 * 3600), kind: "seven_day", since: nil, autoContinues: true))
    }

    private func hasInk(_ image: NSBitmapImageRep, points: Range<CGFloat>) -> Bool {
        let background = image.colorAt(x: 0, y: 0)
        return (Int(points.lowerBound * 2)..<Int(points.upperBound * 2)).contains { x in
            (0..<image.pixelsHigh).contains { image.colorAt(x: x, y: $0) != background }
        }
    }

    /// Die vollste Zeile (Arbeitsordner, BG oder Platz im Workspace, Chip,
    /// Limit mit Datum) mit jedem Chip: Nichts ragt hinaus, rechts steht immer
    /// etwas, und neben einem schmalen Chip bleibt der Titel lesbar.
    func testACrowdedRowFitsWithEveryChip() throws {
        let limit = AgentUsageLimit(resetsAt: Date().addingTimeInterval(5 * 24 * 3600), kind: "seven_day",
                                    since: nil, autoContinues: true)
        let width = SidebarWidthResolver.minWidth
        for row in [Row.project, .pinned, .workspace] {
            var chat = session("MMMMMMMMMMMMMMMMMMMMMMMM", limit: limit)
            chat.workingCopy = AgentWorkingCopy(kind: .worktree, path: "/p/export", name: "export", branch: "export")
            if row == .project { chat.kind = .backgroundChat }
            for running in [0, 1, 3, 4, 12] {
                for errored in [0, 1, 12] {
                    for unread in [0, 1] {
                        children = (total: 24, running: running, errored: errored, unread: unread)
                        let name = "\(row), läuft \(running), Fehler \(errored), ungelesen \(unread)"
                        let image = try bitmap(row, chat, width: width)
                        XCTAssertFalse(hasInk(image, points: (width - 15)..<width), "\(name): ragt rechts hinaus")
                        XCTAssertFalse(hasInk(image, points: 0..<15), "\(name): ragt links hinaus")
                        XCTAssertTrue(hasInk(image, points: (width - 28)..<(width - 16)), "\(name): rechts steht nichts")
                        guard !SubagentChildrenChip.isWide(running: running, errored: errored) else { continue }
                        // Titel beginnt hinter Symbol und Abstand; die ersten
                        // rund 30 pt der 44 tragen mindestens zwei Buchstaben.
                        let start: CGFloat = row == .pinned ? 37 : 55
                        XCTAssertTrue(hasInk(image, points: start..<(start + 8)), "\(name): Titel fehlt")
                        XCTAssertTrue(hasInk(image, points: (start + 18)..<(start + 30)), "\(name): Titel zu kurz")
                    }
                }
            }
        }
    }

    /// Ein einzelner ungelesener Subagent kostet den Titel seinen Platz nicht.
    func testASmallChipKeepsTheTitleReadable() throws {
        XCTAssertFalse(SubagentChildrenChip.isWide(running: 0, errored: 0))
        XCTAssertFalse(SubagentChildrenChip.isWide(running: 1, errored: 0))
        XCTAssertFalse(SubagentChildrenChip.isWide(running: 0, errored: 2))
        XCTAssertTrue(SubagentChildrenChip.isWide(running: 4, errored: 0))
        XCTAssertTrue(SubagentChildrenChip.isWide(running: 1, errored: 1))
    }

    /// Rechtes Ende des Titels in pt: die letzte Spalte vor `end` mit Schrift.
    /// Hintergrund ist, was in derselben Spalte ganz oben steht.
    private func inkEnd(_ image: NSBitmapImageRep, before end: CGFloat) -> CGFloat {
        var x = Int(end * 2) - 1
        while x > 0 {
            let top = image.colorAt(x: x, y: 1)
            if (2..<(image.pixelsHigh - 2)).contains(where: { image.colorAt(x: x, y: $0) != top }) { break }
            x -= 1
        }
        return CGFloat(x + 1) / 2
    }

    /// Überfahren und Auswahl zeigen rechts den Schließen-Knopf. Der Titel
    /// behält dabei seine Breite: Er springt nicht, wenn die Maus über die
    /// Liste fährt. Wo vorher Zeit oder Limit standen, bleibt es leer.
    func testHoverAndSelectionKeepTheTitleWidth() throws {
        // Ohne Platz-Marke: Sie steht zwischen Titel und rechtem Bereich.
        slotBadge = nil
        let limits: [AgentUsageLimit?] = [nil, AgentUsageLimit(
            resetsAt: Date().addingTimeInterval(3600), kind: "five_hour", since: nil, autoContinues: false)]
        for width in Self.widths {
            for row in Row.allCases {
                for limit in limits {
                    let name = "\(row), \(Int(width)) pt, \(limit == nil ? "Zeit" : "Limit")"
                    // Rechter Rand: 8 + 8 pt, an der angehefteten Zeile 10 + 8.
                    let end = width - (row == .pinned ? 18 : 16)
                    // Mindestens der Knopf; meist breiter („vor 3 Tagen“, Limit).
                    let trailing = max(17, trailingWidth(
                        try bitmap(row, session("Ole", limit: limit), width: width), end: end))
                    let still = try bitmap(row, session(Self.longTitle, limit: limit), width: width)
                    let titleEnd = inkEnd(still, before: end - trailing)
                    for pointer in [Pointer.hover, .selected] {
                        let image = try bitmap(row, session(Self.longTitle, limit: limit), width: width, pointer: pointer)
                        // Zwischen Titel und Knopf (16 pt am rechten Rand) nur Hintergrund.
                        XCTAssertEqual(inkEnd(image, before: end - 17), inkEnd(image, before: end - trailing),
                                       "\(name), \(pointer): Der Titel rückt in den Platz von Zeit oder Limit")
                        // Fett gesetzt (Auswahl) kürzt der Titel höchstens ein
                        // Zeichen samt Wortabstand früher („prüfen, F…“ zu „prüfen,…“).
                        let tolerance: CGFloat = pointer == .hover ? 1 : 12
                        XCTAssertEqual(inkEnd(image, before: end - trailing), titleEnd, accuracy: tolerance,
                                       "\(name), \(pointer): Der Titel springt")
                        // Gegen die Zeilenfarbe derselben Spalte: Die Zeile ist eingefärbt.
                        XCTAssertGreaterThan(inkEnd(image, before: end), end - 16, "\(name), \(pointer): Kein Knopf")
                    }
                }
            }
        }
    }

    /// In enger Zeile bleibt unterscheidbar, ob Claude selbst weitermacht:
    /// anderes Zeichen, und VoiceOver sagt es.
    func testAContinuingLimitLooksDifferentInTheShortestForm() throws {
        func limit(_ continues: Bool) -> AgentUsageLimit {
            AgentUsageLimit(resetsAt: Date().addingTimeInterval(3600), kind: "five_hour", since: nil,
                            autoContinues: continues)
        }
        func image(_ view: some View) throws -> Data {
            try ViewSnapshotRenderer.pngData(view, size: CGSize(width: 14, height: 14), appearance: .light, scale: 2,
                                             settle: 0.02)
        }
        XCTAssertNotEqual(try image(UsageLimitMark(size: 9, continues: true)), try image(UsageLimitMark(size: 9)))
        let resets = try XCTUnwrap(limit(true).resetsAt)
        XCTAssertNotEqual(AgentUsageLimitText.label(limit(true)), AgentUsageLimitText.label(limit(false)))
        XCTAssertTrue(AgentUsageLimitText.label(limit(true)).contains(AgentUsageLimitText.clock(resets)))
    }

    /// Unter dem Schließen-Knopf ruht der Status-Punkt: An einer ausgewählten,
    /// arbeitenden Zeile liefe sonst ein unsichtbarer Puls (Core Animation).
    func testACoveredStatusDoesNotPulse() throws {
        try XCTSkipUnless(AgentStatusPulse.softEnabled && !AgentStatusPulse.continuousEnabled, "Sanfter Puls ist aus")
        func pulses(_ view: some View) -> Int {
            let host = NSHostingView(rootView: view.frame(width: 60, height: 26))
            host.frame = CGRect(x: 0, y: 0, width: 60, height: 26)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            func count(_ view: NSView) -> Int {
                (view is SoftPulseRingView ? 1 : 0) + view.subviews.reduce(0) { $0 + count($1) }
            }
            return count(host)
        }
        for status in [AgentSessionRuntimeStatus.working, .awaitingInput] {
            for covered in [false, true] {
                let row = SidebarRowTrailing(showsClose: covered, closeIcon: "xmark", closeHelp: "Archive", onClose: {}) {
                    AgentStatusIndicator(status: status)
                }
                XCTAssertEqual(pulses(row), covered ? 0 : 1, "\(status), verdeckt: \(covered)")
            }
        }
    }
}
