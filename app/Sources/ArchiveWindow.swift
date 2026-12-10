// The archive, shown in a window of the app instead of the browser.
//
// The plugin writes archive/index.html after every answer. This window shows that page and
// loads it again when it changes, so a new question appears on its own.

import AppKit
import WebKit

final class ArchiveWindow: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var web: WKWebView?
    private var timer: Timer?
    private var shown: Date?
    private let page = Store.archive.appendingPathComponent("index.html")

    func show() {
        if window == nil { build() }
        reload(force: true)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Archive"
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = Theme.window
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 640, height: 420)
        w.setFrameAutosaveName("Archive")
        w.delegate = self
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = self
        view.uiDelegate = self
        view.setValue(false, forKey: "drawsBackground")   // no white flash before the page loads
        w.contentView = view
        w.center()
        window = w
        web = view
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.reload(force: false) }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: page.path))?[.modificationDate] as? Date
    }

    private func reload(force: Bool) {
        guard let web, window?.isVisible == true || force else { return }
        guard let changed = modified() else {
            if shown != .distantPast {
                shown = .distantPast
                web.loadHTMLString(Self.empty, baseURL: nil)
            }
            return
        }
        guard force || changed != shown else { return }
        shown = changed
        web.loadFileURL(page, allowingReadAccessTo: Store.home)
    }

    // A photo link opens the photo itself in the default viewer; the page stays where it is.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
            return decisionHandler(.allow)
        }
        NSWorkspace.shared.open(url)
        decisionHandler(.cancel)
    }

    private static let empty = """
        <html><body style="background:#171719;color:rgba(255,255,255,.55);font:14px -apple-system;display:flex;\
        align-items:center;justify-content:center;height:100vh;margin:0;text-align:center">
        <div><div style="color:rgba(255,255,255,.92);font-size:20px;font-weight:600;margin-bottom:8px">No questions yet</div>
        Ask Claude Code something about your bench and it appears here.</div></body></html>
        """
}
