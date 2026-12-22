import XCTest
@testable import WhisperM8

final class RegieTests: XCTestCase {
    @MainActor
    func testOneInactiveNameAndOpenTabsAreNotHiddenByAFold() {
        let project = UUID()
        let rows = ["First", "Second"].map { AgentChatSession(provider: .claude, projectID: project, title: $0, status: .closed) }
        var blocks = SidebarProjectBlocks(stopped: [rows[0]])
        XCTAssertFalse(ProjectChatGroup.needsStoppedFold(blocks.stopped, openTabs: []))
        XCTAssertEqual(ProjectChatGroup.defaultVisibleRowIDs(blocks: blocks, scope: .active, isSearching: false,
            selectedSessionID: nil, stoppedFoldOverride: false), [rows[0].id])
        blocks.stopped = rows
        XCTAssertTrue(ProjectChatGroup.needsStoppedFold(rows, openTabs: []))
        XCTAssertEqual(ProjectChatGroup.defaultVisibleRowIDs(blocks: blocks, scope: .active, isSearching: false,
            selectedSessionID: nil, openTabs: Set(rows.map(\.id))), rows.map(\.id))
    }

    func testHistoryExcludesPinnedAndWorkspaceChats() {
        let project = AgentProject(name: "Example", path: "/example", createdManually: true)
        let chats = (0..<4).map { AgentChatSession(provider: .claude, projectID: project.id, title: "Chat \($0)",
            status: .closed, createdManually: true) }
        let scope = SidebarScopeFilter(scope: .active, runningSessionIDs: [], openTabIDs: [chats[0].id], now: Date(), recentWindow: 0)
        let result = AgentSidebarModelBuilder.snapshot(workspace: .init(projects: [project], sessions: chats),
            pinnedSessionIDs: [chats[1].id], scope: scope, layout: .grouped, query: "", flatVisibleLimit: 50,
            selectedSessionID: nil, gridWorkspaces: [AgentGridWorkspace(slots: [chats[2].id])], remainingOnly: true)
        XCTAssertEqual(result.olderByProject[project.id], [chats[3].id])
    }

    func testArrivalDoesNotReorderOrWidenTheRound() {
        let a = RegieCase(id: UUID(), kind: .question)
        let b = RegieCase(id: UUID(), kind: .question)
        let c = RegieCase(id: UUID(), kind: .failure)
        let d = RegieCase(id: UUID(), kind: .reply, message: UUID())
        let e = RegieCase(id: UUID(), kind: .question)
        var round = RegieRound(entries: [a,b,c], cursor: a.id)
        let live = [e,b,a,c,d]
        round.include([e])
        XCTAssertEqual(round.entries, [a,b,e,c])
        XCTAssertEqual(round.incoming(live), [d])
        XCTAssertEqual(round.next(live), b)
        XCTAssertEqual(round.next([c]), c)
        XCTAssertEqual(round.cursor, a.id)
    }

    @MainActor
    func testPreviewTasksNeverStartARealScheduler() async {
        let model = RegieExample.planned
        let examples = model.snapshot.overviews
        XCTAssertEqual(examples.count, 2)
        XCTAssertTrue(examples.allSatisfy { !$0.task.catchUp && $0.task.permissions.access == .readOnly })
        guard let task = examples.first else { return XCTFail("missing example") }
        let failure = await model.runNow(task.id)
        XCTAssertNotNil(failure)
        XCTAssertEqual(model.snapshot.overviews, examples)
    }

    @MainActor
    func testRepeatedQuestionIsANewCase() {
        let chat = UUID()
        let store = AgentSessionRuntimeStatusStore()
        store.setStatus(.awaitingInput, for: chat)
        func cases() -> [RegieCase] {
            RegieCase.cases(ids: [chat], status: store.statuses, unread: [:], events: store.attentionEvents)
        }
        var round = RegieRound(entries: cases())
        store.setStatus(.awaitingInput, for: chat)
        XCTAssertTrue(round.incoming(cases()).isEmpty)
        store.setStatus(.working, for: chat)
        store.setStatus(.awaitingInput, for: chat)
        XCTAssertTrue(round.remaining(cases()).isEmpty)
        XCTAssertEqual(round.incoming(cases()).count, 1)
        round.include(round.incoming(cases()))
        XCTAssertEqual(round.entries.count, 1)
        XCTAssertEqual(round.remaining(cases()), cases())
    }

