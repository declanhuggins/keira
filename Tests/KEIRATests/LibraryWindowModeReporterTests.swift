import AppKit
import XCTest

@testable import KEIRA

final class LibraryWindowModeReporterTests: XCTestCase {
  @MainActor
  func testLiveResizeOnlySignalsTrackingBoundaries() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false, minimumContentWidth: 760, minimumContentHeight: 520,
      maximumContentWidth: nil, compactContentWidth: 304, expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in }, onModeTransitionCompleted: { _ in })
    var events: [Bool] = []
    reporter.onLiveResizeChange = { events.append($0) }
    window.contentView = reporter
    let center = NotificationCenter.default
    center.post(name: NSWindow.willStartLiveResizeNotification, object: window)
    for _ in 0..<60 { center.post(name: NSWindow.didResizeNotification, object: window) }
    center.post(name: NSWindow.didEndLiveResizeNotification, object: window)
    XCTAssertEqual(events, [true, false])
  }

  @MainActor
  func testCompactTransitionPublishesCompletionAfterTheFrameAnimation() async {
    let transitionCompleted = expectation(description: "compact transition completed")
    var completedModes: [Bool] = []
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      minimumContentWidth: 760,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { isCompact in
        completedModes.append(isCompact)
        transitionCompleted.fulfill()
      }
    )
    window.contentView = reporter

    await Task.yield()
    reporter.setMode(
      isCompact: true,
      minimumContentWidth: 304,
      minimumContentHeight: LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: 304
      ),
      maximumContentWidth: 440,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )

    await fulfillment(of: [transitionCompleted], timeout: 1)
    XCTAssertEqual(completedModes, [true])
    XCTAssertEqual(
      window.contentRect(forFrameRect: window.frame).width,
      304,
      accuracy: 1
    )
    // The completion callback is the phase boundary used by ContentView.
    // Compact constraints must already be installed at that boundary;
    // a parallel duration timer can otherwise lose a frame-level race.
    XCTAssertEqual(window.contentMinSize.width, 304, accuracy: 1)
    XCTAssertEqual(window.contentMaxSize.width, 440, accuracy: 1)
  }

  @MainActor
  func testCompactTransitionPreservesALiveInspectorWidthAboveItsMinimum() async {
    let transitionCompleted = expectation(description: "live-width compact transition")
    let liveInspectorWidth: CGFloat = 392
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      minimumContentWidth: 760,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: liveInspectorWidth,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { isCompact in
        if isCompact { transitionCompleted.fulfill() }
      }
    )
    window.contentView = reporter

    await Task.yield()
    reporter.setMode(
      isCompact: true,
      minimumContentWidth: LibraryShellMetrics.minimumModernCompactContentWidth,
      minimumContentHeight: LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: liveInspectorWidth
      ),
      maximumContentWidth: LibraryShellMetrics.maximumCompactContentWidth,
      compactContentWidth: liveInspectorWidth,
      expandedContentWidth: 900
    )

    await fulfillment(of: [transitionCompleted], timeout: 1)
    XCTAssertEqual(
      window.contentRect(forFrameRect: window.frame).width,
      liveInspectorWidth,
      accuracy: 1
    )
  }

  @MainActor
  func testExpandedTransitionInstallsMinimumBeforePublishingCompletion() async throws {
    let transitionCompleted = expectation(description: "expanded transition completed")
    var constraintStateAtCompletion: (NSSize, CGFloat?, CGFloat?)?
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 304, height: 520),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: true,
      minimumContentWidth: 304,
      minimumContentHeight: LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: 304
      ),
      maximumContentWidth: 440,
      compactContentWidth: 304,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in
        let constraints = window.contentView?.constraints ?? []
        constraintStateAtCompletion = (
          window.contentMinSize,
          constraints.first {
            $0.identifier == "KEIRA.Library.ExpandedMinimumWidth"
          }?.constant,
          constraints.first {
            $0.identifier == "KEIRA.Library.ExpandedMinimumHeight"
          }?.constant
        )
        transitionCompleted.fulfill()
      }
    )
    window.contentView = reporter

    await Task.yield()
    reporter.setMode(
      isCompact: false,
      minimumContentWidth: 760,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )

    await fulfillment(of: [transitionCompleted], timeout: 1)
    let completedState = try XCTUnwrap(constraintStateAtCompletion)
    XCTAssertEqual(completedState.0.width, 760, accuracy: 1)
    XCTAssertEqual(completedState.0.height, 520, accuracy: 1)
    XCTAssertEqual(completedState.1, 760)
    XCTAssertEqual(completedState.2, 520)
  }

  @MainActor
  func testExpandedModeReassertsMinimumDuringLiveResize() async {
    let minimumSize = NSSize(width: 760, height: 520)
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      minimumContentWidth: minimumSize.width,
      minimumContentHeight: minimumSize.height,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 1_240,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in }
    )
    window.contentView = reporter

    // Allow the representable's deferred initial constraint update to run.
    await Task.yield()

    let installedConstraints = try? XCTUnwrap(window.contentView).constraints
    XCTAssertEqual(
      installedConstraints?.first {
        $0.identifier == "KEIRA.Library.ExpandedMinimumWidth"
      }?.constant,
      minimumSize.width
    )
    XCTAssertEqual(
      installedConstraints?.first {
        $0.identifier == "KEIRA.Library.ExpandedMinimumHeight"
      }?.constant,
      minimumSize.height
    )

    // Reproduce SwiftUI temporarily relaxing the scene constraint during
    // a drag, then delivering a resize below the expanded floor.
    window.contentMinSize = .zero
    window.setContentSize(NSSize(width: 900, height: 460))
    NotificationCenter.default.post(
      name: NSWindow.didResizeNotification,
      object: window
    )

    let resultingSize = window.contentRect(forFrameRect: window.frame).size
    XCTAssertGreaterThanOrEqual(resultingSize.width, minimumSize.width)
    XCTAssertGreaterThanOrEqual(resultingSize.height, minimumSize.height)
    XCTAssertEqual(window.contentMinSize, minimumSize)
  }

  @MainActor
  func testRevealedSidebarGrowsOnlyTheWindowLeadingEdge() async throws {
    let revealedMinimumWidth = LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: true,
      isInspectorPresented: false
    )
    // Center the expanded footprint so screen-edge clamping cannot move the fixed edge.
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let x = (visible.midX + revealedMinimumWidth / 2).rounded() - 216
    let window = NSWindow(
      contentRect: NSRect(x: x, y: visible.minY + 20, width: 216, height: 620),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: false,
      minimumContentWidth: 216,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in }
    )
    window.contentView = reporter
    await Task.yield()
    let originalFrame = window.frame

    reporter.setMode(
      isCompact: false,
      isSidebarPresented: true,
      isInspectorPresented: false,
      minimumContentWidth: revealedMinimumWidth,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )

    try await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertEqual(window.frame.maxX, originalFrame.maxX, accuracy: 1)
    XCTAssertEqual(
      window.contentRect(forFrameRect: window.frame).width,
      revealedMinimumWidth,
      accuracy: 1
    )
    XCTAssertEqual(window.contentMinSize.width, revealedMinimumWidth, accuracy: 1)
  }

  @MainActor
  func testRevealedInspectorGrowsOnlyTheWindowTrailingEdge() async throws {
    let revealedMinimumWidth = LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: false,
      isInspectorPresented: true
    )
    // Center the expanded footprint so screen-edge clamping cannot move the fixed edge.
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let x = (visible.midX - revealedMinimumWidth / 2).rounded()
    let window = NSWindow(
      contentRect: NSRect(x: x, y: visible.minY + 20, width: 216, height: 620),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: false,
      minimumContentWidth: 216,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in }
    )
    window.contentView = reporter
    await Task.yield()
    let originalFrame = window.frame

    reporter.setMode(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: true,
      minimumContentWidth: revealedMinimumWidth,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )

    try await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertEqual(window.frame.minX, originalFrame.minX, accuracy: 1)
    XCTAssertEqual(
      window.contentRect(forFrameRect: window.frame).width,
      revealedMinimumWidth,
      accuracy: 1
    )
    XCTAssertEqual(window.contentMinSize.width, revealedMinimumWidth, accuracy: 1)
  }

  @MainActor
  func testPaneVisibilityOnlyResizesWhenTheNewFloorExceedsTheWindow() async {
    let inspectorMinimumWidth = LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: false,
      isInspectorPresented: true
    )
    let window = NSWindow(
      contentRect: NSRect(x: 500, y: 180, width: 640, height: 620),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: false,
      minimumContentWidth: 216,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in }
    )
    window.contentView = reporter
    await Task.yield()
    let originalFrame = window.frame

    reporter.setMode(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: true,
      minimumContentWidth: inspectorMinimumWidth,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )
    await Task.yield()
    await Task.yield()

    XCTAssertEqual(window.frame, originalFrame)
    XCTAssertEqual(window.contentMinSize.width, inspectorMinimumWidth, accuracy: 1)

    reporter.setMode(
      isCompact: false,
      isSidebarPresented: false,
      isInspectorPresented: false,
      minimumContentWidth: 216,
      minimumContentHeight: 520,
      maximumContentWidth: nil,
      compactContentWidth: 304,
      expandedContentWidth: 900
    )
    await Task.yield()
    await Task.yield()

    XCTAssertEqual(window.frame, originalFrame)
    XCTAssertEqual(window.contentMinSize.width, 216, accuracy: 1)
  }

  @MainActor
  func testCompactLiveResizeClampsBothWidthEdgesAndRecomputesHeightFloor() async {
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let reporter = LibraryWindowModeReporter.ReportingView(
      isCompact: true,
      minimumContentWidth: LibraryShellMetrics.minimumModernCompactContentWidth,
      minimumContentHeight: LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: LibraryShellMetrics.minimumModernCompactContentWidth
      ),
      maximumContentWidth: LibraryShellMetrics.maximumCompactContentWidth,
      compactContentWidth: LibraryShellMetrics.minimumModernCompactContentWidth,
      expandedContentWidth: 900,
      onCompactContentWidthChange: { _ in },
      onModeTransitionCompleted: { _ in }
    )
    window.contentView = reporter

    await Task.yield()

    // Reproduce SwiftUI relaxing its scene bounds during a drag. The
    // reporter must recover immediately on didResize, not on mouse-up.
    window.contentMinSize = .zero
    window.contentMaxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    window.setContentSize(NSSize(width: 520, height: 300))
    NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)

    var resultingSize = window.contentRect(forFrameRect: window.frame).size
    XCTAssertEqual(
      resultingSize.width,
      LibraryShellMetrics.maximumCompactContentWidth,
      accuracy: 1
    )
    XCTAssertGreaterThanOrEqual(
      resultingSize.height,
      LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: LibraryShellMetrics.maximumCompactContentWidth
      )
    )

    window.contentMinSize = .zero
    window.contentMaxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    window.setContentSize(NSSize(width: 240, height: 300))
    NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)

    resultingSize = window.contentRect(forFrameRect: window.frame).size
    XCTAssertEqual(
      resultingSize.width,
      LibraryShellMetrics.minimumModernCompactContentWidth,
      accuracy: 1
    )
    XCTAssertGreaterThanOrEqual(
      resultingSize.height,
      LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: LibraryShellMetrics.minimumModernCompactContentWidth
      )
    )
  }
}
