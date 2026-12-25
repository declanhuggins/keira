import WebKit

/// One plain-text diagnostic per run. There is no return channel to the page.
/// Only the current main frame may report an error to the source editor.
@MainActor
final class EditorWebDiagnostics: NSObject, WKScriptMessageHandler {
    private weak var state: EditorWebSession?
    private weak var preview: EditorWebPreview?
    private var received = false

    init(_ state: EditorWebSession, view: WKWebView) {
        self.state = state
        preview = state.preview
        super.init()
        let controller = view.configuration.userContentController
        controller.add(self, contentWorld: .page, name: "keiraEditorError")
        let script = WKUserScript(source: """
            (() => {
              let reported = false;
              function report(text) {
                if (reported) return;
                reported = true;
                window.webkit.messageHandlers.keiraEditorError.postMessage(String(text).slice(0, 640));
              }
              const log = console.error.bind(console);
              console.error = (...args) => {
                log(...args);
                const first = args[0];
                if (typeof first === 'string') report(first);
              };
              addEventListener("error", e => {
                const name = String(e.filename || e.target?.src || e.target?.href || "").split("/").pop();
                if (e.message && !e.lineno && !name) report("Script error. WebKit withheld details. Use console.error with a message to trace it.");
                else if (e.message) report((name || "Page") + ":" + e.lineno + ":" + e.colno + " " + e.message);
                else if (name) report("Could not load " + name);
              }, true);
              addEventListener("unhandledrejection", e => report(e.reason?.message || e.reason || "Rejected promise"));
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
        controller.addUserScript(script)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !received, message.frameInfo.isMainFrame, let state, let preview, state.preview === preview,
              let text = message.body as? String, text.utf8.count <= 2560 else { return }
        received = true
        state.diagnostic = String(text.prefix(640))
    }
}
