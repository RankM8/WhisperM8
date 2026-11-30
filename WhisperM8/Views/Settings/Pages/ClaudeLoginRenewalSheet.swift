import AppKit
import SwiftUI

/// Dialog der Sammel-Erneuerung: Konten wählen, starten, je Konto im Browser
/// bestätigen. Zeigt nur den Stand der `ClaudeLoginRenewalSession`; alle
/// Zustände und Aktionen sind ohne Hover sichtbar.
struct ClaudeLoginRenewalSheet: View {
    @Bindable var session: ClaudeLoginRenewalSession
    var openURL: (URL) -> Void
    var copyLink: (URL) -> Void
    var now: Date
    /// `false` friert die Restzeit auf `now` ein (Vorschau-Bilder).
    var liveClock: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var pastedCode: String
    @State private var confirmsClose = false
    @State private var linkCopied = false

    static let signOutURL = URL(string: "https://claude.ai/logout")!

    init(
        session: ClaudeLoginRenewalSession,
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        copyLink: @escaping (URL) -> Void = ClaudeLoginRenewalSheet.copyToClipboard,
        now: Date = Date(),
        liveClock: Bool = true,
        initialCode: String = ""
    ) {
        self.session = session
        self.openURL = openURL
        self.copyLink = copyLink
        self.now = now
        self.liveClock = liveClock
        _pastedCode = State(initialValue: initialCode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Renew Claude logins")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Button("Close", action: requestClose)
                    .buttonStyle(SettingsButtonStyle.standard)
            }

            Text("Every Claude login ends 30 days after sign-in, no matter how much you use it. For each account your browser opens the Claude sign-in with the email filled in. Bring the browser window where that account is signed in to the front first — then approving there is all it takes. An account only changes once the right one is signed in.")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(session.rows) { row in
                        rowView(row)
                    }
                }
            }
            .frame(maxHeight: 420)

            if session.claudeMissing {
                Text("Claude CLI not found — install Claude Code first.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.statusError)
            }

            HStack(spacing: 10) {
                if session.isRunning {
                    Button("Stop") { session.stop() }
                        .buttonStyle(SettingsButtonStyle.standard)
                } else {
                    Button(startButtonTitle) { session.start() }
                        .buttonStyle(SettingsButtonStyle.primary)
                        .disabled(session.selectedCount == 0 || session.claudeMissing)
                }
                Spacer()
                Text(progressText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .padding(20)
        .frame(width: 620)
        .background(AppTheme.background)
        // Ein versehentliches Esc beendete sonst die laufende Anmeldung stumm.
        .interactiveDismissDisabled(session.isRunning)
        .onChange(of: session.currentName) { _, _ in
            // Code und „kopiert“ gehören zum Konto, das gerade dran war.
            pastedCode = ""
            linkCopied = false
        }
        .alert("A sign-in is still waiting", isPresented: $confirmsClose) {
            Button("End sign-in and close", role: .destructive) {
                session.stop()
                dismiss()
            }
            Button("Keep waiting", role: .cancel) {}
        } message: {
            Text("Closing ends the sign-in for this account. A browser tab that is still open for it stops working.")
        }
    }

    private func requestClose() {
        if session.isRunning {
            confirmsClose = true
        } else {
            session.stop()
            dismiss()
        }
    }

    // MARK: - Zeile

    @ViewBuilder
    private func rowView(_ row: ClaudeLoginRenewalSession.Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { row.isSelected },
                    set: { session.setSelected($0, for: row.name) }
                )) {
                    Text(verbatim: row.name)
                }
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(session.isRunning || row.status.isDone)
                .accessibilityLabel(Text(verbatim: row.name))

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(verbatim: row.email)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(width: 210, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if row.status == .waitingForBrowser {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(verbatim: statusText(row))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(statusColor(row))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            if row.status == .waitingForBrowser, session.currentName == row.name {
                waitingControls
                    .padding(.leading, 30)
            }
            if case .wrongAccount = row.status {
                Button("Sign out on claude.ai") { openURL(Self.signOutURL) }
                    .buttonStyle(SettingsButtonStyle.standard)
                    .padding(.leading, 30)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.border)
                .frame(height: 1)
        }
    }

    /// Aktionen und Erklärungen, solange die CLI auf den Browser wartet.
    private var waitingControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Open sign-in page again") {
                    if let url = session.loginURL { openURL(url) }
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(session.loginURL == nil)

                Button("Copy link") {
                    guard let url = session.loginURL else { return }
                    copyLink(url)
                    linkCopied = true
                }
                .buttonStyle(SettingsButtonStyle.standard)
                .disabled(session.loginURL == nil)

                Button("Skip this account") { session.skipCurrent() }
                    .buttonStyle(SettingsButtonStyle.standard)
            }

            if linkCopied {
                note(Text("Link copied. Paste it into the browser window where this account is signed in."), color: AppTheme.textSecondary)
            }

            note(
                Text("Got an email? Open its link in the same browser window. If a page shows a 6-digit code, enter it in the browser tab where the sign-in started, not here."),
                color: AppTheme.textSecondary
            )

            HStack(spacing: 8) {
                TextField("Long code from the last page (contains a #)", text: $pastedCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 380)
                    .onSubmit(submitCode)
                    .onChange(of: pastedCode) { _, newValue in
                        // Wer weitertippt, hat die alte Rückmeldung gelesen.
                        if !newValue.isEmpty { session.clearCodeFeedback() }
                    }
                Button("Submit code", action: submitCode)
                    .buttonStyle(SettingsButtonStyle.standard)
                    .disabled(pastedCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            note(
                Text("Only needed when a sign-in page opened with “Open sign-in page again” or “Copy link” ends with a long code instead of returning here."),
                color: AppTheme.textTertiary
            )

            switch session.codeFeedback {
            case .problem(let input):
                note(Text(verbatim: input.problemText ?? ""), color: AppTheme.statusAwaiting, weight: .medium)
            case .accepted:
                note(Text("Code passed to the Claude CLI. It is finishing the sign-in…"), color: AppTheme.textSecondary, weight: .medium)
            case .notDelivered:
                note(Text("The sign-in is not ready for a code yet, or it has already ended. Try again in a moment."), color: AppTheme.statusAwaiting, weight: .medium)
            case nil:
                EmptyView()
            }

            if let notice = session.cliNotice {
                note(Text(verbatim: String(localized: "Claude CLI: \(notice)")), color: AppTheme.statusAwaiting)
            }

            if let deadline = session.deadline {
                if liveClock {
                    // Alle 20 Sekunden reicht: die Anzeige rechnet in Minuten.
                    TimelineView(.periodic(from: .now, by: 20)) { context in
                        note(Text(verbatim: Self.remainingText(until: deadline, now: context.date)), color: AppTheme.textTertiary)
                    }
                } else {
                    note(Text(verbatim: Self.remainingText(until: deadline, now: now)), color: AppTheme.textTertiary)
                }
            }
        }
    }

    private func note(_ text: Text, color: Color, weight: Font.Weight = .regular) -> some View {
        text
            .font(.system(size: 11.5, weight: weight))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Ein abgelehnter Code bleibt im Feld stehen, damit man sieht, was gemeint war.
    private func submitCode() {
        if session.submit(code: pastedCode) {
            pastedCode = ""
        }
    }

    static func copyToClipboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        // Die Adresse der Anmeldung gehört nicht in den Zwischenablage-Verlauf.
        ClipboardInternalWrites.claim(pasteboard)
    }

    // MARK: - Texte

    static func remainingText(until deadline: Date, now: Date) -> String {
        let remaining = deadline.timeIntervalSince(now)
        if remaining <= 0 {
            return String(localized: "The waiting time is over. This sign-in is ending.")
        }
        let minutes = Int((remaining / 60).rounded(.up))
        if minutes <= 1 {
            return String(localized: "Waits less than a minute more for the browser")
        }
        return String(localized: "Waits up to \(minutes) more minutes for the browser")
    }

    private var startButtonTitle: String {
        let count = session.selectedCount
        if session.isPaused { return String(localized: "Continue") }
        if count == 1 { return String(localized: "Renew 1 login") }
        return String(localized: "Renew \(count) logins")
    }

    private var progressText: String {
        let done = session.renewedCount
        guard done > 0 else { return "" }
        if done == 1 { return String(localized: "1 login renewed") }
        return String(localized: "\(done) logins renewed")
    }

    private func statusText(_ row: ClaudeLoginRenewalSession.Row) -> String {
        switch row.status {
        case .pending:
            return row.expiry?.summary(now: now) ?? ""
        case .waitingForBrowser:
            return String(localized: "Waiting for your browser — confirm the sign-in there")
        case .renewed(let endsAt):
            guard let endsAt else { return String(localized: "Renewed") }
            let day = endsAt.formatted(.dateTime.day().month(.abbreviated))
            return String(localized: "Renewed — valid until \(day)")
        case .wrongAccount(let signedInAs):
            guard let signedInAs else {
                return String(localized: "Your browser was signed in with another account. Nothing was changed. Bring the browser window with the right account to the front, or sign out there, then continue.")
            }
            return String(localized: "Your browser was signed in as \(signedInAs). Nothing was changed. Bring the browser window with the right account to the front, or sign out there, then continue.")
        case .wrongOrganization(let signedInAs):
            guard let signedInAs else {
                return String(localized: "Right account, wrong organization. Nothing was changed. Continue and pick the other organization on the sign-in page.")
            }
            return String(localized: "Signed in as \(signedInAs): right account, wrong organization. Nothing was changed. Continue and pick the other organization on the sign-in page.")
        case .skipped:
            return String(localized: "Skipped. A browser tab still open for this sign-in no longer works.")
        case .timedOut:
            return String(localized: "No confirmation within 10 minutes. The open browser tab no longer works — start again.")
        case .failed(let message):
            return message
        }
    }

    private func statusColor(_ row: ClaudeLoginRenewalSession.Row) -> Color {
        switch row.status {
        case .pending:
            switch row.expiry?.urgency(now: now) ?? .none {
            case .none: return AppTheme.textTertiary
            case .soon, .urgent: return AppTheme.statusAwaiting
            case .ended: return AppTheme.statusError
            }
        case .waitingForBrowser:
            return AppTheme.textPrimary
        case .renewed:
            return AppTheme.statusWorking
        case .skipped:
            return AppTheme.textTertiary
        case .wrongAccount, .wrongOrganization, .timedOut:
            return AppTheme.statusAwaiting
        case .failed:
            return AppTheme.statusError
        }
    }
}
