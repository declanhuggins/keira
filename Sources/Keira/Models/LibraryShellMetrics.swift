import CoreGraphics
import Foundation

/// Shared sizing policy for the library window and native split view.
enum LibraryShellMetrics {
  static let minimumSidebarWidth: CGFloat = 210
  static let maximumSidebarWidth: CGFloat = 360
  static let maximumInspectorWidth: CGFloat = 440
  /// Leaves room for traffic lights, the centered compact navigation group,
  /// and the always-visible standalone expansion action.
  static let minimumModernCompactContentWidth: CGFloat = 304
  /// The modern inspector and compact browser are the same visual viewport.
  /// Keeping their floors identical prevents a compact/full mode switch from
  /// changing the details column before the window animation even begins.
  static let minimumModernInspectorWidth = minimumModernCompactContentWidth
  static let maximumCompactContentWidth = maximumInspectorWidth

  /// macOS 27's unified Finder-style toolbar occupies one 52-point row.
  /// SwiftUI excludes it from the compact root proposal, while NSWindow's
  /// direct size constraint spans it.
  static let unifiedToolbarHeight: CGFloat = 52
  /// Finder-style standalone glass controls use a 36-point circular hit and
  /// material surface inside the unified toolbar row.
  static let unifiedToolbarControlDiameter: CGFloat = 36
  static let unifiedToolbarControlSpacing: CGFloat = 8
  static let unifiedToolbarTrailingInset: CGFloat = 8
  static let trafficLightReservedWidth: CGFloat = 82
  /// The leading accessory starts one control spacing beyond the traffic
  /// lights. The compact toolbar has no leading accessory.
  static let sidebarButtonLeadingEdge = trafficLightReservedWidth + unifiedToolbarControlSpacing
  /// Every full-library control except the fixed sidebar toggle lives in one
  /// titlebar area whose leading edge tracks the native split separator.
  static let modernTitlebarLeadingTitleWidth: CGFloat = 140
  /// Discover's formatted Workshop total needs a wider title block than the
  /// shorter local-library summary to remain readable without truncation.
  static let modernDiscoverTitlebarLeadingTitleWidth: CGFloat = 184
  static let modernTitlebarContentInset = unifiedToolbarTrailingInset
  static let modernTitlebarExpandedSearchWidth: CGFloat = 240
  static let modernTitlebarMinimumExpandedSearchWidth: CGFloat = 80
  static let minimumModernTitlebarContentWidth: CGFloat =
    (2 * unifiedToolbarControlDiameter)
    + (2 * modernTitlebarContentInset)
    + unifiedToolbarControlSpacing

  static let minimumCompactAccessoryWidth = minimumModernCompactContentWidth - trafficLightReservedWidth

  static func compactAccessoryWidth(for inspectorWidth: CGFloat) -> CGFloat {
    max(minimumCompactAccessoryWidth, inspectorWidth - trafficLightReservedWidth)
  }

  /// Compact titlebar controls live in the trailing AppKit accessory. Its
  /// local origin follows the traffic-light reservation, so subtracting half
  /// that reservation keeps navigation centered in the complete window.
  static func compactTitlebarNavigationCenterX(accessoryWidth: CGFloat) -> CGFloat {
    max(
      unifiedToolbarControlDiameter / 2,
      (accessoryWidth - trafficLightReservedWidth) / 2
    )
  }

  static func compactTitlebarTrailingControlCenterX(accessoryWidth: CGFloat) -> CGFloat {
    max(
      unifiedToolbarControlDiameter / 2,
      accessoryWidth - unifiedToolbarTrailingInset
        - (unifiedToolbarControlDiameter / 2)
    )
  }

  struct NativeToolbarLayout: Equatable {
    let content: ModernTitlebarContent
    let showsActions: Bool
    let showsHistory: Bool
    let showsSort: Bool
    // How far Search can expand before it needs the title's space.
    let titleClearance: CGFloat

    func titleOpacity(searchWidth: CGFloat) -> CGFloat {
      let travel = modernTitlebarExpandedSearchWidth - unifiedToolbarControlDiameter
      if titleClearance >= travel { return 1 }
      guard titleClearance > 0 else { return 0 }
      let consumed = max(0, searchWidth - unifiedToolbarControlDiameter)
      return max(0, 1 - consumed / titleClearance)
    }
  }

