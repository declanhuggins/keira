import SwiftUI
import WebKit

/// Viewport coordinates are relative to the canvas center, in points with Y
/// increasing downward. No pan or zoom is ever written into the draft.
@MainActor @Observable
final class EditorDraftViewport {
    private(set) var zoom: CGFloat = 1
    private(set) var pan = CGPoint.zero

    func fit(_ scale: CGFloat = 1) {
        zoom = min(8, max(0.25, scale))
        pan = .zero
    }

    func zoom(by factor: CGFloat, around anchor: CGPoint, size: CGSize) {
        guard factor.isFinite else { return }
        let target = min(8, max(0.25, zoom * factor))
        let delta = 1 - target / zoom
        zoom = target
        move(x: (anchor.x - pan.x) * delta, y: (anchor.y - pan.y) * delta, size: size)
    }

    func move(x: CGFloat, y: CGFloat, size: CGSize) {
        func bounded(_ offset: CGFloat, _ extent: CGFloat) -> CGFloat {
            let limit = max(0, extent * (1 + zoom) / 2 - 32)
            return min(limit, max(-limit, offset))
        }
        pan = CGPoint(x: bounded(pan.x + x, size.width), y: bounded(pan.y + y, size.height))
    }
}

/// Keep trackpad input inside the preview. WKWebView's built-in page zoom
/// would change layout, and therefore the backing pixels used for posters.
private final class DraftWebView: WKWebView {
    weak var viewport: EditorDraftViewport?

    private func anchor(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x - bounds.midX, y: (point.y - bounds.midY) * (isFlipped ? 1 : -1))
    }

    override func magnify(with event: NSEvent) {
        viewport?.zoom(by: 1 + event.magnification, around: anchor(event), size: bounds.size)
    }

    override func smartMagnify(with event: NSEvent) { viewport?.fit() }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            viewport?.move(x: event.scrollingDeltaX, y: event.scrollingDeltaY, size: bounds.size)
        } else {
            let speed = event.hasPreciseScrollingDeltas ? 0.01 : 0.12
            viewport?.zoom(by: exp(max(-1, min(1, event.scrollingDeltaY * speed))), around: anchor(event), size: bounds.size)
        }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { viewport?.move(x: event.deltaX, y: event.deltaY, size: bounds.size) }
        else { super.otherMouseDragged(with: event) }
    }
}

/// The preview receives only the bundled player and typed data. No file read
/// access, persistent site data, arbitrary page navigation or script evaluation
/// from a document is needed.
struct WallpaperEditorCanvas: NSViewRepresentable {
    let session: EditorSession
    var viewport = EditorDraftViewport()
    var soloID: UUID?

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> WKWebView {
        makePreview(context.coordinator)
    }

