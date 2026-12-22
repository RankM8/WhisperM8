import SwiftUI
import XCTest
@testable import WhisperM8

/// Echte Tab-Views: Die Herkunft steht am Kopf, nicht als Linie an jedem Tab.
/// Die aktive Fläche schließt weiterhin ohne Naht an den Chat-Header an.
@MainActor
final class ChromeTabSeamTests: XCTestCase {
    private let tabWidth: CGFloat = 150
    private let barHeight: CGFloat = 34
    private let headerHeight: CGFloat = 22
    private let leadingPad: CGFloat = 12
    private let scale: CGFloat = 3
    /// Kräftiges Magenta — kommt in keiner Theme-Fläche vor, ist im Bild
    /// als unerwünschte Kontur klar zu erkennen.
    private let groupColor = Color(red: 1, green: 0, blue: 1)

    private func makeSession() -> AgentChatSession {
        AgentChatSession(
            id: UUID(),
            provider: .claude,
            projectID: UUID(),
            title: "Chat",
            lastActivityAt: Date(timeIntervalSince1970: 1_000),
            createdManually: true
        )
    }

    private func makeProject(id: UUID) -> AgentProject {
        AgentProject(
            id: id,
            name: "Repo",
            path: "/tmp/repo",
            color: "#4b76d1",
            lastBranch: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            createdManually: true
        )
    }

    /// Aktiver Tab in einer Gruppe, unten bündig in der Leiste, darunter der
    /// Chat-Header — dieselbe Schichtung wie in `projectChatStrip`.
    private func probe(isSelected: Bool = true, isMultiSelected: Bool = false, groupColor: Color?) -> some View {
        let session = makeSession()
        let width = tabWidth + leadingPad * 2
        return VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Color.clear.frame(width: width, height: barHeight)
                ChatTabButton(
                    session: session,
                    project: makeProject(id: session.projectID),
                    isSelected: isSelected,
                    isMultiSelected: isMultiSelected,
                    statusStore: AgentSessionRuntimeStatusStore(),
                    groupColor: groupColor,
                    onSelect: {},
                    onClose: {}
                )
                .frame(width: tabWidth)
                .padding(.leading, leadingPad)
            }
            .background(AgentTheme.tabBar)

