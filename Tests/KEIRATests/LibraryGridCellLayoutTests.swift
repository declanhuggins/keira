import AppKit
import SwiftUI
import XCTest

@testable import KEIRA

final class LibraryGridCellLayoutTests: XCTestCase {
  @MainActor
  func testEmptyStateStacksActionsAtMinimumLibraryWidth() {
    let buttons = LibraryEmptyStateButtons(actions: [
      LibraryEmptyStateAction(title: "Clear Filters", systemImage: "xmark") {},
      LibraryEmptyStateAction(title: "Show Hidden", systemImage: "eye.slash") {},
    ])
    func measuredHeight(_ width: CGFloat) -> CGFloat {
      let host = NSHostingView(rootView: buttons.frame(width: width))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }
    let wide = measuredHeight(LibraryEmptyStateLayout.maximumContentWidth)
    let narrow = measuredHeight(LibraryEmptyStateLayout.contentWidth(
      for: LibraryGridMetrics.minimumContainerWidth))
    XCTAssertGreaterThan(wide, 0)
    XCTAssertGreaterThan(narrow, wide * 1.5)
  }

  @MainActor
  func testLongIntrinsicContentCannotWidenOrElongateGridCell() {
    let longTitle = String(repeating: "A very long wallpaper title ", count: 20)
    let rootView = SquareWallpaperGridCell {
      Text(longTitle)
        .fixedSize()
    }
    .frame(width: 180)

    let hostingView = NSHostingView(rootView: rootView)
    hostingView.layoutSubtreeIfNeeded()

    XCTAssertEqual(hostingView.fittingSize.width, 180, accuracy: 0.5)
    XCTAssertEqual(hostingView.fittingSize.height, 180, accuracy: 0.5)
  }

  @MainActor
  func testLongCardTitleIsMeasuredInsideExplicitCardContentWidth() {
    let cardWidth: CGFloat = 180
    let contentWidth = WallpaperCardLayout.textContentWidth(for: cardWidth)
    let longTitle = String(repeating: "A very long wallpaper title ", count: 20)
    let rootView = WallpaperCardTextOverlay(
      title: longTitle,
      contentWidth: contentWidth
    )

    let hostingView = NSHostingView(rootView: rootView)
    hostingView.layoutSubtreeIfNeeded()

    XCTAssertEqual(hostingView.fittingSize.width, contentWidth, accuracy: 0.5)
    XCTAssertLessThanOrEqual(
      contentWidth
        + WallpaperCardLayout.textLeadingInset
        + WallpaperCardLayout.textTrailingInset,
      cardWidth
    )
  }

  func testLiquidGlassArtworkFillsOuterCard() {
    XCTAssertGreaterThan(WallpaperCardLayout.modernCornerRadius, 0)
    XCTAssertEqual(WallpaperCardLayout.modernFavoriteButtonDiameter, 26)
  }

  func testLiquidGlassCellInsetMatchesHoverExpansionBleed() {
    XCTAssertEqual(
      WallpaperCardLayout.modernCellInset * 2,
      WallpaperCardLayout.modernHoverExpansion
    )
  }

  @MainActor
  func testGridCellInsetReservesSpaceWithoutChangingOuterSquare() {
    let rootView = SquareWallpaperGridCell(
      contentInset: WallpaperCardLayout.modernCellInset
    ) {
      Color.clear
    }
    .frame(width: 180)

    let hostingView = NSHostingView(rootView: rootView)
    hostingView.layoutSubtreeIfNeeded()

    XCTAssertEqual(hostingView.fittingSize.width, 180, accuracy: 0.5)
    XCTAssertEqual(hostingView.fittingSize.height, 180, accuracy: 0.5)
  }

  func testLiquidGlassHoverScalesTheWholeCardIndependentOfSelection() {
    let cardLength: CGFloat = 180

    XCTAssertEqual(
      WallpaperCardLayout.displayScale(
        for: cardLength,
        isSelected: true,
        isHovered: false,
        reduceMotion: false
      ),
      1
    )
    XCTAssertEqual(
      WallpaperCardLayout.displayScale(
        for: cardLength,
        isSelected: false,
        isHovered: true,
        reduceMotion: false
      ),
      (cardLength + WallpaperCardLayout.modernHoverExpansion) / cardLength
    )
    XCTAssertEqual(
      WallpaperCardLayout.displayScale(
        for: cardLength,
        isSelected: true,
        isHovered: true,
        reduceMotion: false
      ),
      (cardLength + WallpaperCardLayout.modernHoverExpansion) / cardLength
    )
    XCTAssertEqual(
      WallpaperCardLayout.displayScale(
        for: cardLength,
        isSelected: true,
        isHovered: true,
        reduceMotion: true
      ),
      1
    )
    XCTAssertEqual(
      WallpaperCardLayout.displayLength(
        for: cardLength,
        isSelected: false,
        isHovered: true,
        reduceMotion: false
      ),
      cardLength + WallpaperCardLayout.modernHoverExpansion
    )
  }

  func testLiquidGlassHoverKeepsArtworkScaleStableInsideTheBorder() {
    let artworkLength: CGFloat = 170

    XCTAssertEqual(
      WallpaperCardLayout.artworkDisplayScale(
        for: artworkLength,
        isHovered: false,
        reduceMotion: false
      ),
      1
    )
    XCTAssertEqual(
      WallpaperCardLayout.artworkDisplayScale(
        for: artworkLength,
        isHovered: true,
        reduceMotion: false
      ),
      1
    )
    XCTAssertEqual(
      WallpaperCardLayout.artworkDisplayScale(
        for: artworkLength,
        isHovered: true,
        reduceMotion: true
      ),
      1
    )

    let hoveredScale = WallpaperCardLayout.artworkDisplayScale(
      for: artworkLength,
      isHovered: true,
      reduceMotion: false
    )
    XCTAssertEqual(
      artworkLength * hoveredScale,
      artworkLength,
      accuracy: 0.0001
    )
  }

  func testLiquidGlassOutlineWidthIsStableAcrossInteractionStates() {
    XCTAssertEqual(
      WallpaperCardLayout.modernOutlineWidth,
      1
    )
    XCTAssertGreaterThan(
      WallpaperCardLayout.modernOutlineOpacity(isSelected: true, isHovered: false),
      WallpaperCardLayout.modernOutlineOpacity(isSelected: false, isHovered: true)
    )
    XCTAssertGreaterThan(
      WallpaperCardLayout.modernOutlineOpacity(isSelected: false, isHovered: true),
      WallpaperCardLayout.modernOutlineOpacity(isSelected: false, isHovered: false)
    )
  }

  func testCardPressCompressesAndDimsTheWholeSurface() {
    XCTAssertEqual(
      WallpaperCardInteractionVisuals.scale(
        isPressed: false,
        reduceMotion: false
      ),
      1
    )
    XCTAssertEqual(
      WallpaperCardInteractionVisuals.scale(
        isPressed: true,
        reduceMotion: false
      ),
      WallpaperCardInteractionVisuals.pressedScale
    )
    XCTAssertLessThan(
      WallpaperCardInteractionVisuals.brightness(isPressed: true),
      WallpaperCardInteractionVisuals.brightness(isPressed: false)
    )
  }

  func testReduceMotionDisablesCardPressCompression() {
    XCTAssertEqual(
      WallpaperCardInteractionVisuals.scale(
        isPressed: true,
        reduceMotion: true
      ),
      1
    )
  }
}