  /// A centered notice must clear the wider of the two toolbar ends.
  static func centeredNoticeWidth(windowWidth: CGFloat, titleEnd: CGFloat, showsActions: Bool) -> CGFloat {
    let actions = showsActions ? 3 * unifiedToolbarControlDiameter + unifiedToolbarControlSpacing : 52
    let trailing = unifiedToolbarTrailingInset + unifiedToolbarControlDiameter + actions
      + 48 + 2 * unifiedToolbarControlSpacing
    return max(0, windowWidth - 2 * (max(titleEnd, trailing) + unifiedToolbarControlSpacing))
  }

  // The native viewer still occupies a 36 pt slot when its title fades to 1 pt.
  // The flexible spacer, accessory gaps and trailing inset also have real minima.
  private static let toolbarMargins = 3 * unifiedToolbarControlSpacing + unifiedToolbarTrailingInset
    + ToolbarSearchMotion.pressInset
  private static let toolbarHistory = 2 * (unifiedToolbarControlDiameter + unifiedToolbarControlSpacing)
  private static let toolbarSort = 48 + unifiedToolbarControlSpacing
  private static let toolbarGroup = 3 * unifiedToolbarControlDiameter + unifiedToolbarControlSpacing
  private static let toolbarMenu: CGFloat = 52
  private static let toolbarEditor: CGFloat = 112

  private static func toolbarRoom(windowWidth: CGFloat, sidebarWidth: CGFloat) -> CGFloat {
    let toggle = sidebarButtonLeadingEdge + unifiedToolbarControlDiameter + unifiedToolbarTrailingInset
    return windowWidth - max(sidebarWidth, toggle) - toolbarMargins
  }

  static func nativeToolbarLayout(
    windowWidth: CGFloat, sidebarWidth: CGFloat, content: ModernTitlebarContent
  ) -> NativeToolbarLayout {
    let room = toolbarRoom(windowWidth: windowWidth, sidebarWidth: sidebarWidth)
    let history = content == .discover ? toolbarHistory : 0
    // Choose once for both search endpoints. Never swap part of a glass group
    // during the animation. At the smallest widths use the same View Actions menu.
    let showsActions = room >= history + toolbarSort + toolbarGroup
      + unifiedToolbarControlDiameter + modernTitlebarExpandedSearchWidth
    let showsSort = room >= history + toolbarSort + toolbarMenu + toolbarEditor
    let showsHistory = content == .discover && room >= history + toolbarMenu + toolbarEditor
    let clearance = room - history - toolbarSort - (showsActions ? toolbarGroup : toolbarMenu)
      - unifiedToolbarControlDiameter - content.titleWidth
    return NativeToolbarLayout(
      content: content, showsActions: showsActions, showsHistory: showsHistory, showsSort: showsSort,
      titleClearance: min(clearance, modernTitlebarExpandedSearchWidth - unifiedToolbarControlDiameter)
    )
  }

  /// Follow the live divider, including frames before SwiftUI publishes the new
  /// pane widths. Keep the editor continuous when a native slot moves into the menu.
  static func nativeToolbarSearchWidth(
    windowWidth: CGFloat, sidebarWidth: CGFloat, layout: NativeToolbarLayout
  ) -> CGFloat {
    let room = toolbarRoom(windowWidth: windowWidth, sidebarWidth: sidebarWidth)
    let history = layout.content == .discover ? toolbarHistory : 0
    let preferred = room - history - toolbarSort - toolbarMenu - unifiedToolbarControlDiameter
    let installed = room - (layout.showsHistory ? toolbarHistory : 0)
      - (layout.showsSort ? toolbarSort : 0) - (layout.showsActions ? toolbarGroup : toolbarMenu)
      - (layout.titleClearance > 0 ? unifiedToolbarControlDiameter : 0)
    return max(modernTitlebarMinimumExpandedSearchWidth,
               min(modernTitlebarExpandedSearchWidth, installed, max(toolbarEditor, preferred)))
  }

  enum ModernTitlebarLeadingActionSet: Equatable {
    case all
    case importOnly
    case none

