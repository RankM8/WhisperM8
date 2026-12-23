import XCTest
@testable import WhisperM8

/// „Im Chat nennen“ setzt nur Namen ins Eingabefeld und schreibt nie in eine offene Rückfrage.
@MainActor final class ChatFileMentionTests: XCTestCase {
    private let chat = UUID()
    private let files = ["Bild 1.png", "Plan.md"].map {
        ChatFileShelf.Entry(id: UUID(), path: "/Beispiel/geheim/" + $0, date: Date(), stamp: .init(stat()), digest: Data(), copy: nil,
                            earlierCopy: $0 == "Plan.md")
    }

    private func mention(_ refusal: BoardChatInputRules.Refusal? = nil, hasText: Bool = false,
                         writes: Bool = true) -> (ChatFileMention, () -> [String]) {
        final class Log { var texts: [String] = [] }
        let log = Log()
        return (ChatFileMention(refusal: { _ in refusal }, fieldHasText: { _ in hasText },
                                insert: { [chat] text, id in XCTAssertEqual(id, chat); log.texts.append(text); return writes }),
                { log.texts })
    }

    func testOnlyNamesInOneLineWithoutPathOrSend() {
        let (say, log) = mention()
        XCTAssertEqual(say(files, chat: chat, title: "Ole · Titelbild"), .inserted)
        XCTAssertEqual(log().count, 1)
        let text = log()[0]
        XCTAssertTrue(text.contains("Bild 1.png") && text.contains("Plan.md"))
        XCTAssertFalse(text.contains("/")); XCTAssertFalse(text.contains("geheim"))
        XCTAssertFalse(text.contains(where: \.isNewline), "Ein Umbruch könnte absenden")
        XCTAssertTrue(text.hasSuffix(" "))
    }

    func testAppendsWithSpaceToExistingDraft() {
        let (say, log) = mention(hasText: true)
        _ = say(files, chat: chat, title: "Ole")
        XCTAssertTrue(log()[0].hasPrefix(" "))
    }

    func testQuestionApprovalMenuLimitAndStoppedChatGetNothing() {
        for refusal in [BoardChatInputRules.Refusal.awaitingInput, .viewOpen, .starting, .usageLimited, .notRunning,
                        .stillWorking, .inputUncertain] {
            let (say, log) = mention(refusal)
            guard case .refused(let message) = say(files, chat: chat, title: "Ole · Titelbild") else { return XCTFail("\(refusal)") }
            XCTAssertTrue(log().isEmpty, "\(refusal)")
            XCTAssertTrue(message.contains("Ole"), message)
        }
    }

    func testFailedWriteAndEmptySelectionAreReported() {
        let (say, _) = mention(writes: false)
        XCTAssertNotEqual(say(files, chat: chat, title: "Ole"), .inserted)
        let (none, log) = mention()
        XCTAssertNotEqual(none([], chat: chat, title: "Ole"), .inserted)
        XCTAssertTrue(log().isEmpty)
    }

    /// Der echte Weg prüft den Zustand mit denselben Regeln wie „→ Jarvis“.
    func testLivePathUsesTheSharedGuard() {
        let inputs = BoardChatInputs.shared
        let old = (inputs.chatState, inputs.approvalPending, inputs.insert, inputs.fieldVisibility)
        defer { (inputs.chatState, inputs.approvalPending, inputs.insert, inputs.fieldVisibility) = old }
        var written = 0, state = DictationChatState.ready, approval = false
        inputs.chatState = { _ in state }; inputs.approvalPending = { _ in approval }
        inputs.insert = { _, _ in written += 1; return true }; inputs.fieldVisibility = { _ in .empty }
        XCTAssertEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        approval = true
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        approval = false; state = .questionAcceptsText
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        state = .viewOpen
        XCTAssertNotEqual(ChatFileMention.live(files, chat: chat, title: "Ole"), .inserted)
        XCTAssertEqual(written, 1)
    }
}
