import SwiftUI

/// Nur Geometrie, keine Texte oder Pfade. Getrennt nach Fassung und Ansicht.
@Observable final class ShelfReading {
    enum Face { case editorial, plain, serif }
    struct Key: Hashable {
        let id: UUID
        let digest: Data
        let source: Bool
    }
    var face = Face.plain
    var size: CGFloat = 14
    /// Welches Dokument je Chat offen ist. Überlebt den Wechsel des Reiters, nicht den Neustart.
    @ObservationIgnored var opened: [UUID: UUID] = [:]
    @ObservationIgnored private var offsets: [Key: CGFloat] = [:]
    func offset(_ key: Key) -> CGFloat { offsets[key] ?? 0 }
    func record(_ key: Key, y: CGFloat, end: CGFloat) {
        // Nach dem Einklappen reicht der sichtbare Bereich oft bis zum Ende.
        // Das ist keine bewusste Bewegung der Leseposition.
        guard end > 2, offset(key) <= end || y < end - 1 else { return }
        if offsets.count >= 500, offsets[key] == nil, let first = offsets.keys.first { offsets[first] = nil }
        offsets[key] = min(max(0, y), end)
    }
}

/// Beobachtet nur den eigenen ClipView, nie das komplette Fenster. Beim Wechsel
/// der Ansicht wird der noch ausstehende Layout-Aufruf des Vorgängers ungültig.
@MainActor final class ShelfScroll: ObservableObject {
    @Published private(set) var percent: Int?
    private weak var scroll: NSScrollView?
    private var reading: ShelfReading?
    private var key: ShelfReading.Key?
    private var observers: [NSObjectProtocol] = []
    private var layoutPending = false
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func connect(_ view: NSScrollView, reading: ShelfReading, key: ShelfReading.Key) {
        if scroll === view, key == self.key { return }
        disconnect()
        self.reading = reading; self.key = key; scroll = view
        let clip = view.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        view.documentView?.postsFrameChangedNotifications = true
        func observe(_ name: Notification.Name, _ object: NSView, layout: Bool) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.measure(layout: layout) }
            })
        }
        observe(NSView.boundsDidChangeNotification, clip, layout: false)
        observe(NSView.frameDidChangeNotification, clip, layout: true)
        if let doc = view.documentView { observe(NSView.frameDidChangeNotification, doc, layout: true) }
        measure(layout: true)
    }
    func disconnect() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll(); scroll = nil; layoutPending = false
        if percent != nil { percent = nil }
    }
    private func measure(layout: Bool) {
        guard let view = scroll, let reading, let key else { return }
        if layout {
            guard !layoutPending else { return }
            layoutPending = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.scroll === view, self.key == key else { return }
                let clip = view.contentView
                let end = max(0, (view.documentView?.frame.height ?? 0) - clip.bounds.height)
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: min(reading.offset(key), end)))
                view.reflectScrolledClipView(clip)
                self.layoutPending = false
                self.measure(layout: false)
            }
        } else if !layoutPending {
            let bounds = view.contentView.bounds
            let end = max(0, (view.documentView?.frame.height ?? 0) - bounds.height)
            reading.record(key, y: bounds.minY, end: end)
            let next = end > 2 ? Int((min(1, max(0, bounds.minY / end)) * 100).rounded()) : nil
            if next != percent { percent = next }
        }
    }
}

struct ShelfScrollAnchor: NSViewRepresentable {
    let attach: (NSScrollView) -> Void
    final class Anchor: NSView {
        var attach: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let scroll = enclosingScrollView { attach?(scroll) }
        }
    }
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor(); view.attach = attach; return view
    }
    func updateNSView(_ view: Anchor, context: Context) { view.attach = attach }
}
