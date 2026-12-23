import SwiftUI

/// Der Ort steht im Kopf, die Herkunft in Hilfe und Vorlesetext.
/// Der Branch entscheidet nicht über die Farbe.
struct AgentWorkingCopyBadge: View {
    let copy: AgentWorkingCopy

    /// Die Projektauswahl behält ihr bisheriges Lila.
    static let elsewhereColor = Color(red: 0.62, green: 0.45, blue: 0.95)
    static let markerColor = Color.dynamic(light: Color(hex: "#6841A6"), dark: Color(hex: "#B399ED"))

    private var isElsewhere: Bool { Self.isConspicuous(copy) }

    /// Auffällig ist nur ein anderer Ordner als der Hauptordner.
    static func isConspicuous(_ copy: AgentWorkingCopy) -> Bool {
        copy.hasConfirmedHead && copy.kind != .mainFolder
    }

    private var color: Color { Self.isConspicuous(copy) ? Self.markerColor : AgentTheme.textSecondary }

    static func placeText(_ copy: AgentWorkingCopy) -> String {
        copy.kind == .mainFolder ? String(localized: "Main folder") : (copy.name ?? "")
    }

    /// Branch oder „detached“; `nil`, wenn nichts bekannt ist.
    static func branchText(_ copy: AgentWorkingCopy) -> String? {
        if let branch = copy.branch { return branch }
        return copy.detachedHead == true ? String(localized: "detached") : nil
    }

    /// Branch immer, außer der Name einer Arbeitskopie nennt ihn schon.
    private var showsBranch: Bool {
        guard Self.branchText(copy) != nil else { return false }
        return isElsewhere ? !copy.nameRepeatsBranch : true
    }

    /// Je nach Platz im Kopf: Ort und Branch, nur der Ort, der Ort gekürzt,
    /// nur das Symbol. Der Titel davor behält so Vorrang, ohne dass die Marke
    /// zu unlesbaren Fetzen zusammengedrückt wird.
    var body: some View {
        if copy.hasConfirmedHead { badge }
    }

    private var badge: some View {
        ViewThatFits(in: .horizontal) {
            if showsBranch {
                chip(place: .full, branch: .full)
                chip(place: .full, branch: .truncated(110))
                if !isElsewhere {
                    chip(place: .hidden, branch: .full)
                    chip(place: .hidden, branch: .truncated(90))
                }
            }
            chip(place: .full, branch: .hidden)
            chip(place: .truncated(84), branch: .hidden)
            chip(place: .hidden, branch: .hidden)
        }
        // Kein Breitenrahmen: ViewThatFits meldet nur die Breite der
        // gewählten Stufe und nimmt der Konto-Marke nichts weg. Vorrang vor
        // dem Spacer, sonst teilt der HStack den Rest mit ihm und der Branch
        // fällt trotz Platz weg.
        .layoutPriority(0.5)
        .help(Self.accessibilityText(copy) + "\n" + copy.displayPath)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityText(copy))
    }

    private enum PlaceStyle { case full, truncated(CGFloat), hidden }

    private func chip(place: PlaceStyle, branch: PlaceStyle) -> some View {
        HStack(spacing: 4) {
            Image(systemName: Self.iconName(copy.kind)).font(.system(size: 9, weight: .semibold))
            switch place {
            case .full:
                Text(Self.placeText(copy)).font(placeFont).lineLimit(1).fixedSize()
            case .truncated(let width):
                Text(Self.placeText(copy)).font(placeFont).lineLimit(1).truncationMode(.middle).frame(width: width, alignment: .leading)
            case .hidden:
                EmptyView()
            }
            if let name = Self.branchText(copy) {
                let separator = { if case .hidden = place { return false } else { return true } }()
                switch branch {
                case .full:
                    if separator { Text("·").font(.system(size: 11)).opacity(0.6) }
                    Text(name).font(.system(size: 11, design: .monospaced)).lineLimit(1).fixedSize()
                case .truncated(let width):
                    if separator { Text("·").font(.system(size: 11)).opacity(0.6) }
                    Text(name).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                        .truncationMode(.middle).frame(width: width, alignment: .leading)
                case .hidden:
                    EmptyView()
                }
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.30), lineWidth: 0.5))
        .fixedSize()
    }

    private var placeFont: Font { .system(size: 11, weight: .semibold) }

    static func iconName(_ kind: AgentWorkingCopy.Kind) -> String {
        switch kind {
        case .folder: return "info.circle"
        case .mainFolder, .repository: return "folder"
        case .worktree: return "square.on.square"
        case .otherFolder: return "folder.badge.questionmark"
        }
    }

    static func accessibilityText(_ copy: AgentWorkingCopy) -> String {
        let place: String
        switch copy.kind {
        case .folder: return ""
        case .mainFolder: place = placeText(copy)
        case .repository: place = String(localized: "Repository \(copy.name ?? "")")
        case .worktree: place = String(localized: "Worktree \(copy.name ?? "")")
        case .otherFolder: place = String(localized: "Outside the project: \(copy.displayPath)")
        }
        let description: String
        switch copy.source {
        case .write: description = String(localized: "Last file change: \(place)")
        case .shell: description = String(localized: "Shell directory: \(place)")
        case .shared: description = String(localized: "Shared checkout: \(place)")
        case nil: description = place
        }
        if let branch = copy.branch { return description + ", " + String(localized: "branch \(branch)") }
        if copy.detachedHead == true { return description + ", " + String(localized: "detached HEAD") }
        return description
    }
}

/// Kleines Zeichen für Tab und Seitenleiste: nur, wenn der Chat außerhalb
/// des Hauptordners arbeitet (sonst wäre jede Zeile voll davon). Name und
/// Branch stehen sichtbar in Kachelkopf und Kopfzeile.
struct AgentWorkingCopyMarker: View {
    let copy: AgentWorkingCopy?

    var body: some View {
        if let copy, AgentWorkingCopyBadge.isConspicuous(copy) {
            Image(systemName: AgentWorkingCopyBadge.iconName(copy.kind))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AgentWorkingCopyBadge.markerColor)
                .help(AgentWorkingCopyBadge.accessibilityText(copy))
                .accessibilityLabel(AgentWorkingCopyBadge.accessibilityText(copy))
        }
    }
}
