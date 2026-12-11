import SwiftUI

/// Ausdrucksstarke Status-Indikatoren für die Sidebar-Chat-Zeilen.
/// Ersetzt die früher hartkodierten 5px-Punkte in `SessionListButton` und
/// `PinnedSessionRow` (eine Quelle statt zwei Duplikate):
/// - `working`       grüner Sonar-Puls (gefüllter Ring läuft nach außen + blendet aus)
/// - `awaitingInput` atmender Amber-Halo (Outline-Ring, auffälliger) — „wartet auf dich"
/// - `idle`          ruhiger GRAUER Punkt (Prozess lebt, wartet auf Prompt).
///   Bewusst nicht grün: Grün ist exklusiv für „arbeitet gerade" reserviert —
///   der frühere gedimmt-grüne Idle-Punkt war bei 7 px vom Working-Grün kaum
///   unterscheidbar und ließ ruhende Chats dauerhaft „laufend" wirken.
/// - `errored`       hohler roter Ring
/// - `stopped`/`nil` leer → die Row zeigt stattdessen die „zuletzt aktiv"-Zeit
///
/// Die Animation läuft rein render-seitig über eigenen `@State` und kollidiert
/// nicht mit dem Equatable-Skip der Row (Status kommt via onReceive+@State rein).
/// Ruhig-Modus (Default seit LR-AU-002): KEIN Endlos-Animation. Der Status bleibt
/// ohne Bewegung erkennbar — working = grüner Kern + gefüllter Halo, awaitingInput
/// = Amber-Kern + Ring (Form + Farbe, nicht nur Animation). Jeder Dauer-Puls hielt die Layout-Schleife
/// des ganzen Fensters am Laufen (WindowServer ~50 %). Die alte Dauerbewegung
/// gibt es nur mit `defaults write … agentStatusPulseEnabled -bool YES`.
/// Nur `working`/`awaitingInput` haben einen Halo — `idle`/`stopped` sind statisch.
enum AgentStatusPulse {
    /// Einmal pro Prozess gelesen (Schalter wirkt nach Neustart).
    static let continuousEnabled: Bool = AppPreferences().isAgentStatusPulseEnabled
    /// Sanfter Puls über Core Animation (`SoftPulseRing`), Default an.
    static let softEnabled: Bool = AppPreferences().isAgentStatusSoftPulseEnabled

    /// Pur: bewegt sich der Halo dauerhaft?
    static func isContinuous(switchEnabled: Bool) -> Bool { switchEnabled }
}

private struct AgentStatusPulseRestingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Der Status-Punkt ist gerade verdeckt (unter dem Schließen-Knopf einer
    /// Zeile): Er zeigt das Ruhebild, kein Puls läuft unsichtbar weiter.
    var agentStatusPulseResting: Bool {
        get { self[AgentStatusPulseRestingKey.self] }
        set { self[AgentStatusPulseRestingKey.self] = newValue }
    }
}

/// Bedeutung der Status-Punkte für VoiceOver und für Nutzer ohne Farbwahrnehmung
/// (LR-AU-009): Label je Status plus eine Form, die ohne Farbe unterscheidbar
/// ist. Pur und unit-getestet; die Ansicht hängt nur noch dran.
enum AgentStatusAccessibility {
    /// Form des Kerns — working = Scheibe, awaiting = Raute, idle = kleine
    /// graue Scheibe, errored = Ring. Statisch, keine Dauerbewegung.
    enum Shape: Equatable { case disc, diamond, hollowRing, idleDisc, none }

    static func shape(for status: AgentSessionRuntimeStatus?) -> Shape {
        switch status {
        case .working: return .disc
        case .awaitingInput: return .diamond
        case .idle: return .idleDisc
        case .errored: return .hollowRing
        case .stopped, .none: return .none
        }
    }

