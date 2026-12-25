import AppKit
import SwiftUI
import XCTest
@testable import Keira

final class SidebarSplitViewTests: XCTestCase {
  @MainActor
  func testDividerResizesBothSidebarPanes() async throws {
    let host = NSHostingView(rootView: SidebarSplitView(navigation: Color.clear, filters: Color.clear))
    let size = NSSize(width: 260, height: 600)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.contentView = host
    window.setContentSize(size)
    window.layoutIfNeeded()

    func findSplit(in view: NSView) -> NSSplitView? {
      if let split = view as? NSSplitView { return split }
      for child in view.subviews {
        if let split = findSplit(in: child) { return split }
      }
      return nil
    }

    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    window.layoutIfNeeded()
    let split = try XCTUnwrap(findSplit(in: host))
    XCTAssertFalse(split.isVertical)
    let top = try XCTUnwrap(split.arrangedSubviews.first)
    let bottom = try XCTUnwrap(split.arrangedSubviews.last)
    XCTAssertEqual(top.frame.height, 370, accuracy: 1)
    for height: CGFloat in [420, 160] {
      split.setPosition(height, ofDividerAt: 0)
      window.layoutIfNeeded()
      XCTAssertEqual(top.frame.height, height, accuracy: 1)
      XCTAssertEqual(bottom.frame.height, split.bounds.height - height - split.dividerThickness, accuracy: 1)
    }
  }
}
