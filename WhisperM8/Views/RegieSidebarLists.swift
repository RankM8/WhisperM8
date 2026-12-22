import os
import SwiftUI

/// Die beiden Scrollflächen teilen sich einen Reader. Controller und Workspace-Sprung
/// finden damit auch Ziele auf der jeweils anderen Seite der festen Leiste.
struct RegieSidebarLists<Upper: View, Filters: View, Rows: View>: View {
    let searching: Bool
    let hasUpper: Bool
    @Binding var collapsed: Bool
    let count: Int
    var selection: String? = nil
    let add: () -> Void
    @ViewBuilder let upper: () -> Upper
    @ViewBuilder let filters: () -> Filters
    @ViewBuilder let rows: (ScrollViewProxy) -> Rows

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if searching {
                    // Treffer sind eine einzige Liste, unabhängig von gespeicherten Klappzuständen.
                    scroll {
                        upper()
                        rows(proxy)
                    }
                } else {
                    RegieSidebarSplit(hasUpper: hasUpper, collapsed: collapsed,
                        upper: scroll { if hasUpper { upper() } },
                        header: VStack(spacing: 0) {
                            RegieSectionHeader(title: "Other chats", count: collapsed ? count : 0,
                                collapsed: $collapsed,
                                help: collapsed ? String(localized: "Show chats") : String(localized: "Hide chats"),
                                selection: selection, showZero: collapsed) {
                                    Button(action: add) {
                                        Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                                            .frame(width: 22, height: 24).contentShape(Rectangle())
                                    }.help("Choose or add a project for the new chat (⌘N)")
                                    .accessibilityLabel("Choose or add a project for the new chat (⌘N)")
                                }
                            if !collapsed { filters() }
                        },
                        lower: scroll { if !collapsed { rows(proxy) } })
                }
            }
            .background(ControllerListScrollFollower(proxy: proxy))
        }
    }

    private func scroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
                .overlayScrollers()
        }
    }
}

/// Teilt die Höhe zwischen Angepinnt/Workspaces und „Weitere Chats“. Die Listen
/// kommen als fertige Werte herein: Ein Zug am Griff rechnet nur das Layout neu,
/// die Chatzeilen werden dafür nicht neu gebaut.
struct RegieSidebarSplit<Upper: View, Header: View, Lower: View>: View {
    let hasUpper: Bool
    let collapsed: Bool
    let upper: Upper
    let header: Header
    let lower: Lower

    /// Anteil der oberen Liste, 0 = automatische Verteilung. Ein Anteil statt
    /// Punkten, damit die Wahl auch nach einer neuen Fensterhöhe passt.
    @AppStorage("agentSidebarChatsSplit") private var storedShare: Double = 0
    @State private var dragShare: Double?
    @State private var dragStart: CGFloat?
    @State private var room = RegieSidebarRoom()

    private var share: Double { dragShare ?? storedShare }

    var body: some View {
        RegieSidebarLayout(hasUpper: hasUpper, collapsed: collapsed, share: share, room: room) {
            upper
            VStack(spacing: 0) {
                if hasUpper && !collapsed { handle } else if collapsed { RegieSectionDivider() }
                header
            }
            lower
        }
    }

    private var handle: some View {
        RegieSectionDivider()
            .overlay {
                // Dauerhaft sichtbar: Der Griff soll auch ohne Überfahren zu finden sein.
                Capsule().fill(AgentTheme.borderStrong).frame(width: 28, height: 3)
            }
            .overlay {
                GridSplitHandle(axis: .row, onDragChanged: drag, onDragEnded: endDrag,
                                onDoubleClick: { storedShare = 0 }, onHoverChanged: { _ in })
            }
            .help("Drag to resize the chat list. Double-click for the automatic height.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Height of the chat list")
            .accessibilityAdjustableAction { direction in
                // Mehr heißt mehr Platz für „Weitere Chats“, also weniger oben.
                let step: CGFloat = direction == .increment ? -40 : 40
                storedShare = room.share(top: room.top(share: storedShare) + step)
            }
            .accessibilityAction(named: Text("Automatic height")) { storedShare = 0 }
    }

    private func drag(_ translation: CGFloat) {
        // Start ist die sichtbare Lage, sonst liefe der Griff nach einer
        // Begrenzung erst verspätet mit.
        let start = dragStart ?? room.top(share: storedShare)
        dragStart = start
        dragShare = room.share(top: start + translation)
    }

    private func endDrag() {
        if let dragShare { storedShare = dragShare }
        dragShare = nil
        dragStart = nil
    }
}

