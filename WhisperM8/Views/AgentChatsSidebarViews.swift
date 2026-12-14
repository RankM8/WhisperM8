import Combine
import SwiftUI

struct ProjectChatGroup: View {
    let project: AgentProject
    /// Seitenleiste A (WM8-80): Workspace-Hinweise, laufende, gestoppte Chats.
    let blocks: SidebarProjectBlocks
    let isExpanded: Bool
    let selectedSessionID: UUID?
    /// Mehrfach-Auswahl (geteilt mit der Tab-Leiste) — Cmd/Shift-Klick.
    let multiSelection: Set<UUID>
    /// Sessions mit offenem Tab in der globalen Bar — werden heller
    /// dargestellt als geschlossene (Sidebar = Bestand, Tabs = aktiv).
    let openTabIDs: Set<UUID>
    var onSelectProject: () -> Void
    var onToggleExpanded: () -> Void
    var onSelectSession: (UUID) -> Void
    /// Neuer Chat im gewählten Ordner: das Projekt selbst oder einer seiner
    /// Arbeitsordner (WM8-102).
    var onNewChat: (AgentProject) -> Void
    /// Arbeitsordner neben dem Projekt, die unter ihm angezeigt werden. Gibt
    /// es welche, fragt das Plus, wo der Chat starten soll.
    var worktreeProjects: [AgentProject] = []
    /// ⊞ am Header / Kontextmenü: Projekt als LIVE-Grid seiner aktiven Chats
    /// öffnen. `canOpenAsWorkspace` steuert nur den Enabled-Zustand — WELCHE
    /// Chats aktiv sind, weiß allein der Aufrufer (scope-unabhängige
    /// Aktiv-Definition aus dem Sidebar-Snapshot).
    var canOpenAsWorkspace: Bool
    /// Der Projekt-Header IST der Workspace-Header der Projekt-View: solange
    /// ihr Grid in diesem Fenster offen ist, trägt er die Aktiv-Markierung
    /// und der ⊞ bleibt sichtbar/getintet (Rücksprung-Anker).
    var isWorkspaceOpen: Bool = false
    /// Kappungs-Anzeige „9/N", wenn das offene Projekt-Grid nicht alle
    /// aktiven Chats aufnehmen kann (Endstufe 3×3) — `nil` = alles sichtbar.
    var workspaceOccupancyLabel: String?
    var onOpenAsWorkspace: () -> Void
    var onCloseSession: (AgentChatSession) -> Void
    /// Scope der Sidebar — bestimmt, ob die Hover-Aktion rechts archiviert
    /// oder den Chat beendet (`SidebarCloseAction`). Bewusst als WERT statt
    /// als Closure: die Rows vergleichen nur die abgeleiteten Strings und
    /// bleiben damit memoizable.
    var sidebarScope: SidebarScope = .all
    var onRename: (UUID, String) -> Void
    /// Vereinheitlichtes Kontextmenü der Chat-Zeilen — von der Call-Site
    /// injiziert (`sessionContextMenu(_:context:)` in +SessionMenus), damit
    /// die Menü-Definition an EINER Stelle lebt und diese View keine acht
    /// Einzel-Closures für Menü-Aktionen braucht. AnyView, weil der Inhalt
    /// nur bei geöffnetem Menü gebaut wird — kein Render-Hot-Path.
    var sessionMenu: (AgentChatSession) -> AnyView
    /// Dito für die eingerückten Subagent-Kind-Zeilen (reduziertes Menü).
    var subagentChildMenu: (AgentChatSession) -> AnyView
    // P4: Wert-Daten statt Closures — Closures werden pro Parent-Render neu
    // gebaut und verhindern jedes Memoizing; Sets + die stabile
    // Store-Referenz lassen die Rows per Equatable skippen.
    let statusStore: AgentSessionRuntimeStatusStore
    let autoRenamingSessionIDs: Set<UUID>
    /// IDs abgeschlossener Sessions, deren Transkript fehlt — ausgegraut.
    var missingTranscriptSessionIDs: Set<UUID> = []
    /// Subagent-Kinder pro Parent-Row (lokale Session-ID) — rendern
    /// eingerückt direkt unter der Parent-Zeile, ohne Drag&Drop.
    var subagentChildrenByParent: [UUID: [AgentChatSession]] = [:]
    /// Laufende Subagent-Kinder (spawning/running ∪ übernommen mit lebender
    /// PTY) — grüner Punkt + Bruch-Nenner am Chip, „immer sichtbar"-Menge
    /// im Split.
    var workingSubagentSessionIDs: Set<UUID> = []
    /// Fehlgeschlagene Subagent-Kinder — roter Punkt am Chip, Rang 0 im Split.
    var erroredSubagentSessionIDs: Set<UUID> = []
    /// Subagent-Sessions mit ungelesenem Ergebnis — blauer Dot.
    var unreadSubagentSessionIDs: Set<UUID> = []
    /// Parents mit AUSGEKLAPPTEN Subagent-Kindern (Stufe 1, Chip-Chevron;
    /// Default zugeklappt = KEINE Kind-Zeilen, nur der Chip mit Lauf-Puls;
    /// ephemer im AgentWindowStore). Die zweite Stufe (Fertige hinter der
    /// Welle) lebt lokal in `finishedExpandedParentIDs`.
    var expandedSubagentParentIDs: Set<UUID> = []
    var onToggleSubagentChildren: (UUID) -> Void = { _ in }
    var onRenameProjectRequest: (AgentProject) -> Void
    var onSetProjectColor: (UUID, String) -> Void
    var onChooseProjectIcon: (AgentProject) -> Void
    var onAutoDetectProjectIcon: (AgentProject) -> Void
    var onClearProjectIcon: (UUID) -> Void
    var onDeleteProject: (AgentProject) -> Void
    var onSessionDrop: (DraggableSession, _ beforeSessionID: UUID?, _ targetProjectID: UUID) -> Void
    var onProjectDrop: (DraggableProject, _ beforeProjectID: UUID?) -> Void
    /// Klick auf einen Workspace-Hinweis: dorthin springen.
    var onJumpToWorkspace: (UUID) -> Void = { _ in }
    /// Eine Suche öffnet die Faltzeile „N gestoppt“, sonst wären Treffer
    /// unsichtbar.
    var isSearching = false
    /// Faltzeile von Hand geöffnet/geschlossen (UI-Zustand), `nil` = Vorgabe.
    var stoppedFoldOverride: Bool? = nil
    var onSetStoppedFold: (Bool) -> Void = { _ in }

    /// Zeilen der Gruppe in Anzeige-Reihenfolge (laufend vor gestoppt).
    private var sessions: [AgentChatSession] { blocks.rows }

    @State private var isHeaderHovered = false
    @State private var isSessionDragOver = false
    @State private var isProjectDragOver = false
    /// Sidebar-Drop-Indikator: Session-Row, über der die Einfügelinie steht
    /// (= „landet vor dieser Zeile"), bzw. der Append-Footer am Projektende.
    @State private var dropTargetedSessionID: UUID?
    /// Stufe 2 der Subagent-Expansion: Parents, deren FERTIGE Kinder hinter
    /// der Welle-Zeile ausgeklappt sind. Bewusst lokaler View-State (resettet
    /// mit der View-Identity) — die Stufe-1-Expansion lebt im AgentWindowStore.
    @State private var finishedExpandedParentIDs: Set<UUID> = []
    @State private var isFooterDropTargeted = false

    /// Einmal pro View-Init gelesen statt pro Render — das Flag ist ein
    /// Escape-Hatch und aendert sich nur via `defaults write` + App-Neustart.
    private let isDragEnabled = AppPreferences.shared.isAgentSidebarDragEnabled

