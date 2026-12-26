import XCTest

@testable import Keira

final class LibraryShellMetricsTests: XCTestCase {
  func testSearchFadesTitleBeforeSortReachesItInBothDirections() {
    let layout = LibraryShellMetrics.nativeToolbarLayout(
      windowWidth: 732, sidebarWidth: 210, content: .library
    )
    XCTAssertTrue(layout.showsActions)
    let start = LibraryShellMetrics.unifiedToolbarControlDiameter
    let end = LibraryShellMetrics.modernTitlebarExpandedSearchWidth
    let half = start + layout.titleClearance / 2
    let widths = [start, half, start + layout.titleClearance, end, half, start]
    XCTAssertEqual(widths.map { layout.titleOpacity(searchWidth: $0) }, [1, 0.5, 0, 0, 0.5, 1])
  }

  func testLibraryToolbarFitsThreeActionsWithExpandedSearch() {
    let metrics = LibraryShellMetrics.self
    let required = metrics.minimumSidebarWidth + metrics.unifiedToolbarTrailingInset + 48
      + 3 * metrics.unifiedToolbarControlSpacing + 3 * metrics.unifiedToolbarControlDiameter
      + metrics.modernTitlebarExpandedSearchWidth
    for content in [LibraryShellMetrics.ModernTitlebarContent.library, .discover] {
      let width = required + (content == .discover ? 88 : 0)
      XCTAssertTrue(metrics.nativeToolbarLayout(
        windowWidth: width, sidebarWidth: metrics.minimumSidebarWidth, content: content
      ).showsActions)
      XCTAssertFalse(metrics.nativeToolbarLayout(
        windowWidth: width - 1, sidebarWidth: metrics.minimumSidebarWidth, content: content
      ).showsActions)
    }
  }

  func testSearchKeepsTheSameActionsAcrossToolbarBreakpoints() {
    for content in [LibraryShellMetrics.ModernTitlebarContent.library, .discover] {
      for width in 400...1100 {
        let layout = LibraryShellMetrics.nativeToolbarLayout(
          windowWidth: CGFloat(width), sidebarWidth: 210, content: content
        )
        let collapsed = layout.titleOpacity(searchWidth: LibraryShellMetrics.unifiedToolbarControlDiameter)
        let expanded = layout.titleOpacity(searchWidth: LibraryShellMetrics.modernTitlebarExpandedSearchWidth)
        XCTAssertLessThanOrEqual(expanded, collapsed)
        if width == 610 { XCTAssertFalse(layout.showsActions) }
        if width == 1100 { XCTAssertEqual(expanded, 1) }
      }
    }
  }

  func testSortAndRestingSearchRespectTitleAndActionFrames() {
    for width in stride(from: CGFloat(140), through: 1400, by: 4) {
      for expanded in [false, true] {
        let layout = LibraryShellMetrics.modernTitlebarLayout(
          availableWidth: width, isSearchExpanded: expanded)
        let frames = [layout.titleFrame, layout.sortFrame,
                      layout.actionGroupFrame, layout.searchFrame].compactMap { $0 }
        for (left, right) in zip(frames, frames.dropFirst()) {
          XCTAssertLessThanOrEqual(left.maxX + 8, right.minX)
        }
        if width >= 900 { XCTAssertEqual(layout.sortFrame?.width, 48) }
      }
    }
  }

  func testCompactAccessoryKeepsNavigationCenteredAcrossInspectorWidths() {
    for width: CGFloat in [304, 340, 440] {
      let accessory = LibraryShellMetrics.compactAccessoryWidth(for: width)
      XCTAssertEqual(LibraryShellMetrics.compactTitlebarNavigationCenterX(accessoryWidth: accessory)
        + LibraryShellMetrics.trafficLightReservedWidth, width / 2)
      XCTAssertEqual(accessory - LibraryShellMetrics.compactTitlebarTrailingControlCenterX(
        accessoryWidth: accessory), 26)
    }
  }