    var controlCount: Int {
      switch self {
      case .all: 2
      case .importOnly: 1
      case .none: 0
      }
    }
  }

  enum ModernTitlebarTrailingActionSet: Equatable {
    case all
    case firstThreeAndOverflow
    case firstTwoAndOverflow
    case firstAndOverflow
    case overflow

    var controlCount: Int {
      switch self {
      case .all, .firstThreeAndOverflow:
        return 4
      case .firstTwoAndOverflow:
        return 3
      case .firstAndOverflow:
        return 2
      case .overflow:
        return 1
      }
    }

    var visibleActionCount: Int {
      switch self {
      case .all: 4
      case .firstThreeAndOverflow: 3
      case .firstTwoAndOverflow: 2
      case .firstAndOverflow: 1
      case .overflow: 0
      }
    }
  }

  enum ModernTitlebarContent: Equatable {
    case library
    case discover

    fileprivate var titleWidth: CGFloat {
      switch self {
      case .library: modernTitlebarLeadingTitleWidth
      case .discover: modernDiscoverTitlebarLeadingTitleWidth
      }
    }

    fileprivate var leadingActions: ModernTitlebarLeadingActionSet {
      .none
    }

    fileprivate var actionTiers: [ModernTitlebarTrailingActionSet] {
      // Both destinations reserve the same slots, including overflow.
      [.all, .firstTwoAndOverflow, .firstAndOverflow, .overflow]
    }

    fileprivate var expandedLeadingActionTiers: [ModernTitlebarLeadingActionSet] {
      [.none]
    }

    fileprivate var collapsedLeadingActionTiers: [ModernTitlebarLeadingActionSet] {
      []
    }

    fileprivate func controlCount(
      for actions: ModernTitlebarTrailingActionSet
    ) -> Int {
      return actions.controlCount
    }
  }

  struct ModernTitlebarLayout: Equatable {
    let leadingActions: ModernTitlebarLeadingActionSet
    let actions: ModernTitlebarTrailingActionSet
    let showsStandaloneSidebarButton: Bool
    let showsTitle: Bool
    let leadingFrame: CGRect?
    let titleFrame: CGRect?
    let searchFrame: CGRect?
    let actionGroupFrame: CGRect

    // Use only surplus titlebar space. Search retains its trailing anchor and
    // overflow thresholds regardless of whether the sort menu fits.
    var sortFrame: CGRect? {
      guard let titleFrame, actions == .all else { return nil }
      let gap = LibraryShellMetrics.unifiedToolbarControlSpacing
      let available = actionGroupFrame.minX - titleFrame.maxX - 2 * gap
      let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
      guard available >= diameter else { return nil }
      let width: CGFloat = available >= 48 ? 48 : diameter
      return CGRect(x: actionGroupFrame.minX - gap - width, y: 0, width: width, height: diameter)
    }

    var trailingEdge: CGFloat { searchFrame?.maxX ?? actionGroupFrame.maxX }
  }

  private enum ModernTitlebarTitlePolicy {
    case fixed
    case compressible
    case hidden
  }

