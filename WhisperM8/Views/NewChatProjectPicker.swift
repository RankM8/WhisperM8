import SwiftUI

/// Eine Zeile pro Projekt. Innerhalb eines Rangs bleibt die Reihenfolge des
/// Projektwählers erhalten, ohne bei jedem Tastendruck neu zu sortieren.
struct ProjectPickerResults {
    let query: String
    let projects: [AgentProject]
    private var pathMatches: Set<UUID> = []

    init(projects: [AgentProject], query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = term
        guard !term.isEmpty else { self.projects = projects; return }

        let searchPaths = term.contains("/")
        let expandedPath = term.hasPrefix("~/") ? (term as NSString).expandingTildeInPath : nil
        var exact = [AgentProject](), prefixes = [AgentProject](), names = [AgentProject]()
        var branches = [AgentProject](), paths = [AgentProject]()
        for project in projects {
            let name = project.name
            if let match = name.range(of: term, options: .caseInsensitive, locale: .current) {
                if match.lowerBound != name.startIndex { names.append(project) }
                else if match.upperBound == name.endIndex { exact.append(project) }
                else { prefixes.append(project) }
            } else if project.lastBranch?.localizedCaseInsensitiveContains(term) == true {
                branches.append(project)
            } else if searchPaths && (project.path.localizedCaseInsensitiveContains(term)
                || expandedPath.map({ project.path.localizedCaseInsensitiveContains($0) }) == true) {
                paths.append(project)
                pathMatches.insert(project.id)
            }
        }
        self.projects = exact + prefixes + names + branches + paths
    }

    func subtitle(for project: AgentProject) -> String {
        pathMatches.contains(project.id) ? project.path : (project.lastBranch ?? project.path)
    }
}

/// Durchsuchbares Dropdown des „Neuer Chat"-Split-Buttons: alle Projekte
/// (Badge + Name + Branch), das aktuelle Ziel markiert, plus „Projekt
/// hinzufügen…".
///
/// Eigene View mit eigenem Zustand: Suchbegriff und Markierung ändern sich bei
/// jedem Pfeil-Schritt (Tastatur oder Controller). Lägen sie in der
/// `AgentChatsView`, würde jeder Schritt das ganze Fenster samt Seitenleiste
/// neu auswerten — das machte die Auswahl spürbar träge. Beim Öffnen entsteht
/// die View neu, Suchbegriff und Markierung starten also immer frisch.
struct NewChatProjectPicker: View {
    /// Projekte in Anzeige-Reihenfolge (manuell hinzugefügte, sortiert;
    /// Arbeitsordner direkt unter ihrem Haupt-Projekt).
    let projects: [AgentProject]
    /// Arbeitsordner → Haupt-Projekt (WM8-102): eingerückt, mit eigenem Symbol.
    var projectParents: [UUID: UUID] = [:]
    /// Aktuelles Ziel-Projekt (Häkchen).
    let selectedProjectID: UUID?
    /// Vorauswahl beim Öffnen (Controller „Create“), einmalig abgeholt.
    let takePreferredProjectID: () -> UUID?
    let onPick: (AgentProject) -> Void
    let onAddProject: () -> Void
    let onDismiss: () -> Void

