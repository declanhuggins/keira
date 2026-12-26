import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class LibraryTransitionTests: XCTestCase {
    func testSearchUsesASearchEditorWithoutDuplicatingGlassControls() throws {
        let field = KeiraToolbarSearchTextField.makeEditor()
        let cell = try XCTUnwrap(field.cell as? NSSearchFieldCell)
        XCTAssertNil(cell.searchButtonCell)
        XCTAssertNil(cell.cancelButtonCell)
        XCTAssertTrue(field.sendsSearchStringImmediately)
        XCTAssertNil(field.recentsAutosaveName)
        XCTAssertFalse(field.isBezeled)
    }

    func testSearchRepairsKeyLoopBeforeRequestingFocus() {
        final class TrackingWindow: NSWindow {
            var events = [String]()
            override func recalculateKeyViewLoop() {
                events.append("recalculate")
                super.recalculateKeyViewLoop()
            }
            override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
                if responder is NSSearchField { events.append("focus") }
                return super.makeFirstResponder(responder)
            }
        }
        let field = KeiraToolbarSearchTextField.makeEditor()
        XCTAssertFalse(KeiraToolbarSearchTextField.focus(field))
        let window = TrackingWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 52),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = field
        window.events.removeAll()
        field.isEnabled = false
        XCTAssertFalse(KeiraToolbarSearchTextField.focus(field))
        field.isEnabled = true
        XCTAssertTrue(KeiraToolbarSearchTextField.focus(field))
        XCTAssertEqual(Array(window.events.prefix(2)), ["recalculate", "focus"])
    }

    func testDetachedSearchKeepsTheButtonGapAndProtectsTheExpandedRing() {
        let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
        XCTAssertEqual(ToolbarSearchMotion.accessoryWidth(for: diameter), diameter + 8)
        XCTAssertEqual(ToolbarSearchMotion.leadingOverflow(for: diameter, fullScreen: true),
                       ToolbarSearchMotion.leadingOverflow(for: diameter, fullScreen: false))
        for width: CGFloat in [36, 64, 138, 213, 240, 92, 36] {
            let overflow = ToolbarSearchMotion.leadingOverflow(for: width, fullScreen: true)
            let inset = ToolbarSearchMotion.pressInset - overflow
            XCTAssertGreaterThanOrEqual(width - inset, diameter)
            if width == LibraryShellMetrics.modernTitlebarExpandedSearchWidth {
                XCTAssertGreaterThanOrEqual(inset, ToolbarSearchMotion.focusRingWidth)
            }
        }
    }

    func testDetachedSidebarRowsSoftenBelowTheToolbarRegardlessOfRowHeight() {
        for top: CGFloat in [28, 45, 52, 59] {
            for height: CGFloat in [14, 18, 26] {
                let range = SidebarRowEdge.interval(top: top, height: height, detached: true)
                let fadeStart = top + (range.lowerBound + range.upperBound) / 2 * height
                XCTAssertEqual(fadeStart, LibraryShellMetrics.unifiedToolbarHeight, accuracy: 0.001)
                XCTAssertEqual(top + range.upperBound * height, 65, accuracy: 0.001)
            }
        }
    }

    func testGridFollowsTheDividerAcrossColumnChangesInBothDirections() throws {
        for (start, end) in [(378.0, 622.0), (682, 378), (1252, 1496), (1556, 1252)] {
            for zoom: CGFloat in [144, 248, 352] {
                let motion = try XCTUnwrap(LibraryGridMetrics.Reflow(from: start, to: end, preferredWidth: zoom))
                let columns = CGFloat(LibraryGridMetrics.columnCount(for: motion.wide, preferredWidth: zoom))
                let wideCell = LibraryGridMetrics.cellWidth(for: motion.wide, preferredWidth: zoom)
                let narrowCell = LibraryGridMetrics.cellWidth(for: motion.narrow, preferredWidth: zoom)
                let margins = 2 * LibraryGridMetrics.horizontalInset + (columns - 1) * LibraryGridMetrics.spacing
                XCTAssertEqual(motion.destination, end)
                for tick in 0...48 {
                    let progress = CGFloat(tick) / 48
                    let width = motion.narrow + progress * (motion.wide - motion.narrow)
                    let viewport = CGRect(x: 0, y: 0, width: width, height: width > 900 ? 1061 : 578)
                    let frame = motion.layoutFrame(in: viewport)
                    XCTAssertEqual(frame.minY, viewport.minY)
                    XCTAssertEqual(frame.maxY, viewport.maxY)
                    XCTAssertGreaterThanOrEqual(frame.width + 0.0001, viewport.width)
                    XCTAssertEqual((frame.width - margins) / columns,
                                   narrowCell + progress * (wideCell - narrowCell), accuracy: 0.0001)
                }
            }
        }
        XCTAssertNil(LibraryGridMetrics.Reflow(from: 0, to: 640, preferredWidth: 248))
        XCTAssertNil(LibraryGridMetrics.Reflow(from: 640, to: 640, preferredWidth: 248))
    }

    func testScanMatchesSingleLineNoticeHeight() {
        let scan = NSHostingView(rootView: LibraryProgressNotice(label: "Scanning…"))
        let notice = NSHostingView(rootView: NoticeToast(
            notice: UserNotice(message: "Done", style: .success), dismiss: {}))
        XCTAssertEqual(scan.fittingSize.height, notice.fittingSize.height, accuracy: 0.5)
        XCTAssertLessThan(scan.fittingSize.height, LibraryShellMetrics.unifiedToolbarHeight)
    }

    func testCompactToolbarReleasesItsWidthBeforeExpandedControlsAppear() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 926, height: 647),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "CompactToolbarTransition")
        window.toolbarStyle = .unified
        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: false, trailingWidth: 180,
            trailingControls: AnyView(EmptyView()), onToggleSidebar: {})
        window.contentView = installer
        defer { installer.tearDown() }
        await Task.yield()
        let trailing = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
        XCTAssertEqual(trailing.view.frame.width, 180)

        // Inspect both directions before the next run loop can repair a bad frame.
        installer.updateSearch(false)
        installer.update(showsSidebarButton: true, leadingControls: AnyView(EmptyView()),
                         contentLeadingEdge: 244, trailingWidth: 44,
                         trailingControls: AnyView(EmptyView()), onToggleSidebar: {})
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
        XCTAssertEqual(trailing.view.frame.width, 44)

        installer.updateSearch(nil)
        installer.update(showsSidebarButton: false, trailingWidth: 180,
                         trailingControls: AnyView(EmptyView()), onToggleSidebar: {})
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
        XCTAssertTrue(window.titlebarAccessoryViewControllers.first === trailing)
        XCTAssertEqual(trailing.view.frame.width, 180)
    }

    func testCompactResizeKeepsTrailingAndTopEdgesFixedInBothDirections() {
        let full = CGRect(x: 286, y: 143, width: 926, height: 647)
        let compact = CGRect(x: 908, y: 143, width: 304, height: 647)
        for (from, to) in [(full, compact), (compact, full)] {
            var previous = from
            for tick in 0...48 {
                let frame = LibraryWindowModeReporter.ReportingView.interpolatedFrame(
                    from: from, to: to, progress: CGFloat(tick) / 48)
                XCTAssertEqual(frame.maxX, full.maxX)
                XCTAssertEqual(frame.maxY, full.maxY)
                XCTAssertEqual(frame, frame.integral)
                XCTAssertLessThanOrEqual(abs(frame.width - to.width), abs(previous.width - to.width))
                previous = frame
            }
            XCTAssertEqual(previous, to)
        }
    }

    func testInitiallyCollapsedPanesHaveFullWidthControlsBeforeOpening() throws {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        controller.install(
            sidebar: AnyView(Text("Navigation")), content: AnyView(Text("Grid")),
            inspector: AnyView(Text("Details")), isSidebarPresented: false,
            isInspectorPresented: false, sidebarWidth: 244, minimumSidebarWidth: 210,
            maximumSidebarWidth: 360, minimumContentWidth: 216, inspectorWidth: 304,
            minimumInspectorWidth: 304, maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52, toolbarBackdrop: nil)
        controller.view.frame = CGRect(x: 0, y: 0, width: 926, height: 647)
        controller.view.layoutSubtreeIfNeeded()
        for (index, width) in [(0, CGFloat(244)), (2, CGFloat(304))] {
            let pane = try XCTUnwrap(controller.splitViewItems[index].viewController
                as? KeiraNativeSplitView.TranslatingPaneController)
            XCTAssertEqual(pane.view.frame.width, 0, accuracy: 0.5)
            XCTAssertEqual(pane.hostedFrame.width, width, accuracy: 0.5)
        }
    }

    func testInspectorSurvivesCompactRoundTripAndWidthChanges() throws {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        controller.install(
            sidebar: AnyView(Text("Navigation")), content: AnyView(Text("Grid")),
            inspector: AnyView(Text("Details")), isSidebarPresented: true,
            isInspectorPresented: true, sidebarWidth: 210, minimumSidebarWidth: 210,
            maximumSidebarWidth: 360, minimumContentWidth: 216, inspectorWidth: 304,
            minimumInspectorWidth: 304, maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52, toolbarBackdrop: nil)
        controller.view.frame = CGRect(x: 0, y: 0, width: 926, height: 647)
        controller.view.layoutSubtreeIfNeeded()
        let panes = controller.splitViewItems.map(\.viewController)
        let inspector = try XCTUnwrap(panes.last?.children.first?.view)
        controller.setInspectorOnly(true, pinned: true)
        for width: CGFloat in [304, 440, 340, 304] {
            controller.updateThicknesses(
                sidebarWidth: 210, minimumSidebarWidth: 210, maximumSidebarWidth: 360,
                minimumContentWidth: 216, inspectorWidth: width,
                minimumInspectorWidth: width, maximumInspectorWidth: width)
            controller.view.layoutSubtreeIfNeeded()
            let frame = try XCTUnwrap(controller.inspectorHostedFrame)
            XCTAssertEqual(frame.width, width, accuracy: 0.5)
            XCTAssertEqual(frame.maxX, 926, accuracy: 0.5)
            XCTAssertTrue(panes[0].children.first?.view.isHidden == true)
            XCTAssertTrue(panes[1].children.first?.view.isHidden == true)
        }
        controller.setInspectorOnly(false, pinned: false)
        XCTAssertFalse(panes[0].children.first?.view.isHidden == true)
        XCTAssertFalse(panes[1].children.first?.view.isHidden == true)
        XCTAssertTrue(controller.splitViewItems.last?.viewController.children.first?.view === inspector)
    }
}
