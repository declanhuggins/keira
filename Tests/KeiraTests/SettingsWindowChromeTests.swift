import AppKit
import XCTest
@testable import Keira

private final class CountingSettingsWindow: NSWindow {
    var writes = 0
    override var collectionBehavior: NSWindow.CollectionBehavior { didSet { writes += 1 } }
    override var styleMask: NSWindow.StyleMask { didSet { writes += 1 } }
    override var contentMinSize: NSSize { didSet { writes += 1 } }
    override var contentMaxSize: NSSize { didSet { writes += 1 } }
}

final class SettingsWindowChromeTests: XCTestCase {
    @MainActor
    func testStableUpdatesDoNotRewriteWindowChrome() async {
        let window = CountingSettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                                            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.collectionBehavior = [.fullScreenNone, .managed]
        let content = NSView()
        window.contentView = content
        content.addSubview(LibraryWindowChromeReporter.ReportingView(frame: .zero))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.collectionBehavior.contains([.fullScreenPrimary, .managed]))
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenNone))
        window.writes = 0
        for _ in 0..<10 {
            NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(window.writes, 0)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, true)
    }
}