    func testNextSkipsFoldedAndControllerUsesSameRows() {
        let p = UUID()
        let a = AgentChatSession(provider: .claude, projectID: p, title: "First")
        let b = AgentChatSession(provider: .claude, projectID: p, title: "Second")
        let c = AgentChatSession(provider: .claude, projectID: p, title: "Third")
        let entries = [RegieCase(id: a.id, kind: .question), RegieCase(id: b.id, kind: .failure)]
        let view = RegieMailProjection(round: RegieRound(entries: entries), pending: [],
            rows: [.question: [a], .failure: [b], .working: [c]], marks: [], byID: [:], projects: [:], remaining: entries)
        XCTAssertEqual(view.next(collapsed: [.question])?.id, b.id)
        XCTAssertEqual(view.visibleChats(collapsed: [.question]).map(\.id), [b.id,c.id])
        XCTAssertNil(view.next(collapsed: [.question,.failure]))
    }

    func testReplacementDoesNotInheritPreviewApproval() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("report.md")
        try Data("before".utf8).write(to: file)
        let approved = try RegieLocalText.Target(file)
        XCTAssertEqual(try RegieLocalText.read(approved.url, expected: approved), "before")
        try FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("old.md"))
        try Data("after".utf8).write(to: file)
        XCTAssertThrowsError(try RegieLocalText.read(approved.url, expected: approved))
    }

    func testNewerReplyCannotBeReadByOlderReader() throws {
        let a = RegieReply(chat: UUID(), message: UUID())
        let b = RegieReply(chat: a.chat, message: UUID())
        var state = RegieReadState()
        state.finished(a); state.toggle(a); state.finished(b); state.read(a)
        XCTAssertEqual(state.unread[a.chat], b.message)
        XCTAssertEqual(state.saved, [a])
        state.read(b); state.finished(b)
        XCTAssertTrue(state.unread.isEmpty)
        let restored = try JSONDecoder().decode(RegieReadState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
    }

    func testStableRoundAndSeparateArrivals() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let first = RegieCase.cases(ids: [a,b,c,a], status: [b:.errored,c:.awaitingInput], unread: [a:UUID(),b:UUID()])
        XCTAssertEqual(first.map(\.id), [c,b,a])
        let round = RegieRound(entries:first, cursor:c)
        let new = RegieCase(id:d,kind:.question)
        let changed = [new,first[1],first[2]]
        XCTAssertEqual(round.incoming(changed), [new])
        XCTAssertEqual(round.next(changed)?.id, b)
        XCTAssertNil(round.next([new]))
        XCTAssertEqual(round.cursor, c)
    }

    func testBookmarkNeverFallsForward() {
        let item = AgentChatMessage(id:UUID(),role:.assistant,timestamp:Date(),blocks:[.text("ready")])
        let follow = AgentChatMessage(id:UUID(),role:.user,timestamp:Date(),blocks:[.text("next")])
        XCTAssertEqual(RegieReply.resolve(in:[item,follow],exact:item.id),item)
        XCTAssertNil(RegieReply.resolve(in:[item,follow],exact:nil))
        XCTAssertNil(RegieReply.resolve(in:[item],exact:UUID()))
    }

    @MainActor
    func testHtmlPolicyPrecedesFileContent() {
        let body = "<h1>Example</h1>"
        let html = RegieHTML.document(body)
        XCTAssertTrue(html.components(separatedBy: body)[0].contains("default-src 'none'"))
        XCTAssertTrue(html.contains("form-action 'none'"))
        XCTAssertTrue(html.contains("base-uri 'none'"))
        XCTAssertTrue(html.contains("img-src data:"))
    }

    func testPhotoReaderOnlyAcceptsDecodableImages() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not a photo".utf8).write(to:file)
        XCTAssertThrowsError(try RegieMedia.photo(file))
        let png = try XCTUnwrap(Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to:file)
        let image = try RegieMedia.photo(file)
        XCTAssertEqual(image.width,1)
    }

    func testFileReaderRejectsSymlinkBinaryAndOversize() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notes.md"), link = dir.appendingPathComponent("link.md")
        try Data("# Test".utf8).write(to:file)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertEqual(try RegieLocalText.read(file),"# Test")
        XCTAssertThrowsError(try RegieLocalText.read(link))
        XCTAssertThrowsError(try RegieLocalText.read(dir))
        try Data([0,3]).write(to:file)
        XCTAssertThrowsError(try RegieLocalText.read(file))
        try Data(repeating:65,count:RegieLocalText.byteLimit+1).write(to:file)
        XCTAssertThrowsError(try RegieLocalText.read(file))
    }

    func testSettingsAndProfileCoverage() {
        for profile in AppUsageProfile.allCases {
            for reveal in [true,false] {
                let pages = RegieSettings.groups(for:profile,reveal:reveal,query:"").flatMap(\.pages)
                let previous = SettingsNavigation.pageGroups(for:profile,revealAgentPages:reveal).flatMap(\.pages)
                XCTAssertEqual(Set(pages), Set(previous))
                XCTAssertEqual(pages.count, previous.count)
                XCTAssertEqual(pages.count, profile == .full || reveal ? 22 : 12)
            }
        }
        XCTAssertTrue(RegieSettings.groups(for:.full,reveal:false,query:"Linear").flatMap(\.pages).contains(.tickets))
        XCTAssertFalse(RegieSettings.groups(for:.dictationRaw,reveal:false,query:"Linear").flatMap(\.pages).contains(.tickets))
    }

    func testReadingChatDefaultsDoesNotMigrateTheProfile() throws {
        let name = "regie-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = AppPreferences(defaults: defaults)
        prefs.codexPostProcessingModelRaw = "example-model"
        prefs.codexReasoningEffortRaw = "high"
        prefs.codexServiceTierRaw = "priority"
        XCTAssertEqual(prefs.regieChatModel, "example-model")
        XCTAssertEqual(prefs.regieChatEffort, "high")
        XCTAssertEqual(prefs.regieChatTier, "priority")
        for key in ["regieChatModel", "regieChatEffort", "regieChatTier"] { XCTAssertNil(defaults.object(forKey: key)) }
        defaults.set("low", forKey: "regieChatEffort")
        XCTAssertEqual(prefs.regieChatEffort, "low")
        XCTAssertEqual(prefs.codexReasoningEffortRaw, "high")
    }

    func testExistingRegiePreferencesKeepTheirStorageNamesAndOverrides() throws {
        let name = "regie-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // Absichtlich die bisherigen Rohschlüssel: simuliert das schon benutzte Profil.
        defaults.set("existing-model", forKey: "regieChatModel")
        defaults.set("high", forKey: "regieChatEffort")
        defaults.set("priority", forKey: "regieChatTier")
        defaults.set(true, forKey: "regieTabsVisible")
        let prefs = AppPreferences(defaults: defaults)
        prefs.codexPostProcessingModelRaw = "other-model"
        prefs.codexReasoningEffortRaw = "low"
        prefs.codexServiceTierRaw = "standard"
        prefs.initializeRegieDefaults()
        XCTAssertEqual(prefs.regieChatModel, "existing-model")
        XCTAssertEqual(prefs.regieChatEffort, "high")
        XCTAssertEqual(prefs.regieChatTier, "priority")
        XCTAssertTrue(defaults.bool(forKey: PreferenceKeys.regieTabsVisible))
        XCTAssertEqual(prefs.codexPostProcessingModelRaw, "other-model")
        XCTAssertEqual(prefs.codexReasoningEffortRaw, "low")
        XCTAssertEqual(prefs.codexServiceTierRaw, "standard")
    }

    func testChatDefaultsOnlySeedOnce() throws {
        let name = "regie-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        let prefs = AppPreferences(defaults:defaults)
        prefs.codexReasoningEffortRaw = "high"
        prefs.initializeRegieDefaults(); prefs.codexReasoningEffortRaw = "low"; prefs.initializeRegieDefaults()
        XCTAssertEqual(prefs.regieChatEffort,"high")
        XCTAssertEqual(prefs.codexReasoningEffortRaw,"low")
    }

    func testTicketSearchAndWorkspaceCount() {
        let project = AgentProject(name:"Example",path:"/example",createdManually:true)
        let session = AgentChatSession(provider:.claude,projectID:project.id,title:"Example",createdManually:true)
        let space = AgentGridWorkspace(slots:[session.id])
        let result = AgentSidebarModelBuilder.snapshot(workspace:.init(projects:[project],sessions:[session]),
            pinnedSessionIDs:[],scope:.all,layout:.flat,query:"ABC-7",flatVisibleLimit:50,selectedSessionID:nil,
            gridWorkspaces:[space],additionalMatches:[session.id],remainingOnly:true)
        XCTAssertEqual(result.visibleFlatSessions.map(\.id),[session.id]); XCTAssertEqual(result.scopeCounts.all,0)
    }
}