  /// Resolves the shared full-library titlebar in one coordinate space. At
  /// rest Search occupies one circular pitch. When expanded, its trailing
  /// edge remains fixed and its leading edge grows into available space.
  /// Collapsed layouts preserve the leading title by moving rightmost
  /// actions into overflow before the title is removed.
  static func modernTitlebarLayout(
    availableWidth: CGFloat,
    isSearchExpanded: Bool,
    content: ModernTitlebarContent = .library
  ) -> ModernTitlebarLayout {
    let width = max(minimumModernTitlebarContentWidth, availableWidth)
    // Every collapsed tier keeps omitted actions in one right-anchored
    // overflow menu. Settings and Single-click Apply collapse one at a
    // time while the compact-browser and inspector actions collapse as a
    // pair because one visible action plus overflow uses the same width as
    // two visible actions with no overflow.
    let actionTiers = content.actionTiers
    let leadingActions = content.leadingActions

    if isSearchExpanded {
      for actions in actionTiers {
        let maximumSearchWidth = modernTitlebarMaximumSearchWidth(
          availableWidth: width,
          leadingActions: leadingActions,
          actions: actions,
          content: content
        )
        guard maximumSearchWidth >= modernTitlebarExpandedSearchWidth else {
          continue
        }
        let titledLayout = modernTitlebarLayout(
          availableWidth: width,
          leadingActions: leadingActions,
          actions: actions,
          showsStandaloneSidebarButton: true,
          searchWidth: modernTitlebarExpandedSearchWidth,
          titlePolicy: .fixed,
          content: content
        )
        if modernTitlebarFramesFit(titledLayout) {
          return titledLayout
        }
        return modernTitlebarLayout(
          availableWidth: width,
          leadingActions: leadingActions,
          actions: actions,
          showsStandaloneSidebarButton: true,
          searchWidth: modernTitlebarExpandedSearchWidth,
          titlePolicy: .hidden,
          content: content
        )
      }

      // Preserve an active search while moving all secondary actions
      // into the rightmost overflow menu.
      for leadingActions in content.expandedLeadingActionTiers {
        let reducedSearchWidth = modernTitlebarMaximumSearchWidth(
          availableWidth: width,
          leadingActions: leadingActions,
          actions: .overflow,
          content: content
        )
        if reducedSearchWidth >= modernTitlebarMinimumExpandedSearchWidth {
          return modernTitlebarLayout(
            availableWidth: width,
            leadingActions: leadingActions,
            actions: .overflow,
            showsStandaloneSidebarButton: true,
            searchWidth: min(
              modernTitlebarExpandedSearchWidth,
              reducedSearchWidth
            ),
            titlePolicy: .hidden,
            content: content
          )
        }
      }

      let minimumSearchWidth = modernTitlebarMaximumSearchWidth(
        availableWidth: width,
        leadingActions: .none,
        actions: .overflow,
        content: content
      )
      return modernTitlebarLayout(
        availableWidth: width,
        leadingActions: .none,
        actions: .overflow,
        showsStandaloneSidebarButton: false,
        searchWidth: min(
          modernTitlebarExpandedSearchWidth,
          max(unifiedToolbarControlDiameter, minimumSearchWidth)
        ),
        titlePolicy: .hidden,
        content: content
      )
    }

    for actions in actionTiers {
      let layout = modernTitlebarLayout(
        availableWidth: width,
        leadingActions: leadingActions,
        actions: actions,
        showsStandaloneSidebarButton: true,
        searchWidth: unifiedToolbarControlDiameter,
        titlePolicy: .fixed,
        content: content
      )
      if modernTitlebarFramesFit(layout) {
        return layout
      }
    }

    // Once every trailing action is in overflow, keep the overflow frame
    // anchored at the far right.
    for leadingActions in content.collapsedLeadingActionTiers {
      let layout = modernTitlebarLayout(
        availableWidth: width,
        leadingActions: leadingActions,
        actions: .overflow,
        showsStandaloneSidebarButton: true,
        searchWidth: unifiedToolbarControlDiameter,
        titlePolicy: .fixed,
        content: content
      )
      if modernTitlebarFramesFit(layout) {
        return layout
      }
    }

    // The fixed sidebar control moves into overflow next. Let the title
    // compress before removing Search, keeping the text present longest.
    let sidebarOverflowLayout = modernTitlebarLayout(
      availableWidth: width,
      leadingActions: .none,
      actions: .overflow,
      showsStandaloneSidebarButton: false,
      searchWidth: unifiedToolbarControlDiameter,
      titlePolicy: .compressible,
      content: content
    )
    if modernTitlebarFramesFit(
      sidebarOverflowLayout,
      minimumTitleWidth: 96
    ) {
      return sidebarOverflowLayout
    }

    let searchOverflowLayout = modernTitlebarLayout(
      availableWidth: width,
      leadingActions: .none,
      actions: .overflow,
      showsStandaloneSidebarButton: false,
      searchWidth: nil,
      titlePolicy: .compressible,
      content: content
    )
    if modernTitlebarFramesFit(
      searchOverflowLayout,
      minimumTitleWidth: 96
    ) {
      return searchOverflowLayout
    }

    // The title is the final item to leave the bar.
    return modernTitlebarLayout(
      availableWidth: width,
      leadingActions: .none,
      actions: .overflow,
      showsStandaloneSidebarButton: false,
      searchWidth: nil,
      titlePolicy: .hidden,
      content: content
    )
  }

