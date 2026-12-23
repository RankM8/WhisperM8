import SwiftUI

/// Die Auswahl bleibt beim Blick in die Vorschau erhalten. Nur sichtbare Treffer
/// gelangen in die Bestätigung, nie ausgefilterte Häkchen.
struct ChatRelocationSheet: View {
    typealias Move = ChatRelocation
    let inventory: Move.Inventory
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Move.Filter()
    @State private var excluded = Set<UUID>()
    @State private var gpt = false
    @State private var restart = false
    @State private var target = ""
    @State private var preview: Move.Preview?
    @State private var result: Move.Result?
    @State private var changed = false
    @State private var busy = false

    init(inventory: Move.Inventory, preview: Move.Preview? = nil, initialMode: Move.Mode = .claude,
         result: Move.Result? = nil) {
        self.inventory = inventory
        _preview = State(initialValue: preview)
        _result = State(initialValue: result)
        let mode = preview?.target.mode ?? initialMode
        _gpt = State(initialValue: mode != .claude)
        _restart = State(initialValue: mode == .gptRestart)
        _target = State(initialValue: preview?.target.name ?? "")
    }

    private var mode: Move.Mode { gpt ? (restart ? .gptRestart : .gptNext) : .claude }
    private var targets: [String] { gpt ? inventory.gpt : inventory.claude }
    private var kind: String { gpt ? String(localized: "ChatGPT account") : String(localized: "Claude profile") }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Move chats").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if busy { ProgressView().controlSize(.small).accessibilityLabel(Text("Checking chats…")) }
                if result != nil { Text("Result") }
                else if preview != nil { Text("Preview") }
            }.padding(18).background(AppTheme.header)
            Divider()
            if let preview { review(preview) } else { selection }
        }
        .background(AppTheme.panel)
        .frame(width: 700, height: 560)
        .interactiveDismissDisabled(busy)
    }

    private var selection: some View {
        let hits = inventory.items.filter { filter.matches($0, mode: mode) }
        let selected = hits.filter { !excluded.contains($0.id) }
        return VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Picker("Assignment", selection: $gpt) {
                        Text("Claude profile").tag(false)
                        Text("ChatGPT account").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of: gpt) { _, _ in
                        filter.account = nil; target = ""; restart = false; excluded.removeAll()
                    }
                    Picker("Scope", selection: $filter.includeClosed) {
                        Text("Active chats").tag(false)
                        Text("All non-archived chats").tag(true)
                    }.labelsHidden().frame(width: 244)
                }
                HStack {
                    Picker("From", selection: $filter.account) {
                        Text("All accounts").tag(nil as String?)
                        ForEach(gpt ? inventory.gptSources : inventory.claudeSources, id: \.self) { name in
                            Text(verbatim: name).tag(Optional(name))
                        }
                    }
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Picker("To account", selection: $target) {
                        Text("Choose account").tag("")
                        ForEach(targets, id: \.self) { name in Text(verbatim: name).tag(name) }
                    }
                }
                if targets.isEmpty {
                    Text("No signed-in target account available").foregroundStyle(AppTheme.statusAwaiting)
                } else if gpt {
                    Picker("Switch", selection: $restart) {
                        Text("Next launch").tag(false)
                        Text("Safe restart after the reply").tag(true)
                    }.pickerStyle(.segmented)
                }
                HStack {
                    TextField("Search chats", text: $filter.query).textFieldStyle(.roundedBorder)
                    namedPicker("Project", all: "All projects", selection: $filter.project,
                                names: inventory.projects)
                    namedPicker("Workspace", all: "All workspaces", selection: $filter.space,
                                names: inventory.workspaces)
                }
                HStack {
                    Button("Select all matches") { excluded.subtract(hits.map(\.id)) }
                    Button("Deselect matches") { excluded.formUnion(hits.map(\.id)) }
                    Spacer()
                    Text("\(selected.count) of \(hits.count) selected").foregroundStyle(.secondary)
                }.controlSize(.small)
            }.padding(16).disabled(busy)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if hits.isEmpty { Text("No matching chats").padding(24) }
                    ForEach(hits) { item in
                        Toggle(isOn: Binding(get: { !excluded.contains(item.id) }, set: { value in
                            if value { excluded.remove(item.id) } else { excluded.insert(item.id) }
                        })) {
                            HStack {
                                identity(item)
                                Spacer()
                                assignment(item, mode: mode)
                                if item.running {
                                    if !gpt { Text("Running") }
                                } else if item.active { Text("Active") }
                                else { Text("Closed") }
                            }.frame(maxWidth: .infinity)
                        }.toggleStyle(.checkbox).padding(.vertical, 8).disabled(busy)
                        Divider()
                    }
                }.padding(.horizontal, 18).overlayScrollers()
            }
            Divider()
            HStack {
                Text("Claude Code chats only. Defaults and models stay unchanged.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview") {
                    busy = true
                    let destination = Move.Destination(mode: mode, name: target)
                    Task { @MainActor in
                        preview = await AccountSwitchCoordinator.shared.previewRelocation(selected, to: destination)
                        busy = false
                    }
                }.disabled(target.isEmpty || selected.isEmpty || !targets.contains(target)).keyboardShortcut(.defaultAction)
            }.disabled(busy).padding(16)
        }
    }

    private func namedPicker(_ title: LocalizedStringKey, all: LocalizedStringKey, selection: Binding<UUID?>,
                             names: [UUID: String]) -> some View {
        return Picker(title, selection: selection) {
            Text(all).tag(nil as UUID?)
            ForEach(names.keys.sorted { names[$0, default: ""] < names[$1, default: ""] }, id: \.self) { id in
                Text(verbatim: names[id] ?? "").tag(Optional(id))
            }
        }.labelsHidden().frame(width: 178)
    }

    private func identity(_ item: Move.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: item.title).fontWeight(.medium).textSelection(.disabled)
            Text(verbatim: ([item.project] + item.spaces.values.sorted()).joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary)
        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func assignment(_ item: Move.Item, mode: Move.Mode) -> some View {
        if mode != .claude && item.running {
            let current = item.runningGPT ?? String(localized: "Unknown")
            VStack(alignment: .trailing, spacing: 2) {
                if result != nil { Text("Before: \(current)").fontWeight(.medium) }
                else { Text("Running: \(current)").fontWeight(.medium) }
                if result == nil && item.runningGPT != item.source.gpt {
                    Text("Next launch: \(item.source.gpt)").font(.callout).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(verbatim: item.source.account(mode)).fontWeight(.medium)
        }
    }

    private func review(_ plan: Move.Preview) -> some View {
        let allowed = plan.allowed
        let waiting = allowed.filter { if case .wait = $0.action { return true }; return false }.count
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: kind + " → " + plan.target.name).font(.headline)
                if let result {
                    Text("Applied: \(result.moved.count) · Scheduled: \(result.scheduled.count) · Blocked: \(plan.blockedCount) · Errors: \(result.errorCount)")
                    if result.resumeFailureCount > 0 {
                        Text("Of the applied moves, \(result.resumeFailureCount) failed to restart.")
                            .foregroundStyle(AppTheme.statusAwaiting)
                    }
                } else {
                    Text("Ready: \(allowed.count - waiting) · Scheduled: \(waiting) · Blocked: \(plan.lines.count - allowed.count)")
                }
                if let result {
                    if !result.scheduled.isEmpty { Text("Scheduled results also appear above Limits in the sidebar.") }
                } else if plan.target.mode == .gptNext {
                    Text("Only the next launch uses this ChatGPT account. No chats will stop.")
                } else {
                    Text("Idle chats restart. Busy chats wait up to 30 minutes for a safe switch.")
                    if plan.target.mode == .claude { Text("Chat history moves to the new profile. ChatGPT assignments stay unchanged.") }
                }
                if changed { Text("Status changed. Check the updated preview.").foregroundStyle(AppTheme.statusAwaiting) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(plan.lines) { line in
                        HStack {
                            identity(line.item)
                            assignment(line.item, mode: plan.target.mode)
                            VStack(alignment: .trailing, spacing: 2) {
                                if let result, line.action.allowed {
                                    if let failure = result.failures[line.id] {
                                        if result.recovered.contains(line.id) { Text("Original account").bold() }
                                        else if result.moved.contains(line.id) { Text("Moved, resume failed").bold() }
                                        else { Text("Not applied").bold() }
                                        Text(verbatim: failure).font(.callout).foregroundStyle(AppTheme.textPrimary)
                                    } else if result.moved.contains(line.id) { Text("Applied") }
                                    else if result.scheduled.contains(line.id) { Text("Scheduled") }
                                    else { Text("Not applied") }
                                } else {
                                    Text(verbatim: line.action.label).fontWeight(.semibold)
                                    if let reason = line.action.reason { Text(verbatim: reason).font(.callout).foregroundStyle(.secondary) }
                                }
                            }.multilineTextAlignment(.trailing).frame(width: 268, alignment: .trailing)
                        }.padding(.vertical, 9)
                        Divider()
                    }
                }.padding(.horizontal, 18).overlayScrollers()
            }
            Divider()
            HStack {
                if result == nil {
                    Button("Back") { preview = nil; changed = false }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Confirm move") {
                        busy = true
                        Task { @MainActor in
                            switch await AccountSwitchCoordinator.shared.confirmRelocation(plan) {
                            case .changed(let updated): preview = updated; changed = true
                            case .finished(let outcome): result = outcome; changed = false
                            }
                            busy = false
                        }
                    }.buttonStyle(.borderedProminent).disabled(allowed.isEmpty)
                } else {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }.disabled(busy).padding(16)
        }
    }
}

