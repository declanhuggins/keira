import AppKit
import XCTest
@testable import KEIRA

final class ScrollContentInsetInstallerTests: XCTestCase {
    @MainActor
    func testResizeReassertsInsetWhenAppKitMutatesTheSameScrollView() async {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 520),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 520))
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.contentInsets = NSEdgeInsets(top: 24, left: 1, bottom: 2, right: 3)

        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 900))
        let installer = KEIRAScrollContentInsetInstaller.InstallingView(topInset: 8)
        installer.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        documentView.addSubview(installer)
        scrollView.documentView = documentView
        window.contentView = scrollView

        window.contentView?.layoutSubtreeIfNeeded()
        await Task.yield()

        XCTAssertFalse(scrollView.automaticallyAdjustsContentInsets)
        XCTAssertEqual(scrollView.contentInsets.top, 8)
        XCTAssertEqual(scrollView.contentInsets.left, 1)
        XCTAssertEqual(scrollView.contentInsets.bottom, 2)
        XCTAssertEqual(scrollView.contentInsets.right, 3)

        // Reproduce the reset observed during full-library resize without
        // changing the SwiftUI topInset input.
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.contentInsets = NSEdgeInsets(top: 31, left: 1, bottom: 2, right: 3)
        NotificationCenter.default.post(
            name: NSWindow.didResizeNotification,
            object: window
        )

        XCTAssertFalse(scrollView.automaticallyAdjustsContentInsets)
        XCTAssertEqual(scrollView.contentInsets.top, 8)

        installer.tearDown()
        XCTAssertTrue(scrollView.automaticallyAdjustsContentInsets)
        XCTAssertEqual(scrollView.contentInsets.top, 24)
    }
}
