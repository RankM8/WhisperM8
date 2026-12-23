import SwiftUI

enum SidebarChatText {
    /// Nur das erste, tatsächlich ausgeschriebene Ticket zählt, nie eines hinter „+N“.
    static func title(_ original: String, showing key: String) -> String {
        guard !key.isEmpty, original.hasPrefix(key) else { return original }
        var rest = original.dropFirst(key.count)
        guard let next = rest.first, next.isWhitespace || next == ":" || next == "·" else { return original }
        rest = rest.drop(while: \.isWhitespace)
        if let separator = rest.first, ":·–—".contains(separator) || (separator == "-" && rest.dropFirst().first?.isWhitespace == true) {
            rest = rest.dropFirst().drop(while: \.isWhitespace)
        }
        guard rest.contains(where: { !$0.isWhitespace && !":·–—-".contains($0) }) else { return original }
        return String(rest)
    }

    static func elapsed(_ date: Date, now: Date, day: String = String(localized: "d", comment: "Days since last chat activity, e.g. 2d")) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "<1m" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86400))" + day
    }

    static func lastActivity(_ date: Date) -> String {
        String(localized: "last activity:") + " " + date.formatted(date: .abbreviated, time: .standard)
    }
}

/// Das Minus teilt sich den Platz mit dem Status. Die Auswahl allein blendet es
/// nicht ein. Die benannte Aktion an der Zeile bleibt für VoiceOver erreichbar.
struct SidebarChatLine<Icon: View, Extras: View>: View {
    let session: AgentChatSession
    let status: AgentSessionRuntimeStatus?
    let isSelected: Bool
    let isHovered: Bool
    let isMultiSelected: Bool
    let titleColor: Color
    let isMissingTranscript: Bool
    var isAutoRenaming = false
    var unreadResult = false
    var indent: CGFloat = 0
    var pinned = false
    var projectName: String?
    var wideChip = false
    let closeIcon: String
    let closeHelp: String
    let onSelect: () -> Void
    let onClose: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let extras: () -> Extras
    @Environment(\.regieTicketAction) private var showTicket
    @Environment(\.isEnabled) private var enabled

    private var usesMinus: Bool { closeIcon == SidebarCloseAction.endSession.icon }
    private var showsMinus: Bool { usesMinus && isHovered }
    private var showsUnread: Bool { unreadResult && (status == .idle || status == nil) }
    private var limit: AgentUsageLimit? {
        guard !isMissingTranscript, !isAutoRenaming, !showsUnread, AgentStatusIndicator.limitOverlays(status) else { return nil }
        return session.activeUsageLimit()
    }

    var body: some View {
        let currentLimit = limit
        HStack(spacing: 0) {
            if !session.isTerminal, session.status != .archived, let showTicket, enabled {
                RegieTicketContent(id: session.id) { mark in
                    if let mark, let key = mark.working.first, let label = mark.label {
                        // Der Schlüssel passt ganz oder gar nicht. Beide Fassungen
                        // enthalten ihren eigenen Titel, ohne nachträgliche Messung.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                select(SidebarChatText.title(session.title, showing: key), limit: currentLimit)
                                Button { showTicket(session.id) } label: {
                                    RegieTicketLabel(label: label).frame(height: 24).contentShape(Rectangle())
                                }
                                .fixedSize()
                                .help(mark.spoken)
                                .accessibilityLabel(Text(verbatim: mark.spoken))
                            }
                            select(session.title, limit: currentLimit)
                        }
                    } else {
                        select(session.title, limit: currentLimit)
                    }
                }
            } else {
                select(session.title, limit: currentLimit)
            }
            // Zeit und Limit bestimmen auch beim Überfahren die Breite. Das
            // Minus bekommt nur seine eigene Klickfläche, nie die des Tickets.
            signal(currentLimit)
                .padding(.leading, usesMinus ? 4 : 6)
                .padding(.trailing, usesMinus ? 4 : 2)
                .frame(minWidth: usesMinus ? 22 : nil, minHeight: 26, maxHeight: 26)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .accessibilityHidden(true)
                .opacity(showsMinus ? 0 : 1)
                .allowsHitTesting(!showsMinus)
                .overlay(alignment: .trailing) {
                    if showsMinus { closeButton }
                }
                .layoutPriority(2)
            if !usesMinus { closeButton }
        }
        .buttonStyle(.plain)
        .padding(.trailing, 1)
        .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
        .background(isSelected ? AgentTheme.accentTint : (isHovered ? AgentTheme.hover.opacity(0.55) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule().fill(AgentTheme.accent)
                    .frame(width: pinned ? 2 : SidebarGroupGuide.markWidth, height: 14)
                    .padding(.leading, pinned ? 2 : SidebarGroupGuide.markInset)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if isMultiSelected {
                RoundedRectangle(cornerRadius: 6).strokeBorder(AgentTheme.accent.opacity(0.8), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 8)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: closeIcon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isHovered || isSelected ? AgentTheme.textPrimary : AgentTheme.textTertiary)
                .frame(width: 17, height: 17)
                .background(isHovered ? AgentTheme.hover : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: closeHelp))
        .help(closeHelp)
    }

    private func select(_ title: String, limit: AgentUsageLimit?) -> some View {
        Button(action: onSelect) {
            HStack(spacing: SidebarGroupGuide.gap) {
                icon()
                Text(verbatim: title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(titleColor).lineLimit(1).truncationMode(.tail)
                    .frame(minWidth: limit == nil ? 0 : (wideChip ? 22 : 44), idealWidth: 84,
                           maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: session.title)
                    .help(isMissingTranscript ? MissingTranscriptBadge.hint(for: session) : session.title)
                AgentWorkingCopyMarker(copy: session.displayedWorkingCopy)
                extras()
            }
            .padding(.leading, pinned ? 10 : SidebarGroupGuide.iconInset + indent)
            .frame(height: 26).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: summary(limit)))
        .accessibilityAction(named: Text(verbatim: closeHelp)) { onClose() }
    }

    private func summary(_ limit: AgentUsageLimit?) -> String {
        var label = AgentRowAccessibility.summary(title: session.title, status: status, project: projectName)
        if let copy = session.displayedWorkingCopy { label += ", " + AgentWorkingCopyBadge.accessibilityText(copy) }
        if let limit { label += ", " + AgentUsageLimitText.label(limit) }
        if status == .stopped || status == nil { label += ", " + SidebarChatText.lastActivity(session.lastActivityAt) }
        return label
    }

    @ViewBuilder private func signal(_ limit: AgentUsageLimit?) -> some View {
        if isMissingTranscript {
            MissingTranscriptBadge(session: session)
        } else if isAutoRenaming {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
                .foregroundStyle(AgentTheme.accent).help("Title is being generated automatically …")
        } else if showsUnread {
            Circle().fill(Color.blue).frame(width: 7, height: 7).help("New subagent result — not viewed yet")
        } else if let limit {
            SidebarUsageLimitLabel(limit: limit)
        } else if status == .stopped || status == nil {
            let date = session.lastActivityAt
            // Der erste Termin von everyMinute ist auf den Minutenanfang abgerundet.
            TimelineView(.everyMinute) { _ in
                Text(verbatim: SidebarChatText.elapsed(date, now: Date()))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(AgentTheme.textSecondary)
                    .lineLimit(1).fixedSize()
            }
            .help(SidebarChatText.lastActivity(date))
        } else {
            // Keinen verdeckten Puls laufen lassen. Die gemeinsame Spalte
            // ist breiter als jeder Punkt, auch ohne laufenden Status.
            AgentStatusIndicator(status: showsMinus ? nil : status)
        }
    }
}
