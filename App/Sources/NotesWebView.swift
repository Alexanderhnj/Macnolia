import AppKit
import ScanEngine
import SwiftUI
import WebKit

/// Release notes as rich text with pictures. The HTML has been through `NotesHTML.sanitize`;
/// on top of that JavaScript is off, a Content-Security-Policy allows nothing but HTTPS images,
/// nothing is stored (non-persistent data store) and links open in the default browser.
struct NotesWebView: NSViewRepresentable {
    let html: String
    /// The page the notes came from, so relative image addresses resolve (HTTPS only).
    let base: URL?
    let accent: Color

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        view.allowsBackForwardNavigationGestures = false
        #if DEBUG
        // Screenshots run while the window is on another Space; WebKit would not paint it.
        if AppSettings.args.contains("--effects-ignore-visibility") {
            let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if view.responds(to: sel) { view.perform(sel, with: false) }
        }
        #endif
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let page = Self.page(html, accent: NSColor(accent))
        guard context.coordinator.loaded != page else { return }
        context.coordinator.loaded = page
        context.coordinator.allowNext = true
        let safeBase = base.flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        view.loadHTMLString(page, baseURL: safeBase)
    }

    static func page(_ body: String, accent: NSColor) -> String {
        let hex = accent.usingColorSpace(.sRGB).map {
            String(format: "#%02X%02X%02X", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
        } ?? "#3B82F6"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data:; style-src 'unsafe-inline'">
        <style>
        :root { color-scheme: light dark; }
        html, body { background: transparent; margin: 0; }
        body { font: 13px/1.55 -apple-system, system-ui, sans-serif; color: -apple-system-label; padding: 2px 2px 24px;
               -webkit-font-smoothing: antialiased; overflow-wrap: anywhere; max-width: 680px; }
        h1, h2, h3, h4 { font-weight: 600; line-height: 1.3; margin: 1.1em 0 .4em; }
        h1 { font-size: 17px; } h2 { font-size: 15px; } h3, h4 { font-size: 13.5px; }
        body > :first-child { margin-top: 0; }
        p { margin: .45em 0; color: -apple-system-label; }
        ul, ol { padding-left: 1.3em; margin: .4em 0; }
        li { margin: .25em 0; }
        li::marker { color: \(hex); }
        a { color: \(hex); text-decoration: none; } a:hover { text-decoration: underline; }
        img { max-width: 100%; height: auto; border-radius: 10px; margin: .6em 0; display: block;
              box-shadow: 0 1px 3px rgba(0,0,0,.12); }
        code, pre { font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
        pre { white-space: pre-wrap; background: rgba(127,127,127,.12); padding: 8px 10px; border-radius: 8px; }
        hr { border: 0; border-top: 1px solid rgba(127,127,127,.25); margin: 1em 0; }
        table { border-collapse: collapse; } td, th { padding: 3px 8px; border-bottom: 1px solid rgba(127,127,127,.2); }
        small, .secondary { color: -apple-system-secondary-label; }
        </style></head><body>\(body)</body></html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?
        /// Set right before the notes are loaded; every other navigation is refused.
        var allowNext = false

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if allowNext, action.navigationType == .other, action.targetFrame?.isMainFrame == true {
                allowNext = false
                return .allow
            }
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme?.lowercased() == "https" {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }
    }
}
