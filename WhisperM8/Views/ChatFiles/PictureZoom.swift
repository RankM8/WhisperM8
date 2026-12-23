import CoreGraphics

/// Zoom und Ausschnitt der Großansicht. `level` 1 heißt eingepasst, `center` ist die
/// Bildstelle in der Mitte (0 bis 1). Im Vergleich gilt derselbe Wert für beide Bilder.
struct PictureZoom: Equatable {
    var level: CGFloat = 1
    var center = CGPoint(x: 0.5, y: 0.5)

    /// 100 Prozent heißt: ein Bildpunkt je Punkt auf dem Bildschirm.
    static func fit(view: CGSize, pixels: CGSize) -> CGFloat {
        guard pixels.width > 0, pixels.height > 0 else { return 1 }
        return max(0.001, min((view.width - 48) / pixels.width, (view.height - 20) / pixels.height, 1))
    }

    private static func limit(view: CGSize, pixels: CGSize) -> CGFloat { max(12, 4 / fit(view: view, pixels: pixels)) }

    func scale(view: CGSize, pixels: CGSize) -> CGFloat { Self.fit(view: view, pixels: pixels) * level }

    func percent(view: CGSize, pixels: CGSize) -> Int { Int((scale(view: view, pixels: pixels) * 100).rounded()) }

    /// Lage des Bilds, Ursprung oben links. Kleinere Bilder stehen mittig.
    func frame(view: CGSize, pixels: CGSize) -> CGRect {
        let scale = scale(view: view, pixels: pixels)
        func place(_ size: CGFloat, _ available: CGFloat, _ center: CGFloat) -> CGFloat {
            size <= available ? (available - size) / 2 : min(0, max(available - size, available / 2 - center * size))
        }
        let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        return CGRect(origin: CGPoint(x: place(size.width, view.width, center.x), y: place(size.height, view.height, center.y)),
                      size: size)
    }

    /// Hält `center` auf dem, was wirklich zu sehen ist. Sonst liefe er am Rand weiter,
    /// und der nächste Zug zurück bliebe erst einmal ohne Wirkung.
    private mutating func settle(view: CGSize, pixels: CGSize) {
        let frame = frame(view: view, pixels: pixels)
        center.x = frame.width > view.width ? (view.width / 2 - frame.minX) / frame.width : 0.5
        center.y = frame.height > view.height ? (view.height / 2 - frame.minY) / frame.height : 0.5
    }

    mutating func zoom(to next: CGFloat, at point: CGPoint?, view: CGSize, pixels: CGSize) {
        let target = min(Self.limit(view: view, pixels: pixels), max(1, next))
        if let point {
            let old = frame(view: view, pixels: pixels)
            let spot = CGPoint(x: (point.x - old.minX) / old.width, y: (point.y - old.minY) / old.height)
            let size = CGSize(width: old.width * target / level, height: old.height * target / level)
            center = CGPoint(x: spot.x - (point.x - view.width / 2) / size.width,
                             y: spot.y - (point.y - view.height / 2) / size.height)
        }
        level = target
        if level == 1 { self = PictureZoom() } else { settle(view: view, pixels: pixels) }
    }

    mutating func pan(by offset: CGSize, view: CGSize, pixels: CGSize) {
        let size = frame(view: view, pixels: pixels).size
        guard size.width > 0, size.height > 0 else { return }
        center.x -= offset.width / size.width
        center.y -= offset.height / size.height
        settle(view: view, pixels: pixels)
    }

    /// Klick ins Bild: Originalgröße, mindestens aber das Doppelte, und zurück.
    /// Die Prozentanzeige (`exact`) springt genau auf 100, wenn das Bild größer ist als die Fläche.
    mutating func toggle(at point: CGPoint?, view: CGSize, pixels: CGSize, exact: Bool = false) {
        let full = 1 / Self.fit(view: view, pixels: pixels)
        zoom(to: level > 1.01 ? 1 : exact && full > 1.01 ? full : max(2, full), at: point, view: view, pixels: pixels)
    }

    func canPan(view: CGSize, pixels: CGSize) -> Bool {
        let size = frame(view: view, pixels: pixels).size
        return size.width > view.width + 0.5 || size.height > view.height + 0.5
    }

    /// Erst wenn die geladene Vorschau auf dem Bildschirm gestreckt würde.
    func needsFullImage(view: CGSize, pixels: CGSize, loaded: Int, scale display: CGFloat) -> Bool {
        let longest = max(pixels.width, pixels.height)
        guard CGFloat(loaded) + 1 < CGFloat(Self.fullPixelSize(pixels)) else { return false }
        return longest * scale(view: view, pixels: pixels) * display > CGFloat(loaded) * 1.02
    }

    /// Längste Kante beim Nachladen: das Original, höchstens 64 Millionen Bildpunkte (256 MB im Speicher).
    static func fullPixelSize(_ pixels: CGSize) -> Int {
        let area = pixels.width * pixels.height, most: CGFloat = 64_000_000
        let longest = max(pixels.width, pixels.height)
        return Int(area > most ? longest * (most / area).squareRoot() : longest)
    }
}
