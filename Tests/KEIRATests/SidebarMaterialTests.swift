import AppKit
import XCTest
@testable import KEIRA

final class SidebarMaterialTests: XCTestCase {
  @MainActor
  func testSidebarUsesFinderStyleBehindWindowMaterial() {
    let view = KEIRASidebarMaterial.makeEffectView()

    XCTAssertEqual(view.material, .sidebar)
    XCTAssertEqual(view.blendingMode, .behindWindow)
    XCTAssertEqual(view.state, .followsWindowActiveState)
    XCTAssertFalse(view.isEmphasized)
    XCTAssertFalse(view.isAccessibilityElement())
  }
}
