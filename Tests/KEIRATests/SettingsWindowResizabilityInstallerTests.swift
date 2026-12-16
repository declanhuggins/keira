import AppKit
import XCTest
@testable import KEIRA

final class SettingsWindowResizabilityInstallerTests: XCTestCase {
    @MainActor
    func testInstallerRestoresResizableSettingsWindowContract() async {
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

        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.contentMinSize, minimumSize)
        XCTAssertGreaterThan(window.contentMaxSize.width, lockedSize.width)
        XCTAssertGreaterThan(window.contentMaxSize.height, lockedSize.height)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, true)

        // SwiftUI's Settings host can restore the intrinsic fixed size after
        // attachment. The window update notification must repair that late
        // reset without requiring the representable to be recreated.
        window.styleMask.remove(.resizable)
        window.contentMinSize = lockedSize
        window.contentMaxSize = lockedSize
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        NotificationCenter.default.post(
            name: NSWindow.didUpdateNotification,
            object: window
        )

        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.contentMinSize, minimumSize)
        XCTAssertGreaterThan(window.contentMaxSize.width, lockedSize.width)
        XCTAssertGreaterThan(window.contentMaxSize.height, lockedSize.height)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, true)
    }
}
