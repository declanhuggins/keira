import CoreImage
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class NativeSplitViewTests: XCTestCase {
    func testThreePaneShellKeepsBothSidePanesMounted() {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()

        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: AnyView(Text("Inspector")),
            isSidebarPresented: false,
            isInspectorPresented: true,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 520,
            inspectorWidth: 304,
            minimumInspectorWidth: 270,
            maximumInspectorWidth: 420,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: nil
        )

        XCTAssertEqual(controller.splitViewItems.count, 3)
        XCTAssertEqual(controller.splitViewItems[0].behavior, .default)
        XCTAssertEqual(controller.splitViewItems[1].behavior, .default)
        XCTAssertEqual(controller.splitViewItems[2].behavior, .default)
        XCTAssertFalse(controller.splitViewItems[0].isCollapsed)
        XCTAssertFalse(controller.splitViewItems[2].isCollapsed)
        XCTAssertFalse(controller.splitViewItems[2].canCollapse)
    }

    func testTwoPaneShellOmitsInspectorItem() {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()

        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: nil,
            isSidebarPresented: true,
            isInspectorPresented: false,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 520,
            inspectorWidth: nil,
            minimumInspectorWidth: nil,
            maximumInspectorWidth: nil,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: nil
        )

        XCTAssertEqual(controller.splitViewItems.count, 2)
        XCTAssertEqual(controller.splitViewItems[0].behavior, .default)
        XCTAssertEqual(controller.splitViewItems[1].behavior, .default)
    }

    func testFullScreenResizeKeepsSidebarWidthAndHiddenInspector() {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        controller.install(
            sidebar: AnyView(Text("Sidebar")), content: AnyView(Text("Library")),
            inspector: AnyView(Text("Inspector")), isSidebarPresented: true,
            isInspectorPresented: false, sidebarWidth: 244, minimumSidebarWidth: 210,
            maximumSidebarWidth: 360, minimumContentWidth: 216, inspectorWidth: 304,
            minimumInspectorWidth: 304, maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52, toolbarBackdrop: nil
        )
        for width: CGFloat in [926, 1800, 926] {
            controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 647)
            controller.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.splitView.subviews[0].frame.width, 244, accuracy: 0.5)
            XCTAssertEqual(controller.splitView.subviews[2].frame.width, 0, accuracy: 0.5)
        }
    }

    func testWindowResizePreservesPresentedPaneMinimumWidths() {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: AnyView(Text("Inspector")),
            isSidebarPresented: true,
            isInspectorPresented: true,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 216,
            inspectorWidth: 304,
            minimumInspectorWidth: 304,
            maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: nil
        )
        controller.view.frame = CGRect(x: 0, y: 0, width: 1_000, height: 600)
        controller.view.layoutSubtreeIfNeeded()

        controller.view.frame.size.width = 732
        controller.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(controller.splitView.subviews.count, 3)
        XCTAssertGreaterThanOrEqual(controller.splitView.subviews[0].frame.width, 210)
        XCTAssertGreaterThanOrEqual(controller.splitView.subviews[1].frame.width, 216)
        XCTAssertGreaterThanOrEqual(controller.splitView.subviews[2].frame.width, 304)
    }

    func testLeadingPaneKeepsExpandedContentWidthDuringVisibilityTransition() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(edge: .leading)
        pane.loadViewIfNeeded()
        pane.preferredWidth = 240
        pane.usesVisibilityTranslation = true
        pane.view.frame = CGRect(x: 0, y: 0, width: 90, height: 500)
        pane.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(pane.hostedFrame.origin.x, -150, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.width, 240, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.height, 500, accuracy: 0.001)
    }

    func testLeadingPaneReturnsToRestingOriginAtExpandedWidth() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(edge: .leading)
        pane.loadViewIfNeeded()
        pane.preferredWidth = 240
        pane.view.frame = CGRect(x: 0, y: 0, width: 240, height: 500)
        pane.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(pane.hostedFrame.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.width, 240, accuracy: 0.001)
    }

    func testLeadingPaneReflowsFromLeftEdgeDuringDividerResize() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(edge: .leading)
        pane.loadViewIfNeeded()
        pane.preferredWidth = 240
        pane.view.frame = CGRect(x: 0, y: 0, width: 90, height: 500)
        pane.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(pane.hostedFrame.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.width, 90, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.height, 500, accuracy: 0.001)
    }

    func testTrailingPaneKeepsExpandedContentWidthDuringVisibilityTransition() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(edge: .trailing)
        pane.loadViewIfNeeded()
        pane.preferredWidth = 304
        pane.usesVisibilityTranslation = true
        pane.view.frame = CGRect(x: 0, y: 0, width: 96, height: 500)
        pane.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(pane.hostedFrame.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.width, 304, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.height, 500, accuracy: 0.001)
    }

    func testTrailingPaneReflowsToLiveWidthDuringDividerResize() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(edge: .trailing)
        pane.loadViewIfNeeded()
        pane.preferredWidth = 304
        pane.view.frame = CGRect(x: 0, y: 0, width: 96, height: 500)
        pane.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(pane.hostedFrame.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.width, 96, accuracy: 0.001)
        XCTAssertEqual(pane.hostedFrame.height, 500, accuracy: 0.001)
    }

    func testInspectorDividerFramesTranslateTowardTheRightWindowClip() {
        let windowWidth: CGFloat = 1_000
        let inspectorWidth: CGFloat = 304
        let expectedOrigins: [(elapsed: TimeInterval, origin: CGFloat)] = [
            (0, 696),
            (0.045, 743.5),
            (0.09, 848),
            (0.135, 952.5),
            (0.18, 1_000),
        ]

        for expected in expectedOrigins {
            let frame = KeiraNativeSplitView.SidebarAnimationFrame.make(
                elapsed: expected.elapsed,
                duration: 0.18,
                startPosition: windowWidth - inspectorWidth,
                endPosition: windowWidth,
                sidebarContentWidth: inspectorWidth
            )

            // A trailing host lives at local x=0, so its window-space origin
            // is the live divider. It moves right instead of being wiped.
            XCTAssertEqual(frame.dividerPosition, expected.origin, accuracy: 0.01)
        }
    }

    func testSidebarAnimationFramesTranslateContentAndDividerTogether() {
        let expectedFrames: [(elapsed: TimeInterval, divider: CGFloat, origin: CGFloat)] = [
            (0, 0, -240),
            (0.045, 37.5, -202.5),
            (0.09, 120, -120),
            (0.135, 202.5, -37.5),
            (0.18, 240, 0),
        ]

        for expected in expectedFrames {
            let frame = KeiraNativeSplitView.SidebarAnimationFrame.make(
                elapsed: expected.elapsed,
                duration: 0.18,
                startPosition: 0,
                endPosition: 240,
                sidebarContentWidth: 240
            )

            XCTAssertEqual(frame.dividerPosition, expected.divider, accuracy: 0.01)
            XCTAssertEqual(frame.sidebarContentOriginX, expected.origin, accuracy: 0.01)
            XCTAssertEqual(
                frame.sidebarContentOriginX + 240,
                frame.dividerPosition,
                accuracy: 0.01
            )
        }
    }

    func testSidebarClosingFramesAreTheExactReverseOfOpeningFrames() {
        for elapsed in stride(from: 0.0, through: 0.18, by: 0.015) {
            let opening = KeiraNativeSplitView.SidebarAnimationFrame.make(
                elapsed: elapsed,
                duration: 0.18,
                startPosition: 0,
                endPosition: 240,
                sidebarContentWidth: 240
            )
            let closing = KeiraNativeSplitView.SidebarAnimationFrame.make(
                elapsed: 0.18 - elapsed,
                duration: 0.18,
                startPosition: 240,
                endPosition: 0,
                sidebarContentWidth: 240
            )

            XCTAssertEqual(opening.dividerPosition, closing.dividerPosition, accuracy: 0.01)
            XCTAssertEqual(opening.sidebarContentOriginX, closing.sidebarContentOriginX, accuracy: 0.01)
        }
    }

    func testPaneResizePolicySnapsBelowMinimumToMinimumOrCollapsed() {
        XCTAssertEqual(
            KeiraNativeSplitView.PaneResizePolicy.resolvedExtent(
                proposedExtent: 180,
                minimumExtent: 210
            ),
            210
        )
        XCTAssertEqual(
            KeiraNativeSplitView.PaneResizePolicy.resolvedExtent(
                proposedExtent: 105,
                minimumExtent: 210
            ),
            0
        )
        XCTAssertEqual(
            KeiraNativeSplitView.PaneResizePolicy.resolvedExtent(
                proposedExtent: 280,
                minimumExtent: 210
            ),
            280
        )
    }

    func testSidebarSurfaceKeepsContentBelowUnifiedTitlebar() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(
            edge: .leading,
            topSafeAreaInset: 52
        )
        pane.loadViewIfNeeded()

        XCTAssertEqual(pane.hostedAdditionalSafeAreaInsets.top, 52)
    }

    func testSidebarMasksStayAtTheWindowEdgeAcrossRowHeightsAndOffsets() {
        for top: CGFloat in [10, 27, 36, 48] {
            for height: CGFloat in [14, 18, 26] {
                let range = SidebarRowEdge.interval(top: top, height: height)
                XCTAssertEqual(top + range.lowerBound * height, 0, accuracy: 0.001)
                XCTAssertEqual(top + range.upperBound * height, 52, accuracy: 0.001)
            }
        }
    }

    func testSidebarSelectionSuppressesOnlyTheEnclosingTablesAccentFill() {
        let table = NSTableView()
        let cell = NSView()
        let installer = SidebarSelectionStyle.Installer()
        table.addSubview(cell)
        cell.addSubview(installer)
        table.selectionHighlightStyle = .regular
        installer.install()
        XCTAssertEqual(table.selectionHighlightStyle, .none)
    }

    func testSidebarFadeTracksVisibleWidthAndPassesClicksThrough() throws {
        let pane = KeiraNativeSplitView.TranslatingPaneController(
            edge: .leading,
            topSafeAreaInset: 52
        )
        pane.loadViewIfNeeded()
        pane.preferredWidth = 244
        pane.usesVisibilityTranslation = true
        if #available(macOS 26, *) {
            XCTAssertFalse(pane.view.subviews.contains { $0 is KeiraNativeSplitView.SidebarScrollFade })
            return
        }
        let fade = try XCTUnwrap(pane.view.subviews.last as? KeiraNativeSplitView.SidebarScrollFade)
        XCTAssertEqual(fade.blendingMode, .withinWindow)
        XCTAssertEqual(fade.material, .headerView)
        let mask = try XCTUnwrap(fade.layer?.mask as? CAGradientLayer)
        let colors = try XCTUnwrap(mask.colors as? [CGColor])
        XCTAssertEqual(colors.prefix(2).map(\.alpha), [1, 1])
        let stops = try XCTUnwrap(mask.locations?.map(\.doubleValue))
        XCTAssertLessThanOrEqual(stops[1], 0.5)
        XCTAssertEqual(stops.count, colors.count)
        XCTAssertTrue(zip(colors, colors.dropFirst()).allSatisfy { $0.alpha >= $1.alpha })
        XCTAssertTrue(zip(colors, colors.dropFirst()).allSatisfy { $0.alpha - $1.alpha < 0.5 })
        XCTAssertEqual(colors.last?.alpha, 0)
        for width: CGFloat in [244, 120, 0] {
            pane.view.frame = CGRect(x: 0, y: 0, width: width, height: 600)
            pane.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(fade.frame, CGRect(x: 0, y: 548, width: width, height: 52))
            XCTAssertEqual(fade.layer?.mask?.frame, fade.bounds)
            XCTAssertNil(fade.hitTest(CGPoint(x: 30, y: 574)))
        }
    }

    func testInspectorSurfaceKeepsContentBelowUnifiedTitlebar() {
        let pane = KeiraNativeSplitView.TranslatingPaneController(
            edge: .trailing,
            topSafeAreaInset: 52
        )
        pane.loadViewIfNeeded()

        XCTAssertEqual(pane.hostedAdditionalSafeAreaInsets.top, 52)
    }

    func testNativeSplitDividerDoesNotPaintAVisibleBorder() {
        let splitView = KeiraNativeSplitView.BorderlessSplitView()

        XCTAssertEqual(splitView.dividerColor, .clear)
        XCTAssertEqual(splitView.dividerThickness, 0)
    }

    func testToolbarCropsBeforeASingleBlurAndPreservesTransparency() throws {
        let fallback = KeiraNativeSplitView.PassthroughHostingView.make(style: .material)
        XCTAssertNil(fallback.layer?.backgroundFilters)
        let effect = KeiraNativeSplitView.PassthroughHostingView.make(style: .diffuse)
        let layer = try XCTUnwrap(effect.layer)
        let filters = try XCTUnwrap(layer.backgroundFilters as? [CIFilter])
        XCTAssertEqual(filters.map(\.name), ["toolbarRegion", "CIGaussianBlur", "CIColorControls"])
        let color = try XCTUnwrap(filters.last)
        XCTAssertGreaterThan(try XCTUnwrap(color.value(forKey: kCIInputSaturationKey) as? Double), 1)
        XCTAssertTrue(layer.masksToBounds)
        XCTAssertFalse(effect.isAccessibilityElement())
    }

    func testToolbarBackdropTracksContentLeadingEdgeSynchronously() throws {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        var reportedLeadingEdge: CGFloat?
        controller.contentLeadingEdgeDidChange = { reportedLeadingEdge = $0 }
        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: AnyView(Text("Inspector")),
            isSidebarPresented: true,
            isInspectorPresented: true,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 300,
            inspectorWidth: 280,
            minimumInspectorWidth: 280,
            maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: .diffuse
        )
        controller.view.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        let splitView = try XCTUnwrap(
            controller.splitView as? KeiraNativeSplitView.BorderlessSplitView
        )
        splitView.dividerDragWillBegin?()

        let backdrop = try XCTUnwrap(controller.view.subviews.compactMap {
            $0 as? KeiraNativeSplitView.PassthroughHostingView
        }.first)
        let initialFrame = try XCTUnwrap(controller.toolbarBackdropFrame)
        XCTAssertNil(backdrop.hitTest(CGPoint(x: initialFrame.midX, y: initialFrame.midY)))
        XCTAssertEqual(initialFrame.minX, 244, accuracy: 0.5)
        XCTAssertEqual(initialFrame.maxX, 900, accuracy: 0.5)
        XCTAssertEqual(initialFrame.height, 52, accuracy: 0.5)

        // Verify both directions without a run-loop turn between divider updates.
        for width in [245.0, 260, 273, 292, 280, 259, 231, 211] {
            splitView.setPosition(width, ofDividerAt: 0)
            controller.view.layoutSubtreeIfNeeded()
            let bar = try XCTUnwrap(controller.toolbarBackdropFrame)
            let region = try XCTUnwrap(backdrop.layer?.value(
                forKeyPath: "backgroundFilters.toolbarRegion.inputRectangle"
            ) as? CIVector)
            XCTAssertEqual(region.cgRectValue, controller.view.convert(bar, to: nil))
            XCTAssertEqual(bar.minX, try XCTUnwrap(reportedLeadingEdge), accuracy: 0.01)
            XCTAssertEqual(bar.minX, splitView.subviews[1].frame.minX, accuracy: 0.01)
            XCTAssertEqual(bar.maxX, controller.view.bounds.maxX, accuracy: 0.01)
        }

        controller.splitView.setPosition(120, ofDividerAt: 0)
        controller.view.layoutSubtreeIfNeeded()

        let intermediateFrame = try XCTUnwrap(controller.toolbarBackdropFrame)
        XCTAssertEqual(intermediateFrame.minX, 210, accuracy: 0.5)
        XCTAssertEqual(intermediateFrame.maxX, 900, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(reportedLeadingEdge), 210, accuracy: 0.5)

        controller.splitView.setPosition(80, ofDividerAt: 0)
        controller.view.layoutSubtreeIfNeeded()

        let collapsedFrame = try XCTUnwrap(controller.toolbarBackdropFrame)
        XCTAssertEqual(collapsedFrame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(collapsedFrame.maxX, 900, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(reportedLeadingEdge), 0, accuracy: 0.5)
        splitView.dividerDragDidEnd?()
    }

    func testInspectorDividerResizeEnforcesMinimumOrCollapsedWidth() throws {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: AnyView(Text("Inspector")),
            isSidebarPresented: true,
            isInspectorPresented: true,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 300,
            inspectorWidth: 280,
            minimumInspectorWidth: 270,
            maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: nil
        )
        controller.view.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        let splitView = try XCTUnwrap(
            controller.splitView as? KeiraNativeSplitView.BorderlessSplitView
        )
        splitView.dividerDragWillBegin?()

        controller.splitView.setPosition(760, ofDividerAt: 1)
        controller.view.layoutSubtreeIfNeeded()

        let hostedFrame = try XCTUnwrap(controller.inspectorHostedFrame)
        XCTAssertEqual(hostedFrame.minX, 630, accuracy: 0.5)
        XCTAssertEqual(hostedFrame.width, 270, accuracy: 0.5)
        XCTAssertEqual(hostedFrame.maxX, 900, accuracy: 0.5)

        controller.splitView.setPosition(850, ofDividerAt: 1)
        controller.view.layoutSubtreeIfNeeded()

        let collapsedFrame = try XCTUnwrap(controller.inspectorHostedFrame)
        XCTAssertEqual(collapsedFrame.minX, 900, accuracy: 0.5)
        XCTAssertEqual(collapsedFrame.width, 0, accuracy: 0.5)
        splitView.dividerDragDidEnd?()
    }

    func testContentLeadingEdgeIsReportedInSplitViewCoordinates() throws {
        let controller = KeiraNativeSplitView.Controller()
        controller.loadViewIfNeeded()
        var reportedGeometry: KeiraNativeSplitView.Controller.Geometry?
        var publications = 0
        controller.geometryDidChange = { geometry in
            publications += 1
            reportedGeometry = geometry
        }
        controller.install(
            sidebar: AnyView(Text("Sidebar")),
            content: AnyView(Text("Content")),
            inspector: AnyView(Text("Inspector")),
            isSidebarPresented: true,
            isInspectorPresented: true,
            sidebarWidth: 244,
            minimumSidebarWidth: 210,
            maximumSidebarWidth: 360,
            minimumContentWidth: 300,
            inspectorWidth: 280,
            minimumInspectorWidth: 280,
            maximumInspectorWidth: 440,
            sidebarTopSafeAreaInset: 52,
            toolbarBackdrop: nil
        )
        controller.view.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()

        let geometry = try XCTUnwrap(reportedGeometry)
        let laidOutSidebarWidth = try XCTUnwrap(geometry.sidebarWidth)
        XCTAssertGreaterThan(geometry.contentLeadingEdge, 0)
        XCTAssertEqual(geometry.contentLeadingEdge, laidOutSidebarWidth, accuracy: 0.5)

        // Height-only drags must not enqueue new SwiftUI root updates.
        let initialCount = publications
        for height in 601...660 {
            controller.view.frame.size.height = CGFloat(height)
            controller.view.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(publications, initialCount)
        controller.splitView.viewWillStartLiveResize()
        for width in 245...260 {
            controller.splitView.setPosition(CGFloat(width), ofDividerAt: 0)
            controller.view.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(publications, initialCount)
        controller.splitView.viewDidEndLiveResize()
        XCTAssertEqual(publications, initialCount + 1)
        XCTAssertEqual(try XCTUnwrap(reportedGeometry?.sidebarWidth), 260, accuracy: 0.5)
    }
}