    /// Kurzes VoiceOver-Label; `nil` = kein Status, nichts vorlesen.
    static func label(for status: AgentSessionRuntimeStatus?) -> String? {
        switch status {
        case .working: return String(localized: "Working")
        case .awaitingInput: return String(localized: "Waiting for you")
        case .idle: return String(localized: "Ready")
        case .errored: return String(localized: "Error")
        case .stopped, .none: return nil
        }
    }

    /// Tooltip (ausführlicher als das Label).
    static func help(for status: AgentSessionRuntimeStatus?) -> String? {
        switch status {
        case .working: return String(localized: "Working …")
        case .awaitingInput: return String(localized: "May be waiting for your input")
        case .idle: return String(localized: "Ready — waiting for a prompt")
        case .errored: return String(localized: "Ended with an error")
        case .stopped, .none: return nil
        }
    }
}

/// Zusammengefasstes VoiceOver-Element einer Sidebar-Zeile bzw. eines Tabs:
/// Titel, Status, Projekt (LR-AU-009).
enum AgentRowAccessibility {
    static func summary(title: String, status: AgentSessionRuntimeStatus?, project: String?) -> String {
        var parts = [title]
        if let label = AgentStatusAccessibility.label(for: status) { parts.append(label) }
        if let project, !project.isEmpty { parts.append(project) }
        return parts.joined(separator: ", ")
    }
}

struct AgentStatusIndicator: View {
    let status: AgentSessionRuntimeStatus?
    /// Tab-Leiste: dieselben Farben und Bedeutungen, aber 5 pt und ohne Puls —
    /// eine Reihe pulsierender Tabs wäre unruhig.
    var compact = false
    /// Konto am Nutzungslimit (WM8-69): eigene Form (Sanduhr) statt des
    /// ruhenden Punkts. „Arbeitet“ gewinnt — Grün bleibt exklusiv.
    var usageLimit: AgentUsageLimit? = nil

    private var core: CGFloat { compact ? 5 : 7 }

    private var showsLimit: Bool {
        guard let usageLimit, Self.limitOverlays(status) else { return false }
        return usageLimit.isActive()
    }

    /// Die Sanduhr ersetzt nur „ruht“ bzw. keinen Status. „Arbeitet“, eine
    /// Rückfrage und ein Fehler bleiben sichtbar (Review M5).
    static func limitOverlays(_ status: AgentSessionRuntimeStatus?) -> Bool {
        switch status {
        case .idle, .stopped, nil: return true
        case .working, .awaitingInput, .errored: return false
        }
    }

