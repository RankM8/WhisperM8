import SwiftUI

/// Breite der Seitenleiste und der rechten Spalte: ziehen, merken, begrenzen.
extension AgentChatsView {
    // MARK: - Sidebar-Breite (Drag-Resize)

    /// Inspector-Anteil, der in die Sidebar-Obergrenze eingeht — nur wenn er
    /// gerade sichtbar ist.
    var activeInspectorWidth: CGFloat {
        guard isInspectorVisible else { return 0 }
        return inspectorLiveWidth ?? CGFloat(storedInspectorWidth)
    }

    /// Sidebar-Anteil aus Sicht des Inspector-Clampings (Gegenrichtung).
    var activeSidebarWidth: CGFloat {
        sidebarLiveWidth ?? CGFloat(storedSidebarWidth)
    }

    /// Die zu layoutende Inspector-Breite — Spiegel von `currentSidebarWidth`.
    func currentInspectorWidth(windowWidth: CGFloat) -> CGFloat {
        if let live = inspectorLiveWidth { return live }
        return InspectorWidthResolver.effectiveWidth(
            stored: CGFloat(storedInspectorWidth),
            windowWidth: windowWidth,
            sidebarWidth: activeSidebarWidth
        )
    }

    func handleInspectorDrag(translation: CGFloat, windowWidth: CGFloat) {
        if inspectorDragBaseWidth == nil {
            inspectorDragBaseWidth = currentInspectorWidth(windowWidth: windowWidth)
        }
        guard let base = inspectorDragBaseWidth else { return }
        inspectorLiveWidth = InspectorWidthResolver.widthDuringDrag(
            startWidth: base,
            translation: translation,
            windowWidth: windowWidth,
            sidebarWidth: activeSidebarWidth
        )
    }

    func commitInspectorDrag() {
        if let final = inspectorLiveWidth {
            storedInspectorWidth = Double(final)
        }
        inspectorDragBaseWidth = nil
        inspectorLiveWidth = nil
    }

    func resetInspectorWidth() {
        storedInspectorWidth = Double(InspectorWidthResolver.defaultWidth)
        inspectorDragBaseWidth = nil
        inspectorLiveWidth = nil
    }

    /// Die zu layoutende Sidebar-Breite: waehrend eines Drags der Live-Wert,
    /// sonst der persistierte Wunschwert — beide immer frisch gegen die
    /// aktuelle Fensterbreite geclampt (Resize/Fullscreen/kleine Fenster
    /// brauchen so kein Event-Handling).
    func currentSidebarWidth(windowWidth: CGFloat) -> CGFloat {
        if let live = sidebarLiveWidth { return live }
        return SidebarWidthResolver.effectiveWidth(
            stored: CGFloat(storedSidebarWidth),
            windowWidth: windowWidth,
            inspectorWidth: activeInspectorWidth
        )
    }

    /// Drag-Tick vom Handle: beim ersten Tick die Basis (aktuelle effektive
    /// Breite) einfrieren, dann Basis + kumulative Translation clampen.
    func handleSidebarDrag(translation: CGFloat, windowWidth: CGFloat) {
        if sidebarDragBaseWidth == nil {
            sidebarDragBaseWidth = currentSidebarWidth(windowWidth: windowWidth)
        }
        guard let base = sidebarDragBaseWidth else { return }
        sidebarLiveWidth = SidebarWidthResolver.widthDuringDrag(
            startWidth: base,
            translation: translation,
            windowWidth: windowWidth,
            inspectorWidth: activeInspectorWidth
        )
    }

    /// Drag-Ende: den (bereits geclampten) Endwert EINMAL persistieren —
    /// kein Write pro Tick.
    func commitSidebarDrag() {
        if let final = sidebarLiveWidth {
            storedSidebarWidth = Double(final)
        }
        sidebarDragBaseWidth = nil
        sidebarLiveWidth = nil
    }

    /// Doppelklick aufs Handle: zurueck auf die Standardbreite.
    func resetSidebarWidth() {
        storedSidebarWidth = Double(SidebarWidthResolver.defaultWidth)
        sidebarDragBaseWidth = nil
        sidebarLiveWidth = nil
    }
}
