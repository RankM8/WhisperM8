import SwiftUI

/// Der Chatkopf übergibt die lokale Chat-ID, nicht den änderbaren Titel.
/// Die Liste wird nur beim Öffnen aufgebaut, nie im View-Body.
@MainActor @Observable
final class CalloutChatSelection {
    static let shared = CalloutChatSelection(calls: .shared)
    let calls: ChatCallouts
    var chats: [CalloutDialogs.Target] = []
    var selected: UUID?

    init(calls: ChatCallouts) { self.calls = calls }

    func load(preferred: UUID? = nil) {
        let model = AgentWorkspaceUIModel.shared
        let windows = AgentWindowStore.shared
        chats = model.workspace.sessions.compactMap { session in
            guard session.effectiveKind == .chat, session.provider == .claude, session.status != .archived else { return nil }
            return CalloutDialogs.Target(id: session.id, name: session.title)
        }
        let candidate = preferred ?? selected ?? windows.selectedSession(in: windows.primaryWindowID)
        selected = chats.first(where: { $0.id == candidate })?.id ?? chats.first?.id
    }
}

struct PerChatCalloutSettings: View {
    @Bindable var model: CalloutChatSelection

    var body: some View {
        SettingsSection("Callouts by chat") {
            if let id = model.selected {
                SettingsRow(title: "Chat") {
                    Picker("Chat", selection: $model.selected) {
                        ForEach(model.chats) { chat in Text(verbatim: chat.name).tag(Optional(chat.id)) }
                    }.labelsHidden().frame(maxWidth: 300)
                }
                CalloutPreferencesEditor(id: id, calls: model.calls).id(id)
            } else {
                SettingsRow(title: "Open a chat to choose when it speaks.")
            }
        }
    }
}

private struct CalloutPreferencesEditor: View {
    let id: UUID
    let calls: ChatCallouts
    @State private var draft: String?

    var body: some View {
        let mode = calls.mode(id)
        let options = calls.settings(id)
        SettingsRow(title: "When to speak", subtitle: hint(mode)) {
            ChatCalloutMenu(mode: Binding(get: { calls.mode(id) }, set: { calls.set($0, for: id) }))
                .labelsHidden()
        }
        if mode == .status {
            SettingsRow(title: "Update interval", subtitle: "2 to 60 minutes. No wake-ups while idle or muted.") {
                Stepper(value: Binding(get: { calls.settings(id).minutes }, set: {
                    calls.configure(calls.mode(id), for: id, minutes: $0)
                }), in: CalloutSettings.range) {
                    Text("\(options.minutes) min").monospacedDigit()
                }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Speaking preference (optional)").font(.system(size: 13.5))
            Text("Saved for this chat and sent to its model. Do not include secrets.")
                .font(.system(size: 11.5)).foregroundStyle(AppTheme.textSecondary)
            HStack {
                TextField("For example, only tell me about test results.", text: Binding(
                    get: { draft ?? options.wish }, set: { draft = String($0.prefix(CalloutSettings.limit)) }
                )).onSubmit(save)
                Text(verbatim: "\((draft ?? options.wish).count)/300").monospacedDigit().font(.system(size: 11))
                Button("Save", action: save).disabled(draft == nil || draft == options.wish)
            }
        }.padding(.vertical, 10)
    }

    private func save() {
        guard let draft else { return }
        calls.configure(calls.mode(id), for: id, wish: draft)
        self.draft = nil
    }

    private func hint(_ mode: ChatCalloutMode) -> String? {
        switch mode {
        case .smart: return "Hear useful progress, blockers and the result without reading along."
        case .status: return "While background work runs, each update can use model quota."
        default: return nil
        }
    }
}
