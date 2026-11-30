import AppKit
import Carbon.HIToolbox

struct PasteAttachment: Identifiable, Equatable {
    var id: UUID
    var label: String
    var fileURL: URL
    var kind: ContextAttachmentKind
}

struct PastePayload: Equatable {
    var text: String
    var attachments: [PasteAttachment]
    var restoreTextToClipboardAfterPaste: Bool

    static func textOnly(_ text: String) -> PastePayload {
        PastePayload(text: text, attachments: [], restoreTextToClipboardAfterPaste: true)
    }
}

struct PasteDeliveryResult: Equatable {
    var textPasted: Bool
    var pastedAttachments: [PasteAttachment]
    var errors: [String]
    /// Gesetzt, wenn vorn ein Antigravity-Chat steht, der gerade keinen Text
    /// annimmt: kein Cmd+V, der Text bleibt in der Zwischenablage.
    var blockedBy: DictationChatState?
    /// Der Text ist drin, aber nicht alle Anhänge.
    var attachmentsWithheld = false

    static let notRequested = PasteDeliveryResult(textPasted: false, pastedAttachments: [], errors: [])
}

/// Seam für Systemzugriffe des Auto-Paste (Tests ersetzen sie): Rechte,
/// Vordergrund-App, Aktivierung, Tastendruck und Zwischenablage.
struct PasteServiceEnvironment {
    var hasAccessibilityPermission: () -> Bool = { PermissionService.hasAccessibilityPermission }
    var requestAccessibilityPermission: () -> Void = { PermissionService.requestAccessibilityPermission() }
    var isFrontmost: (NSRunningApplication) -> Bool = { NSWorkspace.shared.frontmostApplication == $0 }
    var activate: (NSRunningApplication) -> Void = { $0.activate() }
    /// Cmd+V mit dem Tastencode des aktiven Layouts (LR-DIK-025).
    var postPasteKeyEvent: () -> Bool = {
        KeyCodeResolver.postCommandKey(character: "v", fallback: kVK_ANSI_V)
    }
    /// Nähme ein Antigravity-Chat das Cmd+V entgegen, ohne sicher zu ruhen?
    /// Geprüft unmittelbar vor jedem Tastendruck (WM8-142).
    var antigravityBlock: @MainActor (NSRunningApplication) -> DictationChatState? = {
        AntigravityPasteGuard.block(target: $0)
    }
    /// Läuft unmittelbar vor jedem Cmd+V der App.
    var willPostPaste: @MainActor (NSRunningApplication) -> Void = {
        AntigravityPasteGuard.noteInsert(target: $0)
    }
    var pasteboard: NSPasteboard = .general
    var activationTimeout: TimeInterval = 1.0

    static let live = PasteServiceEnvironment()
}

@MainActor
final class PasteService {
    private let environment: PasteServiceEnvironment

    init(environment: PasteServiceEnvironment = .live) {
        self.environment = environment
    }

    func copyToClipboard(_ text: String) {
        let pasteboard = environment.pasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Eigener Schreibvorgang: der Zwischenablage-Verlauf übergeht ihn.
        ClipboardInternalWrites.markPasteboard(pasteboard)
        ClipboardInternalWrites.claim(pasteboard)
    }

    func pasteToActiveApp(
        previousApp: NSRunningApplication?,
        onMissingPermission: @escaping () -> Void,
        onMissingTarget: @escaping () -> Void
    ) {
        Task {
            _ = await pastePayloadToActiveApp(
                PastePayload.textOnly(environment.pasteboard.string(forType: .string) ?? ""),
                previousApp: previousApp,
                onMissingPermission: onMissingPermission,
                onMissingTarget: onMissingTarget
            )
        }
    }

    func pastePayloadToActiveApp(
        _ payload: PastePayload,
        previousApp: NSRunningApplication?,
        onMissingPermission: () -> Void,
        onMissingTarget: () -> Void
    ) async -> PasteDeliveryResult {
        guard environment.hasAccessibilityPermission() else {
            Logger.permission.error("Accessibility permission missing - cannot auto-paste")
            environment.requestAccessibilityPermission()
            onMissingPermission()
            return PasteDeliveryResult(
                textPasted: false,
                pastedAttachments: [],
                errors: ["Accessibility permission missing for auto-paste."]
            )
        }

        guard let targetApp = previousApp else {
            Logger.paste.error("No previous app captured")
            onMissingTarget()
            return PasteDeliveryResult(
                textPasted: false,
                pastedAttachments: [],
                errors: ["No previous target app captured for auto-paste."]
            )
        }

        Logger.paste.info("Starting paste to: \(targetApp.localizedName ?? "unknown", privacy: .public)")

        await sleep(seconds: 0.05)
        Logger.focus.info("Activating target app...")
        environment.activate(targetApp)
        guard await waitForActivation(of: targetApp) else {
            // LR-DIK-007: Die Ziel-App ist nicht nach vorn gekommen. Cmd+V
            // ginge an die zufällige Frontmost-App — also NICHT pasten. Der
            // Text bleibt in der Zwischenablage, der Aufrufer zeigt den Hinweis.
            Logger.paste.warning("Target app not active after timeout - skipping paste, text stays on clipboard")
            copyToClipboard(payload.text)
            onMissingTarget()
            return PasteDeliveryResult(
                textPasted: false,
                pastedAttachments: [],
                errors: [String(localized: "The target app couldn't be activated. The text is on the clipboard – paste it yourself with Cmd+V.")]
            )
        }
        await sleep(seconds: 0.1)

        var errors: [String] = []
        var pastedAttachments: [PasteAttachment] = []
        var attachmentsWithheld = false

        copyToClipboard(payload.text)
        // Seit der Bestätigung oben sind 100 ms vergangen: Cmd+V geht an die
        // App, die jetzt vorn ist.
        guard environment.isFrontmost(targetApp) else {
            Logger.paste.warning("Target app no longer active - skipping paste, text stays on clipboard")
            onMissingTarget()
            return PasteDeliveryResult(
                textPasted: false, pastedAttachments: [],
                errors: [String(localized: "The target app is no longer in front. The text is on the clipboard – paste it yourself with Cmd+V.")])
        }
        if let blocked = antigravityBlock(targetApp) {
            return PasteDeliveryResult(textPasted: false, pastedAttachments: [], errors: [], blockedBy: blocked)
        }
        Logger.paste.info("Posting text Cmd+V CGEvent")
        let textPasted = postPasteEvent(to: targetApp)
        if !textPasted {
            errors.append("Could not create paste event for text.")
        }

        for attachment in payload.attachments {
            await sleep(seconds: 0.35)
            do {
                try copyAttachmentToClipboard(attachment)
                guard environment.isFrontmost(targetApp), antigravityBlock(targetApp) == nil else {
                    attachmentsWithheld = true
                    break
                }
                Logger.paste.info("Posting attachment Cmd+V CGEvent for \(attachment.label, privacy: .public)")
                if postPasteEvent(to: targetApp) {
                    pastedAttachments.append(attachment)
                } else {
                    errors.append("Could not create paste event for \(attachment.label).")
                }
            } catch {
                let message = "\(attachment.label): \(error.localizedDescription)"
                Logger.paste.error("Failed to prepare attachment paste: \(message, privacy: .public)")
                errors.append(message)
            }
        }

        if payload.restoreTextToClipboardAfterPaste || attachmentsWithheld {
            await sleep(seconds: 0.2)
            copyToClipboard(payload.text)
        }

        return PasteDeliveryResult(
            textPasted: textPasted,
            pastedAttachments: pastedAttachments,
            errors: errors,
            attachmentsWithheld: attachmentsWithheld
        )
    }

