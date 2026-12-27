import AppKit
import XCTest

@testable import Keira

final class LibraryWindowChromeReporterTests: XCTestCase {
  // The reporter enqueues its repair on the main dispatch queue. Yielding a
  // Swift task alone can resume before that queued work has run.
  @MainActor
  private func flushChromeUpdates() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  @MainActor
  func testChromeUpdatesPreserveNativeWindowButtonsAndBehavior() async throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.fullScreenPrimary]
    window.contentMinSize = NSSize(width: 400, height: 300)
    let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    let buttons = try types.map { try XCTUnwrap(window.standardWindowButton($0)) }
    let actions = buttons.map(\.action)
    let targets = buttons.map(\.target)
    let parents = buttons.map(\.superview)
    let delegate = CloseDelegate()
    window.delegate = delegate
    window.contentView = LibraryWindowChromeReporter.ReportingView(frame: .zero)
    await flushChromeUpdates()

    // SwiftUI may rebuild chrome during compact/full and Settings updates.
    for _ in 0..<3 {
      NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
      await flushChromeUpdates()
      for (index, type) in types.enumerated() {
        let button = try XCTUnwrap(window.standardWindowButton(type))
        XCTAssertTrue(button === buttons[index])
        XCTAssertTrue(button.superview === parents[index])
        XCTAssertTrue(button.target === targets[index])
        XCTAssertEqual(button.action, actions[index])
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isHidden)
      }
    }
    XCTAssertTrue(window.styleMask.contains([.closable, .miniaturizable, .resizable]))
    XCTAssertEqual(window.collectionBehavior, [.fullScreenPrimary])
    XCTAssertEqual(window.contentMinSize, NSSize(width: 400, height: 300))
    buttons[0].performClick(nil)
    XCTAssertTrue(delegate.didRequestClose)
    XCTAssertFalse(KeiraAppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
  }

  @MainActor
  private final class CloseDelegate: NSObject, NSWindowDelegate {
    var didRequestClose = false
    func windowShouldClose(_ sender: NSWindow) -> Bool {
      didRequestClose = true
      return false
    }
  }

  @MainActor
  func testReporterRepairsLateSettingsTitlebarReset() async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowChromeReporter.ReportingView(frame: .zero)
    window.contentView = reporter
    await flushChromeUpdates()

    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertTrue(window.titlebarAppearsTransparent)
    XCTAssertEqual(window.toolbarStyle, .unified)

    // SwiftUI's Settings host can rebuild its titlebar after attachment.
    // The next window update must restore the unified full-height chrome
    // so custom controls stay vertically aligned with the traffic lights.
    window.styleMask.remove(.fullSizeContentView)
    window.titlebarAppearsTransparent = false
    window.toolbarStyle = .preference
    NotificationCenter.default.post(
      name: NSWindow.didUpdateNotification,
      object: window
    )
    await flushChromeUpdates()

    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertTrue(window.titlebarAppearsTransparent)
    XCTAssertEqual(window.toolbarStyle, .unified)
  }
}