    var body: some View {
        if showsLimit, let usageLimit {
            UsageLimitMark(size: compact ? 9 : 10, continues: usageLimit.autoContinues == true)
                .frame(width: core, height: core)
                .help(AgentUsageLimitText.help(usageLimit))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AgentUsageLimitText.label(usageLimit))
        } else {
            Group {
                if compact {
                    compactBody
                } else {
                    fullBody
                }
            }
            .modifier(StatusAccessibilityModifier(status: status))
        }
    }

    @ViewBuilder
    private var compactBody: some View {
        switch status {
        case .working:
            Circle().fill(AgentTheme.statusWorking).frame(width: core, height: core)
        case .awaitingInput:
            StatusDiamond(color: AgentTheme.statusAwaiting, size: core)
        case .idle:
            Circle().fill(AgentTheme.textTertiary.opacity(0.55)).frame(width: core, height: core)
        case .errored:
            Circle().strokeBorder(AgentTheme.statusError, lineWidth: 1.2).frame(width: core, height: core)
        case .stopped, .none:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    @ViewBuilder
    private var fullBody: some View {
        switch status {
        case .working:
            PulsingDot(color: AgentTheme.statusWorking, maxScale: 2.7, duration: 2.1, filledRing: true,
                       continuous: AgentStatusPulse.isContinuous(switchEnabled: AgentStatusPulse.continuousEnabled))
        case .awaitingInput:
            PulsingDot(color: AgentTheme.statusAwaiting, maxScale: 2.2, duration: 1.5, filledRing: false,
                       diamondCore: true,
                       continuous: AgentStatusPulse.isContinuous(switchEnabled: AgentStatusPulse.continuousEnabled))
        case .idle:
            Circle()
                .fill(AgentTheme.textTertiary.opacity(0.55))
                .frame(width: core, height: core)
        case .errored:
            Circle()
                .strokeBorder(AgentTheme.statusError, lineWidth: 1.4)
                .frame(width: core, height: core)
        case .stopped, .none:
            Color.clear.frame(width: 1, height: 1)
        }
    }
}

/// Tooltip + VoiceOver-Label für den Status-Punkt. Ohne Status bleibt der
/// Punkt unsichtbar und stumm.
private struct StatusAccessibilityModifier: ViewModifier {
    let status: AgentSessionRuntimeStatus?

    func body(content: Content) -> some View {
        if let label = AgentStatusAccessibility.label(for: status) {
            content
                .help(AgentStatusAccessibility.help(for: status) ?? label)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        } else {
            content.accessibilityHidden(true)
        }
    }
}

/// Sanduhr für „Konto am Nutzungslimit“ (WM8-69): Amber wie „braucht dich“,
/// aber eigene Form, damit sie nicht mit der Raute verwechselt wird.
///
/// `continues`: Claude macht nach dem Limit von selbst weiter. Dann eine
/// Stoppuhr statt der Sanduhr, damit auch die Kurzform „04:20“ in einer engen
/// Zeile sagt, dass kein Kontowechsel nötig ist. Kein Kreispfeil und kein
/// Dreieck: Die stehen im selben Fenster für Neustart, Neu laden und Start.
struct UsageLimitMark: View {
    var size: CGFloat = 10
    var continues = false

    var body: some View {
        // Die Stoppuhr ist bei gleicher Größe breiter als die Sanduhr; etwas
        // kleiner wirkt sie gleich groß.
        Image(systemName: continues ? "timer" : "hourglass")
            .font(.system(size: continues ? size - 1 : size, weight: .bold))
            .foregroundStyle(AgentTheme.statusAwaiting)
    }
}

/// Texte zum Limit: sichtbar „Limit until 04:20“, dazu Tooltip und VoiceOver.
enum AgentUsageLimitText {
    static func clock(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? timeFormatter.string(from: date) : dayTimeFormatter.string(from: date)
    }

    /// Einmal gebaut statt je Render: Einen `DateFormatter` anzulegen ist teuer,
    /// und solange ein Limit gilt, entsteht der Text bei jeder Auswertung von
    /// Status-Punkt (Seitenleiste, Tab, Chat-Kopf) und Kachelkopf.
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()
    private static let dayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMM jj:mm")
        return formatter
    }()

    /// Nur das Datum, für sehr enge Zeilen.
    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter
    }()

    /// Kurz und immer sichtbar: „Continues at 04:20“, wenn Claude von selbst
    /// weitermacht, sonst „Limit until 04:20“ bzw. „Usage limit“.
    static func short(_ limit: AgentUsageLimit, now: Date = Date()) -> String {
        guard let resetsAt = limit.resetsAt else { return String(localized: "Usage limit") }
        if limit.autoContinues == true { return String(localized: "Continues at \(clock(resetsAt, now: now))") }
        return String(localized: "Limit until \(clock(resetsAt, now: now))")
    }

    static func label(_ limit: AgentUsageLimit, now: Date = Date()) -> String {
        guard let resetsAt = limit.resetsAt else { return String(localized: "Account usage limit reached") }
        if limit.autoContinues == true {
            return String(localized: "Account usage limit reached, Claude continues at \(clock(resetsAt, now: now))")
        }
        return String(localized: "Account usage limit reached until \(clock(resetsAt, now: now))")
    }

    static func help(_ limit: AgentUsageLimit, now: Date = Date()) -> String {
        if limit.autoContinues == true {
            return label(limit, now: now) + " — "
                + String(localized: "Claude continues on its own then. A message now would cancel that; queued messages follow afterwards.")
        }
        return label(limit, now: now) + " — " + String(localized: "Messages are queued, not used up. Switch the account to continue now.")
    }
}

