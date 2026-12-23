import AppKit
import SwiftUI
import XCTest
@testable import WhisperM8

@MainActor
final class AccountUsageAccessibilityTests: XCTestCase {
    private func withHost<Content: View>(_ content: Content, check: (NSView) throws -> Void) rethrows {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: content.environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 580),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        _ = host.accessibilityChildren()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try check(host)
    }

    func testAccessibleFooterAndOverview() {
        let profile = ClaudeAccountProfile(name: "TestProfile", configDir: URL(fileURLWithPath: "/demo"),
                                           emailAddress: "voice@example.invalid")
        var snapshot = AccountUsageSnapshot(claude: [profile], activeClaude: profile.name)
        snapshot.claudeUsage[profile.name] = ClaudeAccountUsage(sevenDayPercent: 0, fetchedAt: Date(), isLive: true)
        snapshot.backendEnabled = true
        snapshot.gpt = [.init(name: "North", configDir: profile.configDir, accountID: "demo")]
        snapshot.codexUsage[.backend("North")] = CodexUsage(emailAddress: "north@example.invalid", capturedAt: Date(),
            isLive: true, accountID: "demo", reportedAccountID: "demo", extraResetCount: 2)
        snapshot.gemini = GeminiUsageState(usage: GeminiUsage(groups: [
            .init(name: "Demo Models", buckets: [.init(window: "weekly", remainingFraction: 0.25)])
        ], fetchedAt: Date()))
        let panel = AccountUsagePanel(snapshot: snapshot, refresh: {}, showAccounts: {})
        withHost(SidebarUsageButton(attentionNames: { [] })) { host in
            XCTAssertTrue(accessibleText(host).contains(String(localized: "Account limits")))
        }
        withHost(panel) { host in
            XCTAssertTrue(accessibleText(host).contains(String(localized: "Refresh limits")))
        }
        // Im unsichtbaren Testfenster reicht AppKit den Inhalt von ScrollViews
        // nicht durch. Das gleiche Listendokument daher direkt einhängen.
        withHost(AccountUsageList(comparison: panel.comparison, compact: true, remaining: false,
                                  expanded: nil, toggle: { _ in })) { host in
            let text = accessibleText(host)
            XCTAssertTrue(text.contains(profile.name), text)
            XCTAssertTrue(text.contains(String(localized: "Active")), text)
            XCTAssertTrue(text.contains(String(localized: "Codex CLI / dictation")), text)
            XCTAssertTrue(text.contains("Demo Models"), text)
            XCTAssertTrue(text.contains(ExtraResetSummary(gptCount: 2, asOf: nil).countText), text)
            XCTAssertTrue(text.contains(String(localized: "Extra resets: no current data")), text)
            for percentage: Double? in [nil, 0, 75] {
                let line = UsageGaugeLine(label: "Demo", percent: percentage, resetsAt: nil)
                XCTAssertTrue(text.contains(line.spokenValue), text)
            }
        }
    }

    // SwiftUI liefert auch Knoten, die nicht NSAccessibilityProtocol deklarieren.
    private func accessibleText(_ element: NSObject) -> String {
        func attribute(_ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        let values = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { attribute($0) as? String }
        let children = attribute("accessibilityChildren") as? [NSObject] ?? []
        return (values + children.map(accessibleText)).joined(separator: " | ")
    }

    func testScrollToLastAccount() throws {
        let profiles = (0..<30).map {
            ClaudeAccountProfile(name: "Demo-\($0)", configDir: URL(fileURLWithPath: "/demo"), emailAddress: "demo-\($0)@example.invalid")
        }
        let panel = AccountUsagePanel(snapshot: AccountUsageSnapshot(claude: profiles), refresh: {}, showAccounts: {})
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap(scrollView).first
        }
        try withHost(panel) { host in
            let scroll = try XCTUnwrap(scrollView(host))
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertGreaterThan(document.frame.height, scroll.documentVisibleRect.height)
            XCTAssertLessThanOrEqual(document.frame.width, scroll.contentSize.width + 1)
            document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.maxY, accuracy: 1)
        }
    }
}
