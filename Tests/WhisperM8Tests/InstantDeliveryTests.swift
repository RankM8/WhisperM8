import XCTest
@testable import WhisperM8

/// Sofort-Zustellung ohne Schalter: ab Werk an, die App pflegt ihre Tastenfolge
/// selbst, die Chats bedienen die Notbremse.
final class InstantDeliveryTests: XCTestCase {
    private var home: URL!
    private var suite: String!
    private var preferences: AppPreferences!
    private var profiles: ClaudeAccountProfiles!
    private var file: URL { home.appendingPathComponent(".claude/keybindings.json") }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("instant-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        suite = "instant-\(UUID().uuidString)"
        preferences = AppPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        profiles = ClaudeAccountProfiles(homeDirectory: home)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func sync() -> InstantDelivery.KeyProblem? {
        InstantDelivery.syncKey(preferences: preferences, profiles: profiles, backupDir: home.appendingPathComponent("backups"))
    }

    func testOnFromTheStartAndTheKeyIsAddedNextToForeignOnes() throws {
        XCTAssertTrue(InstantDelivery.isOn(for: UUID(), preferences: preferences))
        try Data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}}]}"#.utf8).write(to: file)
        XCTAssertNil(sync())
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("chat:externalEditor"))
        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(Data(text.utf8)))
        XCTAssertNotNil(preferences.instantDeliveryKeyFile)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("backups").path).count, 1)
        XCTAssertNil(sync(), "Der nächste Start ändert nichts mehr")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
    }

    func testTheBrakeRemovesOnlyTheAppsOwnKey() throws {
        XCTAssertNil(sync())
        preferences.isInstantDeliveryEnabled = false
        XCTAssertNil(sync())
        XCTAssertFalse(ClaudeQuietSubmitKey.isBound(try Data(contentsOf: file)))
        XCTAssertNil(preferences.instantDeliveryKeyFile)

        let users = Data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit"}}]}"#.utf8)
        try users.write(to: file)
        preferences.isInstantDeliveryEnabled = true
        XCTAssertNil(sync())
        preferences.isInstantDeliveryEnabled = false
        XCTAssertNil(sync())
        XCTAssertEqual(try Data(contentsOf: file), users, "Der Eintrag des Users bleibt")
    }

    func testAFailureKeepsTheOwnershipForTheNextTry() throws {
        XCTAssertNil(sync())
        let good = try Data(contentsOf: file)
        try Data("{ kaputt".utf8).write(to: file)
        preferences.isInstantDeliveryEnabled = false
        XCTAssertEqual(sync(), .unreadable)
        XCTAssertNotNil(preferences.instantDeliveryKeyFile)
        try good.write(to: file)
        XCTAssertNil(sync())
        XCTAssertFalse(ClaudeQuietSubmitKey.isBound(try Data(contentsOf: file)))
    }

    /// Zeigt `keybindings.json` inzwischen auf eine andere Datei, gehört der App dort nichts.
    func testTheBrakeLeavesAnotherLinkedFileAlone() throws {
        let fm = FileManager.default
        let first = home.appendingPathComponent("a.json"), second = home.appendingPathComponent("b.json")
        try Data(#"{"bindings":[]}"#.utf8).write(to: first)
        try fm.createSymbolicLink(at: file, withDestinationURL: first)
        XCTAssertNil(sync())
        XCTAssertTrue(ClaudeQuietSubmitKey.isBound(try Data(contentsOf: first)))

        let users = Data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit"}}]}"#.utf8)
        try users.write(to: second)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: second)
        preferences.isInstantDeliveryEnabled = false
        XCTAssertNil(sync())
        XCTAssertEqual(try Data(contentsOf: second), users)
    }

    /// Derselbe Pfad, aber der User hat inzwischen seine eigene Datei dort abgelegt
    /// oder sie bearbeitet: Dann entfernt die App nichts.
    func testTheBrakeLeavesAReplacedOrEditedFileAlone() throws {
        XCTAssertNil(sync())
        let users = Data(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x ctrl+q":"chat:submit"}}]}"#.utf8)
        try users.write(to: file)
        preferences.isInstantDeliveryEnabled = false
        XCTAssertNil(sync())
        XCTAssertEqual(try Data(contentsOf: file), users)
        XCTAssertNil(sync(), "Auch nicht beim nächsten Start")
        XCTAssertEqual(try Data(contentsOf: file), users)
    }

    func testOnlyOneChatForTheFirstTry() {
        let chat = UUID()
        func set(_ mode: String, _ only: String? = nil) -> String? {
            AgentControlRequestHandler.setDeliveryMode(mode, only: only, preferences: preferences)
        }
        XCTAssertNil(set("instant", chat.uuidString))
        XCTAssertTrue(InstantDelivery.isOn(for: chat, preferences: preferences))
        XCTAssertFalse(InstantDelivery.isOn(for: UUID(), preferences: preferences))
        for bad in [("aus", nil), ("queue", chat.uuidString), ("instant", "Titel"), ("instant", "964c5b00")] {
            XCTAssertNotNil(set(bad.0, bad.1), "\(bad)")
        }
        XCTAssertFalse(InstantDelivery.isOn(for: UUID(), preferences: preferences), "Abgelehnt ändert nichts")
        XCTAssertNil(set("instant"))
        XCTAssertTrue(InstantDelivery.isOn(for: UUID(), preferences: preferences), "Danach für alle")
        XCTAssertNil(set("queue"))
        XCTAssertFalse(InstantDelivery.isOn(for: chat, preferences: preferences))
    }

    /// Vor dem Neustart von Hand gesetzt und vertippt: dann für keinen, nie für alle.
    func testAnUnreadableRestrictionFitsNoChat() {
        preferences.instantDeliveryOnly = "964c5b00"
        XCTAssertFalse(InstantDelivery.isOn(for: UUID(), preferences: preferences))
    }

    func testCommandLine() {
        var sent: [[String: String]] = []
        let environment = ChatsDeliveryCommand.Environment(
            perform: { params in
                sent.append(params.compactMapValues { $0 as? String })
                return .ok(.success(requestID: "r", result: .object(["mode": .string("instant"), "keyReady": .bool(false)])))
            },
            resolve: { _ in .resolved(UUID(uuidString: "6C7DAE08-C4DE-4397-A881-A569D9C1BB9F")!, "Test") })
        XCTAssertEqual(ChatsDeliveryCommand.run(["instant", "--only", "Test"], environment: environment), ChatsCLIExit.conflict,
                       "An, aber ohne Tastenfolge: kein Erfolg")
        XCTAssertEqual(sent, [["mode": "instant", "only": "6C7DAE08-C4DE-4397-A881-A569D9C1BB9F"]])
        for bad in [["queue", "--only", "Test"], ["instant", "queue"], ["--only", "Test"], ["an"]] {
            XCTAssertEqual(ChatsDeliveryCommand.run(bad, environment: environment), ChatsCLIExit.usage)
        }
        XCTAssertEqual(sent.count, 1)
    }
}