            Rectangle()
                .fill(AgentTheme.header)
                .frame(width: width, height: headerHeight)
        }
        .frame(width: width, height: barHeight + headerHeight)
    }

    private func render(_ view: some View) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.nsImage, "ImageRenderer lieferte kein Bild")
        return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
    }

    private func isGroupColor(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return false }
        return rgb.redComponent > 0.6 && rgb.blueComponent > 0.6 && rgb.greenComponent < 0.4
    }

    // MARK: - Naht

    func testActiveTabMergesIntoHeaderWithoutSeam() throws {
        let bitmap = try render(probe(groupColor: nil))
        let x = Int((leadingPad + tabWidth / 2) * scale)
        // Von der Tab-Mitte bis kurz vor den unteren Bildrand.
        let start = Int((barHeight - 8) * scale)
        let end = bitmap.pixelsHigh - 3

        let reference = try XCTUnwrap(bitmap.colorAt(x: x, y: start))
        for y in start...end {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
            let delta = max(
                abs(color.redComponent - reference.redComponent),
                max(abs(color.greenComponent - reference.greenComponent),
                    abs(color.blueComponent - reference.blueComponent))
            )
            XCTAssertLessThan(delta, 0.02, "Farbwechsel bei y=\(y): Naht Tab→Header unterbrochen")
        }
    }

    // MARK: - Gruppen und Auswahl

    func testGroupColorDoesNotOutlineActiveOrInactiveTabs() throws {
        for scheme in [ColorScheme.light, .dark] {
            for selected in [true, false] {
                let image = try render(probe(isSelected: selected, groupColor: groupColor).environment(\.colorScheme, scheme))
                let colored = (0..<Int(barHeight * scale)).contains { y in
                    (0..<image.pixelsWide).contains { x in image.colorAt(x: x, y: y).map(isGroupColor) == true }
                }
                XCTAssertFalse(colored, "Gruppenfarbe gehört nur an den Kopf: \(scheme), aktiv: \(selected)")
            }
        }
    }

    func testGroupOriginIsConfinedToTheSymbolAtTheHead() throws {
        // Nur die Herkunft ändern. Der Text und der Rest der Kopfzeile müssen gleich bleiben.
        func head(_ hex: String, project: Bool, scheme: ColorScheme) throws -> NSBitmapImageRep {
            var repo = makeProject(id: UUID())
            repo.color = hex
            return try render(ChatTabGroupLabel(title: "Repo", count: 3, colorHex: hex,
                groupProject: project ? repo : nil, isCollapsed: false, isActive: true, onToggle: {})
                .frame(width: 145, height: barHeight, alignment: .leading)
                .background(AgentTheme.tabBar).environment(\.colorScheme, scheme))
        }
        for scheme in [ColorScheme.light, .dark] {
            for project in [false, true] {
                let first = try head("#ff00ff", project: project, scheme: scheme)
                let second = try head("#00ff00", project: project, scheme: scheme)
                var changes = 0, outside = 0
                for x in 0..<first.pixelsWide {
                    for y in 0..<first.pixelsHigh where first.colorAt(x: x, y: y) != second.colorAt(x: x, y: y) {
                        changes += 1
                        if x < Int(10 * scale) || x >= Int(40 * scale) { outside += 1 }
                    }
                }
                XCTAssertGreaterThan(changes, Int(70 * scale * scale), "Herkunftssymbol fehlt")
                XCTAssertEqual(outside, 0, "Gruppenfarbe außerhalb des Symbols")
            }
        }
    }

    func testActiveGroupTabHasAVisibleHeaderSurfaceInBothAppearances() throws {
        for scheme in [ColorScheme.light, .dark] {
            let active = try render(probe(groupColor: groupColor).environment(\.colorScheme, scheme))
            let idle = try render(probe(isSelected: false, groupColor: groupColor).environment(\.colorScheme, scheme))
            // Freiraum zwischen Titel und Schließen: weder Text noch Symbol sind ein Auswahlbeleg.
            for fraction in [0.5, 0.65] {
                let x = Int((leadingPad + tabWidth * fraction) * scale)
                let y = Int((barHeight - 12) * scale)
                let selected = try XCTUnwrap(active.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let inactive = try XCTUnwrap(idle.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let header = try XCTUnwrap(active.colorAt(x: x, y: active.pixelsHigh - 4)?.usingColorSpace(.deviceRGB))
                XCTAssertGreaterThan(abs(selected.brightnessComponent - inactive.brightnessComponent), 0.01)
                XCTAssertEqual(selected.brightnessComponent, header.brightnessComponent, accuracy: 0.01)
            }
        }
    }

    // MARK: - Mehrfach-Auswahl

    /// Der Auswahl-Ring darf den aktiven Tab unten nicht schließen — sonst
    /// zerschneidet er die nahtlose Fläche zum Header.
    func testMultiSelectDoesNotCloseActiveTabBottom() throws {
        let bitmap = try render(probe(isMultiSelected: true, groupColor: nil))
        let x = Int((leadingPad + tabWidth / 2) * scale)
        let start = Int((barHeight - 6) * scale)
        let end = bitmap.pixelsHigh - 3

        let reference = try XCTUnwrap(bitmap.colorAt(x: x, y: start))
        for y in start...end {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
            let delta = max(
                abs(color.redComponent - reference.redComponent),
                max(abs(color.greenComponent - reference.greenComponent),
                    abs(color.blueComponent - reference.blueComponent))
            )
            XCTAssertLessThan(delta, 0.03, "Auswahl-Ring schneidet bei y=\(y) die Naht")
        }
    }

    // MARK: - Gegenproben

    /// Ohne sichtbaren Unterschied zwischen Leiste und Header wäre der
    /// Nahttest wertlos — hier explizit für BEIDE Erscheinungsbilder.
    func testTabBarIsDistinguishableFromHeaderInBothAppearances() throws {
        for appearance in [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!] {
            var barColor = NSColor.clear
            var headerColor = NSColor.clear
            appearance.performAsCurrentDrawingAppearance {
                barColor = NSColor(AgentTheme.tabBar).usingColorSpace(.deviceRGB) ?? .clear
                headerColor = NSColor(AgentTheme.header).usingColorSpace(.deviceRGB) ?? .clear
            }
            let delta = abs(barColor.brightnessComponent - headerColor.brightnessComponent)
            XCTAssertGreaterThan(
                delta, 0.01,
                "Leiste und Header sind in \(appearance.name.rawValue) nicht unterscheidbar"
            )
        }
    }

    /// Der Chip-Text muss auf JEDER Standard-Gruppenfarbe lesbar sein
    /// (WCAG AA für Fließtext, 4.5:1).
    func testChipTextMeetsContrastOnAllPresetColors() throws {
        for hex in AgentChatColorName.map.keys {
            let text = NSColor(chipTextColor(forHex: hex)).usingColorSpace(.deviceRGB)
            let background = NSColor(Color(hex: hex)).usingColorSpace(.deviceRGB)
            let textLuminance = try relativeLuminance(XCTUnwrap(text))
            let backgroundLuminance = try relativeLuminance(XCTUnwrap(background))
            let lighter = max(textLuminance, backgroundLuminance)
            let darker = min(textLuminance, backgroundLuminance)
            let ratio = (lighter + 0.05) / (darker + 0.05)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "Chip-Text auf \(hex) (\(AgentChatColorName.label(for: hex))) hat nur \(String(format: "%.2f", ratio)):1"
            )
        }
    }

    private func relativeLuminance(_ color: NSColor) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent)
            + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }
}