    /// Fügt den aktuellen Inhalt der Zwischenablage in `previousApp` ein
    /// (Cmd+V), ohne ihn anzufassen. Der Verlauf legt vorher selbst ab, was
    /// eingefügt werden soll. `false`, wenn Recht oder Ziel fehlen; der Inhalt
    /// bleibt dann in der Zwischenablage.
    func pasteClipboardContents(
        to previousApp: NSRunningApplication?,
        onMissingPermission: () -> Void,
        onMissingTarget: () -> Void,
        onBlocked: (DictationChatState) -> Void = { _ in }
    ) async -> Bool {
        guard environment.hasAccessibilityPermission() else {
            environment.requestAccessibilityPermission()
            onMissingPermission()
            return false
        }
        guard let targetApp = previousApp else {
            onMissingTarget()
            return false
        }
        await sleep(seconds: 0.05)
        environment.activate(targetApp)
        guard await waitForActivation(of: targetApp) else {
            onMissingTarget()
            return false
        }
        await sleep(seconds: 0.08)
        guard environment.isFrontmost(targetApp) else {
            onMissingTarget()
            return false
        }
        if let blocked = antigravityBlock(targetApp) {
            onBlocked(blocked)
            return false
        }
        return postPasteEvent(to: targetApp)
    }

    private func antigravityBlock(_ app: NSRunningApplication) -> DictationChatState? {
        let blocked = environment.antigravityBlock(app)
        if let blocked {
            Logger.paste.notice("agy_paste_withheld state=\(String(describing: blocked), privacy: .public)")
        }
        return blocked
    }

    /// `true`, sobald die Ziel-App frontmost ist; `false` nach dem Timeout.
    private func waitForActivation(of app: NSRunningApplication) async -> Bool {
        let start = Date()

        while true {
            if environment.isFrontmost(app) {
                Logger.focus.info("Target app is now active")
                return true
            }

            if Date().timeIntervalSince(start) >= environment.activationTimeout {
                break
            }

            await sleep(seconds: 0.02)
        }

        Logger.focus.warning("Timeout waiting for app activation")
        return false
    }

    private func copyAttachmentToClipboard(_ attachment: PasteAttachment) throws {
        guard FileManager.default.fileExists(atPath: attachment.fileURL.path) else {
            throw PasteServiceError.attachmentMissing(attachment.fileURL.path)
        }

        let pasteboard = environment.pasteboard
        let item = NSPasteboardItem()
        item.setString(attachment.fileURL.absoluteString, forType: .fileURL)

        if let data = try? Data(contentsOf: attachment.fileURL) {
            item.setData(data, forType: NSPasteboard.PasteboardType("public.png"))
        }

        if let image = NSImage(contentsOf: attachment.fileURL),
           let tiffData = image.tiffRepresentation {
            item.setData(tiffData, forType: .tiff)
        }

        ClipboardInternalWrites.mark(item)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            throw PasteServiceError.clipboardWriteFailed(attachment.label)
        }
        ClipboardInternalWrites.claim(pasteboard)
    }

    private func postPasteEvent(to target: NSRunningApplication) -> Bool {
        environment.willPostPaste(target)
        let posted = environment.postPasteKeyEvent()
        if posted {
            Logger.paste.info("Paste event posted successfully")
        } else {
            Logger.paste.error("Failed to create CGEvents")
        }
        return posted
    }

    private func sleep(seconds: TimeInterval) async {
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
    }
}

private enum PasteServiceError: LocalizedError {
    case attachmentMissing(String)
    case clipboardWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .attachmentMissing(let path):
            return "Attachment file is missing at \(path)."
        case .clipboardWriteFailed(let label):
            return "Could not write \(label) to the clipboard."
        }
    }
}
