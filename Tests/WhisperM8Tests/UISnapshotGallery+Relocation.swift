import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    static func relocationFixtures() -> [Fixture] {
        let a = AgentProject(name: "Atlas", path: "/demo/atlas")
        let b = AgentProject(name: "Garden", path: "/demo/garden")
        let chats = ["Outline", "Draft", "Research", "Illustrations", "Launch plan", "Editing", "Cover", "Notes"].enumerated().map { i, title in
            AgentChatSession(provider: .claude, projectID: i.isMultiple(of: 2) ? a.id : b.id,
                             title: title, claudeProfileName: i == 2 ? "Workshop" : nil, gptProfileName: i == 0 ? "Studio" : (i == 1 ? "Desk" : nil))
        }
        let inventory = ChatRelocation.Inventory(workspace: AgentWorkspace(projects: [a,b], sessions: chats),
            running: Set(chats.dropFirst().map(\.id)), tabs: [chats[0].id], pins: [],
            spaces: [.init(name: "Editorial", slots: [chats[0].id,chats[1].id])],
            claude: ["main","Workshop"], gpt: ["main","Studio","Desk"],
            runningGPT: Dictionary(uniqueKeysWithValues: chats.dropFirst().map { ($0.id, "main") }))
        let actions: [ChatRelocation.Action] = [.move, .wait(.unsentInput, 1), .wait(.turnRunning, 2),
            .blocked(String(localized: "Project folder not approved for this Claude profile")), .restart(3),
            .wait(.awaitingInput,4), .wait(.backgroundTasks,5), .restart(6)]
        let preview = ChatRelocation.Preview(target: .init(mode: .gptRestart, name: "Desk"),
            lines: zip(inventory.items, actions).map { .init(item: $0, action: $1) })
        let size = CGSize(width: 700, height: 560)
        return [Fixture(name: "kontoumzug-auswahl", size: size) { AnyView(ChatRelocationSheet(inventory: inventory)) },
                Fixture(name: "kontoumzug-gpt", size: size) {
                    AnyView(ChatRelocationSheet(inventory: inventory, initialMode: .gptRestart))
                },
                Fixture(name: "kontoumzug-ergebnis", size: size) {
                    let result = ChatRelocation.Result()
                    result.moved = [chats[0].id, chats[4].id, chats[7].id]
                    result.failures[chats[4].id] = String(localized: "The account changed. Check the destination and resume the chat manually.")
                    result.scheduled = [chats[5].id, chats[6].id]
                    result.recovered = [chats[2].id]
                    result.failures[chats[2].id] = String(localized: "Resume requested in the original account.")
                    result.failures[chats[1].id] = String(localized: "Check the process, original account, folder approval and history before manually resuming the chat.")
                    return AnyView(ChatRelocationSheet(inventory: inventory, preview: preview, result: result))
                },
                Fixture(name: "kontoumzug-verfallen", size: CGSize(width: 690, height: 340)) {
                    let history = ChatRelocation.History()
                    let expiration = ChatRelocation.Expiration(sessionID: chats[1].id, destination: preview.target,
                                                            fromBulkMove: true, reason: .unsentInput)
                    history.notices = [.init(title: "Outline", target: "ChatGPT · main → Desk", failure: nil),
                        .init(title: "Garden guide: check the planting calendar", target: "ChatGPT · main → Desk",
                              failure: expiration.message, expiration: expiration)]
                    return AnyView(HStack(spacing: 0) {
                        ChatMoveNoticeStrip(history: history).frame(width: 280).background(AgentTheme.sidebar)
                        ChatMoveNoticeList(history: history)
                    })
                },
                Fixture(name: "kontoumzug-meldungen", size: CGSize(width: 410, height: 340)) {
                    let history = ChatRelocation.History()
                    history.notices = [.init(title: "Outline", target: "ChatGPT · main → Desk", failure: nil),
                        .init(title: "Draft", target: "Claude → Studio",
                              failure: AccountMoveWriters.message(AccountMovePlanner.SkipReason.externalWriter.label, stopped: true),
                              expiration: .init(sessionID: chats[1].id, destination: .init(mode: .claude, name: "Studio"),
                                                fromBulkMove: false, reason: .turnRunning))]
                    return AnyView(ChatMoveNoticeList(history: history))
                },
                Fixture(name: "kontoumzug-vorschau", size: size) { AnyView(ChatRelocationSheet(inventory: inventory, preview: preview)) }]
    }
}