    func makePreview(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(coordinator, name: "editorEvent")
        let view = DraftWebView(frame: .zero, configuration: config)
        view.viewport = viewport
        view.underPageBackgroundColor = .clear
        view.navigationDelegate = coordinator
        if let html = try? EditorPlayer.html() {
            view.loadHTMLString(html, baseURL: nil)
        }
        session.getPoster = { [weak view] in
            guard let view, let result = try await view.evaluateJavaScript("window.keiraEditor.poster()") as? String,
                  let data = Data(base64Encoded: result) else { throw EditorFailure("The preview is still loading.") }
            return data
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.syncViewport(view, zoom: viewport.zoom, pan: viewport.pan)
        context.coordinator.sync(view, state: Snapshot(project: session.project, selection: session.selectedID,
            position: session.position, started: session.started, simulate: session.simulateAudio,
            interactive: session.interactive, soloID: soloID,
            propertyPreview: session.interactive ? session.propertyPreview : [:]))
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.session = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "editorEvent")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    struct Snapshot: Equatable {
        let project: EditorProject
        let selection: UUID?
        let position: Double
        let started: Date?
        let simulate: Bool
        var interactive = false
        var soloID: UUID?
        var propertyPreview: [String: JSONValue] = [:]
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var session: EditorSession?
        private var latest: Snapshot?
        private var available: [String:EditorAsset] = [:]
        private var ready = false
        private var sending = false
        private var pending = false
        private var zoom: CGFloat = 1
        private var pan = CGPoint.zero

        init(_ session: EditorSession) { self.session = session }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            sendViewport(view)
            send(view)
        }

        /// Gestures change only the page's CSS transform, independently of
        /// playback, shader compilation, asset transfer or document selection.
        func syncViewport(_ view: WKWebView, zoom: CGFloat, pan: CGPoint) {
            guard zoom != self.zoom || pan != self.pan else { return }
            self.zoom = zoom
            self.pan = pan
            if ready { sendViewport(view) }
        }

        private func sendViewport(_ view: WKWebView) {
            view.callAsyncJavaScript("window.keiraEditor.viewport(zoom,x,y);",
                arguments: ["zoom": zoom, "x": pan.x, "y": pan.y], in: nil, in: .page,
                completionHandler: nil)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            session?.renderError = "The preview stopped. Save your changes and reopen the editor."
        }

        func sync(_ view: WKWebView, state: Snapshot) {
            guard latest != state else { return }
            latest = state
            pending = true
            send(view)
        }

        /// Keep at most one update in flight and retain only the most recent
        /// scene during a slider drag. Assets transfer once per preview.
        private func send(_ view: WKWebView) {
            guard ready, pending, !sending, let state = latest, let session else { return }
            sending = true
            pending = false
            let added = state.project.assets.filter { available[$0.key] != $0.value }
            let cursor = state.started == nil ? state.position : session.cursor(at: Date())
            Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                defer {
                    sending = false
                    send(view)
                }
                do {
                    let media = try await Task.detached(priority: .userInitiated) {
                        String(decoding: try JSONEncoder().encode(added), as: UTF8.self)
                    }.value
                    let scene = String(decoding: try JSONEncoder().encode(state.project.scene), as: UTF8.self)
                    let controls = state.propertyPreview.isEmpty ? [] : state.project.scene.webControls
                    let arguments: [String:Any] = [
                        "controls": String(decoding: try JSONEncoder().encode(controls), as: UTF8.self),
                        "values": String(decoding: try JSONEncoder().encode(state.propertyPreview), as: UTF8.self),
                        "scene": scene, "assets": media, "selection": state.selection?.uuidString as Any? ?? NSNull(),
                        "position": cursor, "running": state.started != nil, "simulate": state.simulate,
                        "interactive": state.interactive, "soloID": state.soloID?.uuidString as Any? ?? NSNull()
                    ]
                    let message = try await view.callAsyncJavaScript(
                        "return window.keiraEditor.update(JSON.parse(scene),JSON.parse(assets),selection,position,running,simulate,interactive,soloID,JSON.parse(controls),JSON.parse(values));",
                        arguments: arguments, in: nil, contentWorld: .page)
                    available = state.project.assets
                    self.session?.renderError = message as? String ?? ""
                } catch {
                    self.session?.renderError = error.localizedDescription
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let session, !session.busy, message.frameInfo.isMainFrame, let data = message.body as? [String:Any] else { return }
            if let error = data["error"] as? String { session.renderError = error; return }
            guard !session.interactive, !session.playing else { return }
            if data["deselect"] as? Bool == true { session.selectedID = nil; return }
            guard let name = data["id"] as? String, let id = UUID(uuidString: name),
                  session.project.scene.layers.contains(where: {
                      $0.id == id && !$0.locked && (latest?.soloID.map { $0 == id } ?? $0.visible)
                  }),
                  let object = data["pose"] as? [String:Any], let json = try? JSONSerialization.data(withJSONObject: object),
                  let pose = try? JSONDecoder().decode(EditorPose.self, from: json), pose.isValid else { return }
            session.selectedID = id
            session.setPose(pose)
        }
    }
}