    @State private var keyboard = ProjectPickerKeyboard()
    /// Zeitpunkt des letzten Pfeil-Schritts. Scrollt die Liste dabei unter
    /// dem ruhenden Mauszeiger weiter, meldet SwiftUI ein Hover auf der Zeile
    /// darunter — das darf die Markierung nicht zurückziehen.
    @State private var lastKeyMove = Date.distantPast
    /// Zählt Pfeil-Schritte und Filterwechsel. Nur sie scrollen die Liste —
    /// ein Hover darf sie nicht bewegen, sonst kriecht sie unter einem
    /// ruhenden Mauszeiger an der Randzeile weiter.
    @State private var scrollRequest = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = ProjectPickerResults(projects: projects, query: keyboard.query)
        let highlightedID = keyboard.selection(in: results.projects)?.id
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(AgentTheme.textTertiary)
                TextField("Search projects…", text: $keyboard.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .accessibilityLabel("Search projects")
                    .onSubmit {
                        let current = ProjectPickerResults(projects: projects, query: keyboard.query)
                        if let target = keyboard.selection(in: current.projects) { onPick(target) }
                    }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(results.projects) { project in
                            row(project, isHighlighted: project.id == highlightedID,
                                indent: results.query.isEmpty, subtitle: results.subtitle(for: project))
                                .id(project.id)
                        }
                        if results.projects.isEmpty {
                            (results.query.isEmpty ? Text("No projects yet") : Text("No project found"))
                                .font(.system(size: 11))
                                .foregroundStyle(AgentTheme.textTertiary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 260)
                // Die Markierung bleibt nach Pfeil-Schritten sichtbar: nur so
                // weit scrollen, wie nötig (Anker nil), ohne Animation, damit
                // gehaltene Pfeile nicht hinterherlaufen.
                .onChange(of: scrollRequest) {
                    guard let highlightedID else { return }
                    proxy.scrollTo(highlightedID)
                }
                .onAppear {
                    searchFocused = true
                    // Schutzzeit wie nach einem Pfeil-Schritt: Ein Mauszeiger,
                    // der beim Öffnen schon über der Liste steht, übernimmt die
                    // Vorauswahl nicht.
                    lastKeyMove = Date()
                    // Vorauswahl vom Controller (Create), sonst das erste Projekt.
                    keyboard.preferredID = ProjectPickerKeyboard.normalize(takePreferredProjectID(), in: results.projects.map(\.id))
                    if let target = keyboard.preferredID {
                        // Erst nach dem ersten Layout steht die Zeile bereit.
                        DispatchQueue.main.async { proxy.scrollTo(target) }
                    }
                }
            }

            Divider()

            Button {
                onAddProject()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12))
                        .frame(width: 16)
                    Text("Add project…")
                        .font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AgentTheme.textSecondary)
                .padding(.horizontal, 11)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(PopoverRowButtonStyle())
        }
        .frame(width: 270)
        .background(AgentTheme.panel)
        // Pfeiltasten bubblen aus dem fokussierten (einzeiligen) Suchfeld hoch:
        // Up/Down navigieren die Ergebnisse, Left/Right bleiben Cursor im Feld.
        .onKeyPress(.downArrow) {
            step(1, in: results.projects)
            return .handled
        }
        .onKeyPress(.upArrow) {
            step(-1, in: results.projects)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        // Auch beim Filtern darf ein ruhender Mauszeiger nicht die Auswahl übernehmen.
        .onChange(of: keyboard.query) {
            lastKeyMove = Date()
            scrollRequest += 1
        }
    }

    private func row(_ project: AgentProject, isHighlighted: Bool, indent: Bool, subtitle: String) -> some View {
        return Button {
            onPick(project)
        } label: {
            let isWorktree = projectParents[project.id] != nil
            HStack(spacing: 8) {
                if isWorktree {
                    // Sortierte Treffer stehen nicht unbedingt unter ihrem Hauptprojekt.
                    // Das Arbeitsordner-Symbol bleibt, der Einzug gilt nur ohne Suche.
                    Image(systemName: AgentWorkingCopyBadge.iconName(.worktree))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AgentWorkingCopyBadge.elsewhereColor)
                        .frame(width: 16)
                        .padding(.leading, indent ? 18 : 0)
                        .help("Worktree next to the project")
                } else {
                    ProjectAvatar(project: project, size: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AgentTheme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(AgentTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if project.id == selectedProjectID {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AgentTheme.accent)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(isHighlighted ? AgentTheme.hover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PopoverRowButtonStyle())
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .onHover { inside in
            guard inside, Date().timeIntervalSince(lastKeyMove) > 0.4 else { return }
            keyboard.preferredID = project.id
        }
    }

    private func step(_ direction: Int, in results: [AgentProject]) {
        lastKeyMove = Date()
        keyboard.step(direction, in: results)
        scrollRequest += 1
    }
}