  func testCompactTitlebarControlsUseWindowRelativePositions() {
    let accessoryWidth =
      LibraryShellMetrics.minimumModernCompactContentWidth
      - LibraryShellMetrics.trafficLightReservedWidth

    XCTAssertEqual(
      LibraryShellMetrics.compactTitlebarNavigationCenterX(
        accessoryWidth: accessoryWidth
      ),
      70
    )
    XCTAssertEqual(
      LibraryShellMetrics.compactTitlebarTrailingControlCenterX(
        accessoryWidth: accessoryWidth
      ),
      196
    )
  }

  func testSettingsSidebarIgnoresPartialWidthDuringNativeTransition() {
    XCTAssertEqual(
      LibraryShellMetrics.settingsSidebarWidth(
        storedWidth: 300,
        measuredWidth: 150,
        isTransitioning: true
      ),
      300
    )
    XCTAssertEqual(
      LibraryShellMetrics.settingsSidebarWidth(
        storedWidth: 300,
        measuredWidth: 280,
        isTransitioning: false
      ),
      280
    )
  }

  func testStoredSidebarWidthClampsToUsableBounds() {
    XCTAssertEqual(
      LibraryShellMetrics.sidebarWidth(10),
      LibraryShellMetrics.minimumSidebarWidth
    )
    XCTAssertEqual(
      LibraryShellMetrics.sidebarWidth(10_000),
      LibraryShellMetrics.maximumSidebarWidth
    )
  }