/// Zuletzt gelegte Maße. Bewusst kein beobachteter Zustand: Der Griff liest sie
/// erst beim Ziehen. SwiftUI darf Layouts abseits des Main Threads rechnen.
final class RegieSidebarRoom: Sendable {
    struct Size { var available: CGFloat = 0, upper: CGFloat = 0, lower: CGFloat = 0 }
    private let size = OSAllocatedUnfairLock(initialState: Size())

    func update(_ value: Size) { size.withLock { $0 = value } }

    func top(share: Double) -> CGFloat {
        let now = size.withLock { $0 }
        return RegieSidebarLayout.upperHeight(available: now.available, upper: now.upper, lower: now.lower,
                                              collapsed: false, share: share)
    }

    /// Anteil für eine gewünschte Höhe, auf das tatsächlich Erreichbare begrenzt.
    func share(top wanted: CGFloat) -> Double {
        let available = size.withLock { $0.available }
        guard available > 0 else { return 0 }
        let reachable = top(share: max(0.001, Double(wanted / available)))
        return max(0.001, Double(reachable / available))
    }
}

/// Die Fußzeile und die Befehle sind bereits abgezogen. Nur im normalen
/// Chatmodus konkurrieren zwei Chatlisten mit den Zeitplänen um den Platz.
struct RegieSidebarDock<Chats: View, Tasks: View>: View {
    var normal: Bool
    @ViewBuilder let chats: () -> Chats
    @ViewBuilder let tasks: () -> Tasks

    var body: some View {
        let layout = normal ? AnyLayout(RegieDockLayout()) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            VStack(spacing: 0) {
                chats()
                if !normal { Spacer(minLength: 0) }
            }
            VStack(spacing: 0) { tasks() }
        }
    }
}

private struct RegieDockLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 270, height: 420))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = ProposedViewSize(width: bounds.width, height: nil)
        let chats = subviews[0].sizeThatFits(ideal).height
        let tasks = subviews[1].sizeThatFits(ideal).height
        let minimum = subviews[1].sizeThatFits(.init(width: bounds.width, height: 0)).height
        let planned = min(tasks, max(minimum, bounds.height - chats))
        let split = max(0, bounds.height - planned)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: split))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                          proposal: .init(width: bounds.width, height: planned))
    }
}

/// Misst die ideale Höhe der beiden Listen direkt im Layout. Keine pro Zeile
/// gemessenen Zustände und keine Rückkopplung über den großen Fenster-Body.
struct RegieSidebarLayout: Layout {
    let hasUpper: Bool
    let collapsed: Bool
    var share: Double = 0
    var room: RegieSidebarRoom?

    /// Mindestens ein Kopf und eine Chatzeile bleiben auf jeder Seite stehen.
    static let minimum: CGFloat = 54

    static func upperHeight(available: CGFloat, upper: CGFloat, lower: CGFloat, collapsed: Bool,
                            share: Double = 0) -> CGFloat {
        if collapsed { return available }
        let wanted: CGFloat
        if share > 0 {
            let edge = min(minimum, available / 2)
            wanted = min(max((available * share).rounded(), edge), available - edge)
        } else {
            // Oben stehen vor dem ersten Chat zwei Köpfe, unten nur der Projektname.
            wanted = max((available * 0.55).rounded(.down), min(88, available - minimum))
        }
        // Ist eine Liste kürzer als ihr Platz, bekommt die andere den Rest.
        return min(upper, max(wanted, available - lower))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 270
        let ideal = ProposedViewSize(width: width, height: nil)
        let header = subviews[1].sizeThatFits(ideal).height
        if let height = proposal.height { return CGSize(width: width, height: max(header, height)) }
        // Platzwunsch an die untere Aufteilung: Workspace samt erster Chatzeile
        // und Projekt samt erster Chatzeile. Kurze Listen brauchen weniger.
        let top = hasUpper ? min(90, subviews[0].sizeThatFits(ideal).height) : 0
        let bottom = collapsed ? 0 : min(60, subviews[2].sizeThatFits(ideal).height)
        return CGSize(width: width, height: header + top + bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = ProposedViewSize(width: bounds.width, height: nil)
        let header = subviews[1].sizeThatFits(ideal).height
        let available = max(0, bounds.height - header)
        let upper = hasUpper && !collapsed ? subviews[0].sizeThatFits(ideal).height : 0
        let lower = collapsed ? 0 : subviews[2].sizeThatFits(ideal).height
        room?.update(.init(available: available, upper: upper, lower: lower))
        let top = Self.upperHeight(available: available, upper: upper, lower: lower, collapsed: collapsed, share: share)
        var y = bounds.minY
        for (index, height) in [top, header, available - top].enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}