  private static func modernTitlebarLayout(
    availableWidth: CGFloat,
    leadingActions: ModernTitlebarLeadingActionSet,
    actions: ModernTitlebarTrailingActionSet,
    showsStandaloneSidebarButton: Bool,
    searchWidth: CGFloat?,
    titlePolicy: ModernTitlebarTitlePolicy,
    content: ModernTitlebarContent
  ) -> ModernTitlebarLayout {
    let controlSize = unifiedToolbarControlDiameter
    let spacing = unifiedToolbarControlSpacing
    let inset = modernTitlebarContentInset
    let leadingWidth = controlGroupWidth(controlCount: leadingActions.controlCount)
    let actionWidth = controlGroupWidth(
      controlCount: content.controlCount(for: actions)
    )
    let leadingFrame =
      leadingActions.controlCount == 0
      ? nil
      : CGRect(x: inset, y: 0, width: leadingWidth, height: controlSize)
    let searchSpace = searchWidth.map { max(controlSize, $0) + spacing } ?? 0
    let actionGroupFrame = CGRect(
      x: availableWidth - inset - searchSpace - actionWidth,
      y: 0,
      width: actionWidth,
      height: controlSize
    )
    let searchFrame = searchWidth.map { requestedWidth in
      let searchMaxX = availableWidth - inset
      return CGRect(
        x: searchMaxX - max(controlSize, requestedWidth),
        y: -1,
        width: max(controlSize, requestedWidth),
        height: 38
      )
    }
    let titleMinX = leadingFrame.map { $0.maxX + spacing } ?? inset
    let titleMaxX = actionGroupFrame.minX - spacing
    let availableTitleWidth = max(0, titleMaxX - titleMinX)
    let titleWidth: CGFloat?
    switch titlePolicy {
    case .fixed:
      // Allow the longer Workshop summary to shrink before moving an action.
      titleWidth = min(content.titleWidth, max(modernTitlebarLeadingTitleWidth, availableTitleWidth))
    case .compressible:
      titleWidth = min(content.titleWidth, availableTitleWidth)
    case .hidden:
      titleWidth = nil
    }
    let titleFrame = titleWidth.map {
      CGRect(
        x: titleMinX,
        y: 0,
        width: $0,
        height: unifiedToolbarHeight
      )
    }

    return ModernTitlebarLayout(
      leadingActions: leadingActions,
      actions: actions,
      showsStandaloneSidebarButton: showsStandaloneSidebarButton,
      showsTitle: titleFrame != nil,
      leadingFrame: leadingFrame,
      titleFrame: titleFrame,
      searchFrame: searchFrame,
      actionGroupFrame: actionGroupFrame
    )
  }

  private static func modernTitlebarMaximumSearchWidth(
    availableWidth: CGFloat,
    leadingActions: ModernTitlebarLeadingActionSet,
    actions: ModernTitlebarTrailingActionSet,
    content: ModernTitlebarContent
  ) -> CGFloat {
    let searchMinX =
      leadingActions.controlCount == 0
      ? modernTitlebarContentInset
      : modernTitlebarContentInset
        + controlGroupWidth(controlCount: leadingActions.controlCount)
        + unifiedToolbarControlSpacing
    let actionWidth = controlGroupWidth(
      controlCount: content.controlCount(for: actions)
    )
    let searchMaxX =
      availableWidth
      - modernTitlebarContentInset
      - actionWidth
      - unifiedToolbarControlSpacing
    return max(0, searchMaxX - searchMinX)
  }

  private static func modernTitlebarFramesFit(
    _ layout: ModernTitlebarLayout,
    minimumTitleWidth: CGFloat? = nil
  ) -> Bool {
    if let minimumTitleWidth,
      (layout.titleFrame?.width ?? 0) < minimumTitleWidth
    {
      return false
    }

    let spacing = unifiedToolbarControlSpacing
    let frames = [
      layout.leadingFrame,
      layout.titleFrame,
      layout.actionGroupFrame,
      layout.searchFrame,
    ].compactMap { $0 }
    guard
      frames.allSatisfy({
        $0.minX >= 0 && $0.maxX <= layout.trailingEdge
      })
    else {
      return false
    }
    return zip(frames, frames.dropFirst()).allSatisfy { lhs, rhs in
      lhs.maxX + spacing <= rhs.minX
    }
  }