    /// Initiales Row-Limit pro Projekt; die "N weitere anzeigen"-Row hebt es
    /// an. Lebt pro Projekt-Identity (ForEach-id) und resettet bewusst, wenn
    /// das Projekt den Suchfilter verlässt, die Sidebar getoggelt wird
    /// (View-Identity weg) oder der Scope wechselt — akzeptiertes Verhalten.
    static let defaultVisibleSessionLimit = 20

    /// Unter „Alle" nur 5 statt 20: Der Container ist nicht-lazy (siehe
    /// `showMoreRow`), SwiftUI legt also für JEDE Zeile sofort die Layer an,
    /// auch weit außerhalb des Sichtbaren. Gemessen 01.10.2026 (150 Projekte,
    /// 31 aufgeklappt, einige hundert Zeilen): ~2,5 s Main-Thread-Arbeit
    /// in `DisplayList.ViewUpdater.render`/`CALayer insertSublayer` beim
    /// Klick auf „Alle" — der User sah 1–2 s Laden.
    static let allScopeVisibleSessionLimit = 5

    static func initialVisibleSessionLimit(for scope: SidebarScope) -> Int {
        scope == .all ? allScopeVisibleSessionLimit : defaultVisibleSessionLimit
    }

    /// `nil` = Startwert des Scopes; „N weitere anzeigen" setzt ihn explizit.
    @State private var expandedVisibleSessionLimit: Int?
    var showsOrigins = false
    var onToggleOrigins: () -> Void = {}
    @State private var historyPresented = false
    var olderIDs: [UUID] = []
    var openOlder: (UUID) -> Void = { _ in }

    private var visibleSessionLimit: Int {
        expandedVisibleSessionLimit ?? Self.initialVisibleSessionLimit(for: sidebarScope)
    }

