import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import WhisperM8

@MainActor
final class ChatInteractiveHTMLTests: XCTestCase {
    /// Nur die Testwelt liefert uns die Identität des Unterrahmens. Produktionscode
    /// und Seitenwelt bekommen keine Schnittstelle zur App.
    private final class LoadedFrame: NSObject, WKScriptMessageHandler {
        var frame: WKFrameInfo?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if !message.frameInfo.isMainFrame { frame = message.frameInfo }
        }
    }

    func withDocument(_ source: String, check: (WKWebView, WKFrameInfo) async throws -> Void) async throws {
        _ = NSApplication.shared
        let rules = try await ChatHTMLWebView.contentRules()
        let policy = ChatHTMLWebView.Guard { XCTFail("WebKit hat die lokale Vorschau abgebrochen") }
        let web = ChatHTMLWebView.makeWebView(rules: rules, guardDelegate: policy)
        let listener = LoadedFrame()
        let controller = web.configuration.userContentController
        controller.add(listener, contentWorld: .defaultClient, name: "ready")
        controller.addUserScript(WKUserScript(source: "window.webkit.messageHandlers.ready.postMessage(true)",
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer {
            controller.removeScriptMessageHandler(forName: "ready", contentWorld: .defaultClient)
            ChatHTMLWebView.dismantleNSView(web, coordinator: policy)
            window.contentView = nil; window.close()
        }
        web.loadHTMLString(ChatHTMLWebView.document(source), baseURL: nil)
        for _ in 0..<200 where listener.frame == nil { try await Task.sleep(for: .milliseconds(25)) }
        let frame = try XCTUnwrap(listener.frame, "Isoliertes Dokument fehlt")
        try await check(web, frame)
    }

    func testInteractiveButtonAndLocalFormState() async throws {
        let body = """
        <!doctype html><html lang="de"><input id="name"><button id="go">OK</button><p id="answer"></p>
        <script>
        document.getElementById('go').onclick = () => {
          document.getElementById('answer').textContent = document.getElementById('name').value + ' & fertig';
        };
        </script></html>
        """
        try await withDocument(body) { web, frame in
            let value = try await web.callAsyncJavaScript("""
                document.getElementById('name').value = 'Frühling';
                document.getElementById('go').click();
                return document.getElementById('answer').textContent;
                """, arguments: [:], in: frame, contentWorld: .page)
            XCTAssertEqual(value as? String, "Frühling & fertig")
            XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
            XCTAssertFalse(web.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
            XCTAssertEqual(web.url?.absoluteString, "about:blank")
            let origin = try await web.callAsyncJavaScript("return self.origin", arguments: [:], in: frame, contentWorld: .page)
            XCTAssertEqual(origin as? String, "null")
        }
    }

    func testOfflinePolicyIsActiveInsideTheRenderedFrame() async throws {
        try await withDocument("<p>Lokaler Test</p>") { web, frame in
            // Nur interne Beispieldaten. Kein externer Endpunkt, keine echten Dateien.
            let value = try await web.callAsyncJavaScript("""
                const policy = document.querySelector('meta[http-equiv="Content-Security-Policy"]');
                if (!policy || !policy.content.includes("connect-src 'none'")) return 'policy';
                if (typeof RTCPeerConnection !== 'undefined' || typeof WebSocket !== 'undefined') return 'transport';
                if (window.webkit?.messageHandlers?.ready) return 'bridge';
                try { await fetch('data:text/plain,probe'); return 'connect'; } catch {}
                return 'offline';
                """, arguments: [:], in: frame, contentWorld: .page)
            XCTAssertEqual(value as? String, "offline")
        }
    }

    func testOfflineDocumentUsesOpaqueScriptOnlySandbox() {
        let raw = "<p title=\"A & B\">Sommer</p>"
        let html = ChatHTMLWebView.document(raw)
        XCTAssertTrue(html.contains("sandbox=\"allow-scripts\""))
        XCTAssertFalse(html.contains(raw))
        XCTAssertTrue(html.contains("&lt;p title=&quot;A &amp; B&quot;&gt;"))
        for policy in ["default-src 'none'", "worker-src 'none'", "connect-src 'none'", "base-uri 'none'",
                       "form-action 'none'", "frame-src 'none'", "script-src 'unsafe-inline'"] {
            XCTAssertTrue(html.contains(policy), policy)
        }
        XCTAssertFalse(html.contains("allow-same-origin"))
        XCTAssertFalse(html.contains("allow-popups"))
        XCTAssertFalse(html.contains("allow-forms"))
    }

    func testOnlyInternalFramesMayLoadWithoutNavigationOrDownload() {
        for main in [true, false] {
            let initial = URL(string: main ? "about:blank" : "about:srcdoc")
            XCTAssertTrue(ChatHTMLWebView.Guard.permits(initial, mainFrame: main, type: .other, download: false))
            XCTAssertFalse(ChatHTMLWebView.Guard.permits(initial, mainFrame: !main, type: .other, download: false))
            XCTAssertFalse(ChatHTMLWebView.Guard.permits(initial, mainFrame: main, type: .linkActivated, download: false))
            XCTAssertFalse(ChatHTMLWebView.Guard.permits(initial, mainFrame: main, type: .other, download: true))
            for path in ["https://example.invalid/", "file:///Beispiel/Notiz.txt", "whisperm8://chat/example", "data:text/plain,test"] {
                XCTAssertFalse(ChatHTMLWebView.Guard.permits(URL(string: path), mainFrame: main, type: .other, download: false))
            }
        }
    }

    func testUserSwitchesModesAndNextDocumentStartsStatic() async throws {
        _ = NSApplication.shared
        func reader() -> some View {
            let file = ChatFileShelf.Entry(id: UUID(), path: "/Example/Plan.html", date: Date(),
                                           stamp: .init(stat()), digest: Data(), copy: nil)
            return ChatFileReader(file: file, text: "<button>OK</button>", image: nil, reveal: {}).id(file.id)
        }
        let host = NSHostingView(rootView: reader())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 290, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let hit = view as? T { return hit }
            for subview in view.subviews {
                if let hit = first(type, in: subview) { return hit }
            }
            return nil
        }
        func modeIs(_ expected: Bool?) async throws {
            for _ in 0..<120 {
                host.layoutSubtreeIfNeeded()
                let web = first(WKWebView.self, in: host)
                if web?.configuration.defaultWebpagePreferences.allowsContentJavaScript == expected { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTFail("Falscher Skriptmodus: \(String(describing: expected))")
        }
        func choose(_ index: Int) throws {
            let picker = try XCTUnwrap(first(NSSegmentedControl.self, in: host))
            XCTAssertEqual(picker.segmentCount, 3)
            picker.selectedSegment = index
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        }
        try await modeIs(false)
        try choose(1); try await modeIs(true)
        try choose(2); try await modeIs(nil)
        try choose(1); try await modeIs(true)
        host.rootView = reader()
        try await modeIs(false)
    }

    func testPreviewStaysStatic() {
        let html = RegieHTML.document("<p>Dokument</p>")
        XCTAssertFalse(html.contains("script-src 'unsafe-inline'"))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }
}
