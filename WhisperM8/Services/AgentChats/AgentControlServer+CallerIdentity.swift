import Foundation

extension AgentControlServer {
    /// Eine behauptete Chat-Identität gilt nur, wenn die PTY dieses Chats in
    /// der Prozesskette des Aufrufers steht (Prozess-ID des Socket-Partners →
    /// Eltern per `sysctl`). Claudes Daemon und seine Worker erben Umgebung samt
    /// `WHISPERM8_SESSION_ID`/`_TOKEN` des Chats, der den Daemon gestartet hat,
    /// sind aber keine Nachfahren seiner PTY — ihre Aufrufe gelten damit als
    /// extern, unabhängig davon, ob Claudes Registry sie (schon) kennt.
    static func correctingCallerIdentity(_ request: ChatsControlRequest, socket fd: Int32) -> ChatsControlRequest {
        guard let claimed = request.actor.sessionID.flatMap(UUID.init(uuidString:)),
              let ptyPID = AgentSessionTokenRegistry.shared.processID(for: claimed),
              let peer = AgentCallerIdentityCheck.peerProcessID(socket: fd) else { return request }
        let chain = AgentCallerIdentityCheck.processChain(startingAt: peer)
        return corrected(request, claimed: claimed, ptyPID: ptyPID, chain: chain)
    }

    /// Pure: Steht die PTY nicht in der Kette, wird der Aufrufer extern.
    static func corrected(
        _ request: ChatsControlRequest,
        claimed: UUID,
        ptyPID: Int32,
        chain: [Int32]
    ) -> ChatsControlRequest {
        guard !chain.contains(ptyPID) else { return request }
        var corrected = request
        corrected.actor = ChatsControlActor()
        Logger.agentStore.notice(
            "control_caller_identity_dropped claimed=\(claimed.uuidString, privacy: .public) pty=\(ptyPID, privacy: .public) peer=\(chain.first ?? -1, privacy: .public) — PTY nicht in der Prozesskette"
        )
        return corrected
    }

    /// Aufrufer ohne Chat-Identität: Steht dahinter ein Chat der
    /// Claude-Desktop-App, den der User freigegeben hat, bekommt er seinen
    /// Namen. Rechte hängen weiter allein an `sessionID` und Token.
    static func recognizingDesktopSender(
        _ request: ChatsControlRequest,
        socket fd: Int32,
        store: DesktopChatSenderStore = .shared,
        probes: () -> DesktopChatSenderCheck.Probes = DesktopChatSenderCheck.Probes.live
    ) -> ChatsControlRequest {
        guard request.actor.sessionID == nil,
              !AgentControlRequestHandler.readOnlyMethods.contains(request.method),
              request.method == AgentControlRequestHandler.desktopIntroduceMethod || !store.all().isEmpty,
              let peer = HandoverPeer.of(socket: fd), let pid = peer.pid, peer.code != nil else { return request }
        let recognized = recognizingDesktopSender(
            request, chain: AgentCallerIdentityCheck.processChain(startingAt: pid), store: store, probes: probes())
        // Dieselbe Prozessversion vor und nach der Prüfung: Endet der Aufrufer
        // währenddessen, gilt sie nicht für den nächsten mit seiner PID.
        guard let after = HandoverPeer.of(socket: fd), after.code != nil,
              after.pid == peer.pid, after.pidVersion == peer.pidVersion else { return request }
        return recognized
    }

    static func recognizingDesktopSender(
        _ request: ChatsControlRequest,
        chain: [Int32],
        store: DesktopChatSenderStore,
        probes: DesktopChatSenderCheck.Probes
    ) -> ChatsControlRequest {
        guard request.actor.sessionID == nil,
              let record = DesktopChatSenderCheck.desktopRecord(chain: chain, probes: probes) else { return request }
        var recognized = request
        recognized.actor.desktopSender = store.sender(for: record)
        if request.method == AgentControlRequestHandler.desktopIntroduceMethod {
            recognized.actor.desktopChat = record
        }
        return recognized
    }
}