  func testModernInspectorAndCompactBrowserShareTheSameWidthFloor() {
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernInspectorWidth,
      LibraryShellMetrics.minimumModernCompactContentWidth
    )
  }

  func testResolvedModernInspectorWidthUsesFrozenThenMeasuredThenStoredWidth() {
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 390,
        measuredWidth: 340,
        frozenWidth: 370
      ),
      370
    )
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 390,
        measuredWidth: 340,
        frozenWidth: nil
      ),
      340
    )
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 390,
        measuredWidth: nil,
        frozenWidth: nil
      ),
      390
    )
  }

  func testResolvedModernInspectorWidthClampsEverySourceToModernBounds() {
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 10,
        measuredWidth: nil,
        frozenWidth: nil
      ),
      LibraryShellMetrics.minimumModernInspectorWidth
    )
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 340,
        measuredWidth: 10_000,
        frozenWidth: nil
      ),
      LibraryShellMetrics.maximumInspectorWidth
    )
    XCTAssertEqual(
      LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: 340,
        measuredWidth: 360,
        frozenWidth: 10
      ),
      LibraryShellMetrics.minimumModernInspectorWidth
    )
  }

  func testModernWindowFloorIncludesVisiblePaneMinimumsAndDividers() {
    let library = LibraryShellMetrics.minimumLibraryContentWidth
    let sidebar = LibraryShellMetrics.minimumSidebarWidth
    let inspector = LibraryShellMetrics.minimumModernInspectorWidth

    XCTAssertEqual(
      LibraryShellMetrics.minimumModernExpandedContentWidth(
        isSidebarPresented: false,
        isInspectorPresented: false
      ),
      library
    )
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernExpandedContentWidth(
        isSidebarPresented: true,
        isInspectorPresented: false
      ),
      library + sidebar + LibraryShellMetrics.nativeSplitDividerWidth
    )
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernExpandedContentWidth(
        isSidebarPresented: false,
        isInspectorPresented: true
      ),
      library + inspector + LibraryShellMetrics.nativeSplitDividerWidth
    )
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernExpandedContentWidth(
        isSidebarPresented: true,
        isInspectorPresented: true
      ),
      library + sidebar + inspector
        + (2 * LibraryShellMetrics.nativeSplitDividerWidth)
    )
  }

  func testCompactModeCapsAtTheInspectorMaximumWidth() {
    XCTAssertEqual(LibraryShellMetrics.minimumModernCompactContentWidth, 304)
    XCTAssertEqual(
      LibraryShellMetrics.maximumContentWidth(isCompact: true),
      LibraryShellMetrics.maximumInspectorWidth
    )
    XCTAssertNil(LibraryShellMetrics.maximumContentWidth(isCompact: false))
  }

  func testModernCompactMinimumHeightFitsPreviewBelowNativeToolbar() {
    let widths: [CGFloat] = [
      LibraryShellMetrics.minimumModernInspectorWidth,
      320,
      LibraryShellMetrics.maximumCompactContentWidth,
    ]

    for width in widths {
      let previewDimension =
        width
        - (2 * LibraryShellMetrics.modernInspectorHorizontalContentInset)
      let contentHeight = LibraryShellMetrics.minimumModernCompactContentHeight(
        for: width
      )
      let availablePreviewHeight =
        contentHeight
        - LibraryShellMetrics.modernInspectorTopContentInset
        - LibraryShellMetrics.compactPreviewFooterSpacing
        - LibraryShellMetrics.libraryStatusBarHeight

      XCTAssertEqual(availablePreviewHeight, previewDimension)

      let windowHeight = LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: width
      )
      XCTAssertEqual(
        windowHeight - LibraryShellMetrics.unifiedToolbarHeight,
        contentHeight
      )
      XCTAssertEqual(
        windowHeight,
        LibraryShellMetrics.modernCompactInspectorContentTopInset
          + previewDimension
          + LibraryShellMetrics.compactPreviewFooterSpacing
          + LibraryShellMetrics.libraryStatusBarHeight
      )
    }

    XCTAssertEqual(
      LibraryShellMetrics.modernCompactInspectorContentTopInset,
      LibraryShellMetrics.unifiedToolbarHeight
        + LibraryShellMetrics.modernInspectorTopContentInset
    )
    XCTAssertEqual(
      LibraryShellMetrics.modernInspectorScrollerTopInset,
      LibraryShellMetrics.unifiedToolbarHeight
    )

    XCTAssertEqual(
      LibraryShellMetrics.minimumModernCompactContentHeight(
        for: LibraryShellMetrics.maximumCompactContentWidth
      )
        - LibraryShellMetrics.minimumModernCompactContentHeight(
          for: LibraryShellMetrics.minimumModernInspectorWidth
        ),
      LibraryShellMetrics.maximumCompactContentWidth
        - LibraryShellMetrics.minimumModernInspectorWidth
    )

    XCTAssertEqual(
      LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: LibraryShellMetrics.minimumModernCompactContentWidth
      ),
      376
    )
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: LibraryShellMetrics.maximumCompactContentWidth
      ),
      512
    )
  }

  func testModernExpandedWindowMinimumPreservesViewportBelowNativeToolbar() {
    XCTAssertEqual(
      LibraryShellMetrics.minimumModernExpandedWindowHeight
        - LibraryShellMetrics.unifiedToolbarHeight,
      LibraryShellMetrics.minimumExpandedContentHeight
    )
  }

  func testModernInspectorUsesUniformContentPaddingInFullAndCompactModes() {
    XCTAssertEqual(
      LibraryShellMetrics.modernCompactInspectorContentTopInset,
      LibraryShellMetrics.unifiedToolbarHeight
        + LibraryShellMetrics.modernInspectorTopContentInset
    )
    XCTAssertEqual(
      LibraryShellMetrics.modernInspectorTopContentInset,
      LibraryShellMetrics.modernInspectorHorizontalContentInset
    )
    XCTAssertEqual(
      LibraryShellMetrics.modernInspectorTopContentInset,
      LibraryGridMetrics.horizontalInset
    )
  }

  func testWindowModeTransitionUsesResponsiveDuration() {
    XCTAssertLessThanOrEqual(
      LibraryShellMetrics.windowModeTransitionDuration,
      0.20
    )
  }

  func testWindowResizePreservesRightEdgeInBothDirections() {
    let visibleFrame = CGRect(x: 0, y: 0, width: 1_800, height: 1_200)
    let expanded = CGRect(x: 554, y: 120, width: 943, height: 760)

    let compact = LibraryShellMetrics.rightAnchoredFrame(
      currentFrame: expanded,
      targetSize: CGSize(width: 304, height: 760),
      visibleFrame: visibleFrame
    )
    XCTAssertEqual(compact.maxX, expanded.maxX)
    XCTAssertEqual(compact.origin.x, 1_193)
    XCTAssertEqual(compact.width, 304)

    let restored = LibraryShellMetrics.rightAnchoredFrame(
      currentFrame: compact,
      targetSize: expanded.size,
      visibleFrame: visibleFrame
    )
    XCTAssertEqual(restored.maxX, compact.maxX)
    XCTAssertEqual(restored, expanded)
  }

  func testPaneGrowthUsesTheRevealedPaneEdge() {
    let visibleFrame = CGRect(x: 0, y: 0, width: 1_800, height: 1_200)
    let libraryOnly = CGRect(x: 700, y: 220, width: 216, height: 620)
    let sidebarTargetWidth = LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: true,
      isInspectorPresented: false
    )
    let inspectorTargetWidth = LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: false,
      isInspectorPresented: true
    )

    let sidebarFrame = LibraryShellMetrics.paneGrowthFrame(
      currentFrame: libraryOnly,
      targetSize: CGSize(width: sidebarTargetWidth, height: 620),
      visibleFrame: visibleFrame,
      growthEdge: .leading
    )
    XCTAssertEqual(sidebarFrame.maxX, libraryOnly.maxX)
    XCTAssertEqual(sidebarFrame.minX, libraryOnly.maxX - sidebarTargetWidth)

    let inspectorFrame = LibraryShellMetrics.paneGrowthFrame(
      currentFrame: libraryOnly,
      targetSize: CGSize(width: inspectorTargetWidth, height: 620),
      visibleFrame: visibleFrame,
      growthEdge: .trailing
    )
    XCTAssertEqual(inspectorFrame.minX, libraryOnly.minX)
    XCTAssertEqual(inspectorFrame.maxX, libraryOnly.minX + inspectorTargetWidth)
  }

  func testHiddenSidebarLeadingButtonsUseTheStandardToolbarPitch() {
    let firstCenter = LibraryShellMetrics.unifiedToolbarControlDiameter / 2
    let secondCenter =
      firstCenter
      + LibraryShellMetrics.unifiedToolbarControlDiameter
      + LibraryShellMetrics.unifiedToolbarControlSpacing
    XCTAssertEqual(secondCenter - firstCenter, 44)
  }

  func testDiscoverTitlebarStartsAtTheContentInsetAndUsesFourActionPitches() throws {
    let layout = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 900,
      isSearchExpanded: false,
      content: .discover
    )

    XCTAssertNil(layout.leadingFrame)
    XCTAssertEqual(
      try XCTUnwrap(layout.titleFrame).minX,
      LibraryShellMetrics.modernTitlebarContentInset,
      accuracy: 0.5
    )
    XCTAssertEqual(
      try XCTUnwrap(layout.titleFrame).width,
      LibraryShellMetrics.modernDiscoverTitlebarLeadingTitleWidth,
      accuracy: 0.5
    )
    XCTAssertGreaterThan(
      LibraryShellMetrics.modernDiscoverTitlebarLeadingTitleWidth,
      LibraryShellMetrics.modernTitlebarLeadingTitleWidth
    )
    XCTAssertEqual(
      layout.actionGroupFrame.width,
      (4 * LibraryShellMetrics.unifiedToolbarControlDiameter)
        + (3 * LibraryShellMetrics.unifiedToolbarControlSpacing),
      accuracy: 0.5
    )
    XCTAssertEqual(
      layout.actionGroupFrame.maxX
        + LibraryShellMetrics.unifiedToolbarControlSpacing,
      try XCTUnwrap(layout.searchFrame).minX,
      accuracy: 0.5
    )
  }

  func testDiscoverKeepsLibraryToolbarPositionsAtEveryCollapseThreshold() {
    for width in stride(from: CGFloat(96), through: 900, by: 1) {
      for expanded in [true, false] {
        let library = LibraryShellMetrics.modernTitlebarLayout(
          availableWidth: width, isSearchExpanded: expanded, content: .library)
        let discover = LibraryShellMetrics.modernTitlebarLayout(
          availableWidth: width, isSearchExpanded: expanded, content: .discover)
        XCTAssertEqual(discover.actions, library.actions)
        XCTAssertEqual(discover.actionGroupFrame, library.actionGroupFrame)
        XCTAssertEqual(discover.searchFrame, library.searchFrame)
      }
    }
  }

  func testDiscoverTitlebarRemainsContainedAcrossWidths() {
    for width in [CGFloat(96), 140, 220, 300, 420, 700, 900] {
      for isExpanded in [false, true] {
        let layout = LibraryShellMetrics.modernTitlebarLayout(
          availableWidth: width,
          isSearchExpanded: isExpanded,
          content: .discover
        )
        assertModernTitlebarLayoutIsContainedAndNonOverlapping(
          layout,
          availableWidth: width,
          context: "discover width=\(width), expanded=\(isExpanded)"
        )
      }
    }
  }

  func testModernTitlebarLayoutIsContainedAndNonOverlappingAcrossWidths() {
    let widths: [CGFloat] = [
      96, 120, 184, 300, 420, 480, 550, 650, 700, 900, 1_200,
    ]

    for width in widths {
      for isExpanded in [false, true] {
        let layout = LibraryShellMetrics.modernTitlebarLayout(
          availableWidth: width,
          isSearchExpanded: isExpanded
        )
        assertModernTitlebarLayoutIsContainedAndNonOverlapping(
          layout,
          availableWidth: width,
          context: "width=\(width), expanded=\(isExpanded)"
        )
      }
    }
  }

  func testCollapsedTitlebarUsesTheRequestedProgressiveOverflowOrder() {
    let expectedTiers:
      [(
        width: CGFloat,
        actions: LibraryShellMetrics.ModernTitlebarTrailingActionSet,
        leading: LibraryShellMetrics.ModernTitlebarLeadingActionSet,
        sidebar: Bool,
        search: Bool,
        title: Bool
      )] = [
        (520, .all, .none, true, true, true),
        (480, .all, .none, true, true, true),
        (440, .all, .none, true, true, true),
        (400, .all, .none, true, true, true),
        (350, .firstTwoAndOverflow, .none, true, true, true),
        (300, .firstAndOverflow, .none, true, true, true),
        (260, .overflow, .none, true, true, true),
        (220, .overflow, .none, false, true, true),
        (180, .overflow, .none, false, false, true),
        (140, .overflow, .none, false, false, false),
      ]

    for tier in expectedTiers {
      let layout = LibraryShellMetrics.modernTitlebarLayout(
        availableWidth: tier.width,
        isSearchExpanded: false
      )

      XCTAssertEqual(layout.actions, tier.actions, "width=\(tier.width)")
      XCTAssertEqual(layout.leadingActions, tier.leading, "width=\(tier.width)")
      XCTAssertEqual(
        layout.showsStandaloneSidebarButton,
        tier.sidebar,
        "width=\(tier.width)"
      )
      XCTAssertEqual(layout.searchFrame != nil, tier.search, "width=\(tier.width)")
      XCTAssertEqual(layout.showsTitle, tier.title, "width=\(tier.width)")
      XCTAssertEqual(
        layout.trailingEdge,
        tier.width - LibraryShellMetrics.modernTitlebarContentInset,
        accuracy: 0.5,
        "width=\(tier.width)"
      )
    }
  }

  func testSettingsAndSingleClickApplyEnterOverflowInSeparateTiers() {
    let settingsOverflow = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 350,
      isSearchExpanded: false
    )
    let singleClickOverflow = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 300,
      isSearchExpanded: false
    )

    XCTAssertEqual(settingsOverflow.actions.visibleActionCount, 2)
    XCTAssertEqual(singleClickOverflow.actions.visibleActionCount, 1)
  }

  func testExpandedSearchKeepsTrailingAnchorAndMovesActionsTogether() throws {
    let collapsed = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 900,
      isSearchExpanded: false
    )
    let expanded = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 900,
      isSearchExpanded: true
    )

    XCTAssertEqual(collapsed.actions, .all)
    XCTAssertEqual(expanded.actions, .all)
    XCTAssertEqual(expanded.actionGroupFrame.width, collapsed.actionGroupFrame.width)
    let collapsedSearchFrame = try XCTUnwrap(collapsed.searchFrame)
    let expandedSearchFrame = try XCTUnwrap(expanded.searchFrame)
    XCTAssertEqual(expandedSearchFrame.maxX, collapsedSearchFrame.maxX)
    XCTAssertEqual(
      expandedSearchFrame.width,
      LibraryShellMetrics.modernTitlebarExpandedSearchWidth
    )
    XCTAssertLessThan(expandedSearchFrame.minX, collapsedSearchFrame.minX)
  }

  func testExpandedSearchCollapsesRightmostActionsOnlyAsSpaceRequires() throws {
    let expectedTiers: [(CGFloat, LibraryShellMetrics.ModernTitlebarTrailingActionSet)] = [
      (900, .all),
      (550, .all),
      (500, .all),
      (450, .all),
      (410, .firstTwoAndOverflow),
      (360, .firstAndOverflow),
      (300, .overflow),
    ]

    for (width, expectedActions) in expectedTiers {
      let layout = LibraryShellMetrics.modernTitlebarLayout(
        availableWidth: width,
        isSearchExpanded: true
      )

      XCTAssertEqual(layout.actions, expectedActions, "width=\(width)")
      XCTAssertEqual(
        try XCTUnwrap(layout.searchFrame).width,
        LibraryShellMetrics.modernTitlebarExpandedSearchWidth,
        "width=\(width)"
      )
    }

    let narrowOverflow = LibraryShellMetrics.modernTitlebarLayout(
      availableWidth: 184,
      isSearchExpanded: true
    )
    XCTAssertEqual(narrowOverflow.actions, .overflow)
    XCTAssertEqual(narrowOverflow.leadingActions, .none)
    XCTAssertGreaterThanOrEqual(
      try XCTUnwrap(narrowOverflow.searchFrame).width,
      LibraryShellMetrics.modernTitlebarMinimumExpandedSearchWidth
    )
    XCTAssertLessThan(
      try XCTUnwrap(narrowOverflow.searchFrame).width,
      LibraryShellMetrics.modernTitlebarExpandedSearchWidth
    )
    XCTAssertEqual(
      narrowOverflow.trailingEdge,
      184 - LibraryShellMetrics.modernTitlebarContentInset
    )
  }

  private func assertModernTitlebarLayoutIsContainedAndNonOverlapping(
    _ layout: LibraryShellMetrics.ModernTitlebarLayout,
    availableWidth: CGFloat,
    context: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let spacing = LibraryShellMetrics.unifiedToolbarControlSpacing
    let frames = [
      layout.leadingFrame,
      layout.titleFrame,
      layout.actionGroupFrame,
      layout.searchFrame,
    ].compactMap { $0 }

    for frame in frames {
      XCTAssertGreaterThanOrEqual(
        frame.minX,
        0,
        context,
        file: file,
        line: line
      )
      XCTAssertLessThanOrEqual(
        frame.maxX,
        availableWidth,
        context,
        file: file,
        line: line
      )
    }

    for (lhs, rhs) in zip(frames, frames.dropFirst()) {
      XCTAssertLessThanOrEqual(
        lhs.maxX + spacing,
        rhs.minX,
        context,
        file: file,
        line: line
      )
    }

    if let titleFrame = layout.titleFrame {
      let expectedMinX =
        layout.leadingFrame.map { $0.maxX + spacing }
        ?? LibraryShellMetrics.modernTitlebarContentInset
      XCTAssertEqual(
        titleFrame.minX,
        expectedMinX,
        accuracy: 0.5,
        context,
        file: file,
        line: line
      )
    }
    XCTAssertEqual(
      layout.trailingEdge,
      availableWidth - LibraryShellMetrics.modernTitlebarContentInset,
      accuracy: 0.5,
      context,
      file: file,
      line: line
    )
  }
}
