import AppKit
import SwiftUI

/// Eine Bildfläche der Großansicht. Das Bild liegt in einer Ebene, die nur verschoben und
/// skaliert wird; Zoomen und Ziehen zeichnen nichts neu.
struct PictureCanvas: NSViewRepresentable {
    let image: CGImage?
    let pixels: CGSize
    let zoom: PictureZoom
    let label: String
    let actions: Actions

    /// Punkte zählen ab oben links in der Fläche.
    struct Actions {
        var click: (CGPoint, CGSize) -> Void = { _, _ in }
        var zoomBy: (CGFloat, CGPoint, CGSize) -> Void = { _, _, _ in }
        var pan: (CGSize, CGSize) -> Void = { _, _ in }
        var toggle: (CGPoint, CGSize) -> Void = { _, _ in }
        /// Größe oder Ausschnitt steht: Reicht die geladene Auflösung noch?
        var settled: (CGSize, CGFloat) -> Void = { _, _ in }
    }

    func makeNSView(context: Context) -> CanvasView { CanvasView() }
    func updateNSView(_ view: CanvasView, context: Context) {
        view.actions = actions
        view.show(image, pixels: pixels, zoom: zoom)
        view.setAccessibilityLabel(label)
    }

    final class CanvasView: NSView {
        var actions = Actions()
        private let picture = CALayer()
        private var pixels = CGSize(width: 1, height: 1)
        private var zoom = PictureZoom()
        private var pressed: CGPoint?
        private var moved = false
        /// Eine Geste zoomt oder verschiebt, sie wechselt nicht mittendrin.
        private var wheelZooms: Bool?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            picture.contentsGravity = .resize
            picture.minificationFilter = .trilinear
            layer?.addSublayer(picture)
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
        }
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        // Die Tasten gehören der Großansicht als Ganzes (`StageKeys`).
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }

        func show(_ image: CGImage?, pixels: CGSize, zoom: PictureZoom) {
            let changed = zoom != self.zoom || pixels != self.pixels
            self.pixels = pixels; self.zoom = zoom
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if picture.contents as! CGImage? !== image { picture.contents = image }
            CATransaction.commit()
            place()
            if changed { window?.invalidateCursorRects(for: self) }
        }

        override func layout() { super.layout(); place() }

        private func place() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            picture.frame = zoom.frame(view: bounds.size, pixels: pixels)
            // Ab doppelter Größe die Bildpunkte zeigen, wie sie sind.
            picture.magnificationFilter = zoom.scale(view: bounds.size, pixels: pixels) >= 3 ? .nearest : .linear
            CATransaction.commit()
            let size = bounds.size, scale = window?.backingScaleFactor ?? 2
            // Nicht während SwiftUI die Ansicht gerade aktualisiert.
            DispatchQueue.main.async { [weak self] in self?.actions.settled(size, scale) }
        }

        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseDown(with event: NSEvent) { pressed = point(event); moved = false }
        override func mouseDragged(with event: NSEvent) {
            guard let start = pressed else { return }
            let now = point(event)
            if !moved, hypot(now.x - start.x, now.y - start.y) <= 4 { return }
            if !moved { moved = true; if zoom.canPan(view: bounds.size, pixels: pixels) { NSCursor.closedHand.set() } }
            pressed = now
            actions.pan(CGSize(width: now.x - start.x, height: now.y - start.y), bounds.size)
        }
        override func mouseUp(with event: NSEvent) {
            if pressed != nil, !moved { actions.click(point(event), bounds.size) }
            pressed = nil; moved = false
            window?.invalidateCursorRects(for: self)
        }

        override func magnify(with event: NSEvent) { actions.zoomBy(1 + event.magnification, point(event), bounds.size) }
        override func smartMagnify(with event: NSEvent) { actions.toggle(point(event), bounds.size) }

        override func scrollWheel(with event: NSEvent) {
            let pans = zoom.canPan(view: bounds.size, pixels: pixels)
            let command = !event.modifierFlags.intersection([.command, .control]).isEmpty
            if event.phase == .began || event.phase == .mayBegin || (event.phase == [] && event.momentumPhase == []) {
                wheelZooms = command || !pans
            }
            let precise = event.hasPreciseScrollingDeltas
            if wheelZooms ?? !pans {
                // Der Nachlauf einer Zoomgeste schiebt nichts weiter.
                guard event.momentumPhase == [], event.scrollingDeltaY != 0 else { return }
                actions.zoomBy(exp(event.scrollingDeltaY * (precise ? 0.006 : 0.12)), point(event), bounds.size)
            } else {
                let factor: CGFloat = precise ? 1 : 12
                actions.pan(CGSize(width: event.scrollingDeltaX * factor, height: event.scrollingDeltaY * factor), bounds.size)
            }
        }

        override func resetCursorRects() {
            guard zoom.canPan(view: bounds.size, pixels: pixels) else {
                if #available(macOS 15.0, *) { addCursorRect(bounds, cursor: .zoomIn) }
                return
            }
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

/// Hält die Tastatur, solange etwas den Chat verdeckt. Ohne sie ginge jede Taste
/// ungesehen in das Terminal dahinter.
struct StageKeys: NSViewRepresentable {
    /// `true`, wenn die Taste verarbeitet wurde.
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyView { let view = KeyView(); view.handle = handle; return view }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.release() }

    final class KeyView: NSView {
        var handle: (NSEvent) -> Bool = { _ in false }
        private weak var previous: NSResponder?
        private weak var held: NSWindow?
        private var watch: NSKeyValueObservation?
        /// Noch gedrückte Taste.
        private var pressed: UInt16?

        override var acceptsFirstResponder: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        // Fängt Klicks und Scrollen neben den Knöpfen ab, damit nichts ins Terminal fällt.
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func rightMouseDown(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, held !== window else { return }
            held = window
            previous = (window.firstResponder as? KeyRest)?.previous ?? window.firstResponder
            DispatchQueue.main.async { [weak self] in self?.take() }
            // Ein Chat, der hinter der Ansicht startet, holt sich sonst den Fokus zurück.
            watch = window.observe(\.firstResponder) { [weak self] window, _ in
                guard BoardChatFocusRule.isTerminal(window.firstResponder) else { return }
                DispatchQueue.main.async { self?.take() }
            }
        }
        private func take() { if let window, window.firstResponder !== self { window.makeFirstResponder(self) } }

        func release() {
            watch = nil
            guard let held, held.firstResponder === self || held.firstResponder === held else { return }
            let target = (previous as? NSView).flatMap { $0.window === held ? $0 : nil }
            if let pressed { KeyRest.begin(pressed, in: held, previous: target) } else { held.makeFirstResponder(target) }
        }

        override func keyDown(with event: NSEvent) {
            // Tab wandert zu den Knöpfen, alles Unbekannte endet hier.
            if event.keyCode == 48 { super.keyDown(with: event); return }
            // Mit ⌘ meldet macOS das Loslassen nicht, die Taste gälte sonst für immer als gedrückt.
            pressed = event.modifierFlags.contains(.command) ? nil : event.keyCode
            _ = handle(event)
        }
        override func keyUp(with event: NSEvent) { if event.keyCode == pressed { pressed = nil } }
    }

    /// Esc schließt beim Drücken, die Taste ist dann noch unten. Ihre Wiederholungen gingen sonst ins
    /// Terminal und brächen dort den laufenden Auftrag ab. Bis zum Loslassen landen sie hier.
    final class KeyRest: NSResponder {
        private(set) weak var previous: NSView?
        private weak var window: NSWindow?
        private let code: UInt16
        private var turn = 0
        /// Das Fenster hält seinen Empfänger nicht fest.
        private static var current: KeyRest?

        private init(_ code: UInt16, _ window: NSWindow, _ previous: NSView?) {
            self.code = code; self.window = window; self.previous = previous
            super.init()
        }
        required init?(coder: NSCoder) { nil }

        static func begin(_ code: UInt16, in window: NSWindow, previous: NSView?) {
            let rest = KeyRest(code, window, previous)
            current = rest
            if window.makeFirstResponder(rest) { rest.expire() } else { current = nil; window.makeFirstResponder(previous) }
        }

        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == code, event.isARepeat { expire(); return }
            giveBack()
            // Noch einmal durch die Beobachter der App, jetzt mit dem Terminal als Empfänger: Sie
            // übersetzen etwa ⇧Eingabe und führen die Schätzung zum Entwurf.
            NSApp.postEvent(event, atStart: true)
        }
        override func keyUp(with event: NSEvent) { if event.keyCode == code { giveBack() } }
        override func resignFirstResponder() -> Bool { if Self.current === self { Self.current = nil }; return true }

        /// Kommt das Loslassen nie an, etwa nach einem Programmwechsel, bleibt die Tastatur nicht hängen.
        private func expire() {
            turn += 1
            let now = turn
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in if let self, self.turn == now { self.giveBack() } }
        }
        private func giveBack() {
            turn += 1
            guard let window, window.firstResponder === self else { return }
            window.makeFirstResponder(previous?.window === window ? previous : nil)
        }
    }
}
