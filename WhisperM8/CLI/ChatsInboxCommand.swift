import Foundation

/// `chats inbox`: Nachrichten für einen Chat der Claude-Desktop-App, für die
/// Mod `whisperm8` in seiner Sitzung. Antwortet immer mit einer Zeile JSON
/// (`state`: message · empty · off · notAllowed · acknowledged · rejected · unknown).
enum ChatsInboxCommand {
    static let usage = "Usage: whisperm8 chats inbox [--wait | --ack ID | --reject ID] [--session ID]"

    struct Environment {
        var perform: ([String: Any]) -> ChatsLiveSupport.PerformResult = {
            ChatsLiveSupport.perform(method: AgentControlRequestHandler.desktopInboxMethod, params: $0)
        }
        /// Änderungszeit der Warteschlange.
        var changedAt: () -> Date? = {
            (try? FileManager.default.attributesOfItem(atPath: AgentPromptQueueStore.defaultFileURL().path))?[.modificationDate] as? Date
        }
        var pause: () -> Void = { Thread.sleep(forTimeInterval: 1) }
        var parentIsAlive: () -> Bool = { getppid() > 1 }
        /// So lange wartet ein Aufruf höchstens, in Runden zu einer Sekunde.
        var rounds = 110
        /// Auch ohne Änderung nachsehen, etwa ob es ausgeschaltet wurde.
        var recheckEvery = 20
    }

    static func run(_ arguments: [String], environment: Environment = Environment()) -> Int32 {
        var arguments = arguments
        var params: [String: Any] = [:]
        // Die Unterhaltung der Mod; passt sie nicht zu der, die die App sieht, kommt nichts.
        if arguments.count >= 2, arguments[arguments.count - 2] == "--session" {
            params["session"] = arguments.removeLast()
            arguments.removeLast()
        }
        switch (arguments.first, arguments.count) {
        case (nil, _), ("--wait", 1): break
        case ("--ack", 2), ("--reject", 2):
            params[String(arguments[0].dropFirst(2))] = arguments[1]
            return finish(environment.perform(params))
        default: CLIIO.err(usage); return ChatsCLIExit.usage
        }
        let waits = arguments.first == "--wait"
        var seen: Date?
        for round in 0..<(waits ? environment.rounds : 1) where environment.parentIsAlive() {
            let changed = environment.changedAt()
            if round % environment.recheckEvery == 0 || changed != seen {
                seen = changed
                let result = environment.perform(params)
                guard case .ok(let response) = result, response.ok, response.result?["state"]?.stringValue == "empty" else {
                    return finish(result)
                }
            }
            if waits { environment.pause() }
        }
        CLIIO.out(#"{"state":"empty"}"#)
        return ChatsCLIExit.ok
    }

    private static func finish(_ result: ChatsLiveSupport.PerformResult) -> Int32 {
        switch result {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok, let value = response.result, let payload = ChatsLiveSupport.anyValue(value) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys) else {
                return ChatsLiveSupport.mapError(response)
            }
            CLIIO.out(String(decoding: data, as: UTF8.self))
            return ChatsCLIExit.ok
        }
    }
}
