import XCTest
@testable import WhisperM8

/// Ein Workspace aus einer neueren App-Version kann Chats mit einem Provider
/// enthalten, den dieser Build nicht kennt. Er darf daran nicht scheitern und
/// diese Chats beim Speichern nicht verlieren.
final class AgentWorkspaceUnknownProviderTests: XCTestCase {
    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Workspace mit einem Claude-Chat; ein zweiter Eintrag bekommt per
    /// JSON-Bearbeitung einen Provider aus der Zukunft und ein Feld, das
    /// dieser Build nicht kennt.
    private func workspaceJSON() throws -> (data: Data, projectID: UUID, futureID: UUID) {
        let project = AgentProject(name: "Demo", path: "/tmp/demo")
        let known = AgentChatSession(provider: .claude, projectID: project.id, title: "Bekannt")
        let future = AgentChatSession(provider: .codex, projectID: project.id, title: "Neu")
        let workspace = AgentWorkspace(projects: [project], sessions: [known, future])
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder().encode(workspace)) as? [String: Any]
        )
        var sessions = try XCTUnwrap(object["sessions"] as? [[String: Any]])
        sessions[1]["provider"] = "fromTheFuture"
        sessions[1]["futureOnlyField"] = ["count": 3, "ratio": 0.5, "flag": true, "none": NSNull()]
        object["sessions"] = sessions
        let data = try JSONSerialization.data(withJSONObject: object)
        return (data, project.id, future.id)
    }

    func testUnknownProviderDoesNotBreakDecoding() throws {
        let (data, _, _) = try workspaceJSON()
        let workspace = try decoder().decode(AgentWorkspace.self, from: data)
        XCTAssertEqual(workspace.sessions.map(\.title), ["Bekannt"])
        XCTAssertEqual(workspace.unknownProviderSessions.count, 1)
        XCTAssertEqual(workspace.unknownProviderSessions.first?["provider"]?.stringValue, "fromTheFuture")
    }

    func testUnknownProviderSessionSurvivesRoundTrip() throws {
        let (data, _, futureID) = try workspaceJSON()
        let workspace = try decoder().decode(AgentWorkspace.self, from: data)
        let rewritten = try encoder().encode(workspace)

        let before = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: rewritten) as? [String: Any])
        let beforeFuture = try XCTUnwrap((before["sessions"] as? [[String: Any]])?
            .first { $0["id"] as? String == futureID.uuidString })
        let afterFuture = try XCTUnwrap((after["sessions"] as? [[String: Any]])?
            .first { $0["id"] as? String == futureID.uuidString })
        XCTAssertEqual(NSDictionary(dictionary: beforeFuture), NSDictionary(dictionary: afterFuture))

        let again = try decoder().decode(AgentWorkspace.self, from: rewritten)
        XCTAssertEqual(again, workspace)
    }

    func testKnownSessionStillFailsOnBrokenData() throws {
        let (data, _, _) = try workspaceJSON()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var sessions = try XCTUnwrap(object["sessions"] as? [[String: Any]])
        sessions[0].removeValue(forKey: "title")
        object["sessions"] = sessions
        let broken = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try decoder().decode(AgentWorkspace.self, from: broken))
    }

    func testRawJSONKeepsIntegersAsIntegers() throws {
        let raw = try JSONDecoder().decode(RawJSONValue.self, from: Data(#"{"a":3,"b":0.5,"c":[true,null,"x"]}"#.utf8))
        XCTAssertEqual(raw["a"], .int(3))
        XCTAssertEqual(raw["b"], .double(0.5))
        XCTAssertEqual(raw["c"], .array([.bool(true), .null, .string("x")]))
        let text = String(decoding: try JSONEncoder().encode(raw["a"]), as: UTF8.self)
        XCTAssertEqual(text, "3")
    }
}

/// Rundlauf über das echte Repository (Auflage G): ein unbekannter Chat in
/// der Mitte des Arrays überlebt Laden und Speichern; er rutscht dabei ans
/// Ende der Liste (gewollt, die Reihenfolge der Seitenleiste hängt an
/// `sortIndex`, nicht an der Position im Array).
final class AgentWorkspaceRepositoryUnknownProviderTests: XCTestCase {
    func testUnknownSessionInTheMiddleSurvivesLoadAndSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-unknown-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("AgentSessions.json")
        let repo = AgentWorkspaceRepository(fileURL: fileURL)

        let project = AgentProject(name: "Repo", path: "/tmp/repo")
        let first = AgentChatSession(provider: .claude, projectID: project.id, title: "Erster")
        let middle = AgentChatSession(provider: .codex, projectID: project.id, title: "Mitte")
        let last = AgentChatSession(provider: .codex, projectID: project.id, title: "Letzter")
        try repo.save(AgentWorkspace(projects: [project], sessions: [first, middle, last]))

        // Den mittleren Eintrag so umschreiben, wie ihn eine neuere Version schriebe.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        var sessions = try XCTUnwrap(object["sessions"] as? [[String: Any]])
        sessions[1]["provider"] = "fromTheFuture"
        sessions[1]["futureOnlyField"] = ["n": 7]
        let futureBefore = sessions[1]
        object["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)

        let loaded = repo.load(migrate: { $0 })
        XCTAssertEqual(loaded.sessions.map(\.title), ["Erster", "Letzter"])
        XCTAssertEqual(loaded.unknownProviderSessions.count, 1)

        try repo.save(loaded)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        let savedSessions = try XCTUnwrap(saved["sessions"] as? [[String: Any]])
        XCTAssertEqual(savedSessions.map { $0["id"] as? String },
                       [first.id.uuidString, last.id.uuidString, middle.id.uuidString],
                       "der unbekannte Eintrag steht nach dem Speichern am Ende")
        XCTAssertEqual(NSDictionary(dictionary: savedSessions[2]), NSDictionary(dictionary: futureBefore))

        // Und ein zweiter Rundlauf ändert nichts mehr.
        XCTAssertEqual(repo.load(migrate: { $0 }), loaded)
    }
}
