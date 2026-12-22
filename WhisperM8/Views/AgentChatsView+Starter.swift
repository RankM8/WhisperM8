import SwiftUI

extension AgentChatsView {
    var sidebarCommandRows: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                newChatSplitButton

                sidebarIconButton(icon: "arrow.clockwise", help: String(localized: "Re-read sessions (⌘R)")) {
                    AgentScanCoordinator.shared.requestScan(reason: .manual)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            .padding(.horizontal, 8)

            if !archiveModeActive {
            HStack(spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AgentTheme.textTertiary)
                TextField(regieInboxOpen ? String(localized: "Search inbox") : String(localized: "Search chats"), text: regieSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .focused($sidebarFilterFocused)
                if !regieSearch.wrappedValue.isEmpty {
                    Button {
                        regieSearch.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AgentTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            .background(AgentTheme.control, in: RoundedRectangle(cornerRadius: 8))
            // Die ganze Pille nimmt den Klick: das Textfeld selbst ist nur eine
            // Zeile hoch, Lupe und Rand darum fokussierten vorher nichts.
            .contentShape(Rectangle())
            .onTapGesture { sidebarFilterFocused = true }
            Button { toggleRegieInbox() } label: {
                HStack(spacing: 4) {
                    Image(systemName: regieInboxOpen ? "tray.fill" : "tray")
                    RegieCount()
                }
                    .padding(.horizontal, 8).frame(minWidth: 32, minHeight: 30)
                    .background(regieInboxOpen ? AgentTheme.selection : AgentTheme.control, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).help("Inbox").accessibilityLabel("Inbox")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
            }
        }
    }

    /// Kompakter 30×30 Icon-Button für sekundäre Sidebar-Aktionen
    /// (Aktualisieren) neben dem primären „Neuer Chat".
    @ViewBuilder
    private func sidebarIconButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AgentTheme.textSecondary)
                .frame(width: 30, height: 30)
                .background(AgentTheme.hover, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// „Neuer Chat" als Split-Button: links startet sofort im aktuellen
    /// Zielprojekt (Badge sichtbar → man sieht, wo der Chat landet), der
    /// ▾-Teil rechts öffnet ein durchsuchbares Dropdown zum Wählen eines
    /// anderen Projekts oder zum Hinzufügen eines neuen.
    private var newChatSplitButton: some View {
        HStack(spacing: 0) {
            Button {
                // Ohne sichtbares Projekt führt der Knopf direkt zum Hinzufügen
                // statt still in einem importierten Ordner zu starten (LR-AU-004).
                if selectedProject == nil {
                    _ = addProject()
                } else {
                    createDefaultSession()
                }
            } label: {
                HStack(spacing: 7) {
                    if let project = selectedProject {
                        ProjectAvatar(project: project, size: 15)
                        Text("New chat")
                            .font(.system(size: 12, weight: .semibold))
                    } else {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Add project…")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(AgentTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                // Dezenter Keycap-Hinweis: ⌘N öffnet den durchsuchbaren Picker.
                // Als Trailing-Overlay, damit „Neuer Chat" zentriert bleibt.
                .overlay(alignment: .trailing) {
                    Text("⌘N")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AgentTheme.textTertiary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(AgentTheme.hover, in: RoundedRectangle(cornerRadius: 4))
                        .opacity(selectedProject == nil ? 0 : 1)
                        .padding(.trailing, 8)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(selectedProject.map { String(localized: "New chat in \($0.name)") } ?? String(localized: "Add a project folder to start a chat"))

            Divider().frame(height: 16)

            Button {
                showNewChatProjectPicker.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AgentTheme.textSecondary)
                    .frame(width: 28, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose or add a project for the new chat (⌘N)")
            .popover(isPresented: $showNewChatProjectPicker, arrowEdge: .bottom) {
                newChatProjectPicker
            }
        }
        .background(AgentTheme.control, in: RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: .infinity)
    }

    /// Durchsuchbares Dropdown des Split-Buttons (eigene View, siehe
    /// `NewChatProjectPicker`).
    private var newChatProjectPicker: some View {
        NewChatProjectPicker(
            projects: AgentProjectDisplay.pickerOrder(mainProjects: manualProjects, allProjects: workspace.projects, parents: projectParents), projectParents: projectParents,
            selectedProjectID: selectedProjectID,
            takePreferredProjectID: { commandState.takePreferredNewChatProjectID() },
            onPick: { startNewChat(in: $0) },
            onAddProject: {
                showNewChatProjectPicker = false
                if let project = addProject() {
                    startNewChat(in: project)
                }
            },
            onDismiss: { showNewChatProjectPicker = false }
        )
    }
}
