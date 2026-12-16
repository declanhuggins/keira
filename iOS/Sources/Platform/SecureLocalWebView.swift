#if KEIRA_ENABLE_DOWNLOADED_WEB_RUNTIME
import SwiftUI
import WebKit

struct SecureLocalWebView: UIViewRepresentable {
    let entryURL: URL
    let projectRoot: URL

    func makeCoordinator() -> Coordinator { Coordinator(entryURL: entryURL, projectRoot: projectRoot) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.lockdownScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.prepareAndLoad(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    private static let lockdownScript = #"""
    (() => {
      const deny = () => Promise.reject(new TypeError("Network access is disabled by Keira"));
      Object.defineProperty(window, "WebSocket", { value: undefined, configurable: false });
      Object.defineProperty(window, "Worker", { value: undefined, configurable: false });
      Object.defineProperty(window, "SharedWorker", { value: undefined, configurable: false });
      Object.defineProperty(window, "RTCPeerConnection", { value: undefined, configurable: false });
      Object.defineProperty(window, "WebTransport", { value: undefined, configurable: false });
      Object.defineProperty(window, "fetch", { value: deny, configurable: false });
      window.open = () => null;
    })();
    """#

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let entryURL: URL
        private let projectRoot: URL
        private var hasLoaded = false

        init(entryURL: URL, projectRoot: URL) {
            self.entryURL = entryURL
            self.projectRoot = projectRoot
        }

        func prepareAndLoad(_ webView: WKWebView) {
            let rules = #"""
            [{"trigger":{"url-filter":"^(https?|wss?|ftp)://"},"action":{"type":"block"}}]
            """#
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "com.keiraengine.ios.network-block-v1",
                encodedContentRuleList: rules
            ) { [weak self, weak webView] ruleList, error in
                guard let self, let webView, error == nil, let ruleList else { return }
                webView.configuration.userContentController.add(ruleList)
                self.load(webView)
            }
        }

        private func load(_ webView: WKWebView) {
            guard !hasLoaded else { return }
            hasLoaded = true
            webView.loadFileURL(entryURL, allowingReadAccessTo: projectRoot)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased()
            let permittedScheme = scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob"
            let containedFile = !url.isFileURL || Self.isContained(url.resolvingSymlinksInPath(), in: projectRoot)
            decisionHandler(permittedScheme && containedFile ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        private static func isContained(_ candidate: URL, in root: URL) -> Bool {
            let candidatePath = candidate.standardizedFileURL.path
            let rootPath = root.standardizedFileURL.path
            return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
        }
    }
}
#endif