    var body: some View {
        let _ = (PerfSignposts.sidebar.emitEvent("sidebar.bodyEval.projectGroup"), PerformanceCounters.shared.count(.bodyProjectGroup))
        VStack(alignment: .leading, spacing: 0) {
            groupHeader
                .controllerListRow(.project(project.id))

            if isExpanded && (!sessions.isEmpty || !blocks.workspaceHints.isEmpty || showsOrigins) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(blocks.workspaceHints) { hint in
                        if showsOrigins {
                            SidebarWorkspaceHintRow(hint: hint, statusStore: statusStore,
                                containsSelection: selectedSessionID.map(hint.sessionIDs.contains) ?? false) {
                                onJumpToWorkspace(hint.workspaceID)
                            }
                            ForEach(hint.sessionIDs, id: \.self) { id in
                                if let chat = AgentWorkspaceUIModel.shared.session(id: id) {
                                    sessionRowWithChildren(chat)
                                }
                            }
                        }
                    }
                    ForEach(blocks.running) { session in
                        sessionRowWithChildren(session)
                    }
                    if !blocks.stopped.isEmpty {
                        let foldOpen = isStoppedFoldOpen
                        if Self.needsStoppedFold(blocks.stopped, openTabs: openTabIDs) {
                            SidebarStoppedFoldRow(count: blocks.stopped.count, isOpen: foldOpen) {
                                onSetStoppedFold(!foldOpen)
                            }
                        }
                        let slice = AgentSidebarSorting.visibleStopped(
                            blocks.stopped, foldOpen: foldOpen, limit: visibleSessionLimit, revealID: revealTargetID)
                        ForEach(slice.visible) { session in
                            sessionRowWithChildren(session)
                        }
                        if slice.hiddenCount > 0 {
                            showMoreRow(hiddenCount: slice.hiddenCount)
                        }
                    }
                    Color.clear
                        .frame(height: sessions.isEmpty && !showsOrigins ? 0 : 5)
                        .contentShape(Rectangle())
                        .overlay(alignment: .top) {
                            if isFooterDropTargeted {
                                Capsule()
                                    .fill(AgentTheme.accent)
                                    .frame(height: 2)
                                    .padding(.horizontal, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .dropDestination(for: DraggableSession.self) { items, _ in
                            isFooterDropTargeted = false
                            guard let dropped = items.first else { return false }
                            onSessionDrop(dropped, nil, project.id)
                            return true
                        } isTargeted: { isFooterDropTargeted = $0 }
                        .animation(.easeOut(duration: 0.1), value: isFooterDropTargeted)
                }
                .background(alignment: .leading) { SidebarGroupGuide(bottomInset: 6) }
            }
        }
        // Wie `flatVisibleSessionLimit`: ein Scope-Wechsel startet wieder beim
        // Startwert des neuen Scopes.
        .onChange(of: sidebarScope) { _, _ in expandedVisibleSessionLimit = nil }
    }

    /// Eine Chat-Zeile samt ihren Subagent-Kindern.
    @ViewBuilder
    private func sessionRowWithChildren(_ session: AgentChatSession) -> some View {
        // Split EINMAL pro Parent — speist den Fortschritts-Chip
        // (Segment-Bruch) UND die Kinder-Aufteilung.
        let children = subagentChildrenByParent[session.id] ?? []
        let split = children.isEmpty ? nil : AgentSidebarModelBuilder.subagentChildSplit(
            children: children,
            erroredIDs: erroredSubagentSessionIDs,
            workingIDs: workingSubagentSessionIDs,
            unreadIDs: unreadSubagentSessionIDs,
            selectedID: selectedSessionID
        )
        sessionRow(session, split: split)
            .controllerListRow(.chat(session.id))
        // Variante D (revidiert 2026-07-09): das Chip-Chevron
        // klappt ALLE Kinder zu — auch laufende. Zugeklappt
        // bleibt nur der Chip; dass noch etwas arbeitet, zeigt
        // dort der pulsierende Punkt. Ausgeklappt: aktive
        // Kinder (fehlgeschlagen + laufend) direkt, alles
        // Fertige hinter der Welle-Zeile (zweite Stufe, lokaler
        // State). Ein selektiertes Kind erzwingt die Expansion
        // (Reveal, z.B. nach Notification-Klick).
        if let split {
            let isTopExpanded = expandedSubagentParentIDs.contains(session.id)
                || children.contains { $0.id == selectedSessionID }
            if isTopExpanded {
                ForEach(split.visible) { child in
                    subagentChildRow(child)
                }
                if !split.hidden.isEmpty {
                    let finishedOpen = finishedExpandedParentIDs.contains(session.id)
                    subagentFooterRow(
                        parentID: session.id,
                        split: split,
                        isExpanded: finishedOpen
                    )
                    if finishedOpen {
                        ForEach(split.hidden) { child in
                            subagentChildRow(child)
                        }
                    }
                }
            }
        }
    }

    // Ein einzelner Name ist hilfreicher als eine Zeile, die nur „1 gestoppt“ meldet.
    static func needsStoppedFold(_ stopped: [AgentChatSession], openTabs: Set<UUID>) -> Bool {
        stopped.count > 1 && !stopped.allSatisfy { openTabs.contains($0.id) }
    }

    private var isStoppedFoldOpen: Bool {
        !Self.needsStoppedFold(blocks.stopped, openTabs: openTabIDs) || AgentSidebarSorting.isStoppedFoldOpen(
            scope: sidebarScope, override: stoppedFoldOverride, isSearching: isSearching)
    }

    /// Zeilen, die die Gruppe zeigt (Faltzeile nach gespeichertem Zustand,
    /// „N weitere“ in der Vorgabe) — für die Navigation ohne Maus.
    static func defaultVisibleRowIDs(
        blocks: SidebarProjectBlocks,
        scope: SidebarScope,
        isSearching: Bool,
        selectedSessionID: UUID?,
        stoppedFoldOverride: Bool? = nil,
        openTabs: Set<UUID> = []
    ) -> [UUID] {
        let foldOpen = !needsStoppedFold(blocks.stopped, openTabs: openTabs) || AgentSidebarSorting.isStoppedFoldOpen(
            scope: scope, override: stoppedFoldOverride, isSearching: isSearching)
        let stopped = AgentSidebarSorting.visibleStopped(
            blocks.stopped, foldOpen: foldOpen, limit: initialVisibleSessionLimit(for: scope),
            revealID: selectedSessionID
        ).visible
        return (blocks.running + stopped).map(\.id)
    }

    /// Row, die trotz Row-Limit sichtbar sein muss: die selektierte Session
    /// dieses Projekts — oder der Parent eines selektierten Subagent-Kindes
    /// (Kinder rendern nur unter einer sichtbaren Parent-Row; ohne Reveal
    /// bliebe die Selektion nach einem Notification-Klick unsichtbar).
    private var revealTargetID: UUID? {
        guard let selectedSessionID else { return nil }
        if sessions.contains(where: { $0.id == selectedSessionID }) { return selectedSessionID }
        return subagentChildrenByParent.first { _, children in
            children.contains { $0.id == selectedSessionID }
        }?.key
    }

    /// Pure Slice-Logik — testbar. Ersetzt die frühere stille prefix(20)-
    /// Kappung, bei der Sessions ab Platz 21 kommentarlos unsichtbar waren.
    /// `mustIncludeID` hebt das Limit bis zu dieser Row an (Selektions-Reveal)
    /// — unbekannte IDs ändern nichts.
    static func visibleSlice(
        of sessions: [AgentChatSession],
        limit: Int,
        mustIncludeID: UUID? = nil
    ) -> (visible: ArraySlice<AgentChatSession>, hiddenCount: Int) {
        var effectiveLimit = max(0, limit)
        if let mustIncludeID,
           let index = sessions.firstIndex(where: { $0.id == mustIncludeID }),
           index >= effectiveLimit {
            effectiveLimit = index + 1
        }
        let visible = sessions.prefix(effectiveLimit)
        return (visible, sessions.count - visible.count)
    }

    /// Bewusst KEINE Drag/Drop-Modifier an dieser Row. Der Container bleibt
    /// nicht-lazy (LazyVStack + .draggable = Mai-2026-Freeze, Fix 60ca683) —
    /// das initiale Limit hält die Row-Anzahl klein, damit non-lazy
    /// bezahlbar bleibt.
    private func showMoreRow(hiddenCount: Int) -> some View {
        Button {
            expandedVisibleSessionLimit = visibleSessionLimit + 50
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text("Show \(hiddenCount) more")
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(AgentTheme.textTertiary)
            .padding(.leading, 28)
            .padding(.trailing, 8)
            .frame(minHeight: 24, maxHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show more sessions of this project")
    }

    /// Fuß-Zeile unter den aktiven Subagent-Kindern: zählt die verborgenen
    /// FERTIGEN Kinder und blendet sie auf Klick ein (Stufe 2, lokaler State
    /// — Stufe 1 ist das Chip-Chevron). Bewusst die LEISESTE Zeile der
    /// Gruppe — kleiner und flacher als eine Kind-Zeile, ohne Rahmen/Fläche.
    /// Mit dem B4-Chip (2026-07-10) ohne Segmentleiste: den Fertig-Anteil
    /// trägt niemand mehr, die Zahl reicht. Ungelesenes im verborgenen Teil
    /// markiert ein blauer Punkt (Details beim Aufklappen an den Kind-Zeilen).
    private func subagentFooterRow(
        parentID: UUID,
        split: SubagentChildSplit,
        isExpanded: Bool
    ) -> some View {
        Button {
            if finishedExpandedParentIDs.contains(parentID) {
                finishedExpandedParentIDs.remove(parentID)
            } else {
                finishedExpandedParentIDs.insert(parentID)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 6.5, weight: .semibold))
                Text("\(split.hidden.count) done")
                    .font(.system(size: 11))
                    .monospacedDigit()
                if split.hiddenUnreadCount > 0 {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 5, height: 5)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(AgentTheme.textTertiary)
            // 52 = 8 (Row-Außenrand der SessionListButton-Zeilen) + 44
            // (Subagent-Einzug): bündig mit den Kind-Zeilen darüber — die
            // Fußzeile gehört zur Subagent-Ebene, nicht zur Chat-Ebene.
            .padding(.leading, 52)
            .padding(.trailing, 8)
            .frame(minHeight: 22, maxHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(SubagentFooterHelp.text(done: split.hidden.count, unread: split.hiddenUnreadCount, isExpanded: isExpanded))
    }

    /// Eingerückte Kind-Zeile eines Subagent-Jobs. Bewusst OHNE Drag&Drop
    /// (Kinder kleben an ihrem Parent) und mit reduziertem Kontextmenü.
    @ViewBuilder
    private func subagentChildRow(_ child: AgentChatSession) -> some View {
        let closeAction = SidebarCloseAction.resolve(scope: sidebarScope, session: child)
        SessionListButton(
            session: child,
            isSelected: selectedSessionID == child.id,
            isMultiSelected: false,
            isOpenTab: openTabIDs.contains(child.id),
            accentColorHex: project.color,
            statusStore: statusStore,
            isAutoRenaming: false,
            isMissingTranscript: false,
            closeIcon: closeAction.icon,
            closeHelp: closeAction.help,
            indentAsSubagent: true,
            isUnreadSubagentResult: unreadSubagentSessionIDs.contains(child.id),
            onSelect: { onSelectSession(child.id) },
            onClose: { onCloseSession(child) }
        )
        .equatable()
        .contextMenu {
            subagentChildMenu(child)
        }
    }

    @ViewBuilder
    private func sessionRow(_ session: AgentChatSession, split: SubagentChildSplit?) -> some View {
        // Der Fortschritts-Chip speist sich aus dem Split (einmal pro Parent
        // berechnet): laufend = Nenner-Abzug, verborgen fertig = Chevron.
        let closeAction = SidebarCloseAction.resolve(scope: sidebarScope, session: session)
        SessionListButton(
            session: session,
            isSelected: selectedSessionID == session.id,
            isMultiSelected: multiSelection.contains(session.id),
            isOpenTab: openTabIDs.contains(session.id),
            accentColorHex: project.color,
            statusStore: statusStore,
            isAutoRenaming: autoRenamingSessionIDs.contains(session.id),
            isMissingTranscript: missingTranscriptSessionIDs.contains(session.id),
            closeIcon: closeAction.icon,
            closeHelp: closeAction.help,
            isUnreadSubagentResult: unreadSubagentSessionIDs.contains(session.id),
            runningChildCount: split?.workingCount ?? 0,
            erroredChildCount: split?.erroredCount ?? 0,
            unreadChildCount: split?.hiddenUnreadCount ?? 0,
            childCount: split?.totalCount ?? 0,
            isChildrenExpanded: expandedSubagentParentIDs.contains(session.id),
            onSelect: { onSelectSession(session.id) },
            onClose: { onCloseSession(session) },
            onToggleChildren: { onToggleSubagentChildren(session.id) }
        )
        // .equatable() VOR den Drag-Modifiern — die Modifier-Kette dahinter
        // bleibt byte-identisch zum reaktivierten Drag&Drop (7e84b7c).
        .equatable()
        .sidebarDraggable(
            DraggableSession(sessionID: session.id, sourceProjectID: project.id),
            enabled: isDragEnabled
        ) {
            sessionDragPreview(session)
        }
        .dropDestination(for: DraggableSession.self) { items, _ in
            dropTargetedSessionID = nil
            guard let dropped = items.first else { return false }
            onSessionDrop(dropped, session.id, project.id)
            return true
        } isTargeted: { targeted in
            if targeted {
                dropTargetedSessionID = session.id
            } else if dropTargetedSessionID == session.id {
                dropTargetedSessionID = nil
            }
        }
        // Einfügelinie „landet vor dieser Zeile" — analog zur Tab-Leiste.
        .overlay(alignment: .top) {
            if dropTargetedSessionID == session.id {
                Capsule()
                    .fill(AgentTheme.accent)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.1), value: dropTargetedSessionID)
        .contextMenu {
            sessionMenu(session)
        }
    }

    private func toggleOrigins() {
        if !isExpanded { onToggleExpanded() }
        if isExpanded || !showsOrigins { onToggleOrigins() }
    }

    private var groupHeader: some View {
        HStack(spacing: 3) {
            Button(action: onToggleExpanded) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .medium))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(AgentTheme.textTertiary)
                    .frame(width: 16, height: 24).contentShape(Rectangle())
            }.accessibilityLabel(isExpanded ? String(localized: "Hide chats") : String(localized: "Show chats"))
            Button(action: onSelectProject) {
                HStack(spacing: 7) {
                    ProjectAvatar(project: project, size: 16)
                    Text(verbatim: project.name).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AgentTheme.textPrimary).lineLimit(1).truncationMode(.tail)
                    if blocks.workspaceHints.isEmpty && olderIDs.isEmpty, let branch = project.lastBranch {
                        Text(verbatim: branch).font(.system(size: 11)).foregroundStyle(AgentTheme.textTertiary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    }
                }.frame(minWidth: 80, maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .help([project.name, project.lastBranch, project.path].compactMap { $0 }.joined(separator: " · "))
            if let first = blocks.workspaceHints.first {
                let multiple = blocks.workspaceHints.count > 1
                let open = isExpanded && showsOrigins
                Button(action: toggleOrigins) {
                    HStack(spacing: 3) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9))
                        if multiple {
                            Text(verbatim: String(blocks.workspaceHints.count))
                            Image(systemName: "square.stack")
                        } else {
                            Text(verbatim: first.name).lineLimit(1).truncationMode(.tail)
                            Text(verbatim: String(first.sessionIDs.count)).monospacedDigit().fixedSize()
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(open ? AgentTheme.accent : AgentTheme.textSecondary)
                    .frame(minWidth: 32, maxWidth: multiple ? 38 : 78, minHeight: 24, alignment: .trailing)
                    .contentShape(Rectangle())
                }.help(blocks.workspaceHints.map { "\($0.name) · \($0.sessionIDs.count)" }.joined(separator: "\n"))
                .accessibilityLabel("Show workspace chats")
                .layoutPriority(1)
            }
            if let workspaceOccupancyLabel {
                Text(workspaceOccupancyLabel).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(AgentTheme.accent).fixedSize()
                    .help("The grid shows \(workspaceOccupancyLabel) active chats — final stage 3×3 reached")
            }
            if !olderIDs.isEmpty {
                Button { historyPresented.toggle() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                        Text(verbatim: String(olderIDs.count)).monospacedDigit()
                    }.font(.system(size: 11)).foregroundStyle(AgentTheme.textSecondary)
                        .padding(.horizontal, 3).frame(height: 24).contentShape(Rectangle())
                }.fixedSize().help("Older chats").accessibilityLabel("Older chats")
                    .accessibilityValue(Text(verbatim: String(olderIDs.count)))
                    .popover(isPresented: $historyPresented, arrowEdge: .trailing) {
                        RegieProjectHistory(project: project, ids: olderIDs, choose: openOlder, menu: sessionMenu)
                    }
            }
            Button(action: onOpenAsWorkspace) {
                Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isWorkspaceOpen ? AgentTheme.accent : AgentTheme.textSecondary)
                    .frame(width: 19, height: 24).contentShape(Rectangle())
            }.disabled(!canOpenAsWorkspace && !isWorkspaceOpen)
            .help(isWorkspaceOpen ? String(localized: "Show project grid again") : canOpenAsWorkspace
                ? String(localized: "Open project as workspace (live grid of the active chats)")
                : String(localized: "No active chats in this project"))
            if worktreeProjects.isEmpty {
                Button { onNewChat(project) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isHeaderHovered ? AgentTheme.textSecondary : AgentTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Start a new Codex chat in the project")
            } else {
                // In der Gruppe stehen auch Chats aus Arbeitsordnern:
                // Das Plus fragt, wo der neue Chat startet, statt still
                // den Hauptordner zu nehmen (WM8-102).
                Menu {
                    Button { onNewChat(project) } label: {
                        Label("Main folder", systemImage: "folder")
                    }
                    ForEach(worktreeProjects) { worktree in
                        Button { onNewChat(worktree) } label: {
                            Label(worktree.name, systemImage: AgentWorkingCopyBadge.iconName(.worktree))
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isHeaderHovered ? AgentTheme.textSecondary : AgentTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New chat: choose the main folder or a worktree")
            }
        }
        // Pfeilmitte auf der Leitlinie der Gruppe (SidebarGroupGuide.lineX).
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(minHeight: 28, maxHeight: 28)
        .background(isSessionDragOver || isProjectDragOver ? AgentTheme.selection : headerBackground, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 7)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .onHover { isHeaderHovered = $0 }
        .sidebarDraggable(DraggableProject(projectID: project.id), enabled: isDragEnabled) {
            projectDragPreview
        }
        .dropDestination(for: DraggableProject.self) { items, _ in
            guard let dropped = items.first, dropped.projectID != project.id else { return false }
            onProjectDrop(dropped, project.id)
            return true
        } isTargeted: { isProjectDragOver = $0 }
        .dropDestination(for: DraggableSession.self) { items, _ in
            guard let dropped = items.first else { return false }
            onSessionDrop(dropped, nil, project.id)
            return true
        } isTargeted: { isSessionDragOver = $0 }
        .contextMenu {
            if let branch = project.lastBranch { Text(verbatim: branch) }
            if !olderIDs.isEmpty { Button("Older chats") { historyPresented = true } }
            ForEach(blocks.workspaceHints) { hint in
                Button { onJumpToWorkspace(hint.workspaceID) } label: {
                    Label { Text(verbatim: hint.name) } icon: { Image(systemName: "arrow.up") }
                }
            }
            Button("Open as workspace", systemImage: "square.grid.2x2") {
                onOpenAsWorkspace()
            }
            .disabled(!canOpenAsWorkspace && !isWorkspaceOpen)
            Divider()
            Button("Rename…", systemImage: "pencil") {
                onRenameProjectRequest(project)
            }
            Menu("Color") {
                ForEach(AgentProjectColor.palette, id: \.self) { color in
                    Button {
                        onSetProjectColor(project.id, color)
                    } label: {
                        Label {
                            Text(AgentChatColorName.label(for: color))
                        } icon: {
                            Image(nsImage: colorSwatchImage(hex: color))
                        }
                    }
                }
            }
            Divider()
            Button("Choose icon…", systemImage: "photo") {
                onChooseProjectIcon(project)
            }
            Button("Detect icon automatically", systemImage: "sparkles.rectangle.stack") {
                onAutoDetectProjectIcon(project)
            }
            // Nur gespeicherte Werte: Das Menü entsteht mit jedem Neuzeichnen.
            if project.iconRelativePath != nil || project.customIconAbsolutePath != nil {
                Button("Remove icon", systemImage: "xmark.circle", role: .destructive) {
                    onClearProjectIcon(project.id)
                }
            }
            Divider()
            Button("Delete project…", systemImage: "trash", role: .destructive) {
                onDeleteProject(project)
            }
        }
    }

    /// Projekt-Header werden nicht als „selektiert" hervorgehoben — genau
    /// EINE Selektions-Markierung in der Sidebar: die aktive Chat-Zeile.
    /// Ausnahme: Als Anker der offenen Projekt-View trägt der Header die
    /// Workspace-Aktiv-Tönung (gleiche Optik wie Workspace-Header).
    private var headerBackground: Color {
        if isWorkspaceOpen { return AgentTheme.accentTint }
        if isHeaderHovered { return AgentTheme.hover }
        return Color.clear
    }

    /// Leichtgewichtiges Drag-Preview statt System-Snapshot der Live-Row.
    /// Die Rows haben Animationen (`contentTransition`, Hover-States) — beim
    /// Mai-2026-Haenger war teures Preview-Rendering ein Verdaechtiger, daher
    /// bekommen Drags hier bewusst eine statische, billige Ansicht.
    private func sessionDragPreview(_ session: AgentChatSession) -> some View {
        HStack(spacing: 6) {
            AgentSessionIcon(session: session, size: 11, tint: AgentTheme.textSecondary)
            Text(session.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AgentTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(AgentTheme.sidebar, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AgentTheme.border, lineWidth: 1))
    }

    private var projectDragPreview: some View {
        HStack(spacing: 6) {
            ProjectAvatar(project: project)
            Text(project.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AgentTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(AgentTheme.sidebar, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AgentTheme.border, lineWidth: 1))
    }
}

extension View {
    /// Haengt `.draggable(payload, preview:)` nur an, wenn das Escape-Hatch
    /// `agentSidebarDragEnabled` nicht gezogen wurde (siehe `AppPreferences`).
    /// Hintergrund: `.draggable` + `LazyVStack` hat im Mai 2026 die ganze App
    /// eingefroren (gefixt in 60ca683). Der Sidebar-Container ist seitdem ein
    /// nicht-lazy `VStack` — sollte der Haenger trotzdem zurueckkommen, laesst
    /// sich das Feature per `defaults write` ohne Rebuild deaktivieren.
    @ViewBuilder
    func sidebarDraggable<Payload: Transferable, Preview: View>(
        _ payload: Payload,
        enabled: Bool,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        if enabled {
            self.draggable(payload, preview: preview)
        } else {
            self
        }
    }
}

/// Die „Agenten-Straße" des Subagent-Chips (B4, 2026-07-10): 1 Balken =
/// 1 laufender Agent (vom Aufrufer bei 6 gedeckelt — die Zahl daneben trägt
/// die Wahrheit). Über die Reihe wandert das Lauflicht der Transcription-Bar
/// links → rechts. Die Phase kommt aus der WANDUHR (`TimelineView`), nicht
/// aus per-Balken-`onAppear`-Animationen: eine gemeinsame Zeitbasis für alle
/// Balken (und alle Rows) — kommt ein Agent dazu oder fällt einer weg,
/// steigt der Balken in korrekter Phase ein statt eigenständig loszupulsen,
/// und nichts driftet über Re-Renders auseinander. Nur Opazität variiert —
/// keine Geometrie, kein Layout-Zappeln.
struct SubagentRoad: View {
    let barCount: Int

    /// Gesamtzyklus wie der CSS-Keyframe „scan" des Prototyps (1,1 s) …
    nonisolated static let cycle: Double = 1.1
    /// … mit 0,13 s Phasenversatz je Balken (Lauflicht links → rechts).
    nonisolated static let stagger: Double = 0.13

    var body: some View {
        Group {
            if AgentStatusPulse.continuousEnabled {
                // A/B-Schalter an: altes Lauflicht (30 fps). Jeder Frame gleicht die
                // Display-List des ganzen Fensters ab (LR-AU-002).
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    bars(at: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                // Ruhig-Modus: eingefrorene Welle (versetzte Opazitäten), keine
                // TimelineView — die Anzahl der Balken trägt die Information.
                bars(at: Self.restTime)
            }
        }
        .fixedSize()
        .accessibilityHidden(true) // die Zahl daneben trägt die Information
    }

    /// Fester Zeitpunkt der eingefrorenen Welle im Ruhig-Modus.
    nonisolated static let restTime: Double = 0.2

    private func bars(at now: TimeInterval) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<barCount, id: \.self) { index in
                Capsule()
                    .fill(AgentTheme.statusWorking)
                    .frame(width: 2, height: 7)
                    .opacity(Self.opacity(at: now, index: index))
            }
        }
    }

    /// Helligkeit eines Balkens zum Zeitpunkt `time` — pur + getestet
    /// (SubagentRoadWaveTests). Kurve wie „scan": schneller Anstieg auf den
    /// ersten 18 % des Zyklus, langsames Abklingen über den Rest; Balken i
    /// ist exakt die um i·stagger verschobene Kurve von Balken 0.
    nonisolated static func opacity(at time: TimeInterval, index: Int) -> Double {
        var phase = ((time - Double(index) * stagger) / cycle)
            .truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        let rise = 0.18
        let value = phase < rise
            ? phase / rise
            : 1 - (phase - rise) / (1 - rise)
        return 0.3 + 0.7 * value
    }
}

/// Subagent-Chip an einer Parent-Row — „Agenten-Straße, randlos" (B4,
/// beschlossen 2026-07-10, Prototyp docs/design/subagent-chip-strasse-
/// varianten.html): kein Kasten, kein Fertig-Bruch, keine Segmentleiste.
/// Grammatik: läuft etwas → Straße (1 Balken = 1 laufender Agent,
/// Deckel 6, Lauflicht links → rechts) + grüne Laufzahl; Ruhe → nur die
/// graue Bestandszahl. Fehler = roter Stand-Balken + Zahl, Ungelesen =
/// blauer Punkt. Das Chevron bleibt der Button (klappt ALLE Kinder auf/zu).
/// Geteilt zwischen `SessionListButton` (Chat-Liste) und
/// `PinnedSessionRow` (Workspace-Rows) — eine Optik, eine Pflege-Stelle.
struct SubagentChildrenChip: View {
    let childCount: Int
    let runningChildCount: Int
    let erroredChildCount: Int
    let unreadChildCount: Int
    let isChildrenExpanded: Bool
    let onToggle: () -> Void

    /// Nimmt der Chip so viel Platz, dass in einer vollen Zeile nur noch der
    /// Titel nachgeben kann?
    static func isWide(running: Int, errored: Int) -> Bool {
        running > 3 || errored > 9 || (running > 0 && errored > 0)
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: isChildrenExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(runningChildCount > 0 ? AgentTheme.statusWorking : AgentTheme.textTertiary)
            if runningChildCount > 0 {
                SubagentRoad(barCount: min(runningChildCount, 6))
                Text("\(runningChildCount)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(AgentTheme.statusWorking)
            } else {
                Text("\(childCount)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(AgentTheme.textTertiary)
            }
            if erroredChildCount > 0 {
                Capsule()
                    .fill(AgentTheme.statusError)
                    .frame(width: 2, height: 7)
                Text("\(erroredChildCount)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(AgentTheme.statusError)
            }
            if unreadChildCount > 0 {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 4, height: 4)
            }
        }
        // Randlos, aber die Klick-Fläche bleibt in voller Chip-Größe
        // erhalten (Padding ohne Optik).
        .padding(.horizontal, 2)
        .padding(.vertical, 1.5)
        .fixedSize()
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var helpText: String {
        var parts: [String] = []
        if runningChildCount > 0 {
            parts.append(String(localized: "\(runningChildCount) of \(childCount) subagents running"))
        } else {
            parts.append(String(localized: "\(childCount) subagents"))
        }
        if erroredChildCount > 0 { parts.append(String(localized: "\(erroredChildCount) failed")) }
        if unreadChildCount > 0 { parts.append(String(localized: "\(unreadChildCount) unread")) }
        let action = isChildrenExpanded ? String(localized: "click to collapse") : String(localized: "click to expand")
        return parts.joined(separator: " · ") + " — " + action
    }
}

struct SessionListButton: View {
    let session: AgentChatSession
    let isSelected: Bool
    /// Teil einer Mehrfach-Auswahl (Cmd/Shift-Klick) — Akzent-Ring zusätzlich
    /// zur aktiven (`isSelected`) Zeile.
    var isMultiSelected: Bool = false
    /// `true` wenn der Chat gerade als Tab in der globalen Bar offen ist —
    /// offene Chats erscheinen heller als geschlossene (Sidebar = Bestand,
    /// Tab-Bar = aktive Auswahl).
    let isOpenTab: Bool
    /// Projektfarbe (Hex) für den Auswahl-Akzent im Einzug — ersetzt die
    /// frühere Connector-Linie.
    let accentColorHex: String?
    /// Stabile Store-Referenz — bewusst KEIN @ObservedObject: Die Row
    /// subscribt per `onReceive` nur auf den Status IHRER Session
    /// (statusPublisher), statt bei jedem Tick irgendeiner Session neu zu
    /// rendern. Der Status (inkl. awaitingInput) kommt vollständig aus dem
    /// `AgentSessionStatusCoordinator` — kein Fallback mehr auf „PTY läuft"
    /// (der ließ frische Chats ohne Prompt fälschlich pulsieren).
    let statusStore: AgentSessionRuntimeStatusStore
    /// `true` waehrend der AutoNamer fuer diese Session einen
    /// `claude -p`-Subprocess laufen hat. UI zeigt Sparkles-Pulse statt
    /// des normalen Status-Dots.
    let isAutoRenaming: Bool
    /// `true` wenn zu dieser (abgeschlossenen) Session kein Transkript auf der
    /// Platte liegt: entweder gelöscht (z.B. von Claudes Cleanup) oder nie
    /// entstanden, weil keine Nachricht gesendet wurde. Row wird ausgegraut;
    /// welcher Fall es ist, entscheidet `MissingTranscriptBadge`.
    var isMissingTranscript: Bool = false
    /// Icon + Tooltip der Hover-Aktion rechts. Default = Archivieren; der
    /// Archiv-Modus der Sidebar nutzt dieselbe Row mit „Wiederherstellen".
    var closeIcon: String = "xmark"
    var closeHelp: String = String(localized: "Archive")
    /// Subagent-Kind unter seiner Parent-Row: stärkerer Einzug (44 statt 28)
    /// + SUB-Pill. Kinder haben kein Drag&Drop (macht der Aufrufer).
    var indentAsSubagent: Bool = false
    /// Ungelesenes Subagent-Ergebnis (running→done/failed, noch nicht
    /// geöffnet): blauer Dot statt des grauen Idle-Punkts.
    var isUnreadSubagentResult: Bool = false
    /// Anzahl aktuell LAUFENDER Subagent-Kinder dieser Session — speist die
    /// Agenten-Straße (1 Balken = 1 laufender Agent) + die grüne Laufzahl.
    var runningChildCount: Int = 0
    /// Fehlgeschlagene Kinder — roter Stand-Balken + rote Zahl im Chip
    /// (kaputt bewegt sich nicht; der Kontrast zur laufenden Straße trägt).
    var erroredChildCount: Int = 0
    /// Verborgene fertige Kinder mit ungelesenem Ergebnis — blauer Punkt
    /// am Chip-Ende (nur „da ist was", keine Zahl).
    var unreadChildCount: Int = 0
    /// Gesamtzahl der Subagent-Kinder — die graue Bestandszahl im
    /// Ruhezustand; der Chip erscheint, sobald es welche gibt.
    var childCount: Int = 0
    /// Sind die Kinder ausgeklappt (Stufe 1)? Steuert das Chevron im Chip.
    var isChildrenExpanded: Bool = false
    var onSelect: () -> Void
    var onClose: () -> Void
    /// Klick auf den Kinder-Chip (Auf-/Einklappen). Closures sind — wie
    /// onSelect/onClose — bewusst NICHT Teil des Equatable-Vergleichs.
    var onToggleChildren: (() -> Void)?

    /// Nicht privat: Bilder und Tests zeigen damit den Hover-Zustand.
    @State var isHovered = false
    /// Live-Status via Per-Item-Publisher; umgeht den Equatable-Skip korrekt
    /// (Updates kommen über @State, nicht über Parent-Re-Render).
    @State private var liveStatus: AgentSessionRuntimeStatus?

    private var customColor: Color? {
        guard let hex = session.color, !hex.isEmpty else { return nil }
        return Color(hex: hex)
    }

    var body: some View {
        let _ = PerfSignposts.sidebar.emitEvent("sidebar.bodyEval.sessionRow")
        Button(action: onSelect) {
            ZStack(alignment: .leading) {
                // Auswahl-Akzent (Indigo) im Einzug — genau eine Markierung,
                // einheitlich mit dem Indigo-Selektions-Hintergrund.
                if isSelected {
                    Capsule()
                        .fill(AgentTheme.accent)
                        .frame(width: SidebarGroupGuide.markWidth, height: 14)
                        .padding(.leading, SidebarGroupGuide.markInset)
                }

                HStack(spacing: SidebarGroupGuide.gap) {
                    Group {
                        if let customColor {
                            Circle()
                                .fill(customColor.opacity(isSelected ? 0.95 : 0.7))
                                .frame(width: 6, height: 6)
                        } else {
                            AgentSessionIcon(session: session, size: 11, tint: AgentTheme.textTertiary)
                        }
                    }
                    .frame(width: SidebarGroupGuide.iconSize)
                    .opacity(isOpenTab || isSelected ? 1 : 0.55)

                    Text(session.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: minimumTitleWidth, alignment: .leading)
                        .layoutPriority(1)
                        // Smooth crossfade wenn der AutoNamer den Titel
                        // austauscht — statt eines harten Pops.
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.3), value: session.title)
                        .help(session.title)

                    AgentWorkingCopyMarker(copy: session.workingCopy)

                    if session.isBackgroundChat {
                        kindPill("BG", color: .indigo)
                            .help("Background agent — runs independently of this window")
                    } else if session.isAgentView {
                        kindPill("VIEW", color: .orange)
                            .help("Agent overview — Claude’s dashboard of all sessions")
                    } else if session.isSubagentJob {
                        kindPill("SUB", color: .teal)
                            .help("Subagent — a helper chat started by another chat")
                    }

                    if childCount > 0 {
                        subagentChildrenChip
                    }

                    Spacer(minLength: 0)
                    if !session.isTerminal && session.status != .archived {
                        RegieRowMarks(id: session.id, clickable: true, compact: session.activeUsageLimit() != nil && childCount > 0)
                    }
                    trailingIndicator
                        // Vor dem Titel: Sonst ragen Zeit oder Limit über ihn.
                        .layoutPriority(2)
                }
                .padding(.leading, SidebarGroupGuide.iconInset + (indentAsSubagent ? 16 : 0))
                .padding(.trailing, 8)
            }
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if isMultiSelected {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AgentTheme.accent.opacity(0.8), lineWidth: 1.5)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onReceive(statusStore.statusPublisher(for: session.id)) { liveStatus = $0 }
        // Zusammengefasstes VoiceOver-Element (Titel, Status) + Schließen-Aktion
        // ohne Hover erreichbar (LR-AU-009).
        .accessibilityLabel(AgentRowAccessibility.summary(title: session.title, status: resolvedStatus, project: nil))
        .accessibilityAction(named: Text(verbatim: closeHelp)) { onClose() }
    }

    private var titleColor: Color {
        if isMissingTranscript { return AgentTheme.textTertiary }
        return (isSelected || isOpenTab) ? AgentTheme.textPrimary : AgentTheme.textSecondary
    }

    private var trailingIndicator: some View {
        SidebarRowTrailing(showsClose: isHovered || isSelected, closeIcon: closeIcon, closeHelp: closeHelp,
                           onClose: onClose) {
            if isMissingTranscript {
                MissingTranscriptBadge(session: session)
            } else {
                statusIndicator
            }
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        // Auto-Rename hat Vorrang über den Runtime-Status: der User soll
        // wissen warum sich gleich der Titel ändert.
        if isAutoRenaming {
            Image(systemName: "sparkles")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(AgentTheme.accent)
                .help("Title is being generated automatically …")
        } else if isUnreadSubagentResult, resolvedStatus == .idle || resolvedStatus == nil {
            // Fertiger Subagent-Job mit ungelesenem Ergebnis: blauer Dot
            // statt des grauen Idle-Punkts (View-Wissen — kein eigener
            // RuntimeStatus-Fall).
            Circle()
                .fill(Color.blue)
                .frame(width: 7, height: 7)
                .help("New subagent result — not viewed yet")
        } else {
            if AgentStatusIndicator.limitOverlays(resolvedStatus), let limit = session.activeUsageLimit() {
                // Am Nutzungslimit (WM8-69): Sanduhr und Uhrzeit sichtbar.
                SidebarUsageLimitLabel(limit: limit)
            } else {
                switch resolvedStatus {
                case .working, .awaitingInput, .idle, .errored:
                    AgentStatusIndicator(status: resolvedStatus)
                case .stopped, .none:
                    // Kein Live-Status → „zuletzt aktiv" statt Indikator.
                    Text(SidebarRelativeTime.short(session.lastActivityAt))
                        .lineLimit(1)
                        .fixedSize()
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(AgentTheme.textTertiary)
                }
            }
        }
    }

    /// Subagent-Chip an der Parent-Row — geteilte Komponente
    /// (`SubagentChildrenChip`), damit Chat-Liste und Workspace-Rows
    /// dieselbe Optik tragen.
    private var subagentChildrenChip: some View {
        SubagentChildrenChip(
            childCount: childCount,
            runningChildCount: runningChildCount,
            erroredChildCount: erroredChildCount,
            unreadChildCount: unreadChildCount,
            isChildrenExpanded: isChildrenExpanded,
            onToggle: { onToggleChildren?() }
        )
    }

    private var resolvedStatus: AgentSessionRuntimeStatus? {
        liveStatus
    }

    /// Neben einer Nutzungsgrenze behält der Titel Platz, auch in der
    /// schmalsten Leiste. Nicht neben einem breiten Subagent-Chip: Sonst liefe
    /// eine volle Zeile über.
    private var minimumTitleWidth: CGFloat? {
        guard !SubagentChildrenChip.isWide(running: runningChildCount, errored: erroredChildCount),
              AgentStatusIndicator.limitOverlays(resolvedStatus), session.activeUsageLimit() != nil else { return nil }
        return SidebarUsageLimitLabel.minimumTitleWidth
    }

    private var rowBackground: Color {
        if isSelected { return AgentTheme.accentTint }
        if isHovered { return AgentTheme.hover.opacity(0.55) }
        return Color.clear
    }

    /// Kleines Pill-Label rechts neben dem Titel, das die "Sonder-Kind" einer
    /// Session anzeigt (BG = Background-Agent, VIEW = Claude Agents View).
    /// Wird nur fuer `.backgroundChat` und `.agentView` gezeigt — normale
    /// `.chat`-Sessions bleiben minimalistisch.
    @ViewBuilder
    private func kindPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .tracking(0.04)
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(color.opacity(0.30), lineWidth: 0.5)
            )
            .fixedSize()
    }
}

/// WICHTIG (Pflegefalle): Neue darstellungsrelevante Wert-Felder an
/// `SessionListButton` MÜSSEN hier ergänzt werden, sonst aktualisiert die Row
/// still nicht (`.equatable()` skippt den Body). Explizit NICHT verglichen:
/// `statusStore` (stabile Referenz; Live-Updates laufen über
/// onReceive+@State und umgehen den Skip korrekt) und die Action-Closures
/// (keine Render-Inputs). Abgesichert durch SessionListButtonEquatableTests.
extension SessionListButton: Equatable {
    nonisolated static func == (lhs: SessionListButton, rhs: SessionListButton) -> Bool {
        lhs.session == rhs.session
            && lhs.isSelected == rhs.isSelected
            && lhs.isOpenTab == rhs.isOpenTab
            && lhs.accentColorHex == rhs.accentColorHex
            && lhs.isAutoRenaming == rhs.isAutoRenaming
            && lhs.isMissingTranscript == rhs.isMissingTranscript
            && lhs.isMultiSelected == rhs.isMultiSelected
            && lhs.closeIcon == rhs.closeIcon
            && lhs.closeHelp == rhs.closeHelp
            && lhs.indentAsSubagent == rhs.indentAsSubagent
            && lhs.isUnreadSubagentResult == rhs.isUnreadSubagentResult
            && lhs.runningChildCount == rhs.runningChildCount
            && lhs.erroredChildCount == rhs.erroredChildCount
            && lhs.unreadChildCount == rhs.unreadChildCount
            && lhs.childCount == rhs.childCount
            && lhs.isChildrenExpanded == rhs.isChildrenExpanded
    }
}

/// Zeile der „Gepinnt"-Sektion: Repo-Badge (ProjectAvatar) statt
/// Provider-Icon, damit die Projektzugehörigkeit projektübergreifend auf
/// einen Blick erkennbar ist. Verhalten sonst wie `SessionListButton`.
struct PinnedSessionRow: View {
    let session: AgentChatSession
    let project: AgentProject?
    let isSelected: Bool
    var isMultiSelected: Bool = false
    let statusStore: AgentSessionRuntimeStatusStore
    /// `true` wenn das Transkript dieser Session nicht mehr auf der Platte
    /// liegt — toter Zeiger, ausgegraut + Hinweis (siehe `SessionListButton`).
    var isMissingTranscript: Bool = false
    /// Icon + Tooltip der Hover-Aktion rechts — wie bei `SessionListButton`
    /// aus `SidebarCloseAction` gespeist. Default = Archivieren; `nil` beim
    /// Tooltip fällt auf die terminal-bewusste Beschriftung zurück.
    var closeIcon: String = "xmark"
    var closeHelp: String?
    /// Slot-Platzierung in einer Workspace-Gruppe („S1"–„S9") — nur die
    /// Workspace-Sektion setzt das; Gepinnt-Rows bleiben unverändert.
    var slotBadge: String? = nil
    var inWorkspace = false
    /// Subagent-Chip (Grammatik wie `SessionListButton`) — nur die
    /// Workspace-Sektion setzt das; ohne Kinder bleibt die Row unverändert.
    var runningChildCount: Int = 0
    var erroredChildCount: Int = 0
    var unreadChildCount: Int = 0
    var childCount: Int = 0
    var isChildrenExpanded: Bool = false
    var onToggleChildren: (() -> Void)?
    var onSelect: () -> Void
    var onClose: () -> Void

    /// Nicht privat: Bilder und Tests zeigen damit den Hover-Zustand.
    @State var isHovered = false
    @State private var liveStatus: AgentSessionRuntimeStatus?

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: SidebarGroupGuide.gap) {
                let iconSize = inWorkspace ? SidebarGroupGuide.iconSize : 14
                if let project {
                    ProjectAvatar(project: project, size: iconSize)
                        .help(project.name)
                } else {
                    AgentSessionIcon(session: session, size: 11, tint: AgentTheme.textTertiary)
                        .frame(width: iconSize, alignment: .center)
                }

                Text(session.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isMissingTranscript ? AgentTheme.textTertiary : AgentTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: minimumTitleWidth, alignment: .leading)
                    .layoutPriority(1)
                    .help(isMissingTranscript ? MissingTranscriptBadge.hint(for: session) : session.title)

                Spacer(minLength: 0)
                AgentWorkingCopyMarker(copy: session.workingCopy)

                if childCount > 0 {
                    SubagentChildrenChip(
                        childCount: childCount,
                        runningChildCount: runningChildCount,
                        erroredChildCount: erroredChildCount,
                        unreadChildCount: unreadChildCount,
                        isChildrenExpanded: isChildrenExpanded,
                        onToggle: { onToggleChildren?() }
                    )
                }

                if !session.isTerminal { RegieRowMarks(id: session.id, clickable: true, compact: session.activeUsageLimit() != nil && childCount > 0) }
                trailingIndicator
                    .layoutPriority(2)
            }
            .padding(.leading, inWorkspace ? SidebarGroupGuide.iconInset : 10)
            .padding(.trailing, inWorkspace ? 8 : 10)
            // 26 statt 28 (WM8-80): ein Zeilenmaß mit den Projektzeilen.
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule().fill(AgentTheme.accent)
                        .frame(width: inWorkspace ? SidebarGroupGuide.markWidth : 2, height: 14)
                        .padding(.leading, inWorkspace ? SidebarGroupGuide.markInset : 2)
                }
            }
            .overlay {
                if isMultiSelected {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AgentTheme.accent.opacity(0.8), lineWidth: 1.5)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onReceive(statusStore.statusPublisher(for: session.id)) { liveStatus = $0 }
        .accessibilityLabel(AgentRowAccessibility.summary(title: session.title, status: resolvedStatus, project: project?.name))
        .accessibilityAction(named: Text(verbatim: resolvedCloseHelp)) { onClose() }
    }

    private var resolvedCloseHelp: String {
        closeHelp ?? (session.isTerminal ? String(localized: "Close terminal") : String(localized: "Archive"))
    }

    private var trailingIndicator: some View {
        SidebarRowTrailing(showsClose: isHovered || isSelected, closeIcon: closeIcon, closeHelp: resolvedCloseHelp,
                           onClose: onClose) {
            if isMissingTranscript {
                MissingTranscriptBadge(session: session)
            } else if AgentStatusIndicator.limitOverlays(resolvedStatus), let limit = session.activeUsageLimit() {
                // Am Nutzungslimit (WM8-69): Sanduhr und Uhrzeit sichtbar.
                SidebarUsageLimitLabel(limit: limit)
            } else {
                switch resolvedStatus {
                case .working, .awaitingInput, .idle, .errored:
                    AgentStatusIndicator(status: resolvedStatus)
                case .stopped, .none:
                    // Kein Live-Status → „zuletzt aktiv" statt Indikator.
                    let date = session.lastActivityAt
                    let relative = SidebarRelativeTime.short(date)
                    Text(verbatim: inWorkspace && Date().timeIntervalSince(date) < 86400
                        ? date.formatted(date: .omitted, time: .shortened) : relative)
                        .help(date.formatted() + " · " + relative)
                        .lineLimit(1)
                        .fixedSize()
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(AgentTheme.textTertiary)
                }
            }
        }
    }

    private var resolvedStatus: AgentSessionRuntimeStatus? {
        liveStatus
    }

    /// Neben einer Nutzungsgrenze behält der Titel Platz, auch in der
    /// schmalsten Leiste. Nicht neben einem breiten Subagent-Chip: Sonst liefe
    /// eine volle Zeile über.
    private var minimumTitleWidth: CGFloat? {
        guard !SubagentChildrenChip.isWide(running: runningChildCount, errored: erroredChildCount),
              AgentStatusIndicator.limitOverlays(resolvedStatus), session.activeUsageLimit() != nil else { return nil }
        return SidebarUsageLimitLabel.minimumTitleWidth
    }

    private var rowBackground: Color {
        if isSelected { return AgentTheme.accentTint }
        if isHovered { return AgentTheme.hover.opacity(0.55) }
        return Color.clear
    }
}

/// Rechter Bereich einer Chat-Zeile. Status, Zeit oder Limit bleiben immer im
/// Layout; beim Überfahren und an der Auswahl liegt der Schließen-Knopf darüber,
/// und der Inhalt darunter wird nur unsichtbar. So bleibt die Breite gleich, und
/// der Titel springt nicht, wenn die Maus über die Liste fährt. Ein verdeckter
/// Status-Punkt ruht (`agentStatusPulseResting`): kein unsichtbarer Puls.
struct SidebarRowTrailing<Content: View>: View {
    let showsClose: Bool
    let closeIcon: String
    let closeHelp: String
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .environment(\.agentStatusPulseResting, showsClose)
            .opacity(showsClose ? 0 : 1)
            .allowsHitTesting(!showsClose)
            .accessibilityHidden(showsClose)
            .frame(minWidth: 28, alignment: .trailing)
            .overlay(alignment: .trailing) {
                if showsClose {
                    // Echter Button statt Image + onTapGesture (LR-AU-009); dieselbe
                    // Aktion hängt zusätzlich als accessibilityAction an der Zeile.
                    Button(action: onClose) {
                        Image(systemName: closeIcon)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(AgentTheme.textSecondary)
                            .frame(width: 16, height: 16)
                            .background(AgentTheme.hover, in: RoundedRectangle(cornerRadius: 3))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(closeHelp)
                    .help(closeHelp)
                }
            }
    }
}

struct SidebarCommandRow: View {
    let icon: String
    let title: String
    var isActive: Bool = false
    var trailingIcon: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16)
                .foregroundStyle(isActive ? AgentTheme.textPrimary : AgentTheme.textSecondary)
            Text(title)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? AgentTheme.textPrimary : AgentTheme.textSecondary)
                .lineLimit(1)
            Spacer()
            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AgentTheme.textTertiary)
                    .frame(width: 16)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct SidebarRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(rowBackground(pressed: configuration.isPressed))
            )
            .padding(.horizontal, 8)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func rowBackground(pressed: Bool) -> Color {
        if pressed { return AgentTheme.selectionStrong }
        if isHovered { return AgentTheme.hover }
        return Color.clear
    }
}

