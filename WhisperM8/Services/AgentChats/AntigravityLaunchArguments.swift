import Foundation

/// Zusatz-Argumente für `agy` ohne kopflosen Lauf. Im Tab läuft agy immer mit
/// seiner Oberfläche; `-p`/`--print`/`--prompt` (samt Wert, in jeder
/// Schreibweise) kommen dort nie an. Pur, damit Startbefehl und
/// Befehlsvorschau der Einstellungen dasselbe zeigen.
enum AntigravityLaunchArguments {
    struct Result: Equatable {
        /// Was gestartet wird.
        var kept: [String]
        /// Was entfernt wurde, in der Reihenfolge der Eingabe.
        var removed: [String]
    }

    /// Lange Namen des kopflosen Laufs (agy nimmt `-name` und `--name`).
    static let headlessNames: Set<String> = ["p", "print", "prompt"]

    /// Lange Schalter ohne Bindestrich, die ein `p` enthalten oder sonst wie
    /// gebündelte Kurzschalter aussähen — sie bleiben stehen.
    static let knownLongNames: Set<String> = [
        "agent", "continue", "conversation", "effort", "mode", "model", "project",
        "resume", "sandbox", "settings", "help", "version",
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
            let isLong = argument.hasPrefix("--")
            let body = String(argument.dropFirst(isLong ? 2 : 1))
            let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts.first ?? "")
            let hasInlineValue = parts.count == 2

            let headless: Bool
            let valueMayFollow: Bool
            if headlessNames.contains(name) {
                headless = true
                valueMayFollow = !hasInlineValue
            } else if !isLong, !hasInlineValue, isShortFlagBundle(name), name.contains("p") {
                // Gebündelte Kurzschalter wie `-xp`: ein `p` darin ist der
                // kopflose Lauf. Ein Wert kann nur folgen, wenn `p` zuletzt steht.
                headless = true
                valueMayFollow = name.last == "p"
            } else {
                headless = false
                valueMayFollow = false
            }
            guard headless else {
                kept.append(argument)
                continue
            }
            removed.append(argument)
            // Der Auftrag des kopflosen Laufs (`-p "fix bug"`) geht mit.
            if valueMayFollow, index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                index += 1
                removed.append(arguments[index])
            }
        }
        return Result(kept: kept, removed: removed)
    }

    /// `-xp`: nur Buchstaben, mindestens zwei, kein bekannter langer Name.
    private static func isShortFlagBundle(_ name: String) -> Bool {
        name.count >= 2
            && name.allSatisfy { $0.isASCII && $0.isLetter }
            && !knownLongNames.contains(name)
    }
}