/// Sanduhr plus „Limit until …“ für den Kachelkopf, bzw. Stoppuhr plus
/// „Continues at …“. In der Seitenleiste steht `SidebarUsageLimitLabel` mit
/// kürzeren Fassungen.
struct AgentUsageLimitLabel: View {
    let limit: AgentUsageLimit
    /// Schon berechnet, wenn der Aufrufer den Text selbst braucht.
    var text: String?

    var body: some View {
        Self.Content(text: text ?? AgentUsageLimitText.short(limit), continues: limit.autoContinues == true)
            .help(AgentUsageLimitText.help(limit))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AgentUsageLimitText.label(limit))
    }

    /// Was zu sehen ist. Der Kachelkopf hält dafür Platz frei
    /// (`TicketTileWidth.usageLimitWidth`), ein Test misst beides.
    struct Content: View {
        let text: String
        var continues = false

        var body: some View {
            HStack(spacing: 3) {
                UsageLimitMark(size: 9, continues: continues)
                Text(verbatim: text)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(AgentTheme.statusAwaiting)
            }
        }
    }
}

/// Nutzungsgrenze in der Chat-Zeile der Seitenleiste: der ganze Text, wenn er
/// neben den Titel passt, sonst nur die Uhrzeit (an einem anderen Tag mit
/// Datum, dann nur das Datum), zuletzt das Zeichen allein. Macht Claude von
/// selbst weiter, ist das Zeichen eine Stoppuhr statt der Sanduhr, so
/// bleiben die Kurzformen unterscheidbar. Der Tooltip nennt alles.
struct SidebarUsageLimitLabel: View {
    /// So viel behält der Titel neben dem Limit, auch in der schmalsten Leiste.
    /// 44 statt 48: Mit Arbeitsordner, BG, Subagent-Chip samt Fehler und
    /// ungelesenem Ergebnis lief die vollste Zeile sonst 1,5 pt über.
    static let minimumTitleWidth: CGFloat = 44

    let limit: AgentUsageLimit

    var body: some View {
        let continues = limit.autoContinues == true
        ViewThatFits(in: .horizontal) {
            AgentUsageLimitLabel.Content(text: AgentUsageLimitText.short(limit), continues: continues)
            if let resetsAt = limit.resetsAt {
                AgentUsageLimitLabel.Content(text: AgentUsageLimitText.clock(resetsAt), continues: continues)
                if !Calendar.current.isDateInToday(resetsAt) {
                    AgentUsageLimitLabel.Content(text: AgentUsageLimitText.day(resetsAt), continues: continues)
                }
            }
            UsageLimitMark(size: 9, continues: continues)
        }
        .help(AgentUsageLimitText.help(limit))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AgentUsageLimitText.label(limit))
    }
}

/// Raute als Form-Signal für „wartet auf dich" — statisch, gleiche optische
/// Größe wie die Scheibe.
private struct StatusDiamond: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.12)
            .fill(color)
            .frame(width: size * 0.8, height: size * 0.8)
            .rotationEffect(.degrees(45))
            .frame(width: size, height: size)
    }
}

/// Gefüllter Kern + Ring. `filledRing` = Sonar (gefüllt, working), sonst Halo
/// (Outline, awaiting). `continuous` = Dauer-Puls (nur per A/B-Schalter);
/// sonst steht der Ring ruhig (statischer Halo, keine Animation).
private struct PulsingDot: View {
    let color: Color
    let maxScale: CGFloat
    let duration: Double
    let filledRing: Bool
    /// Raute statt Scheibe als Kern (Form-Signal ohne Farbe, LR-AU-009).
    var diamondCore = false
    var continuous = false

    /// Ruhe-Größe/-Deckkraft des Halos im Ruhig-Modus: sichtbar größer als der
    /// Idle-Punkt, ohne Bewegung.
    private let restScale: CGFloat = 1.7
    private let restOpacity: Double = 0.35

