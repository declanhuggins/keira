import AppKit
import SwiftUI
import XCTest

@testable import Keira

final class NativeToolbarLayoutTests: XCTestCase {
  private typealias Metrics = LibraryShellMetrics

  func testReportedDiscoverWidthsKeepOneMenuBesideSortAndSearch() {
    for (window, sidebar) in [(794, 245), (746, 210), (732, 210)] {
      let layout = Metrics.nativeToolbarLayout(
        windowWidth: CGFloat(window), sidebarWidth: CGFloat(sidebar), content: .discover
      )
      XCTAssertTrue(layout.showsHistory)
      XCTAssertTrue(layout.showsSort)
      XCTAssertFalse(layout.showsActions)
      XCTAssertEqual(Metrics.nativeToolbarSearchWidth(
        windowWidth: CGFloat(window), sidebarWidth: CGFloat(sidebar), layout: layout
      ), 240)
    }
    XCTAssertTrue(Metrics.nativeToolbarLayout(
      windowWidth: 794, sidebarWidth: 245, content: .library
    ).showsActions)
  }

  func testBothDirectionsAtTheGlassGroupBreakpoints() {
    for content in [Metrics.ModernTitlebarContent.library, .discover] {
      for sidebar: CGFloat in [0, 210, 245, 360] {
        let boundary = max(134, sidebar) + (content == .discover ? 574 : 486)
        for offset: CGFloat in [-1, -0.5, 0, 1, 0, -0.5, -1] {
          let layout = Metrics.nativeToolbarLayout(
            windowWidth: boundary + offset, sidebarWidth: sidebar, content: content
          )
          XCTAssertEqual(layout.showsActions, offset >= 0)
          XCTAssertEqual(Metrics.nativeToolbarSearchWidth(
            windowWidth: boundary + offset, sidebarWidth: sidebar, layout: layout
          ), 240)
        }
      }
    }
  }

  func testNarrowWidthsReserveActualNativeSlotsAndAnEditableField() {
    for content in [Metrics.ModernTitlebarContent.library, .discover] {
      for sidebar: CGFloat in [0, 210, 245, 360] {
        var last: CGFloat = 0
        for width in stride(from: max(304, sidebar + 216), through: 1294, by: 1) {
          let layout = Metrics.nativeToolbarLayout(
            windowWidth: width, sidebarWidth: sidebar, content: content
          )
          let field = Metrics.nativeToolbarSearchWidth(
            windowWidth: width, sidebarWidth: sidebar, layout: layout
          )
          XCTAssertTrue((80...240).contains(field))
          if last > 0 { XCTAssertTrue((0...1).contains(field - last)) }
          last = field

          // Measured native item extents, including the invisible title viewer.
          var used = max(134, sidebar) + (layout.showsHistory ? 85 : 0)
          used += layout.titleClearance > 0 ? 36 : 0
          used += 8 + (layout.showsSort ? 48 + 8 : 0)
          used += (layout.showsActions ? 113 : 52) + 8
          used += ToolbarSearchMotion.accessoryWidth(for: field)
          XCTAssertLessThanOrEqual(used, width)
        }
      }
    }
  }

  @MainActor
  func testBothFocusArcsFitEvenWhenTheNativeAccessoryClips() {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    let shell = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView.TrailingAccessoryShell(host: host)
    for limit: CGFloat in [80, 112, 184, 240] {
      for step in Array(0...60) + Array((0...60).reversed()) {
        let progress = CGFloat(step) / 60
        let width = ToolbarSearchMotion.width(progress, expandedWidth: limit)
        XCTAssertEqual(ToolbarSearchMotion.progress(width: width, expandedWidth: limit), progress, accuracy: 0.001)
        shell.contentWidth = ToolbarSearchMotion.accessoryWidth(for: width)
        shell.leadingOverflow = ToolbarSearchMotion.leadingOverflow(for: width)
        shell.frame = CGRect(x: 0, y: 0, width: shell.contentWidth, height: 52)
        shell.layoutSubtreeIfNeeded()
        let left = host.frame.minX + ToolbarSearchMotion.pressInset
        let right = host.frame.maxX - Metrics.unifiedToolbarTrailingInset
        XCTAssertEqual(right - left, width, accuracy: 0.01)
        if ToolbarSearchMotion.searchOpacities(progress: progress).field > 0 {
          XCTAssertGreaterThanOrEqual(left, ToolbarSearchMotion.focusRingWidth)
          XCTAssertGreaterThanOrEqual(shell.bounds.maxX - right, ToolbarSearchMotion.focusRingWidth)
        }
      }
    }
  }
}
