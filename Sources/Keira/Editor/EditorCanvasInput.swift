import SwiftUI

/// Keep NSEvent handling inside the canvas. Never intercept scrolling in the
/// layer list, inspector or another window.
struct EditorCanvasInput: NSViewRepresentable {
    enum Event {
        case down(CGPoint), drag(CGPoint), up(CGPoint), hover(CGPoint), leave
        case pan(CGSize), zoom(CGFloat, CGPoint), fit
    }
    let enabled: Bool
    let receive: (Event) -> Void

    func makeNSView(context: Context) -> EditorCanvasInputView { EditorCanvasInputView() }
    func updateNSView(_ view: EditorCanvasInputView, context: Context) {
        view.receive = enabled ? receive : nil
    }
    static func dismantleNSView(_ view: EditorCanvasInputView, coordinator: ()) { view.receive = nil }
}

final class EditorCanvasInputView: NSView {
    var receive: ((EditorCanvasInput.Event) -> Void)?
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        receive?(.down(point(event)))
    }
    override func mouseDragged(with event: NSEvent) { receive?(.drag(point(event))) }
    override func mouseUp(with event: NSEvent) { receive?(.up(point(event))) }
    override func mouseMoved(with event: NSEvent) { receive?(.hover(point(event))) }
    override func mouseExited(with event: NSEvent) { receive?(.leave) }
    override func magnify(with event: NSEvent) {
        receive?(.zoom(max(0.1, 1 + event.magnification), point(event)))
    }
    override func smartMagnify(with event: NSEvent) { receive?(.fit) }
    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            receive?(.pan(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)))
        } else {
            let rate = event.hasPreciseScrollingDeltas ? 0.01 : 0.12
            receive?(.zoom(exp(max(-1, min(1, event.scrollingDeltaY * rate))), point(event)))
        }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { receive?(.pan(CGSize(width: event.deltaX, height: event.deltaY))) }
        else { super.otherMouseDragged(with: event) }
    }
}
