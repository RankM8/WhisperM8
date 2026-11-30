import Foundation

/// Ordnet ein, was jemand ins Code-Feld des Erneuerungs-Dialogs einfügt.
///
/// Bei der Anmeldung gibt es zwei Arten von Code. claude.ai zeigt einen kurzen
/// Bestätigungscode aus Ziffern, wenn der Link aus der Mail in einem anderen
/// Fenster geöffnet wurde als die Anmeldung; der gehört in den Browser. Die
/// Claude-CLI erwartet dagegen den langen Code mit `#` in der Mitte, den die
/// letzte Seite der Ausweich-Adresse anzeigt.
///
/// Die Regeln folgen der Prüfung der CLI (v2.1.332). Die CLI lehnt alles
/// andere mit einem Hinweis ab, wartet aber weiter; der Dialog fängt das
/// deshalb vorher ab und erklärt es an Ort und Stelle (WM8-149).
enum ClaudeLoginCodeInput: Equatable {
    /// Der lange Code für die CLI, bereinigt.
    case authorizationCode(String)
    case empty
    /// Kurzer Ziffern-Code von claude.ai — gehört in den Browser.
    case verificationCode
    /// Adresse der Rückleitung an den eigenen Rechner.
    case localAddress
    /// Irgendeine Web-Adresse, etwa der Link aus der Mail.
    case webAddress
    /// Kein `#`, eine der beiden Hälften fehlt, oder Leerraum mittendrin.
    case incomplete

    static func classify(_ raw: String) -> ClaudeLoginCodeInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .empty }
        let lowered = text.lowercased()
        if matches(lowered, #"https?://(localhost|127\.0\.0\.1|\[::1\])[:/]"#) {
            return .localAddress
        }
        if matches(lowered, #"https?://|/magic-link#"#) {
            return .webAddress
        }
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        if (4...10).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return .verificationCode
        }
        // Die CLI liest zeilenweise: von mehreren Zeilen nähme sie nur die
        // erste, der Tausch scheiterte, und das Konto stünde auf „fehlgeschlagen“.
        guard !text.contains(where: \.isWhitespace) else { return .incomplete }
        let parts = text.components(separatedBy: "#")
        guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return .incomplete }
        return .authorizationCode(text)
    }

    /// Was der Dialog dazu sagt; `nil`, wenn der Code an die CLI gehen kann.
    var problemText: String? {
        switch self {
        case .authorizationCode:
            return nil
        case .empty:
            return String(localized: "Paste the long code first.")
        case .verificationCode:
            return String(localized: "That is a verification code from claude.ai. Enter it in the browser, on the page that asks for it (the tab where the sign-in started). Only the long code belongs here, and only if the last page shows one.")
        case .localAddress:
            return String(localized: "That address only works in a browser on this Mac. Use “Open sign-in page again” and paste the code its last page shows.")
        case .webAddress:
            return String(localized: "That is a web address, not the code. If it is a sign-in link, open it in the browser window where the sign-in started.")
        case .incomplete:
            return String(localized: "That is not the code as the page shows it. Copy all of it in one piece, including the # in the middle, without spaces or line breaks.")
        }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
