import AppKit
import XCTest
@testable import Keira

final class SidebarMaterialTests: XCTestCase {
  @MainActor
  func testFullScreenSidebarAndToolbarUseTheSameMaterialUntilExit() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let sidebar = KeiraSidebarMaterial.SidebarSurface()
    let toolbar = KeiraSidebarMaterial.SidebarSurface(toolbar: true)
    window.contentView = sidebar
    XCTAssertFalse(sidebar.neutral)
    NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
    XCTAssertTrue(toolbar.neutral)
    XCTAssertTrue(toolbar.clipsToBounds)
    XCTAssertEqual(sidebar.neutral, toolbar.neutral)
    NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
    XCTAssertFalse(sidebar.neutral)
  }

  @MainActor
  func testSidebarUsesFinderStyleBehindWindowMaterial() {
    let view = KeiraSidebarMaterial.makeEffectView()

    XCTAssertEqual(view.material, .sidebar)
    XCTAssertEqual(view.blendingMode, .behindWindow)
    XCTAssertEqual(view.state, .followsWindowActiveState)
    XCTAssertFalse(view.isEmphasized)
    XCTAssertFalse(view.isAccessibilityElement())
  }
}