/// Hover-/Press-Hintergrund für Zeilen in Popovers (z. B. Projekt-Picker des
/// „Neuer Chat"-Split-Buttons). Wie `SidebarRowButtonStyle`, aber ohne Einzug —
/// die Popover-Zeilen sollen über die volle Breite hovern.
struct PopoverRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isHovered || configuration.isPressed ? AgentTheme.hover : Color.clear)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}

/// Feine senkrechte Linie hinter den Chats einer Gruppe (Workspace, Projekt).
/// Sie liegt unter dem Klapp-Pfeil des Kopfes; die Auswahl zeichnet ihr eigenes
/// Stück in Akzentfarbe darüber. Rein grafisch, ohne Trefferfläche.
struct SidebarGroupGuide: View {
    /// x-Position der Linie in der Seitenleiste (Mitte des Kopf-Pfeils).
    static let lineX: CGFloat = 21
    // Gemeinsame Spalten für Projekt- und Workspace-Chats, unabhängig vom Symbol.
    static let iconInset: CGFloat = 27
    static let iconSize: CGFloat = 12
    static let gap: CGFloat = 6
    static let markInset = lineX - 8 - 1
    static let markWidth: CGFloat = 3
    /// Etwas kräftiger als die Abschnittslinien, damit sie auch neben Symbolen trägt.
    static let color = Color.dynamic(light: Color.black.opacity(0.15), dark: Color.white.opacity(0.15))
    var bottomInset: CGFloat = 2

    var body: some View {
        Rectangle()
            .fill(Self.color)
            .frame(width: 1)
            .padding(.top, 2)
            .padding(.bottom, bottomInset)
            .padding(.leading, Self.lineX)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
