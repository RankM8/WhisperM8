import SwiftUI
import ImageIO
import WebKit

/// Ansicht eines lokalen HTML-Dokuments ohne Skripte, externe Ressourcen oder Browserprofil.
struct RegieHTML: NSViewRepresentable {
    let source: String
    static func document(_ body: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'; frame-src 'none'; object-src 'none'">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>:root{color-scheme:light dark}body{font:14px -apple-system;overflow-wrap:anywhere}img{max-width:100%;height:auto}</style>
        </head><body>\(body)</body></html>
        """
    }
    final class Guard: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame == true, action.request.url?.absoluteString == "about:blank",
                  action.navigationType == .other else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
    }
    func makeCoordinator() -> Guard { Guard() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsLinkPreview = false
        web.navigationDelegate = context.coordinator
        web.loadHTMLString(Self.document(source), baseURL: nil)
        return web
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Guard) { view.stopLoading(); view.navigationDelegate = nil }
}

enum RegieMedia {
    static let images: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff"]
    static func photo(_ url: URL, expected: RegieLocalText.Target? = nil) throws -> CGImage {
        let data = try RegieLocalText.data(url, limit: 24 * 1024 * 1024, expected: expected)
        return try photo(data)
    }
    /// Maße aus dem Dateikopf, ohne das Bild zu entpacken. Gedrehte Fotos zählen aufrecht.
    static func pixels(_ data: Data) -> [Int]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return turned ? [height, width] : [width, height]
    }
    static func photo(_ data: Data, maxPixelSize: Int = 2048) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.jpeg", "public.png", "public.heic", "public.heif", "com.compuserve.gif", "org.webmproject.webp", "public.tiff"].contains(type),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw RegieLocalText.Failure.unsupported }
        return image
    }
}

struct RegieFileRequest: Identifiable, Equatable {
    let id = UUID()
    let chat: UUID
    let url: URL
    var plan: RegiePreviewPlan? = nil
    var page: ChatFileShelf.Page?
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    static let requested = Notification.Name("regie.preview.requested")
}
