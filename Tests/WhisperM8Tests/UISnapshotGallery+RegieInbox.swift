import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    @MainActor static func regieInboxFixture() -> Fixture {
        Fixture(name: "regie-postfach", size: CGSize(width: 300, height: 550)) {
            let project = AgentProject(name: "Nordgrat", path: "/demo/nordgrat", color: "#3977CE",
                                       lastBranch: nil, createdManually: true)
            let runtime = AgentSessionRuntimeStatusStore()
            let names = ["Druckfreigabe", "Kartenlegende", "Bildrechte", "Vorwort", "Tourenkarte", "Höhenprofile", "Register"]
            let chats = names.enumerated().map { index, title in
                AgentChatSession(id: UUID(), provider: .claude, projectID: project.id, title: title,
                    lastActivityAt: Date(timeIntervalSince1970: Double(200 - index)), createdManually: true)
            }
            for (index, chat) in chats.enumerated() {
                let status: AgentSessionRuntimeStatus = index < 2 ? .awaitingInput : index == 2 ? .errored : .working
                runtime.setStatus(status, for: chat.id)
            }
            let byID = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0) })
            return AnyView(RegieInbox(projects: [project], spaces: [], selection: chats[0].id, query: "",
                round: .constant(nil), scope: .constant(nil), saved: .constant(false), choose: { _ in }, read: { _, _ in },
                menu: { _ in AnyView(EmptyView()) }, runtime: runtime, lookup: { byID[$0] },
                collapsed: .constant([]), searchFolds: .constant([])).background(AgentTheme.sidebar))
        }
    }
}
