import AppKit
import SwiftUI
import XCTest
@testable import KEIRA

final class InspectorActionLayoutTests: XCTestCase {
  @MainActor
  func testEmptyInspectorFillsThePaneAcrossSelections() throws {
    for prompt in [InspectorPrompt.wallpaper, .collection, .noMatches] {
      for width in [272, 304, 408] {
        let renderer = ImageRenderer(content: prompt)
        renderer.proposedSize = ProposedViewSize(width: CGFloat(width), height: 500)
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, 500)
      }
    }
  }

  @MainActor
  func testWorkshopCoverCannotExpandItsTile() {
    for aspect: CGFloat in [5, 0.2, 1] {
      let image = SquareWallpaperGridCell {
        Color.primary.aspectRatio(aspect, contentMode: .fill)
      }.clipped()
      let renderer = ImageRenderer(content: image)
      renderer.proposedSize = ProposedViewSize(width: 184, height: 184)
      XCTAssertEqual(renderer.cgImage?.width, 184)
      XCTAssertEqual(renderer.cgImage?.height, 184)
    }
  }

  @MainActor
  func testInspectorPreviewRemainsSquareAcrossPaneWidths() {
    for width: CGFloat in [272, 320, 408] {
      let preview = SquareWallpaperGridCell {
        Color.clear.aspectRatio(16 / 9, contentMode: .fill)
      }.frame(width: width)
      let host = NSHostingView(rootView: preview)
      host.layoutSubtreeIfNeeded()
      XCTAssertEqual(host.fittingSize.width, width, accuracy: 0.5)
      XCTAssertEqual(host.fittingSize.height, width, accuracy: 0.5)
    }
  }
}
