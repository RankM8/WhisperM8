import Foundation

/// Zusatz-Argumente für `agy` ohne die Schalter, die WhisperM8 für einen
/// Antigravity-Chat selbst setzt oder nie zulässt. Pur, damit Startbefehl und
/// Befehlsvorschau der Einstellungen dasselbe zeigen.
///
/// agy liest Schalter wie Gos `flag`-Paket (gemessen 28.11.2026 mit `agy -h`,
/// `-hz`, `--zz`, `-z=1`): `-name` und `--name` sind gleich, `-name=wert` geht,
/// Bündel wie `-hz` gibt es nicht („flags provided but not defined“). Deshalb
/// entfernt der Filter genau die bekannten Namen, mit oder ohne `=wert`, und
/// rät nichts: Ein unbekanntes `-pfix` ist für agy ein Startfehler, kein Lauf
/// ohne Oberfläche.
enum AntigravityLaunchArguments {
    struct Result: Equatable {
        /// Was gestartet wird.
        var kept: [String]
        /// Was entfernt wurde, in der Reihenfolge der Eingabe.
        var removed: [String]
    }

    /// Name → nimmt einen Wert. Kopfloser Lauf (`p`, `print`, `prompt`) ist nie
    /// erlaubt; Startauftrag, Konversation und Einstellungen wählt die App.
    static let appManagedFlags: [String: Bool] = [
        "p": true, "print": true, "prompt": true,
        "i": true, "prompt-interactive": true,
        "c": false, "continue": false,
        "r": true, "resume": true, "conversation": true,
        "settings": true,
    ]

    static func filter(_ arguments: [String]) -> Result {
        var kept: [String] = []
        var removed: [String] = []
        var index = 0
        var afterTerminator = false
        while index < arguments.count {
            let argument = arguments[index]
            defer { index += 1 }
            if afterTerminator || argument == "--" || !argument.hasPrefix("-") || argument == "-" {
                if argument == "--" { afterTerminator = true }
                kept.append(argument)
                continue
            }
            let body = String(argument.dropFirst(argument.hasPrefix("--") ? 2 : 1))
            let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts.first ?? "")
            guard let takesValue = appManagedFlags[name] else {
                kept.append(argument)
                continue
            }
            removed.append(argument)
            // Der Wert geht mit (`-p "fix bug"`), außer er steht schon im
            // Schalter oder das Nächste ist selbst ein Schalter.
            if takesValue, parts.count == 1, index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                index += 1
                removed.append(arguments[index])
            }
        }
        return Result(kept: kept, removed: removed)
    }
}
