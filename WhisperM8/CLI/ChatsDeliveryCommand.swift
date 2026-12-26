import Foundation

/// `chats delivery [instant|queue]`: Notbremse der Sofort-Zustellung, von den Chats
/// selbst zu bedienen. Ohne Angabe nur der Stand.
enum ChatsDeliveryCommand {
    static let usage = "Usage: whisperm8 chats delivery [instant [--only <ref>] | queue] [--json]"

    struct Environment {
        var perform: ([String: Any]) -> ChatsLiveSupport.PerformResult = {
            ChatsLiveSupport.perform(method: AgentControlRequestHandler.deliveryModeMethod, params: $0)
        }
        var resolve: (String) -> ChatsLiveSupport.TargetResolution = { ChatsLiveSupport.resolveTarget(ref: $0) }
    }

    static func run(_ arguments: [String], environment: Environment = Environment()) -> Int32 {
        var params: [String: Any] = [:]
        var json = false
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--json": json = true
            case "instant" where params["mode"] == nil, "queue" where params["mode"] == nil: params["mode"] = arguments[index]
            case "--only" where params["mode"] as? String == "instant" && index + 1 < arguments.count:
                index += 1
                switch environment.resolve(arguments[index]) {
                case .resolved(let id, _): params["only"] = id.uuidString
                case .failed(let code): return code
                }
            default: CLIIO.err(usage); return ChatsCLIExit.usage
            }
            index += 1
        }
        switch environment.perform(params) {
        case .failed(let code): return code
        case .ok(let response):
            guard response.ok, let result = response.result else { return ChatsLiveSupport.mapError(response) }
            ChatsLiveSupport.printResult(response, json: json, humanLine: line)
            let isBroken = result["mode"]?.stringValue == "instant" && result["keyReady"]?.boolValue != true
            return isBroken ? ChatsCLIExit.conflict : ChatsCLIExit.ok
        }
    }

    static func line(_ result: ChatsControlJSON) -> String {
        guard result["mode"]?.stringValue == "instant" else {
            return "Sofort-Zustellung: aus. `send` an arbeitende Chats wird vorgemerkt, bis sie anhalten."
        }
        let scope = result["only"]?.stringValue.map { "nur für Chat \($0.prefix(8).lowercased())" } ?? "für alle Chats"
        guard result["keyReady"]?.boolValue == true else {
            return "Sofort-Zustellung: an (\(scope)), wirkt aber nicht: Ctrl+X Ctrl+Q fehlt in Claudes keybindings.json oder "
                + "ist dort anders belegt. `send` wird vorgemerkt."
        }
        return "Sofort-Zustellung: an (\(scope)). `send` erreicht arbeitende Claude-Chats nach dem laufenden Schritt."
    }
}
