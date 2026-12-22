import SwiftUI
import WebKit

/// Nur für die gerade geöffnete Fassung. Keine gespeicherte Freigabe und kein CLI-Schalter.
enum ChatHTMLMode: Hashable {
    case preview, interactive, source
}

struct ChatHTMLControls: View {
    @Binding var mode: ChatHTMLMode

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("HTML view", selection: $mode) {
                Text("Preview").tag(ChatHTMLMode.preview)
                Text("Interactive").tag(ChatHTMLMode.interactive)
                Text("Source").tag(ChatHTMLMode.source)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            if mode == .interactive {
                Label("Offline · Embedded scripts only", systemImage: "network.slash")
                    .foregroundStyle(.secondary)
            } else if mode == .preview {
                Text("Scripts off. Only use Interactive for files you trust.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}

/// Eine eigene Webansicht pro Aktivierung. Erst laden, wenn die Inhaltsregeln
/// bereit sind. Bei Fehlern nie auf eine unbeschränkte Webansicht ausweichen.
struct ChatInteractiveHTML: View {
    let source: String
    @State private var rules: WKContentRuleList?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Text("Interactive preview unavailable. Switch back to Preview or Source.")
                    .font(.system(size: 12)).padding()
            } else if let rules {
                ChatHTMLWebView(source: source, rules: rules, failed: { failed = true })
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                let compiled = try await ChatHTMLWebView.contentRules()
                if !Task.isCancelled { rules = compiled }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// Das äußere Dokument enthält nur den Rahmen. Das HTML erhält weder die
/// Datei-URL noch eine gemeinsame Herkunft, eine App-Brücke oder ein Profil.
struct ChatHTMLWebView: NSViewRepresentable {
    let source: String
    let rules: WKContentRuleList
    let failed: () -> Void

    private static var cachedRules: WKContentRuleList?
    static func contentRules() async throws -> WKContentRuleList {
        if let cachedRules { return cachedRules }
        // Der Regeltext ist konstant. Keine Dateinamen oder Inhalte im WebKit-Regelspeicher.
        let encoded = #"""
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^about:srcdoc$"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:","resource-type":["image","font"]},"action":{"type":"ignore-previous-rules"}}
        ]
        """#
        guard let store = WKContentRuleListStore.default(),
              let list = try await store.compileContentRuleList(forIdentifier: "ChatHTMLLocal-v1", encodedContentRuleList: encoded)
        else { throw RegieLocalText.Failure.unsupported }
        cachedRules = list
        return list
    }

    nonisolated static func document(_ source: String) -> String {
        let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'; worker-src 'none'; media-src 'none'; manifest-src 'none'"
        let privacy = "<meta name=\"referrer\" content=\"no-referrer\"><meta http-equiv=\"x-dns-prefetch-control\" content=\"off\">"
        // Die gesamte Vorlage ist ein einzelner Attributwert, nie Markup der Hülle.
        let child = "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy); frame-src 'none'\">" + privacy + source
        let escaped = child.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src about:">
        \(privacy)
        <style>html,body,iframe{display:block;width:100%;height:100%;margin:0;border:0}html{color-scheme:light dark}</style>
        </head><body><iframe sandbox="allow-scripts" referrerpolicy="no-referrer"
        allow="camera 'none'; microphone 'none'; geolocation 'none'; display-capture 'none'; clipboard-read 'none'; clipboard-write 'none'; fullscreen 'none'; payment 'none'; autoplay 'none'"
        srcdoc="\(escaped)"></iframe></body></html>
        """
    }

    /// Zusätzlich zur Dokumentrichtlinie keine Echtzeitverbindungen, Geräte,
    /// Dateiauswahl oder Übergabe von Dateien per Ziehen in die Vorschau.
    private static let restrictions = #"""
    (() => {
      for (const name of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport','WebSocket','EventSource',
                          'showOpenFilePicker','showSaveFilePicker','showDirectoryPicker']) {
        try { Object.defineProperty(window, name, {value:undefined, configurable:false, writable:false}); } catch {}
      }
      for (const kind of ['dragenter','dragover','drop','contextmenu']) {
        window.addEventListener(kind, event => {event.preventDefault();event.stopImmediatePropagation()}, true);
      }
      window.addEventListener('paste', event => {
        if (event.clipboardData?.files.length) {event.preventDefault();event.stopImmediatePropagation()}
      }, true);
    })();
    """#

    static func makeWebView(rules: WKContentRuleList, guardDelegate: Guard) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsAirPlayForMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(rules)
        config.userContentController.addUserScript(WKUserScript(source: restrictions, injectionTime: .atDocumentStart,
                                                               forMainFrameOnly: false, in: .page))
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = guardDelegate
        web.uiDelegate = guardDelegate
        web.unregisterDraggedTypes()
        return web
    }

    func makeCoordinator() -> Guard { Guard(failed: failed) }
    func makeNSView(context: Context) -> WKWebView {
        let web = Self.makeWebView(rules: rules, guardDelegate: context.coordinator)
        let parent = context.coordinator
        let source = source
        parent.loading = Task { @MainActor [weak web] in
            let markup = await Task.detached(priority: .userInitiated) { Self.document(source) }.value
            guard !Task.isCancelled, let web else { return }
            web.loadHTMLString(markup, baseURL: nil)
        }
        return web
    }
    func updateNSView(_ web: WKWebView, context: Context) {}
    static func dismantleNSView(_ web: WKWebView, coordinator: Guard) {
        coordinator.loading?.cancel()
        coordinator.stopped = true
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    @MainActor final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
        let failed: () -> Void
        var loading: Task<Void, Never>?
        var stopped = false
        init(failed: @escaping () -> Void) { self.failed = failed }

        static func permits(_ url: URL?, mainFrame: Bool, type: WKNavigationType, download: Bool) -> Bool {
            guard type == .other, !download else { return false }
            if mainFrame { return url?.absoluteString == "about:blank" }
            return url?.absoluteString == "about:srcdoc"
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.targetFrame,
                  Self.permits(action.request.url, mainFrame: target.isMainFrame,
                               type: action.navigationType, download: action.shouldPerformDownload)
            else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
            completionHandler(nil)
        }
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { if !stopped { failed() } }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if !stopped { failed() }
        }
    }
}