    @State private var animate = false
    @Environment(\.agentStatusPulseResting) private var resting
    private let core: CGFloat = 7

    /// Bewegt sich gerade etwas? Verdeckt nie.
    private var moves: Bool { continuous && !resting }

    var body: some View {
        ZStack {
            if !continuous, !resting, AgentStatusPulse.softEnabled {
                // Sanfter Puls im Render-Server statt SwiftUI-Animation
                // (siehe `SoftPulseRing`) — gleiche Form wie der alte Puls.
                SoftPulseRing(
                    color: NSColor(color), maxScale: maxScale, duration: duration * 1.3,
                    filled: filledRing, startOpacity: filledRing ? 0.45 : 0.65)
                    .frame(width: core, height: core)
                    .allowsHitTesting(false)
            } else {
                ring
                    .frame(width: core, height: core)
                    .scaleEffect(ringScale)
                    .opacity(ringOpacity)
            }
            if diamondCore {
                StatusDiamond(color: color, size: core)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: core, height: core)
            }
        }
        .frame(width: core, height: core)
        .onAppear {
            guard continuous, !resting else { return }
            // Aus dem Ruhezustand starten, dann unendlich nach außen pulsen.
            animate = false
            withAnimation(.easeOut(duration: duration).repeatForever(autoreverses: false)) {
                animate = true
            }
        }
        // Nur mit dem alten Dauer-Puls (continuous): Nach dem Verdecken neu starten.
        .onChange(of: resting) { _, nowResting in
            guard continuous else { return }
            animate = false
            guard !nowResting else { return }
            withAnimation(.easeOut(duration: duration).repeatForever(autoreverses: false)) {
                animate = true
            }
        }
    }

    private var ringScale: CGFloat {
        if moves { return animate ? maxScale : 1 }
        return restScale
    }

    private var ringOpacity: Double {
        if moves { return animate ? 0 : (filledRing ? 0.45 : 0.65) }
        return restOpacity
    }

    @ViewBuilder
    private var ring: some View {
        if filledRing {
            Circle().fill(color)
        } else {
            Circle().strokeBorder(color, lineWidth: 1.6)
        }
    }
}

/// Kompakte „vor X"-Formatierung für die Sidebar-Zeilen (zuletzt aktiv),
/// über `RelativeDateTimeFormatter` lokalisiert (de: „vor 5 Min.", en: „5 min. ago").
/// `now` und `locale` injizierbar für deterministische Tests.
enum SidebarRelativeTime {
    /// Zwei Formatter je Locale (benannt für „jetzt", numerisch ab einer Minute) —
    /// die Zeile wird je Sidebar-Body ausgewertet, ein Formatter pro Aufruf
    /// wäre ein heißer Pfad. Ein Locale-Wechsel ist selten und legt einen
    /// neuen Eintrag an.
    private static let lock = NSLock()
    private static var cache: [String: (named: RelativeDateTimeFormatter, numeric: RelativeDateTimeFormatter)] = [:]

    private static func formatters(for locale: Locale) -> (named: RelativeDateTimeFormatter, numeric: RelativeDateTimeFormatter) {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[locale.identifier] { return cached }
        func make(_ style: RelativeDateTimeFormatter.DateTimeStyle) -> RelativeDateTimeFormatter {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .abbreviated
            formatter.dateTimeStyle = style
            return formatter
        }
        let pair = (named: make(.named), numeric: make(.numeric))
        cache[locale.identifier] = pair
        return pair
    }

    static func short(_ date: Date, now: Date = Date(), locale: Locale = .current) -> String {
        let pair = formatters(for: locale)
        // Unter einer Minute nur „jetzt" (named) — numerisch käme „vor 12 Sek.";
        // ab einer Minute numerisch, damit „vor 2 Mon." statt „letzter Monat" steht.
        if now.timeIntervalSince(date) < 60 {
            return pair.named.localizedString(for: now, relativeTo: now)
        }
        return pair.numeric.localizedString(for: date, relativeTo: now)
    }
}