  private static func controlGroupWidth(controlCount: Int) -> CGFloat {
    guard controlCount > 0 else { return 0 }
    return CGFloat(controlCount) * unifiedToolbarControlDiameter
      + CGFloat(controlCount - 1) * unifiedToolbarControlSpacing
  }

  static let defaultExpandedContentWidth: CGFloat = 1_240
  static let windowModeTransitionDuration: TimeInterval = 0.20
  static let paneVisibilityTransitionDuration: TimeInterval = 0.24
  static let minimumExpandedContentHeight: CGFloat = 520

  static let modernInspectorHorizontalContentInset: CGFloat = 16
  /// The modern inspector follows the library grid's uniform 16-point
  /// content margin on every edge.
  static let modernInspectorTopContentInset = modernInspectorHorizontalContentInset
  /// A full-library inspector is placed below the unified toolbar by the
  /// native inspector container. Compact mode is a full-window root, so its
  /// content root uses the equivalent absolute inset. Both paths therefore
  /// keep the preview at exactly the same window-space Y coordinate.
  static let modernCompactInspectorContentTopInset =
    unifiedToolbarHeight + modernInspectorTopContentInset
  /// Compact content scrolls beneath the glass toolbar, while the scrollbar
  /// itself begins at the toolbar's lower edge.
  static let modernInspectorScrollerTopInset = unifiedToolbarHeight
  static let libraryStatusBarHeight: CGFloat = 28
  /// Native split-view dividers consume layout width in addition to their
  /// adjacent columns. Include each visible divider in the window floor so
  /// every pane can still reach its declared minimum simultaneously.
  static let nativeSplitDividerWidth: CGFloat = 1
  /// Keeps the footer clear of the preview while covering the first details
  /// row, whose 16-point stack spacing begins immediately below the image.
  static let compactPreviewFooterSpacing: CGFloat = 8

  /// Preserve the window resize floor with room for a card and both grid insets.
  static let minimumLibraryContentWidth: CGFloat = 216
  /// A forgiving invisible hit target centered over a one-point visual
  /// separator. This width must never contribute to pane layout.
  static let resizeHandleWidth: CGFloat = 13

  static func sidebarWidth(_ storedWidth: Double) -> CGFloat {
    CGFloat(storedWidth).clamped(to: minimumSidebarWidth...maximumSidebarWidth)
  }

  /// A native split-view reveal proposes partial widths while it animates.
  /// Keep using the settled width until AppKit completes the transition.
  static func settingsSidebarWidth(
    storedWidth: Double,
    measuredWidth: CGFloat?,
    isTransitioning: Bool
  ) -> CGFloat {
    let resolvedWidth =
      isTransitioning
      ? CGFloat(storedWidth)
      : (measuredWidth ?? CGFloat(storedWidth))
    return resolvedWidth.clamped(to: minimumSidebarWidth...maximumSidebarWidth)
  }

  /// Native inspector geometry is the current truth. A short-lived frozen
  /// value wins only while a split-view animation is deliberately pinning
  /// that geometry; SceneStorage is the fallback used before first layout.
  static func resolvedModernInspectorWidth(
    storedWidth: Double,
    measuredWidth: CGFloat?,
    frozenWidth: CGFloat?
  ) -> CGFloat {
    let resolvedWidth = frozenWidth ?? measuredWidth ?? CGFloat(storedWidth)
    return resolvedWidth.clamped(
      to: minimumModernInspectorWidth...maximumInspectorWidth
    )
  }

  enum PanelEdge {
    case leading
    case trailing
  }

  /// The modern split view owns each pane's live width. Its window floor is
  /// therefore the sum of the panes' *minimums*, not their current divider
  /// positions. This lets a native sidebar or inspector contract before the
  /// window itself reaches its minimum, and removes hidden panes entirely.
  static func minimumModernExpandedContentWidth(
    isSidebarPresented: Bool,
    isInspectorPresented: Bool
  ) -> CGFloat {
    // With both panes hidden the grid alone is narrower than the traffic
    // lights, sidebar toggle, View Actions and a usable search editor.
    let panes = minimumLibraryContentWidth
      + (isSidebarPresented ? minimumSidebarWidth : 0)
      + (isInspectorPresented ? minimumModernInspectorWidth : 0)
      + (isSidebarPresented ? nativeSplitDividerWidth : 0)
      + (isInspectorPresented ? nativeSplitDividerWidth : 0)
    return max(minimumModernCompactContentWidth, panes)
  }

