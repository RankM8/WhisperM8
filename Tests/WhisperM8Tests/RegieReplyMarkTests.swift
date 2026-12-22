import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class RegieReplyMarkTests: XCTestCase {
    func testOnlyInboxMarksAnUnreadReply() throws {
        let project = AgentProject(name: "Nordgrat", path: "/demo/nordgrat", createdManually: true)
        let chat = AgentChatSession(provider: .claude, projectID: project.id, title: "Kartenlegende", createdManually: true)
        let runtime = AgentSessionRuntimeStatusStore()
        runtime.setStatus(.idle, for: chat.id)
        let reply = RegieReply(chat: chat.id, message: UUID())
        var state = RegieReadState()
        state.finished(reply)
        func mailRow() -> RegieMailRow {
            RegieMailRow(chat: chat, project: project, kind: .ready, selected: false,
                         exact: state.unread[chat.id], pick: { _ in }, read: { _, _ in }, menu: { _ in AnyView(EmptyView()) })
        }
        let unread = mailRow()
        state.read(reply)
        let read = mailRow()
        XCTAssertNotEqual(unread, read)
        let suite = "ReplyMarkTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: PreferenceKeys.ticketBoardEnabled)
        let view = VStack(spacing: 4) {
            PinnedSessionRow(session: chat, project: project, isSelected: false, statusStore: runtime,
                             inWorkspace: true, onSelect: {}, onClose: {})
            SessionListButton(session: chat, isSelected: false, isOpenTab: true, accentColorHex: nil,
                              statusStore: runtime, isAutoRenaming: false, onSelect: {}, onClose: {})
            Divider()
            unread
            read
        }.defaultAppStorage(defaults).background(AgentTheme.sidebar)
        for appearance in ViewSnapshotRenderer.Appearance.allCases {
            let png = try ViewSnapshotRenderer.pngData(view, size: CGSize(width: 320, height: 200), appearance: appearance)
            let filter = ProcessInfo.processInfo.environment["WHISPERM8_SNAPSHOT_ONLY"] ?? ""
            if let folder = ProcessInfo.processInfo.environment["WHISPERM8_SNAPSHOT_DIR"], !folder.isEmpty,
               filter.isEmpty || "regie-antwortpunkt".contains(filter) {
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("regie-antwortpunkt-\(appearance.rawValue).png"))
            }
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
            // Rechts stehen die grauen Statuspunkte und der blaue Postfachpunkt, links die Projektlogos.
            let x = bitmap.pixelsWide * 3 / 4
            let blueRows = (0..<bitmap.pixelsHigh).filter { row in
                (x..<bitmap.pixelsWide).contains { col in
                    guard let color = bitmap.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { return false }
                    return color.blueComponent > 0.85 && color.redComponent < 0.25 && color.greenComponent < 0.75
                }
            }
            XCTAssertFalse(blueRows.isEmpty)
            XCTAssertTrue(blueRows.allSatisfy { (bitmap.pixelsHigh * 2 / 5 ..< bitmap.pixelsHigh * 3 / 5).contains($0) })
        }
    }
}
