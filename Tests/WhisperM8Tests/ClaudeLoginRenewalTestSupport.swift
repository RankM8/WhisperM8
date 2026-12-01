import XCTest
@testable import WhisperM8

// Gemeinsames Gerüst der Tests zur Login-Erneuerung (`ClaudeLoginRenewer`).

/// Schlüsselbund im Speicher: Service → Secret.
final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    var failWritesFor: Set<String> = []
    /// Lesen scheitert mit Status 1 (z. B. Schlüsselbund gesperrt).
    var unreadable: Set<String> = []
    /// Schreiben „gelingt“, legt aber etwas anderes ab (Rücklesen weicht ab).
    var corruptWritesFor: Set<String> = []
    /// Läuft nach jedem erfolgreichen Schreiben.
    var afterWrite: ((String) -> Void)?
    /// Läuft vor jedem Lesen mit der laufenden Nummer je Service — für
    /// Überschreiber von außen zu einem bestimmten Zeitpunkt.
    var beforeRead: ((String, Int) -> Void)?
    private var readCounts: [String: Int] = [:]
    private(set) var deleted: [String] = []
    /// Jeder Schreibversuch, auch ein gescheiterter.
    private(set) var writeAttempts: [String] = []

    /// Zählt das Lesen wieder ab 1 — für Tests, die mehrere Läufe machen.
    func resetReadCounts() {
        lock.lock(); readCounts = [:]; lock.unlock()
    }

    subscript(service: String) -> String? {
        get { lock.lock(); defer { lock.unlock() }; return items[service] }
        set { lock.lock(); defer { lock.unlock() }; items[service] = newValue }
    }

    func install(in profiles: inout ClaudeAccountProfiles) {
        profiles.securityRunner = { [self] arguments in
            guard let index = arguments.firstIndex(of: "-s"), index + 1 < arguments.count else { return (1, "") }
            let service = arguments[index + 1]
            switch arguments.first {
            case "find-generic-password":
                lock.lock()
                let count = (readCounts[service] ?? 0) + 1
                readCounts[service] = count
                lock.unlock()
                beforeRead?(service, count)
                guard !unreadable.contains(service) else { return (1, "") }
                guard let secret = self[service] else { return (44, "") }
                return (0, secret + "\n")
            case "delete-generic-password":
                lock.lock(); deleted.append(service); lock.unlock()
                self[service] = nil
                return (0, "")
            default:
                return (1, "")
            }
        }
        profiles.keychainWriter = { [self] service, _, secret in
            lock.lock(); writeAttempts.append(service); lock.unlock()
            guard !failWritesFor.contains(service) else { return 1 }
            self[service] = corruptWritesFor.contains(service) ? String(secret.prefix(9)) : secret
            afterWrite?(service)
            return 0
        }
    }
}

/// Spielt `claude auth login`: schreibt Kontodaten und Secret in den Zwischenordner.
struct FakeLoginRunner: ClaudeLoginProcessRunning {
    var keychain: FakeKeychain
    var signedInAccount: [String: Any]?
    var stagedSecret: String?
    var result = ClaudeLoginProcessResult(end: .exited, exitCode: 0, output: "Login successful.\n")
    var recorder = Recorder()
    /// Etwas, das passiert, während der Browser offen ist.
    var duringLogin: (() -> Void)?

    final class Recorder: @unchecked Sendable {
        var arguments: [String] = []
        var stagingDir: String?
    }

    func run(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        workingDirectory: String,
        timeout: TimeInterval,
        control: ClaudeLoginProcessControl,
        onLoginURL: @escaping @Sendable (URL) -> Void
    ) async -> ClaudeLoginProcessResult {
        recorder.arguments = arguments
        let dir = environmentOverrides["CLAUDE_CONFIG_DIR"] ?? ""
        recorder.stagingDir = dir
        if let signedInAccount {
            let data = try! JSONSerialization.data(withJSONObject: ["oauthAccount": signedInAccount])
            try! data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(".claude.json"))
        }
        if let stagedSecret {
            keychain[ClaudeAccountProfiles.keychainService(forConfigDirPath: dir)] = stagedSecret
        }
        onLoginURL(URL(string: "https://claude.com/cai/oauth/authorize?code=true")!)
        duringLogin?()
        return result
    }
}

/// Ein Profil „work“ mit Kontodaten und altem Login; Schlüsselbund im Speicher.
class ClaudeLoginRenewerTestCase: XCTestCase {
    var home: URL!
    var keychain: FakeKeychain!
    var profiles: ClaudeAccountProfiles!

    let account: [String: Any] = [
        "emailAddress": "ada@example.com", "accountUuid": "acct-1", "organizationUuid": "org-1",
    ]
    let oldSecret = #"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0,"loginEnded":"time_limit"},"mcpOAuth":{"figma":{"accessToken":"keep-me"}}}"#
    let freshSecret = #"{"claudeAiOauth":{"accessToken":"new-at","refreshToken":"new-rt","expiresAt":1900000000000,"refreshTokenExpiresAt":1902592000000}}"#

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("login-renew-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        keychain = FakeKeychain()
        profiles = ClaudeAccountProfiles(homeDirectory: home, keychainAccount: "tester")
        keychain.install(in: &profiles)
        _ = try profiles.createProfile(named: "work")
        let data = try JSONSerialization.data(withJSONObject: ["oauthAccount": account, "numStartups": 7])
        try data.write(to: profiles.claudeJSONURL(forProfile: "work"))
        keychain[profiles.keychainService(forProfile: "work")] = oldSecret
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func renewer(_ runner: FakeLoginRunner) -> ClaudeLoginRenewer {
        var renewer = ClaudeLoginRenewer()
        renewer.profiles = profiles
        renewer.commandResolver = { _ in "/usr/local/bin/claude" }
        renewer.processRunner = runner
        renewer.stagingRoot = home.appendingPathComponent("staging")
        renewer.makeStagingName = { "stage01" }
        renewer.settleDelay = 0
        renewer.profileReadRetryDelay = 0
        return renewer
    }

    func entry(_ service: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(keychain[service]).utf8)) as? [String: Any])
    }

    func object(_ secret: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(secret.utf8)) as? NSDictionary)
    }

    let otherAccount: [String: Any] = [
        "emailAddress": "bob@example.com", "accountUuid": "acct-2", "organizationUuid": "org-9",
    ]
    let otherSecret = #"{"claudeAiOauth":{"accessToken":"b-at","refreshToken":"b-rt","expiresAt":1900000000000},"mcpOAuth":{"linear":{"accessToken":"b-mcp"}}}"#

    func writeProfileAccount(_ account: [String: Any]) {
        try? JSONSerialization.data(withJSONObject: ["oauthAccount": account])
            .write(to: profiles.claudeJSONURL(forProfile: "work"))
    }
}
