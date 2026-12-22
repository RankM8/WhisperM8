import SwiftUI

enum RegieSettings {
    static func title(_ page: SettingsPage) -> String {
        switch page {
        case .aiOutput: return String(localized: "Post-processing")
        case .output: return String(localized: "History")
        case .claudeAccounts: return String(localized: "Claude profiles")
        default: return page.title
        }
    }
    static func groups(for profile: AppUsageProfile, reveal: Bool, query: String) -> [SettingsPageGroup] {
        let allowed = Set(SettingsNavigation.pageGroups(for: profile, revealAgentPages: reveal).flatMap(\.pages))
        let sections: [(String, SettingsLaunchClass, [SettingsPage])] = [
            ("Dictation", .core, [.recording, .transcription, .aiOutput, .context, .output]),
            ("Agent Chats", .core, [.agentChats, .cli]),
            ("Accounts", .advanced, [.claudeAccounts, .gptBackend]),
            ("App", .core, [.general, .permissions, .clipboard, .statistics, .about]),
            ("Advanced", .advanced, [.claudeHooks]),
            ("Labs", .labs, [.voiceGate, .jarvis, .tickets, .restart, .scheduledTasks, .antigravity, .controller])
        ]
        let keywords: [SettingsPage: String] = [
            .recording: String(localized: "Microphone, hotkey, audio ducking, auto-paste"),
            .aiOutput: String(localized: "Codex, modes, templates, test lab, thinking, speed"),
            .agentChats: String(localized: "Tabs, notifications, stay awake, grid, Codex"),
            .general: String(localized: "Appearance, notch, pill, updates, keyboard cleaning"),
            .transcription: "Groq OpenAI ChatGPT",
            .tickets: "Linear", .gptBackend: "GPT ChatGPT", .claudeAccounts: "Claude MCP"
        ]
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sections.compactMap { name, kind, pages in
            let found = pages.filter { page in
                allowed.contains(page) && (term.isEmpty || [String(localized: String.LocalizationValue(name)), page.rawValue, page.title, title(page), page.subtitle, keywords[page] ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(term) })
            }
            return found.isEmpty ? nil : SettingsPageGroup(title: name, launchClass: kind, pages: found)
        }
    }
}

struct RegieChatDefaultsSection: View {
    @AppStorage(PreferenceKeys.regieTabsVisible) private var showTabs = false
    // Kein Schreiben beim Öffnen. Ohne eigene Vorgabe denselben bisherigen
    // Wert anzeigen, den der Startweg in AppPreferences tatsächlich verwendet.
    @AppStorage(PreferenceKeys.regieChatModel) private var chosenModel: String?
    @AppStorage(PreferenceKeys.regieChatEffort) private var chosenEffort: String?
    @AppStorage(PreferenceKeys.regieChatTier) private var chosenTier: String?
    @AppStorage(PreferenceKeys.codexPostProcessingModel) private var legacyModel = CodexPostProcessingModel.defaultModel.rawValue
    @AppStorage(PreferenceKeys.codexReasoningEffort) private var legacyEffort = CodexReasoningEffort.defaultEffort.rawValue
    @AppStorage(PreferenceKeys.codexServiceTier) private var legacyTier = CodexServiceTier.defaultTier.rawValue
    @State private var catalog: CodexModelCatalog?

    private var model: String { chosenModel ?? legacyModel }
    private var effort: String { chosenEffort ?? legacyEffort }
    private var speed: String { chosenTier ?? legacyTier }

    var body: some View {
        SettingsSection("Tabs and Codex chat defaults") {
            Toggle("Show tab strip", isOn: $showTabs)
            if let catalog {
                let slug = CodexModelSelection.resolveSlug(model, catalog: catalog)
                SettingsPickerRow(title: "Model", selection: Binding(get: { model }, set: { chosenModel = $0 }),
                    options: [CodexModelSelection.autoRawValue] + catalog.pickerModelSlugs(including: model)) { option in
                    Text(verbatim: option == CodexModelSelection.autoRawValue ? String(localized: "Automatic") : catalog.modelDisplayName(option))
                }
                SettingsPickerRow(title: "Thinking", selection: Binding(get: { effort }, set: { chosenEffort = $0 }),
                    options: catalog.pickerEffortValues(forModelSlug: slug, including: effort)) { choice in
                    Text(settingsLocalized: CodexModelCatalog.effortDisplayName(choice))
                }
            }
            SettingsPickerRow(title: "Speed", selection: Binding(get: { speed }, set: { chosenTier = $0 }),
                              options: CodexServiceTier.allCases.map(\.rawValue)) { value in
                Text(settingsLocalized: CodexServiceTier.resolve(value).displayName)
            }
            SettingsHelpText("Model and thinking apply to new Codex chats. Speed also applies on resume. Each setting follows dictation until you change it here.")
        }
        .task { catalog = await Task.detached { CodexModelCatalogStore.shared.catalog() }.value }
        .onChange(of: chosenModel) { _, raw in
            guard let raw, let catalog else { return }
            let slug = CodexModelSelection.resolveSlug(raw, catalog: catalog)
            if catalog.shouldReplaceEffort(effort, forModelSlug: slug) { chosenEffort = CodexModelCatalog.conflictFallbackEffort }
        }
    }
}

/// Nur im geöffneten Einstellungsfenster, keine Speicherung in Benutzervorgaben.
@Observable final class RegieLabDraft {
    var input = ""
}
