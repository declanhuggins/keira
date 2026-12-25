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
    func testSettingsSidebarStaysFixedAcrossDividerMovesAndWindowResizes() {
        let split = NSSplitViewController()
        let sidebar = NSViewController()
        sidebar.view = NSView()
        let detail = NSViewController()
        detail.view = NSView()
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        split.addSplitViewItem(item)
        split.addSplitViewItem(NSSplitViewItem(viewController: detail))
        let window = NSWindow(contentViewController: split)
        defer { window.orderOut(nil) }

        window.setContentSize(NSSize(width: 860, height: 620))
        XCTAssertTrue(item.canCollapse)
        let installer = SettingsSidebarBehavior.Installer(frame: .zero)
        sidebar.view.addSubview(installer)
        XCTAssertFalse(item.canCollapse)
        // NavigationSplitView reapplies its defaults after attachment.
        item.canCollapse = true
        item.minimumThickness = 120
        item.maximumThickness = 420
        XCTAssertFalse(item.canCollapse)
        XCTAssertFalse(item.canCollapseFromWindowResize)
        XCTAssertFalse(item.isCollapsed)
        XCTAssertEqual(item.minimumThickness, SettingsSidebarBehavior.width)
        XCTAssertEqual(item.maximumThickness, SettingsSidebarBehavior.width)

        for width: CGFloat in [860, 720, 1050] {
            window.setContentSize(NSSize(width: width, height: 620))
            for position: CGFloat in [406, 0, 160] {
                split.splitView.setPosition(position, ofDividerAt: 0)
                split.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(sidebar.view.frame.width, SettingsSidebarBehavior.width, accuracy: 0.5)
            }
        }

        installer.removeFromSuperview()
        item.canCollapse = true
        item.maximumThickness = 400
        XCTAssertTrue(item.canCollapse)
        XCTAssertEqual(item.maximumThickness, 400)
    }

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