  /// Resolves an AppKit target frame while preserving the current upper-right
  /// anchor whenever the target fits on the active display.
  static func rightAnchoredFrame(
    currentFrame: CGRect,
    targetSize: CGSize,
    visibleFrame: CGRect
  ) -> CGRect {
    var target = CGRect(
      x: currentFrame.maxX - targetSize.width,
      y: currentFrame.maxY - targetSize.height,
      width: targetSize.width,
      height: targetSize.height
    )

    if target.width <= visibleFrame.width {
      target.origin.x = min(
        max(target.origin.x, visibleFrame.minX),
        visibleFrame.maxX - target.width
      )
    } else {
      target.origin.x = visibleFrame.minX
    }

    if target.height <= visibleFrame.height {
      target.origin.y = min(
        max(target.origin.y, visibleFrame.minY),
        visibleFrame.maxY - target.height
      )
    } else {
      target.origin.y = visibleFrame.maxY - target.height
    }

    return target
  }

  /// Grows an undersized expanded window from the edge occupied by a newly
  /// revealed pane. A leading sidebar keeps the library's right edge fixed;
  /// a trailing inspector keeps its left edge fixed. Screen clamping is the
  /// only circumstance in which that preferred anchor may move.
  static func paneGrowthFrame(
    currentFrame: CGRect,
    targetSize: CGSize,
    visibleFrame: CGRect,
    growthEdge: PanelEdge
  ) -> CGRect {
    var target = CGRect(
      x: growthEdge == .leading
        ? currentFrame.maxX - targetSize.width
        : currentFrame.minX,
      y: currentFrame.maxY - targetSize.height,
      width: targetSize.width,
      height: targetSize.height
    )

    if target.width <= visibleFrame.width {
      target.origin.x = min(
        max(target.origin.x, visibleFrame.minX),
        visibleFrame.maxX - target.width
      )
    } else {
      target.origin.x = visibleFrame.minX
    }

    if target.height <= visibleFrame.height {
      target.origin.y = min(
        max(target.origin.y, visibleFrame.minY),
        visibleFrame.maxY - target.height
      )
    } else {
      target.origin.y = visibleFrame.maxY - target.height
    }

    return target
  }

  /// Modern compact content is proposed the area below the native unified
  /// toolbar. Its minimum therefore contains only the inspector's own
  /// content insets, tallest supported preview, footer clearance, and status bar.
  static func minimumModernCompactContentHeight(for viewportWidth: CGFloat) -> CGFloat {
    let compactWidth = viewportWidth.clamped(
      to: minimumModernCompactContentWidth...maximumCompactContentWidth
    )
    let previewDimension = max(
      0,
      compactWidth - (2 * modernInspectorHorizontalContentInset)
    )
    return modernInspectorTopContentInset
      + previewDimension
      + compactPreviewFooterSpacing
      + libraryStatusBarHeight
  }

  /// NSWindow's direct size constraint spans the unified toolbar as well as
  /// the compact root. SwiftUI's root minimum above deliberately does not.
  static func minimumModernCompactWindowHeight(for viewportWidth: CGFloat) -> CGFloat {
    unifiedToolbarHeight + minimumModernCompactContentHeight(for: viewportWidth)
  }

  /// Expanded modern content is also proposed below the unified toolbar.
  /// Keep the direct NSWindow constraint in window coordinates so live
  /// resizing cannot consume the toolbar row from the SwiftUI viewport.
  static var minimumModernExpandedWindowHeight: CGFloat {
    unifiedToolbarHeight + minimumExpandedContentHeight
  }

  static func maximumContentWidth(isCompact: Bool) -> CGFloat? {
    isCompact ? maximumCompactContentWidth : nil
  }
}

extension CGFloat {
  fileprivate func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
    Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}
