import Foundation

/// `chats introduce <Name>`: Ein Chat der Claude-Desktop-App wählt den Namen, unter
/// dem er schreibt. Ohne das gilt der Teil seines Titels vor dem Doppelpunkt.
enum ChatsIntroduceCommand {
    static let usage = "Usage: whisperm8 chats introduce <Name> [--json]"

    static func run(_ arguments: [String], perform: ([String: Any]) -> ChatsLiveSupport.PerformResult = {
        ChatsLiveSupport.perform(method: AgentControlRequestHandler.desktopIntroduceMethod, params: $0)
    }) -> Int32 {
        let names = arguments.filter { $0 != "--json" }
        guard names.count == 1, !names[0].hasPrefix("-") else { CLIIO.err(usage); return ChatsCLIExit.usage }
        switch perform(["name": names[0]]) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: arguments.contains("--json")) {
                "✓ Deine Nachrichten tragen den Absender „\($0["sender"]?.stringValue ?? names[0])“"
            }
            return ChatsCLIExit.ok
        }
    }
}

/// `chats desktop [on|off]`: Direkte Nachrichten zwischen Desktop-App und WhisperM8.
enum ChatsDesktopCommand {
    static let usage = "Usage: whisperm8 chats desktop [on | off] [--json]"

    static func run(_ arguments: [String], perform: ([String: Any]) -> ChatsLiveSupport.PerformResult = {
        ChatsLiveSupport.perform(method: AgentControlRequestHandler.desktopModeMethod, params: $0)
    }) -> Int32 {
        let words = arguments.filter { $0 != "--json" }
        guard words.isEmpty || words == ["on"] || words == ["off"] else { CLIIO.err(usage); return ChatsCLIExit.usage }
        switch perform(words.first.map { ["on": $0 == "on"] } ?? [:]) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: arguments.contains("--json")) {
                $0["on"]?.boolValue == true
                    ? "Direkte Nachrichten mit der Desktop-App: an. Ein Desktop-Chat holt ab, sobald er das Plugin whisperm8 geladen hat."
                    : "Direkte Nachrichten mit der Desktop-App: aus. Desktop-Chats erscheinen als „extern“ und bekommen nichts zugestellt."
            }
            return ChatsCLIExit.ok
        }
    }
}