/// Bleibt auch nach dem Schließen des Umzugsdialogs in allen Fenstern erreichbar.
struct ChatMoveNoticeStrip: View {
    let history: ChatRelocation.History
    var retry: (ChatRelocation.Expiration) -> Void = { _ in }
    @State private var presented = false

    var body: some View {
        let count = history.notices.count
        if count > 0 {
            let errors = history.notices.filter { $0.failure != nil }.count
            let expired = history.notices.last { $0.expiration != nil }
            Button { presented = true } label: {
                HStack {
                    Image(systemName: errors == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(errors == 0 ? AppTheme.textPrimary : AppTheme.statusAwaiting)
                    VStack(alignment: .leading, spacing: 3) {
                        if let expired, let details = expired.expiration {
                            if expired.hasExpired { Text("Account switch expired").bold() } else { Text("Account switch not applied").bold() }
                            Text(verbatim: expired.title).lineLimit(1)
                            Text(verbatim: expired.hasExpired ? details.explanation : expired.failure ?? details.explanation)
                                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        }
                        Text("Chat moves: \(count) · Errors: \(errors)").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                }.font(.system(size: 12, weight: .medium)).padding(9).contentShape(Rectangle())
                    .background(AppTheme.statusAwaiting.opacity(expired == nil ? 0 : 0.12))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $presented) {
                ChatMoveNoticeList(history: history) { expired in
                    presented = false
                    DispatchQueue.main.async { retry(expired) }
                }
            }
        }
    }
}

struct ChatMoveNoticeList: View {
    let history: ChatRelocation.History
    var retry: (ChatRelocation.Expiration) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scheduled chat moves").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(history.notices.reversed()) { notice in
                        Divider()
                        Text(verbatim: notice.title).fontWeight(.medium)
                        Text(verbatim: notice.target).font(.callout).foregroundStyle(.secondary)
                        if let failure = notice.failure {
                            Label { Text(verbatim: failure).fixedSize(horizontal: false, vertical: true) } icon: {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(AppTheme.statusAwaiting)
                            }
                            if let expiration = notice.expiration {
                                Button("Try again") { retry(expiration) }
                            }
                        } else { Label("Applied", systemImage: "checkmark.circle") }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Clear results") { dismiss(); history.notices.removeAll() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(16).frame(width: 410, height: 340).background(AppTheme.panel)
    }
}
