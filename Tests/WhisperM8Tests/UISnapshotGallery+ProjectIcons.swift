import AppKit
import SwiftUI
@testable import WhisperM8

extension UISnapshotGallery {
    /// Echte Logos aus einem Wegwerf-Ordner, dazu Projekte ohne Logo und mit
    /// fehlender Datei (Buchstabe).
    @MainActor
    static func projectIconFixtures() -> [Fixture] {
        [Fixture(name: "projekt-logos", size: CGSize(width: 260, height: 60)) {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("whisperm8-projekt-logos", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" width="16" height="16"><rect width="16" height="16" rx="4" fill="#0b7285"/><circle cx="8" cy="8" r="4.5" fill="#fff"/></svg>"##
            try? Data(svg.utf8).write(to: folder.appendingPathComponent("logo.svg"))
            let wide = NSImage(size: NSSize(width: 300, height: 100), flipped: false) { rect in
                NSColor.systemGreen.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: 115, y: 15, width: 70, height: 70)).fill()
                return true
            }
            try? wide.tiffRepresentation?.write(to: folder.appendingPathComponent("wide.tiff"))
            let projects = [
                AgentProject(name: "svg", path: folder.path, color: "#E8590C", iconRelativePath: "logo.svg"),
                AgentProject(name: "breit", path: folder.path, color: "#E8590C", iconRelativePath: "wide.tiff"),
                AgentProject(name: "fehlt", path: folder.path, color: "#E8590C", iconRelativePath: "weg.png"),
                AgentProject(name: "ohne", path: folder.path, color: "#3D6DF2"),
            ]
            for project in projects { _ = ProjectIconCache.shared.entry(for: project) }
            return AnyView(HStack(spacing: 10) {
                ForEach(projects) { project in
                    ProjectAvatar(project: project)
                    ProjectAvatar(project: project, size: 13)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }]
    }
}
