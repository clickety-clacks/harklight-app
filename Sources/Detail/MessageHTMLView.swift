import SwiftUI
import UIKit
import WebKit

/// Shows a message's sender-supplied HTML (`message.html`) inline, in place of
/// its body text, where the message is shown in full.
///
/// The page is self-contained HTML, CSS and JavaScript, kept apart from
/// Harklight and the network:
/// - its website data store is non-persistent, so it shares no cookies or
///   storage with anything else;
/// - nothing from Harklight is exposed to the page: no script message
///   handler, cookie or token is reachable from the page's own scripts;
/// - a content rule list blocks every http, https, ws and wss load, and the
///   page has no peer connections (`RTCPeerConnection` is removed);
/// - a web link (http or https) the person taps opens in the system browser;
///   other link schemes are ignored, and the web view never navigates away
///   from the message.
///
/// The view is as tall as its page, follows the page as it grows or shrinks,
/// and does not scroll by itself, so it scrolls with the message around it.
struct MessageHTMLView: View {
    let html: String
    @State private var height: CGFloat = 1

    var body: some View {
        MessageHTMLWebView(html: html, height: $height)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("message-html")
    }

}

private struct MessageHTMLWebView: UIViewRepresentable {
    let html: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // Measuring runs in its own script world: the page's scripts cannot
        // see or call its message handler.
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(source: Self.noPeerConnectionScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source: Self.pageSetupScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: Self.measuringWorld))
        controller.add(context.coordinator, contentWorld: Self.measuringWorld, name: Self.heightMessage)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.load(html, into: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.load(html, into: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    private static let measuringWorld = WKContentWorld.world(name: "harklight-message-html")
    private static let heightMessage = "height"

    /// Lays the page out for the screen and both appearances unless the page
    /// says otherwise, then reports the page's height whenever it changes.
    private static let pageSetupScript = """
    (() => {
      const head = document.head || document.documentElement;
      const addMeta = (name, content) => {
        if (document.querySelector(`meta[name="${name}"]`)) return;
        const meta = document.createElement('meta');
        meta.name = name;
        meta.content = content;
        head.prepend(meta);
      };
      addMeta('viewport', 'width=device-width, initial-scale=1');
      addMeta('color-scheme', 'light dark');
      // The bottom of the laid-out content, including text that overflows a
      // fixed-height element. Without a doctype the root and body stretch to
      // the viewport, so their boxes and scrollHeight would hold the view at
      // its current frame; the content's own boxes don't. With a doctype the
      // root's box is content-sized, so it stays a lower bound there and
      // covers what a range can't see, such as generated content.
      const root = document.documentElement;
      const px = (style, name) => parseFloat(style[name]) || 0;
      const measure = () => {
        const standards = document.compatMode === 'CSS1Compat';
        let extent = standards ? root.getBoundingClientRect().bottom + window.scrollY : 0;
        const body = document.body;
        if (body) {
          const range = document.createRange();
          range.selectNodeContents(body);
          let bottom = range.getBoundingClientRect().bottom + window.scrollY;
          const last = body.lastElementChild;
          if (last) bottom += Math.max(0, px(getComputedStyle(last), 'marginBottom'));
          const style = getComputedStyle(body);
          bottom += px(style, 'paddingBottom') + px(style, 'borderBottomWidth')
            + Math.max(0, px(style, 'marginBottom'));
          extent = Math.max(extent, bottom);
        }
        return Math.max(1, Math.ceil(extent));
      };
      let last = 0;
      const report = () => {
        const height = measure();
        if (height === last) return;
        last = height;
        window.webkit.messageHandlers.height.postMessage(height);
      };
      // Overflow can change without any box resizing: watch the content and
      // the width as well.
      const resize = new ResizeObserver(report);
      resize.observe(root);
      if (document.body) resize.observe(document.body);
      new MutationObserver(report).observe(root,
        { subtree: true, childList: true, characterData: true, attributes: true });
      window.addEventListener('resize', report);
      window.addEventListener('load', report);
      report();
    })();
    """

    /// Removes peer connections from the page and its frames before any of
    /// its scripts run. WebKit has no public switch for WebRTC.
    private static let noPeerConnectionScript = """
    for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
      try { Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false }); }
      catch (_) { try { delete window[name]; } catch (_) {} }
    }
    """

    /// Only web links leave for the system browser; other schemes could reach
    /// Harklight's own URL handling or another app.
    @MainActor private static func openInBrowser(_ url: URL?) {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// Blocks every network load; the page itself is loaded as a string.
    private static let networkBlockRules = """
    [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}}]
    """

    @MainActor private static var networkBlock: Task<WKContentRuleList?, Never>?

    /// Compiled once and shared by every message's web view.
    @MainActor static func networkBlockList() async -> WKContentRuleList? {
        if let networkBlock { return await networkBlock.value }
        let task = Task { @MainActor in
            try? await WKContentRuleListStore.default()
                .compileContentRuleList(forIdentifier: "harklight-message-html-no-network",
                                        encodedContentRuleList: networkBlockRules)
        }
        networkBlock = task
        return await task.value
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        private var loadedHTML: String?
        private var loading: Task<Void, Never>?

        init(height: Binding<CGFloat>) { self.height = height }

        /// Loads the page once the network block is in place, and again only
        /// when the HTML changes (a revised message).
        func load(_ html: String, into webView: WKWebView) {
            guard html != loadedHTML else { return }
            loadedHTML = html
            loading?.cancel()
            loading = Task { [weak webView] in
                guard let rules = await MessageHTMLWebView.networkBlockList(),
                      !Task.isCancelled, let webView else { return }
                let controller = webView.configuration.userContentController
                controller.removeAllContentRuleLists()
                controller.add(rules)
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? NSNumber else { return }
            let measured = max(1, CGFloat(truncating: value))
            if abs(height.wrappedValue - measured) >= 1 { height.wrappedValue = measured }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated {
                // A link within the page itself (#section) stays in the page.
                if action.request.url?.scheme == "about" { return .allow }
                // A tapped web link opens in the system browser, never here.
                MessageHTMLWebView.openInBrowser(action.request.url)
                return .cancel
            }
            // Only the message's own page (loaded from a string) and its
            // in-page frames load; nothing replaces the message.
            let isOwnPage = action.request.url.map { $0.scheme == "about" } ?? true
            return action.targetFrame?.isMainFrame == false || isOwnPage ? .allow : .cancel
        }

        /// A link meant for a new window opens in the system browser too.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated {
                MessageHTMLWebView.openInBrowser(action.request.url)
            }
            return nil
        }
    }
}
