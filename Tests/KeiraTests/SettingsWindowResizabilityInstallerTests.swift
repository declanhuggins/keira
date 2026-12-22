import AppKit
import XCTest
@testable import Keira

private final class CountingSettingsWindow: NSWindow {
    var writes = 0
    override var styleMask: NSWindow.StyleMask { didSet { writes += 1 } }
    override var contentMinSize: NSSize { didSet { writes += 1 } }
    override var contentMaxSize: NSSize { didSet { writes += 1 } }
}

final class SettingsWindowResizabilityInstallerTests: XCTestCase {
    @MainActor
    func testStableUpdatesDoNotRewriteWindowChrome() {
        let window = CountingSettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = SettingsWindowResizabilityInstaller.InstallingView(
            minimumContentSize: NSSize(width: 720, height: 480))
        window.writes = 0
        for _ in 0..<10 {
            NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        }
        XCTAssertEqual(window.writes, 0)
    }

    @MainActor
    func testInstallerRestoresSettingsWindowControlsAndSizeLimits() async {
        let lockedSize = NSSize(width: 860, height: 620)
        let minimumSize = NSSize(width: 720, height: 480)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: lockedSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentMinSize = lockedSize
        window.contentMaxSize = lockedSize

        let installer = SettingsWindowResizabilityInstaller.InstallingView(
            minimumContentSize: minimumSize
        )
        window.contentView = installer
        await Task.yield()

        XCTAssertTrue(window.styleMask.contains([.resizable, .miniaturizable]))
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isEnabled, true)
        XCTAssertEqual(window.standardWindowButton(.miniaturizeButton)?.isEnabled, true)
        XCTAssertEqual(window.contentMinSize, minimumSize)
        XCTAssertGreaterThan(window.contentMaxSize.width, lockedSize.width)
        XCTAssertGreaterThan(window.contentMaxSize.height, lockedSize.height)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, true)

        // SwiftUI's Settings host can restore the intrinsic fixed size after
        // attachment. The window update notification must repair that late
        // reset without requiring the representable to be recreated.
        window.styleMask.subtract([.resizable, .miniaturizable])
        window.contentMinSize = lockedSize
        window.contentMaxSize = lockedSize
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        NotificationCenter.default.post(
            name: NSWindow.didUpdateNotification,
            object: window
        )

        XCTAssertTrue(window.styleMask.contains([.resizable, .miniaturizable]))
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isEnabled, true)
        XCTAssertEqual(window.standardWindowButton(.miniaturizeButton)?.isEnabled, true)
        XCTAssertEqual(window.contentMinSize, minimumSize)
        XCTAssertGreaterThan(window.contentMaxSize.width, lockedSize.width)
        XCTAssertGreaterThan(window.contentMaxSize.height, lockedSize.height)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, true)
    }
}
