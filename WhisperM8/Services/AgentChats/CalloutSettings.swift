import Foundation

struct CalloutSettings: Codable, Equatable {
    static let range = 2...60
    static let limit = 300
    var minutes = 10
    var wish = ""

    static func clean(_ text: String) -> String {
        let line = text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || scalar.properties.isWhitespace ? " " : String(scalar)
        }.joined()
        return String(line.trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

struct CalloutConfiguration: Decodable {
    let mode: ChatCalloutMode
    let minutes: Int?
    let wish: String?
}

/// Eine Frist je Chat für Werkzeughinweise und Weckrufe zusammen. Bei
/// Unterbrechungen weder den Takt nachholen noch mehrere Ansagen aufstauen.
struct CalloutCadence {
    var since: Date?

    func remaining(at now: Date, minutes: Int) -> Int {
        let elapsed = max(0, now.timeIntervalSince(since ?? now))
        return Int(max(0, Double(minutes * 60) - elapsed).rounded(.up))
    }

    mutating func claim(at now: Date, minutes: Int, active: Bool, blocked: Bool) -> Bool {
        guard active else { since = nil; return false }
        if since == nil || now < (since ?? now) { since = now }
        guard !blocked, remaining(at: now, minutes: minutes) == 0 else { return false }
        since = now
        return true
    }
}
